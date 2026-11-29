// The two settings that let one image serve the shared instance and a branch's:
// which hosts are the platform's own site, and which ref of its repository is
// built.
const test = require('node:test');
const assert = require('node:assert/strict');

const { platformHosts, platformRef, platformScope, cookieName } = require('../hosts');

test('no configured hosts means the shared instance: the bare domain and www', () => {
  assert.deepEqual([...platformHosts()], ['kosmos.local', 'www.kosmos.local']);
  assert.deepEqual([...platformHosts('')], ['kosmos.local', 'www.kosmos.local']);
});

test('a branch instance names its own hosts', () => {
  assert.deepEqual([...platformHosts('feat-x.kosmos.local,www.feat-x.kosmos.local')], [
    'feat-x.kosmos.local',
    'www.feat-x.kosmos.local',
  ]);
});

test('the host list tolerates the spaces and case a manifest may carry', () => {
  assert.deepEqual([...platformHosts(' Feat-X.Kosmos.Local , www.Feat-X.kosmos.local ')],
    ['feat-x.kosmos.local', 'www.feat-x.kosmos.local']);
});

test('the shared instance scopes its session to the domain', () => {
  assert.equal(platformScope(platformHosts()), 'kosmos.local');
});

test('a branch instance scopes its session to its own host', () => {
  assert.equal(
    platformScope(platformHosts('feat-x.kosmos.local,www.feat-x.kosmos.local')),
    'feat-x.kosmos.local',
  );
});

test('the shared instance keeps the shared session cookie', () => {
  assert.equal(cookieName(), 'kosmos_cms');
  assert.equal(cookieName('HEAD'), 'kosmos_cms');
});

test('a branch instance keeps a session cookie of its own', () => {
  assert.equal(cookieName('qa-feat-x'), 'kosmos_cms_qa_feat_x');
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
