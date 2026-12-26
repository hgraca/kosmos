// Nextcloud destination: the app password through occ, and CalDAV/CardDAV
// writes into the default calendar and address book.
const test = require('node:test');
const assert = require('node:assert/strict');

const {
  mintAppPassword,
  revokeAppPassword,
  revokeJobTokens,
  authHeader,
  collectionResponses,
  pickCollection,
  createNextcloud,
  objectName,
} = require('../import-nextcloud');

const CALENDARS = `<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
  <d:response><d:href>/remote.php/dav/calendars/user1/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>
  <d:response><d:href>/remote.php/dav/calendars/user1/personal/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/><c:calendar/></d:resourcetype><d:displayname>Personal</d:displayname></d:prop></d:propstat></d:response>
  <d:response><d:href>/remote.php/dav/calendars/user1/holidays/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/><c:calendar/></d:resourcetype><d:displayname>Holidays</d:displayname></d:prop></d:propstat></d:response>
</d:multistatus>`;

const ADDRESSBOOKS = `<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:" xmlns:cr="urn:ietf:params:xml:ns:carddav">
  <d:response><d:href>/remote.php/dav/addressbooks/users/user1/contacts/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/><cr:addressbook/></d:resourcetype><d:displayname>Contacts</d:displayname></d:prop></d:propstat></d:response>
</d:multistatus>`;

test('the app password is minted through occ and parsed from its output', async () => {
  const calls = [];
  const run = (command, args) => {
    calls.push({ command, args });
    return {
      status: 0,
      stdout: 'Created app password\napp password: kFrH9-TXk4s-gUoOQ-KOVH8\n',
      stderr: '',
    };
  };
  const answer = await mintAppPassword({ run, namespace: 'talos-cloud', uid: 'user1@talos-cloud.local' });
  assert.equal(answer.token, 'kFrH9-TXk4s-gUoOQ-KOVH8');
  const exec = calls[0].args;
  assert.ok(exec.includes('user:auth-tokens:add'));
  assert.ok(exec.includes('--name=talos-import'));
  assert.equal(exec[exec.length - 1], 'user1@talos-cloud.local');
});

test('a failed occ call reports an error instead of a token', async () => {
  const run = () => ({ status: 1, stdout: '', stderr: 'user not found' });
  const answer = await mintAppPassword({ run, uid: 'user1@talos-cloud.local' });
  assert.match(answer.error, /user not found/);
  assert.equal(answer.token, undefined);
  assert.equal((await mintAppPassword({ run, uid: 'bad uid\n' })).error, 'uid');
});

test('revoking deletes the named token and tolerates a failed list', async () => {
  const calls = [];
  const run = (command, args) => {
    calls.push(args);
    if (args.includes('user:auth-tokens:list')) {
      return {
        status: 0,
        stdout: JSON.stringify([
          { id: 7, name: 'browser', type: 'temporary' },
          { id: 9, name: 'talos-import', type: 'permanent' },
        ]),
        stderr: '',
      };
    }
    return { status: 0, stdout: '', stderr: '' };
  };
  const answer = await revokeAppPassword({ run, uid: 'user1@talos-cloud.local' });
  assert.equal(answer.revoked, true);
  assert.equal(answer.found, 1);
  const deletion = calls.find((args) => args.includes('user:auth-tokens:delete'));
  assert.ok(deletion);
  assert.equal(deletion[deletion.length - 1], '9');
  assert.equal((await revokeAppPassword({ run: () => ({ status: 1, stdout: '', stderr: '' }), uid: 'u@x' })).revoked, false);
});

test('stale job-named app passwords are swept and other tokens are left alone', async () => {
  const calls = [];
  const run = (command, args) => {
    calls.push(args);
    if (args.includes('user:auth-tokens:list')) {
      return {
        status: 0,
        stdout: JSON.stringify([
          { id: 3, name: 'talos-import-aaaaaaaaaaaaaaaaaaaaaaaa-11111111', type: 'permanent' },
          { id: 4, name: 'talos-import-bbbbbbbbbbbbbbbbbbbbbbbb-22222222', type: 'permanent' },
          { id: 5, name: 'talos-import-my-own-token', type: 'permanent' },
          { id: 6, name: 'my-phone', type: 'permanent' },
        ]),
        stderr: '',
      };
    }
    return { status: 0, stdout: '', stderr: '' };
  };
  const answer = await revokeJobTokens({ run, uid: 'user1@talos-cloud.local' });
  assert.equal(answer.revoked, 2);
  // A sweep whose lease is lost stops before deleting anything further.
  const stale = await revokeJobTokens({ run, uid: 'user1@talos-cloud.local', shouldContinue: () => false });
  assert.equal(stale.revoked, 0);
  const deleted = calls.filter((args) => args.includes('user:auth-tokens:delete')).map((args) => args[args.length - 1]);
  assert.deepEqual(deleted, ['3', '4']);
});

test('the default calendar and address book are picked from the DAV listing', async () => {
  const entries = collectionResponses(CALENDARS);
  assert.equal(entries.length, 3);
  assert.equal(pickCollection(entries, 'calendar', 'personal').href, '/remote.php/dav/calendars/user1/personal/');
  const books = collectionResponses(ADDRESSBOOKS);
  assert.equal(pickCollection(books, 'addressBook', 'contacts').href, '/remote.php/dav/addressbooks/users/user1/contacts/');
  assert.equal(pickCollection([], 'calendar', 'personal'), null);
});

test('events and contacts are PUT into the default collections with Basic auth', async () => {
  const calls = [];
  const fetchImpl = async (url, init) => {
    calls.push({ url, init });
    if (init.method === 'PROPFIND' && url.includes('/calendars/')) {
      return { ok: true, status: 207, text: async () => CALENDARS };
    }
    if (init.method === 'PROPFIND' && url.includes('/addressbooks/')) {
      return { ok: true, status: 207, text: async () => ADDRESSBOOKS };
    }
    return { ok: true, status: 201, text: async () => '' };
  };
  const nextcloud = createNextcloud({ base: 'http://nextcloud:8080/', uid: 'user1@talos-cloud.local', token: 'tok', fetchImpl });
  const calendar = await nextcloud.defaultCalendar();
  const book = await nextcloud.defaultAddressBook();
  await nextcloud.putEvent(calendar.href, 'e1', 'BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n');
  await nextcloud.putContact(book.href, 'c1', 'BEGIN:VCARD\r\nEND:VCARD\r\n');

  const propfind = calls[0];
  assert.match(propfind.url, /remote\.php\/dav\/calendars\/user1%40talos-cloud\.local\/$/);
  assert.equal(propfind.init.headers.authorization, `Basic ${Buffer.from('user1@talos-cloud.local:tok').toString('base64')}`);
  const putEvent = calls.find((call) => call.init.method === 'PUT' && call.url.endsWith('.ics'));
  assert.match(putEvent.url, /\/calendars\/user1\/personal\/import-e1-[0-9a-f]{12}\.ics$/);
  assert.equal(putEvent.init.headers['content-type'], 'text/calendar; charset=utf-8');
  const putContact = calls.find((call) => call.init.method === 'PUT' && call.url.endsWith('.vcf'));
  assert.match(putContact.url, /\/addressbooks\/users\/user1\/contacts\/import-c1-[0-9a-f]{12}\.vcf$/);
  assert.equal(putContact.init.headers['content-type'], 'text/vcard; charset=utf-8');
});

test('a failed DAV write throws so the worker can record the skip', async () => {
  const fetchImpl = async (url, init) => {
    if (init.method === 'PROPFIND') return { ok: true, status: 207, text: async () => CALENDARS };
    return { ok: false, status: 500, text: async () => '' };
  };
  const nextcloud = createNextcloud({ base: 'http://nextcloud', uid: 'u@x', token: 't', fetchImpl });
  await assert.rejects(() => nextcloud.putEvent('/remote.php/dav/calendars/u/personal/', 'e1', 'x'), /caldav 500/);
});

test('auth header and object names are safe and collision-resistant', () => {
  assert.match(authHeader('u@x', 't'), /^Basic /);
  const first = objectName('import-', 'a/b c');
  const second = objectName('import-', 'a_b_c');
  assert.notEqual(first, second, 'lossy sanitizing must not merge two distinct UIDs');
  assert.match(first, /^import-a_b_c-[0-9a-f]{12}$/);
  assert.equal(objectName('import-', 'a/b c'), first);
  assert.equal(objectName('import-', '').startsWith('import-'), true);
});
