// Microsoft read-only adapter: OneDrive (owned files), Outlook mail folders
// and messages, Calendars and Contacts, over Microsoft Graph.
const { icsFromEvent, vcardFromContact, readLimitedBody } = require('./import-formats');

const GRAPH = 'https://graph.microsoft.com/v1.0';

// Folders the member does not read as mail; they are skipped like Gmail's spam
// and trash.
const SKIP_WELL_KNOWN = new Set(['deleteditems', 'junkemail', 'drafts', 'conflicts', 'syncissues', 'serverfailures', 'localfailures', 'recoverableitemsdeletions']);

function isFolder(item) {
  return Boolean(item && item.folder);
}

// Graph reports an item's parent as a path (`/drive/root:/A/B`), so the tree is
// built from the parent path rather than a second listing.
function driveTree(items, rootName = 'OneDrive') {
  return (items || [])
    .filter((item) => !isFolder(item))
    .map((item) => {
      const rawPath = String((item.parentReference && item.parentReference.path) || '');
      const marker = '/root:';
      const at = rawPath.indexOf(marker);
      const tail = at >= 0 ? rawPath.slice(at + marker.length).replace(/^\/+/, '') : '';
      const segments = [rootName, ...tail.split('/').filter(Boolean), item.name];
      return {
        id: item.id,
        path: segments.join('/'),
        name: item.name,
        mimeType: (item.file && item.file.mimeType) || 'application/octet-stream',
        size: Number(item.size || 0),
        modifiedTime: item.lastModifiedDateTime || '',
        native: false,
        exportMime: '',
        downloadUrl: item['@microsoft.graph.downloadUrl'] || '',
      };
    });
}

function folderPathFor(name, parentPath) {
  return parentPath ? `${parentPath}/${name}` : name;
}

// Graph reports event times in the mailbox's timezone without an offset unless
// the request pins `Prefer: outlook.timezone="UTC"`; a naive value is read as
// UTC here, matching that pinned request.
function graphDate(value, timeZone) {
  if (!value) return '';
  let text = String(value).replace(/(\.\d{3})\d+/, '$1');
  const zone = String(timeZone || 'UTC').toUpperCase();
  if (!/[zZ]$|[+-]\d\d:?\d\d$/.test(text) && zone === 'UTC') text += 'Z';
  return text;
}

// Graph spells the relative week ordinal as a word; iCalendar takes its number.
const GRAPH_ORDINALS = { first: 1, second: 2, third: 3, fourth: 4, last: -1 };

const GRAPH_WEEKDAYS = {
  sunday: 'SU',
  monday: 'MO',
  tuesday: 'TU',
  wednesday: 'WE',
  thursday: 'TH',
  friday: 'FR',
  saturday: 'SA',
};

// Graph describes a recurrence as pattern + range; iCalendar takes one RRULE.
// The common patterns are translated; an unknown one is left out rather than
// emitting a rule that says something else.
function recurrenceLines(recurrence) {
  if (!recurrence || !recurrence.pattern || !recurrence.range) return [];
  const { pattern, range } = recurrence;
  const interval = Number(pattern.interval) > 0 ? Number(pattern.interval) : 1;
  const days = (pattern.daysOfWeek || []).map((day) => GRAPH_WEEKDAYS[String(day).toLowerCase()]).filter(Boolean);
  const index = GRAPH_ORDINALS[String(pattern.index || '').toLowerCase()];
  const parts = [];
  switch (String(pattern.type || '').toLowerCase()) {
    case 'daily':
      parts.push('FREQ=DAILY');
      break;
    case 'weekly':
      parts.push('FREQ=WEEKLY');
      if (days.length) parts.push(`BYDAY=${days.join(',')}`);
      break;
    case 'absolutemonthly':
      parts.push('FREQ=MONTHLY');
      if (pattern.dayOfMonth) parts.push(`BYMONTHDAY=${Number(pattern.dayOfMonth)}`);
      break;
    case 'relativemonthly':
      parts.push('FREQ=MONTHLY');
      if (days.length && Number.isFinite(index)) parts.push(`BYDAY=${index}${days[0]}`);
      break;
    case 'absoluteyearly':
      parts.push('FREQ=YEARLY');
      if (pattern.month) parts.push(`BYMONTH=${Number(pattern.month)}`);
      if (pattern.dayOfMonth) parts.push(`BYMONTHDAY=${Number(pattern.dayOfMonth)}`);
      break;
    case 'relativeyearly':
      parts.push('FREQ=YEARLY');
      if (pattern.month) parts.push(`BYMONTH=${Number(pattern.month)}`);
      if (days.length && Number.isFinite(index)) parts.push(`BYDAY=${index}${days[0]}`);
      break;
    default:
      return [];
  }
  parts.push(`INTERVAL=${interval}`);
  const rangeType = String(range.type || '').toLowerCase();
  if (rangeType === 'numbered' && Number(range.numberOfOccurrences) > 0) {
    parts.push(`COUNT=${Number(range.numberOfOccurrences)}`);
  }
  if (rangeType === 'enddate' && range.endDate) {
    parts.push(`UNTIL=${String(range.endDate).replace(/-/g, '')}T235959Z`);
  }
  return [`RRULE:${parts.join(';')}`];
}

function eventOf(raw) {
  return icsFromEvent({
    uid: raw.iCalUId || raw.id,
    summary: raw.subject,
    description: (raw.body && (raw.body.contentType === 'html' ? stripHtml(raw.body.content) : raw.body.content)) || raw.bodyPreview,
    location: raw.location && raw.location.displayName,
    start: graphDate(raw.start && raw.start.dateTime, raw.start && raw.start.timeZone),
    end: graphDate(raw.end && raw.end.dateTime, raw.end && raw.end.timeZone),
    allDay: Boolean(raw.isAllDay),
    url: raw.webLink,
    organizer: raw.organizer && raw.organizer.emailAddress
      ? { email: raw.organizer.emailAddress.address, name: raw.organizer.emailAddress.name }
      : null,
    attendees: (raw.attendees || []).map((a) => ({
      email: a.emailAddress && a.emailAddress.address,
      name: a.emailAddress && a.emailAddress.name,
    })),
    recurrenceLines: recurrenceLines(raw.recurrence),
  });
}

function stripHtml(html) {
  return String(html || '')
    .replace(/<br\s*\/?>/gi, '\n')
    .replace(/<\/p>/gi, '\n')
    .replace(/<[^>]+>/g, '')
    .replace(/&nbsp;/g, ' ')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .trim();
}

function contactOf(raw) {
  // Graph's emailAddresses[].name is the contact's display name, not a
  // vCard TYPE such as work or home, so it is deliberately dropped.
  const emails = (raw.emailAddresses || []).map((e) => ({ value: e.address }));
  const phones = [...(raw.businessPhones || []), ...(raw.homePhones || [])].map((value) => ({ value }));
  return {
    uid: raw.id,
    name: raw.displayName || (emails[0] && emails[0].value) || '',
    emails,
    phones,
    org: [raw.companyName, raw.jobTitle].filter(Boolean).join(', '),
  };
}

function createMicrosoft({ accessToken, fetchImpl = fetch }) {
  const request = async (url, { raw = false, follow = true, headers = {} } = {}) => {
    const answer = await fetchImpl(url, {
      headers: { authorization: `Bearer ${accessToken}`, ...headers },
      redirect: follow ? 'follow' : 'manual',
    });
    if (!answer.ok) throw new Error(`graph ${answer.status}`);
    if (raw) {
      return { bytes: Buffer.from(await answer.arrayBuffer()) };
    }
    return answer.json();
  };

  const listAll = async (firstUrl, pick, options = {}) => {
    const items = [];
    let url = firstUrl;
    while (url) {
      const page = await request(url, options);
      items.push(...(pick(page) || []));
      url = page['@odata.nextLink'] || '';
    }
    return items;
  };

  const childFolders = async (folderId) => {
    return listAll(
      `${GRAPH}/me/mailFolders/${encodeURIComponent(folderId)}/childFolders?$top=100`,
      (page) => page.value || [],
    );
  };

  const walkFolders = async (folder, parentPath, out, seen = new Set()) => {
    if (!folder || seen.has(folder.id)) return;
    seen.add(folder.id);
    const wellKnown = String(folder.wellKnownName || '').toLowerCase();
    const path = folderPathFor(folder.displayName || folder.id, parentPath);
    const skip = SKIP_WELL_KNOWN.has(wellKnown);
    if (!skip) out.push({ id: folder.id, name: folder.displayName || folder.id, path: `Outlook/${path}` });
    for (const child of await childFolders(folder.id)) {
      await walkFolders(child, path, out, seen);
    }
  };

  return {
    async driveItems() {
      const queue = [`${GRAPH}/me/drive/root/children?$top=200`];
      const items = [];
      const seen = new Set();
      while (queue.length) {
        const url = queue.shift();
        const page = await request(url);
        for (const item of page.value || []) {
          if (!item || seen.has(item.id)) continue;
          seen.add(item.id);
          // Remote items point into another drive and are not the member's own
          // content; they are not imported and not walked.
          if (item.deleted || item.remoteItem) continue;
          items.push(item);
          if (isFolder(item)) {
            queue.push(`${GRAPH}/me/drive/items/${encodeURIComponent(item.id)}/children?$top=200`);
          }
        }
        if (page['@odata.nextLink']) queue.push(page['@odata.nextLink']);
      }
      return items;
    },
    driveTree(items) {
      return driveTree(items, 'OneDrive');
    },
    async download(item, { maxBytes = 0 } = {}) {
      let url = item.downloadUrl;
      if (!url) {
        const entry = await request(`${GRAPH}/me/drive/items/${encodeURIComponent(item.id)}?$select=@microsoft.graph.downloadUrl`);
        url = entry['@microsoft.graph.downloadUrl'] || `${GRAPH}/me/drive/items/${encodeURIComponent(item.id)}/content`;
      }
      const answer = await fetchImpl(url, { headers: url.startsWith(GRAPH) ? { authorization: `Bearer ${accessToken}` } : {} });
      if (!answer.ok) throw new Error(`graph download ${answer.status}`);
      const bytes = await readLimitedBody(answer, maxBytes);
      return { bytes, path: item.path, mimeType: item.mimeType };
    },
    async mailFolders() {
      const folders = await listAll(`${GRAPH}/me/mailFolders?$top=100`, (page) => page.value || []);
      const out = [];
      for (const folder of folders) {
        await walkFolders(folder, '', out);
      }
      return out;
    },
    // One bounded page per call: messages are downloaded until the byte budget
    // is reached and the cursor keeps the provider page URL plus the next index,
    // so neither a whole folder nor a whole page of large mail is held at once.
    async mailMessages(folderId, { pageToken = '', budgetBytes = 32 * 1024 * 1024, maxMessageBytes = 32 * 1024 * 1024 } = {}) {
      let cursor = {
        url: `${GRAPH}/me/mailFolders/${encodeURIComponent(folderId)}/messages?$top=100&$select=id,receivedDateTime,size`,
        i: 0,
      };
      if (pageToken) {
        try {
          cursor = JSON.parse(Buffer.from(pageToken, 'base64url').toString('utf8'));
        } catch {
          // An unreadable cursor starts the folder again.
        }
      }
      const page = await request(cursor.url);
      const list = page.value || [];
      const out = [];
      let total = 0;
      let index = Number(cursor.i) || 0;
      while (index < list.length) {
        if (out.length && total >= budgetBytes) break;
        const message = list[index];
        index += 1;
        if (Number(message.size || 0) > maxMessageBytes) {
          out.push({ id: message.id, oversized: true });
          continue;
        }
        const answer = await fetchImpl(`${GRAPH}/me/messages/${encodeURIComponent(message.id)}/$value`, {
          headers: { authorization: `Bearer ${accessToken}` },
        });
        if (!answer.ok) {
          out.push({ id: message.id, failed: true, reason: `graph ${answer.status}` });
          continue;
        }
        let raw;
        try {
          raw = await readLimitedBody(answer, maxMessageBytes);
        } catch (error) {
          if (/file too large/i.test(String(error && error.message))) {
            out.push({ id: message.id, oversized: true });
            continue;
          }
          throw error;
        }
        const date = message.receivedDateTime ? new Date(message.receivedDateTime) : null;
        out.push({ id: message.id, raw, ...(date ? { date } : {}) });
        total += raw.length;
      }
      let next = '';
      if (index < list.length) {
        next = Buffer.from(JSON.stringify({ url: cursor.url, i: index })).toString('base64url');
      } else if (page['@odata.nextLink']) {
        next = Buffer.from(JSON.stringify({ url: page['@odata.nextLink'], i: 0 })).toString('base64url');
      }
      return { messages: out, nextPageToken: next };
    },
    async calendars() {
      const me = await request(`${GRAPH}/me?$select=mail,userPrincipalName`);
      const calendars = await listAll(`${GRAPH}/me/calendars?$top=200`, (page) => page.value || []);
      const own = [me.mail, me.userPrincipalName].filter(Boolean).map((value) => value.toLowerCase());
      const out = [];
      for (const calendar of calendars) {
        const owner = calendar.owner && calendar.owner.address ? String(calendar.owner.address).toLowerCase() : '';
        // Shared calendars the member merely sees are not owned by them.
        if (owner && own.length && !own.includes(owner)) continue;
        const events = await listAll(
          `${GRAPH}/me/calendars/${encodeURIComponent(calendar.id)}/events?$top=200`,
          (page) => page.value || [],
          { headers: { prefer: 'outlook.timezone="UTC"' } },
        );
        out.push({ id: calendar.id, name: calendar.name || calendar.id, events: events.map(eventOf) });
      }
      return out;
    },
    async contacts() {
      const contacts = await listAll(`${GRAPH}/me/contacts?$top=200`, (page) => page.value || []);
      return contacts.map((contact) => vcardFromContact(contactOf(contact)));
    },
  };
}

module.exports = createMicrosoft;
module.exports.createMicrosoft = createMicrosoft;
module.exports.driveTree = driveTree;
module.exports.SKIP_WELL_KNOWN = SKIP_WELL_KNOWN;
module.exports.eventOf = eventOf;
module.exports.contactOf = contactOf;
module.exports.recurrenceLines = recurrenceLines;
