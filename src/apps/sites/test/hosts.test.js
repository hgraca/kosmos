// The two settings that let one image serve the shared instance and a branch's:
// which hosts are the platform's own site, and which ref of its repository is
// built.
const test = require('node:test');
const assert = require('node:assert/strict');

const { platformHosts, platformRef, platformScope, cookieName } = require('../hosts');

test('no configured hosts means the shared instance: the bare domain and www', () => {
  assert.deepEqual([...platformHosts()], ['talos-cloud.local', 'www.talos-cloud.local']);
  assert.deepEqual([...platformHosts('')], ['talos-cloud.local', 'www.talos-cloud.local']);
});

test('a branch instance names its own hosts', () => {
  assert.deepEqual([...platformHosts('feat-x.talos-cloud.local,www.feat-x.talos-cloud.local')], [
    'feat-x.talos-cloud.local',
    'www.feat-x.talos-cloud.local',
  ]);
});

test('the host list tolerates the spaces and case a manifest may carry', () => {
  assert.deepEqual([...platformHosts(' Feat-X.Talos-Cloud.Local , www.Feat-X.talos-cloud.local ')],
    ['feat-x.talos-cloud.local', 'www.feat-x.talos-cloud.local']);
});

test('the shared instance scopes its session to the domain', () => {
  assert.equal(platformScope(platformHosts()), 'talos-cloud.local');
});

test('a branch instance scopes its session to its own host', () => {
  assert.equal(
    platformScope(platformHosts('feat-x.talos-cloud.local,www.feat-x.talos-cloud.local')),
    'feat-x.talos-cloud.local',
  );
});

test('the shared instance keeps the shared session cookie', () => {
  assert.equal(cookieName(), 'talos_cloud_cms');
  assert.equal(cookieName('HEAD'), 'talos_cloud_cms');
});

test('a branch instance keeps a session cookie of its own', () => {
  assert.equal(cookieName('qa-feat-x'), 'talos_cloud_cms_qa_feat_x');
  assert.notEqual(cookieName('qa-feat-x'), cookieName('HEAD'));
});

test('an empty ref follows the default branch', () => {
  assert.equal(platformRef(), 'HEAD');
  assert.equal(platformRef('  '), 'HEAD');
});

test('a branch instance builds the ref it was given', () => {
  assert.equal(platformRef('qa-feat-x'), 'qa-feat-x');
  assert.equal(platformRef(' qa-feat-x '), 'qa-feat-x');
});

// The namespace a member's buckets live in: the same label the seeder builds and
// the pages offer as a host, so one account names one namespace however it is
// reached. A drift here would point the storage page at buckets that are not the
// member's.
test('the namespace is the account label, and the platform agrees with the seeder', async () => {
  const { slugFor } = require('../hosts');
  const { hostnameOf } = await import('../platform/src/lib/hostname.mjs');

  for (const login of ['user1@talos-cloud.local', 'aaaa.dddd@talos-cloud.local', 'AAAA.DDDD@talos-cloud.local', 'talos-cloud-admin@talos-cloud.local']) {
    assert.equal(slugFor(login), hostnameOf(login.split('@')[0]), login);
  }
  assert.equal(slugFor('aaaa.dddd@talos-cloud.local'), 'aaaa-dddd');
  assert.equal(slugFor('a_b@talos-cloud.local'), 'a-b');
  assert.equal(slugFor(''), '');
  assert.equal(slugFor(undefined), '');
});

// The portal offers a member's site editor on the slug the session reports: a
// slug no DNS label accepts would build a host that cannot resolve, so the two
// rules for "usable label" must agree.
test('the portal and the pages agree on which slug can name a site host', async () => {
  const { HOSTNAME_OK } = require('../signup');
  const { isHostname } = await import('../platform/src/lib/hostname.mjs');

  for (const slug of ['user1', 'aaaa-dddd', '', 'a', 'a'.repeat(63), 'a'.repeat(64), '-x', 'x-', 'a_b']) {
    assert.equal(HOSTNAME_OK(slug), isHostname(slug), slug);
  }
});

// A well-formed label can still be a host a member has no site on: the platform's
// own hosts, the forge's reserves, and an organisation's `-org` namespace.
test('the portal offers a site editor only on a personal site host', () => {
  const { SITE_HOST_OK } = require('../signup');

  assert.equal(SITE_HOST_OK('user1'), true);
  assert.equal(SITE_HOST_OK('aaaa-dddd'), true);
  for (const host of ['', 'a', '-x', 'a_b', 'a'.repeat(64), 'git', 'admin', 'mail-admin', 'talos-cloud', 'alice-org']) {
    assert.equal(SITE_HOST_OK(host), false, host);
  }
});

// The seeder decides which bucket a person's storage lives under, so its copy of
// the rule is the one that must agree with the portal's. It is read out of the
// script and run, rather than restated: a test that retyped the sed expression
// would compare the test with itself.
test('the seeder reduces a login to the same label the portal does', async () => {
  const { execFileSync } = require('node:child_process');
  const fs = require('node:fs');
  const path = require('node:path');
  const { slugFor } = require('../hosts');

  const script = fs.readFileSync(path.join(__dirname, '../../../../src/scripts/seed-platform.sh'), 'utf8');
  const start = script.indexOf('slugify_name() {');
  const end = script.indexOf('\n}', start);
  assert.ok(start > -1 && end > start, 'the seeder must still define slugify_name');
  const definition = script.slice(start, end + 2);

  for (const login of ['user1@talos-cloud.local', 'aaaa.dddd@talos-cloud.local', 'AAAA.DDDD@talos-cloud.local', 'a_b@talos-cloud.local', 'talos-cloud-admin@talos-cloud.local']) {
    const local = login.split('@')[0];
    const seeded = execFileSync('bash', ['-c', `${definition}\nslugify_name "${local}"`], { encoding: 'utf8' }).trim();
    assert.equal(seeded, slugFor(login), login);
  }

  // The separator the bucket scheme reserves can never appear in a slug, because
  // the seeder collapses every run of them to one dash.
  const doubled = execFileSync('bash', ['-c', `${definition}\nslugify_name "a..b"`], { encoding: 'utf8' }).trim();
  assert.equal(doubled.includes('--'), false, doubled);
});
