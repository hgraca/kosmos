// `/login/session` answers the header: who is signed in, where their site is,
// and whether the dev-only apps are offered where the platform runs.
// `server` refuses to load without a realm issuer; the module under test does
// not care which one it is.
process.env.KC_ISSUER ??= 'https://auth.talos-cloud.local/realms/talos-cloud';
const test = require('node:test');
const assert = require('node:assert/strict');

const { sessionAnswer } = require('../server');

const member = { login: 'user1@talos-cloud.local', email: 'user1@example.com' };

test('the dev-only apps are offered only in local', () => {
  assert.equal(sessionAnswer(member, 'local').dev, true);
  assert.equal(sessionAnswer(member, 'staging').dev, false);
  assert.equal(sessionAnswer(member, 'prod').dev, false);
});

test('an unset environment is not local', () => {
  assert.equal(sessionAnswer(member, '').dev, false);
  assert.equal(sessionAnswer(member, undefined).dev, false);
});

test('a signed-out visitor gets no session to answer', () => {
  assert.deepEqual(sessionAnswer(null, 'local'), { signedIn: false });
});

test('a signed-in answer still carries the site slug', () => {
  const answer = sessionAnswer({ login: 'aaaa.dddd@talos-cloud.local' }, 'local');
  assert.equal(answer.signedIn, true);
  assert.equal(answer.user, 'aaaa.dddd@talos-cloud.local');
  assert.equal(answer.slug, 'aaaa-dddd');
});

test('the export is offered only where the seeder serves it', () => {
  assert.equal(sessionAnswer(member, 'local', true).export, true);
  assert.equal(sessionAnswer(member, 'local', false).export, false);
});

test('the backoffice is offered only to a member of talos-cloud-admins', () => {
  assert.equal(sessionAnswer(member, 'local').admin, false);
  assert.equal(sessionAnswer({ ...member, groups: [] }, 'local').admin, false);
  assert.equal(sessionAnswer({ ...member, groups: ['talos-cloud-users'] }, 'local').admin, false);
  assert.equal(sessionAnswer({ ...member, groups: ['talos-cloud-admins'] }, 'local').admin, true);
  assert.equal(
    sessionAnswer({ ...member, groups: ['talos-cloud-users', 'talos-cloud-admins'] }, 'staging').admin,
    true,
  );
});
