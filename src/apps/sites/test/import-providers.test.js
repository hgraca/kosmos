// The read-only provider adapters: tree mirroring, skipped mail folders, ODF
// exports and the interchange formats the destination stores.
const test = require('node:test');
const assert = require('node:assert/strict');

const google = require('../import-google');
const microsoft = require('../import-microsoft');
const { icsFromEvent, vcardFromContact } = require('../import-formats');

function jsonFetch(routes) {
  const calls = [];
  const fetchImpl = async (url, init = {}) => {
    calls.push({ url: String(url), init });
    for (const [pattern, handler] of routes) {
      if (String(url).includes(pattern)) {
        const answer = typeof handler === 'function' ? await handler(url, init) : handler;
        if (Buffer.isBuffer(answer)) {
          return {
            ok: true,
            status: 200,
            headers: { get: () => 'application/octet-stream' },
            arrayBuffer: async () => answer,
          };
        }
        return { ok: true, status: 200, json: async () => answer, arrayBuffer: async () => Buffer.from('') };
      }
    }
    throw new Error(`unexpected fetch ${url}`);
  };
  return { fetchImpl, calls };
}

test('google drive tree mirrors folders and exports native documents to ODF', () => {
  const tree = google.driveTree([
    { id: 'f1', name: 'Docs', mimeType: 'application/vnd.google-apps.folder' },
    { id: 'd1', name: 'Plan', mimeType: 'application/vnd.google-apps.document', parents: ['f1'], size: '0' },
    { id: 'x1', name: 'Sheet', mimeType: 'application/vnd.google-apps.spreadsheet', parents: ['f1'] },
    { id: 'p1', name: 'Deck', mimeType: 'application/vnd.google-apps.presentation', parents: [] },
    { id: 'b1', name: 'note.txt', mimeType: 'text/plain', parents: ['f1'], size: '12' },
    { id: 'u1', name: 'Form', mimeType: 'application/vnd.google-apps.form', parents: [] },
  ]);
  assert.deepEqual(
    tree.map((item) => item.path).sort(),
    [
      'Google Drive/Docs/Plan.odt',
      'Google Drive/Docs/Sheet.ods',
      'Google Drive/Deck.odp',
      'Google Drive/Docs/note.txt',
    ].sort(),
  );
  const doc = tree.find((item) => item.id === 'd1');
  const note = tree.find((item) => item.id === 'b1');
  assert.equal(doc.exportMime, 'application/vnd.oasis.opendocument.text');
  assert.equal(doc.native, true);
  assert.equal(doc.mimeType, 'application/vnd.google-apps.document', 'the source MIME type stays on the item');
  assert.equal(note.native, false);
  assert.equal(note.size, 12);
});

test('google duplicate sibling names get a stable source-id suffix instead of overwriting', () => {
  const items = [
    { id: 'aaaa1111ffff', name: 'Report', mimeType: 'application/vnd.google-apps.document', parents: [] },
    { id: 'bbbb2222ffff', name: 'Report', mimeType: 'application/vnd.google-apps.document', parents: [] },
    { id: 'Report', name: 'Report.odt', mimeType: 'application/octet-stream', parents: [] },
  ];
  const byId = (list) => Object.fromEntries(list.map((item) => [item.id, item.path]));
  const first = google.driveTree(items);
  assert.equal(new Set(first.map((item) => item.path)).size, 3, 'no two items share a destination path');
  // Deterministic whichever order Drive lists them in: the plain name goes to
  // the lowest source id, every other collision carries its own id.
  const reversed = google.driveTree([...items].reverse());
  assert.deepEqual(byId(reversed), byId(first));
  const paths = Object.values(byId(first)).sort();
  assert.deepEqual(paths, [
    'Google Drive/Report (aaaa1111).odt',
    'Google Drive/Report (bbbb2222).odt',
    'Google Drive/Report.odt',
  ].sort());
  // A real file named like a generated suffix does not get collided with either.
  const withLookalike = google.driveTree([
    ...items,
    { id: 'zzzz9999ffff', name: 'Report (aaaa1111).odt', mimeType: 'application/octet-stream', parents: [] },
  ]);
  assert.equal(new Set(withLookalike.map((item) => item.path)).size, 4);
});

test('google duplicate sibling folder names cannot merge their files', () => {
  const tree = google.driveTree([
    { id: 'f1aaaa11', name: 'Docs', mimeType: 'application/vnd.google-apps.folder', parents: [] },
    { id: 'f2bbbb22', name: 'Docs', mimeType: 'application/vnd.google-apps.folder', parents: [] },
    { id: 'file1', name: 'a.txt', mimeType: 'text/plain', parents: ['f1aaaa11'], size: '1' },
    { id: 'file2', name: 'b.txt', mimeType: 'text/plain', parents: ['f2bbbb22'], size: '1' },
  ]);
  const paths = tree.map((item) => item.path).sort();
  assert.equal(paths.length, 2);
  assert.equal(new Set(paths).size, 2, 'the two folders keep distinct paths');
  assert.ok(paths.some((entry) => entry.includes('Docs/a.txt')));
  assert.ok(paths.some((entry) => entry.includes('(f2bbbb22)')), 'the duplicate folder carries its id');
});

test('google drive items are the member\'s own and not trashed', async () => {
  const { fetchImpl, calls } = jsonFetch([
    ['/drive/v3/files?', { files: [
      { id: 'a', name: 'a.txt', mimeType: 'text/plain', ownedByMe: true },
      { id: 'b', name: 'b.txt', mimeType: 'text/plain', ownedByMe: false },
    ] }],
  ]);
  const client = google.createGoogle({ accessToken: 'tok', fetchImpl });
  const items = await client.driveItems();
  assert.deepEqual(items.map((i) => i.id), ['a']);
  assert.match(decodeURIComponent(calls[0].url), /'me' in owners and trashed = false/);
});

test('google native documents export as ODF and binary files download raw', async () => {
  const { fetchImpl, calls } = jsonFetch([
    ['/export?mimeType=', Buffer.from('odt-bytes')],
    ['?alt=media', Buffer.from('raw-bytes')],
  ]);
  const client = google.createGoogle({ accessToken: 'tok', fetchImpl });
  // The item carries the source MIME type; the export target is found from it.
  const [docItem] = client.driveTree([
    { id: 'd1', name: 'Plan', mimeType: 'application/vnd.google-apps.document', parents: [] },
  ]);
  const doc = await client.download(docItem);
  assert.deepEqual(doc.bytes, Buffer.from('odt-bytes'));
  assert.equal(doc.mimeType, 'application/vnd.oasis.opendocument.text');
  assert.match(calls[0].url, /export\?mimeType=application%2Fvnd\.oasis\.opendocument\.text/);
  const bin = await client.download({ id: 'b1', path: 'Google Drive/x.bin', mimeType: 'application/octet-stream' });
  assert.deepEqual(bin.bytes, Buffer.from('raw-bytes'));
});

test('google mail folders keep only INBOX, Sent and Draft; system views and categories are skipped', async () => {
  const { fetchImpl } = jsonFetch([
    ['/labels', { labels: [
      { id: 'INBOX', name: 'INBOX', type: 'system' },
      { id: 'SENT', name: 'SENT', type: 'system' },
      { id: 'SPAM', name: 'SPAM', type: 'system' },
      { id: 'TRASH', name: 'TRASH', type: 'system' },
      { id: 'IMPORTANT', name: 'IMPORTANT', type: 'system' },
      { id: 'UNREAD', name: 'UNREAD', type: 'system' },
      { id: 'STARRED', name: 'STARRED', type: 'system' },
      { id: 'CATEGORY_SOCIAL', name: 'CATEGORY_SOCIAL', type: 'system' },
      { id: 'Label_1', name: 'Work/2026', type: 'user' },
    ] }],
  ]);
  const client = google.createGoogle({ accessToken: 'tok', fetchImpl });
  const folders = await client.mailFolders();
  assert.deepEqual(folders.map((f) => f.name), ['INBOX', 'Sent', 'Work/2026']);
  assert.equal(folders[0].path, 'Google/INBOX');
  assert.equal(folders[2].path, 'Google/Work/2026');
});

test('google mail messages page by cursor and budget with their date', async () => {
  const raw = Buffer.from('Subject: Hi\r\n\r\nHello\r\n').toString('base64url');
  const { fetchImpl, calls } = jsonFetch([
    ['/messages?labelIds=Label_1', (url) =>
      url.includes('pageToken=provider-2')
        ? { messages: [{ id: 'm3' }] }
        : { messages: [{ id: 'm1' }, { id: 'm2' }] },
    ],
    ['/messages/m1?format=metadata', { id: 'm1', sizeEstimate: 10 }],
    ['/messages/m2?format=metadata', { id: 'm2', sizeEstimate: 10 }],
    ['/messages/m3?format=metadata', { id: 'm3', sizeEstimate: 10 }],
    ['/messages/m1?format=raw', { raw, internalDate: '1767600000000' }],
    ['/messages/m2?format=raw', { raw, internalDate: '' }],
    ['/messages/m3?format=raw', { raw, internalDate: '' }],
  ]);
  const client = google.createGoogle({ accessToken: 'tok', fetchImpl });
  const decode = (token) => JSON.parse(Buffer.from(token, 'base64url').toString('utf8'));
  const first = await client.mailMessages('Label_1', { budgetBytes: 1 });
  assert.equal(first.messages.length, 1, 'the byte budget stops the page after one message');
  assert.equal(first.messages[0].raw.toString('utf8'), 'Subject: Hi\r\n\r\nHello\r\n');
  assert.equal(first.messages[0].date.getTime(), 1767600000000);
  assert.deepEqual(decode(first.nextPageToken), { p: '', i: 1 });
  const second = await client.mailMessages('Label_1', { pageToken: first.nextPageToken });
  assert.equal(second.messages.length, 1);
  assert.equal(second.messages[0].id, 'm2');
  assert.equal(second.messages[0].date, undefined);
  assert.equal(second.nextPageToken, '');
  // A provider page token rides the cursor when the list page itself ends.
  const third = await client.mailMessages('Label_1', {
    pageToken: Buffer.from(JSON.stringify({ p: 'provider-2', i: 0 })).toString('base64url'),
  });
  assert.equal(third.messages.length, 1);
  assert.ok(calls.some((call) => call.url.includes('pageToken=provider-2')));
});

test('an oversized mail message is reported, not buffered, and the cursor advances', async () => {
  const small = Buffer.from('Subject: Small\r\n\r\nok\r\n').toString('base64url');
  const { fetchImpl } = jsonFetch([
    ['/messages?labelIds=Label_1', { messages: [{ id: 'big' }, { id: 'ok' }] }],
    ['/messages/big?format=metadata', { id: 'big', sizeEstimate: 5000 }],
    ['/messages/ok?format=metadata', { id: 'ok', sizeEstimate: 10 }],
    ['/messages/ok?format=raw', { raw: small, internalDate: '' }],
  ]);
  const client = google.createGoogle({ accessToken: 'tok', fetchImpl });
  const page = await client.mailMessages('Label_1', { maxMessageBytes: 1000 });
  assert.equal(page.messages[0].id, 'big');
  assert.equal(page.messages[0].oversized, true);
  assert.equal(page.messages[1].id, 'ok');
  assert.ok(page.messages[1].raw);
  assert.equal(page.nextPageToken, '');
});

test('google calendars keep the owned ones and build ICS events with their recurrence', async () => {
  const { fetchImpl } = jsonFetch([
    ['/calendarList', { items: [
      { id: 'me@x', summary: 'Primary', primary: true, accessRole: 'owner' },
      { id: 'shared@x', summary: 'Shared', accessRole: 'reader' },
    ] }],
    ['/calendars/me%40x/events', { items: [
      { id: 'e1', summary: 'Standup', start: { dateTime: '2026-01-05T09:00:00Z' }, end: { dateTime: '2026-01-05T09:30:00Z' }, recurrence: ['RRULE:FREQ=WEEKLY;BYDAY=MO', 'EXDATE;VALUE=DATE:20260112'] },
    ] }],
  ]);
  const client = google.createGoogle({ accessToken: 'tok', fetchImpl });
  const calendars = await client.calendars();
  assert.equal(calendars.length, 1);
  assert.equal(calendars[0].name, 'Primary');
  assert.match(calendars[0].events[0], /SUMMARY:Standup/);
  assert.match(calendars[0].events[0], /DTSTART:20260105T090000Z/);
  assert.match(calendars[0].events[0], /RRULE:FREQ=WEEKLY;BYDAY=MO/);
  assert.match(calendars[0].events[0], /EXDATE;VALUE=DATE:20260112/);
});

test('google contacts become vCards', async () => {
  const { fetchImpl } = jsonFetch([
    ['/people/me/connections', { connections: [
      { resourceName: 'people/1', names: [{ displayName: 'Ada Lovelace' }], emailAddresses: [{ value: 'ada@x', type: 'work' }] },
    ] }],
  ]);
  const client = google.createGoogle({ accessToken: 'tok', fetchImpl });
  const cards = await client.contacts();
  assert.match(cards[0], /BEGIN:VCARD/);
  assert.match(cards[0], /FN:Ada Lovelace/);
  assert.match(cards[0], /EMAIL;TYPE=WORK:ada@x/);
});

test('microsoft drive tree maps Graph parent paths under OneDrive', () => {
  const tree = microsoft.driveTree([
    { id: 'd', name: 'Docs', folder: { childCount: 1 }, parentReference: { path: '/drive/root:' } },
    { id: 'f', name: 'a.txt', file: { mimeType: 'text/plain' }, size: 5, parentReference: { path: '/drive/root:/Docs' } },
    { id: 'g', name: 'b.txt', file: { mimeType: 'text/plain' }, size: 6, parentReference: { path: '/drive/root:' } },
  ]);
  assert.deepEqual(tree.map((i) => i.path), ['OneDrive/Docs/a.txt', 'OneDrive/b.txt']);
});

test('microsoft drive skips remote shared items before walking', async () => {
  const { fetchImpl } = jsonFetch([
    ['/me/drive/root/children', { value: [
      { id: 'r', name: 'Shared folder', folder: { childCount: 2 }, remoteItem: { id: 'x', file: {} }, parentReference: { path: '/drive/root:' } },
      { id: 'f', name: 'mine.txt', file: { mimeType: 'text/plain' }, size: 1, parentReference: { path: '/drive/root:' } },
    ] }],
  ]);
  const client = microsoft.createMicrosoft({ accessToken: 'tok', fetchImpl });
  const items = await client.driveItems();
  assert.deepEqual(items.map((i) => i.id), ['f'], 'the remote item is neither imported nor traversed');
});

test('microsoft drive walks child folders and skips trashed items', async () => {
  const { fetchImpl } = jsonFetch([
    ['/me/drive/root/children', { value: [
      { id: 'd', name: 'Docs', folder: { childCount: 1 }, parentReference: { path: '/drive/root:' } },
      { id: 't', name: 'old.txt', file: { mimeType: 'text/plain' }, deleted: { state: 'deleted' } },
    ] }],
    ['/me/drive/items/d/children', { value: [
      { id: 'f', name: 'a.txt', file: { mimeType: 'text/plain' }, size: 5, parentReference: { path: '/drive/root:/Docs' } },
    ] }],
  ]);
  const client = microsoft.createMicrosoft({ accessToken: 'tok', fetchImpl });
  const items = await client.driveItems();
  assert.deepEqual(items.map((i) => i.id).sort(), ['d', 'f'], 'the deleted item is dropped by the adapter');
  assert.deepEqual(client.driveTree(items).map((i) => i.path), ['OneDrive/Docs/a.txt']);
});

test('microsoft mail folders skip Junk and Deleted Items, nest children and follow nextLink', async () => {
  const { fetchImpl } = jsonFetch([
    ['/me/mailFolders?', (url) =>
      url.includes('page=2')
        ? { value: [{ id: 'arch', displayName: 'Archive', wellKnownName: 'archive' }] }
        : {
            value: [
              { id: 'inbox', displayName: 'Inbox', wellKnownName: 'inbox' },
              { id: 'junk', displayName: 'Junk Email', wellKnownName: 'junkemail' },
              { id: 'del', displayName: 'Deleted Items', wellKnownName: 'deleteditems' },
            ],
            '@odata.nextLink': 'https://graph.microsoft.com/v1.0/me/mailFolders?page=2',
          },
    ],
    ['/me/mailFolders/inbox/childFolders', { value: [
      { id: 'proj', displayName: 'Projects', wellKnownName: null },
    ] }],
    ['/me/mailFolders/proj/childFolders', { value: [] }],
    ['/me/mailFolders/junk/childFolders', { value: [] }],
    ['/me/mailFolders/del/childFolders', { value: [] }],
    ['/me/mailFolders/arch/childFolders', { value: [] }],
  ]);
  const client = microsoft.createMicrosoft({ accessToken: 'tok', fetchImpl });
  const folders = await client.mailFolders();
  assert.deepEqual(folders.map((f) => f.path), ['Outlook/Inbox', 'Outlook/Inbox/Projects', 'Outlook/Archive']);
});

test('microsoft contacts become vCards and calendars build ICS from Graph events', async () => {
  const calls = [];
  const fetchImpl = async (url, init = {}) => {
    calls.push({ url: String(url), headers: init.headers || {} });
    const routes = [
      ['/me/contacts', { value: [
        { id: 'c1', displayName: 'Grace Hopper', emailAddresses: [{ address: 'grace@x', name: 'Grace Hopper' }], businessPhones: ['+1'] },
      ] }],
      ['/me?$select=', { mail: 'me@x', userPrincipalName: 'me@x' }],
      ['/me/calendars?', { value: [
        { id: 'own', name: 'Mine', owner: { address: 'me@x' } },
        { id: 'shared', name: 'Theirs', owner: { address: 'other@x' } },
      ] }],
      ['/me/calendars/own/events', { value: [
        { id: 'e1', subject: 'Demo', start: { dateTime: '2026-02-01T10:00:00.0000000', timeZone: 'UTC' }, end: { dateTime: '2026-02-01T11:00:00.0000000', timeZone: 'UTC' } },
        { id: 'e2', subject: 'Naive', start: { dateTime: '2026-02-01T12:00:00.0000000', timeZone: 'UTC' }, end: { dateTime: '2026-02-01T13:00:00.0000000', timeZone: 'UTC' } },
      ] }],
    ];
    for (const [pattern, body] of routes) {
      if (String(url).includes(pattern)) {
        return { ok: true, status: 200, json: async () => body, arrayBuffer: async () => Buffer.from('') };
      }
    }
    throw new Error(`unexpected ${url}`);
  };
  const client = microsoft.createMicrosoft({ accessToken: 'tok', fetchImpl });
  const cards = await client.contacts();
  assert.match(cards[0], /FN:Grace Hopper/);
  assert.match(cards[0], /EMAIL:grace@x/);
  assert.doesNotMatch(cards[0], /TYPE=GRACE HOPPER/i, 'the display name is not a vCard type');
  const calendars = await client.calendars();
  assert.deepEqual(calendars.map((c) => c.name), ['Mine']);
  assert.match(calendars[0].events[0], /DTSTART:20260201T100000Z/);
  assert.match(calendars[0].events[1], /DTSTART:20260201T120000Z/);
  const eventCall = calls.find((call) => call.url.includes('/events'));
  assert.equal(eventCall.headers.prefer, 'outlook.timezone="UTC"', 'events are requested in UTC so no offset is lost');
});

test('microsoft recurrence patterns become an RRULE with the series range', () => {
  const weekly = microsoft.recurrenceLines({
    pattern: { type: 'weekly', interval: 2, daysOfWeek: ['monday', 'wednesday'] },
    range: { type: 'endDate', endDate: '2026-12-31' },
  });
  assert.deepEqual(weekly, ['RRULE:FREQ=WEEKLY;BYDAY=MO,WE;INTERVAL=2;UNTIL=20261231T235959Z']);
  const monthly = microsoft.recurrenceLines({
    pattern: { type: 'relativeMonthly', interval: 1, index: 'last', daysOfWeek: ['friday'] },
    range: { type: 'numbered', numberOfOccurrences: 6 },
  });
  assert.deepEqual(monthly, ['RRULE:FREQ=MONTHLY;BYDAY=-1FR;INTERVAL=1;COUNT=6']);
  const ordinal = microsoft.recurrenceLines({
    pattern: { type: 'relativeYearly', interval: 1, month: 11, index: 'second', daysOfWeek: ['thursday'] },
    range: { type: 'noEnd' },
  });
  assert.deepEqual(ordinal, ['RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=2TH;INTERVAL=1']);
  assert.deepEqual(microsoft.recurrenceLines({ pattern: { type: 'unknown' }, range: { type: 'noEnd' } }), []);
  assert.deepEqual(microsoft.recurrenceLines(null), []);
  const ics = microsoft.eventOf({
    id: 'e9',
    subject: 'Weekly',
    start: { dateTime: '2026-02-01T10:00:00', timeZone: 'UTC' },
    recurrence: {
      pattern: { type: 'daily', interval: 1 },
      range: { type: 'noEnd' },
    },
  });
  assert.match(ics, /RRULE:FREQ=DAILY;INTERVAL=1/);
});

test('microsoft mail messages page by cursor with their received date', async () => {
  const raw = Buffer.from('Subject: Hey\r\n\r\nBody\r\n');
  const calls = [];
  const fetchImpl = async (url, init = {}) => {
    calls.push(String(url));
    if (String(url).includes('/me/mailFolders/inbox/messages')) {
      return {
        ok: true,
        status: 200,
        json: async () => ({
          value: [{ id: 'm1', receivedDateTime: '2026-01-02T03:04:05Z', size: 10 }],
          '@odata.nextLink': 'https://graph.microsoft.com/v1.0/next-page',
        }),
        arrayBuffer: async () => Buffer.from(''),
      };
    }
    if (String(url).includes('/me/messages/m1/$value')) {
      return { ok: true, status: 200, arrayBuffer: async () => raw };
    }
    return { ok: true, status: 200, json: async () => ({ value: [] }), arrayBuffer: async () => Buffer.from('') };
  };
  const client = microsoft.createMicrosoft({ accessToken: 'tok', fetchImpl });
  const page = await client.mailMessages('inbox');
  assert.equal(page.messages.length, 1);
  assert.equal(page.messages[0].raw.toString(), raw.toString());
  assert.equal(page.messages[0].date.toISOString(), '2026-01-02T03:04:05.000Z');
  const cursor = JSON.parse(Buffer.from(page.nextPageToken, 'base64url').toString('utf8'));
  assert.deepEqual(cursor, { url: 'https://graph.microsoft.com/v1.0/next-page', i: 0 });
  assert.match(calls[0], /\$select=id,receivedDateTime,size/);
});

test('reading a body enforces the byte cap as it streams', async () => {
  const { readLimitedBody } = require('../import-formats');
  const { ReadableStream } = require('node:stream/web');
  const stream = () => new ReadableStream({
    start(controller) {
      controller.enqueue(new Uint8Array(4));
      controller.enqueue(new Uint8Array(4));
      controller.close();
    },
  });
  const small = await readLimitedBody({ body: stream() }, 100);
  assert.equal(small.length, 8);
  await assert.rejects(() => readLimitedBody({ body: stream() }, 5), /file too large/);
});

test('google calendar list follows nextPageToken across pages', async () => {
  const { fetchImpl } = jsonFetch([
    ['/calendarList', (url) =>
      url.includes('pageToken=p2')
        ? { items: [{ id: 'c2@x', summary: 'Work', accessRole: 'owner' }] }
        : { items: [{ id: 'me@x', summary: 'Primary', primary: true, accessRole: 'owner' }], nextPageToken: 'p2' },
    ],
    ['/calendars/me%40x/events', { items: [] }],
    ['/calendars/c2%40x/events', { items: [] }],
  ]);
  const client = google.createGoogle({ accessToken: 'tok', fetchImpl });
  const calendars = await client.calendars();
  assert.deepEqual(calendars.map((c) => c.name), ['Primary', 'Work']);
});

test('the source UID of an ICS or vCard names the destination resource', () => {
  const { uidOf } = require('../import-formats');
  const ics = icsFromEvent({ uid: 'event-uid-1', summary: 'X' });
  assert.equal(uidOf(ics), 'event-uid-1');
  assert.equal(uidOf(vcardFromContact({ uid: 'contact-uid-1', name: 'Y' })), 'contact-uid-1');
  assert.equal(uidOf('no uid here'), '');
  assert.equal(uidOf(''), '');
});

test('event and contact builders escape the iCalendar and vCard specials', () => {
  const ics = icsFromEvent({ uid: 'u1', summary: 'a;b,c', description: 'line1\nline2' });
  assert.match(ics, /SUMMARY:a\\;b\\,c/);
  assert.match(ics, /DESCRIPTION:line1\\nline2/);
  const card = vcardFromContact({ uid: 'v1', name: 'Doe; John', emails: ['j@x'] });
  assert.match(card, /^N:.*Doe\\;/m);
  assert.match(card, /EMAIL:j@x/);
});
