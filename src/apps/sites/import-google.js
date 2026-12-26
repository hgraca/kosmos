// Google read-only adapter: Drive (owned files), Gmail labels and messages,
// Calendar events and Contacts. Every call is a read; nothing here writes or
// deletes at the provider.
const { icsFromEvent, vcardFromContact, readLimitedBody } = require('./import-formats');

const DRIVE = 'https://www.googleapis.com/drive/v3';
const GMAIL = 'https://gmail.googleapis.com/gmail/v1/users/me';
const CALENDAR = 'https://www.googleapis.com/calendar/v3';
const PEOPLE = 'https://people.googleapis.com/v1';

// Google native documents are exported straight to the open format.
const EXPORT_TARGETS = {
  'application/vnd.google-apps.document': {
    mime: 'application/vnd.oasis.opendocument.text',
    ext: 'odt',
  },
  'application/vnd.google-apps.spreadsheet': {
    mime: 'application/vnd.oasis.opendocument.spreadsheet',
    ext: 'ods',
  },
  'application/vnd.google-apps.presentation': {
    mime: 'application/vnd.oasis.opendocument.presentation',
    ext: 'odp',
  },
};

// Gmail system labels are views, not folders: only the three that hold mail are
// mirrored, and every other system label (spam, trash, categories, UNREAD,
// STARRED, IMPORTANT, CHAT) is skipped. User labels all mirror.
const SYSTEM_FOLDER_IDS = new Set(['INBOX', 'SENT', 'DRAFT']);

const SYSTEM_LABEL_NAMES = { INBOX: 'INBOX', SENT: 'Sent', DRAFT: 'Draft' };

function isNative(mimeType) {
  return String(mimeType || '').startsWith('application/vnd.google-apps.');
}

function exportTargetFor(mimeType) {
  return EXPORT_TARGETS[String(mimeType || '')] || null;
}

function folderNameFor(label) {
  return SYSTEM_LABEL_NAMES[label.id] || String(label.name || label.id || '');
}

// A flat Drive listing becomes the mirrored tree the drive expects, prefixed by
// the source's top-level folder. Parents that are not in the listing (a shared
// folder that slipped through) stop the walk at that name.
function driveTree(items, rootName = 'Google Drive') {
  const idOrder = (a, b) => (String(a.id) < String(b.id) ? -1 : String(a.id) > String(b.id) ? 1 : 0);
  // Build in source-id order: whichever order Drive lists the items in, folder
  // suffixes and their children's paths come out the same on every import.
  const ordered = [...(items || [])].sort(idOrder);
  const byId = new Map(ordered.map((item) => [item.id, item]));
  const paths = new Map();
  // Two sibling folders may share a name in Drive: each keeps its own path, a
  // duplicate one carrying a stable source-id suffix, so their files never merge.
  const folderPaths = new Map();
  const pathFor = (item, seen = new Set()) => {
    if (paths.has(item.id)) return paths.get(item.id);
    if (seen.has(item.id)) return [rootName];
    seen.add(item.id);
    const parentId = (item.parents || [])[0];
    const parent = parentId ? byId.get(parentId) : null;
    const base = parent ? pathFor(parent, seen) : [rootName];
    let full = [...base, item.name];
    const isFolder = item.mimeType === 'application/vnd.google-apps.folder';
    if (isFolder) {
      const taken = (candidate) => folderPaths.has(candidate.join('/')) &&
        folderPaths.get(candidate.join('/')) !== item.id;
      if (taken(full)) {
        const suffix = String(item.id).slice(0, 8);
        let counter = 1;
        let candidate = [...base, `${item.name} (${suffix})`];
        while (taken(candidate)) candidate = [...base, `${item.name} (${suffix}-${counter++})`];
        full = candidate;
      }
      folderPaths.set(full.join('/'), item.id);
    }
    paths.set(item.id, full);
    return full;
  };
  // Folders are resolved first, in id order, before any child path is built.
  for (const item of ordered) {
    if (item.mimeType === 'application/vnd.google-apps.folder') pathFor(item);
  }
  const entries = ordered
    .filter((item) => item.mimeType !== 'application/vnd.google-apps.folder')
    .filter((item) => !isNative(item.mimeType) || exportTargetFor(item.mimeType))
    .map((item) => {
      const target = exportTargetFor(item.mimeType);
      const parts = pathFor(item);
      if (target) {
        parts[parts.length - 1] = `${item.name}.${target.ext}`;
      }
      return {
        id: item.id,
        path: parts.join('/'),
        name: parts[parts.length - 1],
        // The source MIME type stays: the download path decides export vs raw
        // from it, and the ODF target rides in exportMime for the report.
        mimeType: item.mimeType || 'application/octet-stream',
        size: Number(item.size || 0),
        modifiedTime: item.modifiedTime || '',
        native: Boolean(target),
        exportMime: target ? target.mime : '',
      };
    });
  // Drive allows two files with the same name in a folder (and a Google Doc
  // named `Plan` exports as `Plan.odt`, colliding with an uploaded `Plan.odt`):
  // a duplicate path gets a stable source-id suffix so neither file is lost.
  // Sort by source id first so the same file always keeps the plain name,
  // whichever order Drive lists them in, and never take a name a real file has.
  entries.sort(idOrder);
  const used = new Set(entries.map((entry) => entry.path));
  const assigned = new Set();
  for (const entry of entries) {
    if (!assigned.has(entry.path)) {
      assigned.add(entry.path);
      continue;
    }
    const slash = entry.path.lastIndexOf('/');
    const dir = entry.path.slice(0, slash + 1);
    const name = entry.path.slice(slash + 1);
    const dot = name.lastIndexOf('.');
    const base = dot > 0 ? name.slice(0, dot) : name;
    const ext = dot > 0 ? name.slice(dot) : '';
    let unique = `${base} (${String(entry.id).slice(0, 8)})${ext}`;
    let counter = 2;
    while (used.has(`${dir}${unique}`) || assigned.has(`${dir}${unique}`)) {
      unique = `${base} (${String(entry.id).slice(0, 8)}-${counter})${ext}`;
      counter += 1;
    }
    entry.name = unique;
    entry.path = `${dir}${unique}`;
    used.add(entry.path);
    assigned.add(entry.path);
  }
  return entries;
}

function eventOf(raw) {
  return icsFromEvent({
    uid: raw.iCalUID || raw.id,
    summary: raw.summary,
    description: raw.description,
    location: raw.location,
    start: raw.start && (raw.start.dateTime || raw.start.date),
    end: raw.end && (raw.end.dateTime || raw.end.date),
    allDay: Boolean(raw.start && raw.start.date),
    url: raw.htmlLink,
    organizer: raw.organizer ? { email: raw.organizer.email, name: raw.organizer.displayName } : null,
    attendees: (raw.attendees || []).map((a) => ({ email: a.email, name: a.displayName })),
    recurrenceLines: Array.isArray(raw.recurrence) ? raw.recurrence : [],
  });
}

function contactOf(person) {
  const emails = (person.emailAddresses || []).map((e) => ({ value: e.value, type: e.type }));
  const phones = (person.phoneNumbers || []).map((p) => ({ value: p.value, type: p.type }));
  return {
    uid: person.resourceName || '',
    name: (person.names && person.names[0] && person.names[0].displayName) || (emails[0] && emails[0].value) || '',
    emails,
    phones,
    org: (person.organizations || [])
      .map((o) => [o.title, o.name].filter(Boolean).join(', '))
      .filter(Boolean)
      .join('; '),
  };
}

function createGoogle({ accessToken, fetchImpl = fetch }) {
  const request = async (url, { raw = false } = {}) => {
    const answer = await fetchImpl(url, { headers: { authorization: `Bearer ${accessToken}` } });
    if (!answer.ok) throw new Error(`google ${answer.status}`);
    if (raw) {
      const bytes = Buffer.from(await answer.arrayBuffer());
      return { bytes, type: (answer.headers && answer.headers.get && answer.headers.get('content-type')) || '' };
    }
    return answer.json();
  };

  const listAll = async (firstUrl, pick) => {
    const items = [];
    let url = firstUrl;
    while (url) {
      const page = await request(url);
      items.push(...(pick(page) || []));
      url = page.nextPageToken
        ? `${firstUrl}${firstUrl.includes('?') ? '&' : '?'}pageToken=${encodeURIComponent(page.nextPageToken)}`
        : '';
    }
    return items;
  };

  return {
    async driveItems() {
      const query = encodeURIComponent("'me' in owners and trashed = false");
      const url = `${DRIVE}/files?q=${query}&pageSize=1000&fields=nextPageToken,files(id,name,mimeType,size,modifiedTime,parents,ownedByMe)`;
      const items = await listAll(url, (page) => page.files || []);
      return items.filter((item) => item.ownedByMe !== false);
    },
    driveTree(items) {
      return driveTree(items, 'Google Drive');
    },
    async download(item, { maxBytes = 0 } = {}) {
      const target = exportTargetFor(item.mimeType);
      const url = target
        ? `${DRIVE}/files/${encodeURIComponent(item.id)}/export?mimeType=${encodeURIComponent(target.mime)}`
        : `${DRIVE}/files/${encodeURIComponent(item.id)}?alt=media`;
      const answer = await fetchImpl(url, { headers: { authorization: `Bearer ${accessToken}` } });
      if (!answer.ok) throw new Error(`google ${answer.status}`);
      const bytes = await readLimitedBody(answer, maxBytes);
      return { bytes, path: item.path, mimeType: target ? target.mime : item.mimeType };
    },
    async mailFolders() {
      const page = await request(`${GMAIL}/labels`);
      return (page.labels || [])
        .filter((label) => label.type !== 'system' || SYSTEM_FOLDER_IDS.has(label.id))
        .map((label) => ({
          id: label.id,
          name: folderNameFor(label),
          path: `Google/${folderNameFor(label)}`,
        }))
        .filter((folder) => folder.name);
    },
    // One bounded page per call: ids are listed a page at a time and messages
    // are downloaded until the byte budget is reached, so a page never holds a
    // whole label — nor more than budgetBytes of raw mail — in memory. The
    // cursor carries the provider page token and the next index in that list.
    async mailMessages(folderId, { pageToken = '', budgetBytes = 32 * 1024 * 1024, maxMessageBytes = 32 * 1024 * 1024 } = {}) {
      let cursor = { p: '', i: 0 };
      if (pageToken) {
        try {
          cursor = JSON.parse(Buffer.from(pageToken, 'base64url').toString('utf8'));
        } catch {
          cursor = { p: '', i: 0 };
        }
      }
      const url = `${GMAIL}/messages?labelIds=${encodeURIComponent(folderId)}&maxResults=100${
        cursor.p ? `&pageToken=${encodeURIComponent(cursor.p)}` : ''
      }`;
      const page = await request(url);
      const list = page.messages || [];
      const out = [];
      let total = 0;
      let index = Number(cursor.i) || 0;
      while (index < list.length) {
        if (out.length && total >= budgetBytes) break;
        const message = list[index];
        index += 1;
        // Ask the cheap metadata view what the message weighs before fetching
        // its raw form: an oversized message is reported, not buffered.
        const meta = await request(
          `${GMAIL}/messages/${encodeURIComponent(message.id)}?format=metadata&fields=id,sizeEstimate`,
        );
        if (Number((meta && meta.sizeEstimate) || 0) > maxMessageBytes) {
          out.push({ id: message.id, oversized: true });
          continue;
        }
        const full = await request(`${GMAIL}/messages/${encodeURIComponent(message.id)}?format=raw`);
        if (!full.raw) {
          out.push({ id: message.id, failed: true, reason: 'no message content' });
          continue;
        }
        const date = full.internalDate ? new Date(Number(full.internalDate)) : null;
        const raw = Buffer.from(full.raw, 'base64url');
        if (raw.length > maxMessageBytes) {
          out.push({ id: message.id, oversized: true });
          continue;
        }
        out.push({ id: message.id, raw, ...(date ? { date } : {}) });
        total += raw.length;
      }
      let next = '';
      if (index < list.length) {
        next = Buffer.from(JSON.stringify({ p: cursor.p, i: index })).toString('base64url');
      } else if (page.nextPageToken) {
        next = Buffer.from(JSON.stringify({ p: page.nextPageToken, i: 0 })).toString('base64url');
      }
      return { messages: out, nextPageToken: next };
    },
    async calendars() {
      const owned = await listAll(
        `${CALENDAR}/users/me/calendarList`,
        (page) =>
          (page.items || []).filter((entry) => entry.accessRole === 'owner' || entry.primary === true),
      );
      const out = [];
      for (const entry of owned) {
        const events = await listAll(
          `${CALENDAR}/calendars/${encodeURIComponent(entry.id)}/events?maxResults=250&singleEvents=false`,
          (page) => page.items || [],
        );
        out.push({ id: entry.id, name: entry.summary || entry.id, events: events.map(eventOf) });
      }
      return out;
    },
    async contacts() {
      const people = await listAll(
        `${PEOPLE}/people/me/connections?personFields=names,emailAddresses,phoneNumbers,organizations&pageSize=500`,
        (page) => page.connections || [],
      );
      return people.map((person) => vcardFromContact(contactOf(person)));
    },
  };
}

module.exports = createGoogle;
module.exports.createGoogle = createGoogle;
module.exports.driveTree = driveTree;
module.exports.exportTargetFor = exportTargetFor;
module.exports.isNative = isNative;
module.exports.SYSTEM_FOLDER_IDS = SYSTEM_FOLDER_IDS;
module.exports.EXPORT_TARGETS = EXPORT_TARGETS;
module.exports.folderNameFor = folderNameFor;
module.exports.eventOf = eventOf;
module.exports.contactOf = contactOf;
