// The CMS gets the six endpoints it calls and nothing else. The point of the
// table is what it refuses: a webhook, a deploy key or a collaborator edit is not
// an editorial action, and each of them would otherwise run with the server's own
// forge token.
// `server` refuses to load without a realm issuer; the modules under test do
// not care which one it is.
process.env.KC_ISSUER ??= 'https://auth.talos-cloud.local/realms/talos-cloud';
const test = require('node:test');
const assert = require('node:assert/strict');

const { isAdminApiRoute } = require('../server');

const REPO = 'repos/talos-cloud/website';

test('the six endpoints Decap calls are admitted', () => {
  assert.equal(isAdminApiRoute('GET', REPO), true, 'the repository, for permissions');
  assert.equal(isAdminApiRoute('GET', `${REPO}/commits`), true, 'last author and date');
  assert.equal(isAdminApiRoute('GET', `${REPO}/git/blobs/abc123`), true, 'file content');
  assert.equal(isAdminApiRoute('GET', `${REPO}/git/trees/main:src/content`), true, 'listing');
  assert.equal(isAdminApiRoute('POST', `${REPO}/contents`), true, 'the batch write');
  assert.equal(isAdminApiRoute('GET', `${REPO}/branches/main`), true, 'the head listFiles reads');
});

test('the branch read is a read, and reaches nothing beyond it', () => {
  assert.equal(isAdminApiRoute('HEAD', `${REPO}/branches/main`), true);
  for (const method of ['POST', 'PUT', 'PATCH', 'DELETE']) {
    assert.equal(
      isAdminApiRoute(method, `${REPO}/branches/main`),
      false,
      `${method} on a branch must be refused`,
    );
  }
  assert.equal(
    isAdminApiRoute('GET', `${REPO}/branches/main/protection`),
    false,
    'a branch read is not a door to its settings',
  );
});

test('HEAD is treated as the GET it is', () => {
  assert.equal(isAdminApiRoute('HEAD', `${REPO}/commits`), true);
});

test('nothing that changes the repository’s own settings is admitted', () => {
  for (const path of [
    `${REPO}/hooks`,
    `${REPO}/keys`,
    `${REPO}/collaborators`,
    `${REPO}/releases`,
    `${REPO}/actions/runners`,
    `${REPO}/transfer`,
    `${REPO}/branches`,
    `${REPO}/git/refs`,
  ]) {
    assert.equal(isAdminApiRoute('POST', path), false, `POST ${path} must be refused`);
    assert.equal(isAdminApiRoute('GET', path), false, `GET ${path} must be refused`);
  }
});

test('the contents endpoint admits a batch and a single file, never a bare read', () => {
  // The editor posts a batch, and also writes, reads and deletes one file at a
  // time — the e2e write probe is exactly that shape.
  assert.equal(isAdminApiRoute('POST', `${REPO}/contents`), true, 'the batch write');
  assert.equal(isAdminApiRoute('PUT', `${REPO}/contents/x.md`), true);
  assert.equal(isAdminApiRoute('DELETE', `${REPO}/contents/x.md`), true);
  assert.equal(isAdminApiRoute('GET', `${REPO}/contents/x.md`), true);
  assert.equal(isAdminApiRoute('PUT', `${REPO}/contents/x/y.md`), true, 'a nested path');
  // A bare `contents` is a listing the CMS does not ask for, and it would let a
  // caller enumerate the repository.
  assert.equal(isAdminApiRoute('GET', `${REPO}/contents`), false);
  assert.equal(isAdminApiRoute('PUT', `${REPO}/contents`), false);
  assert.equal(isAdminApiRoute('DELETE', `${REPO}/contents`), false);
});

test('a path that leaves the repository is not a route', () => {
  assert.equal(isAdminApiRoute('GET', 'repos/talos-cloud/website/../admin/users'), false);
  assert.equal(isAdminApiRoute('GET', 'users'), false);
  assert.equal(isAdminApiRoute('POST', 'orgs/talos-cloud/teams'), false);
});

test('a tree path cannot climb out of the repository', () => {
  // fetch normalises `..`, so admitting it would reach /admin/users.
  assert.equal(isAdminApiRoute('GET', `${REPO}/git/trees/../../admin/users`), false);
  assert.equal(isAdminApiRoute('GET', `${REPO}/git/trees/main:src/../../x`), false);
  // The shape a real call takes is still admitted.
  assert.equal(isAdminApiRoute('GET', `${REPO}/git/trees/main:src/content`), true);
});

test('a path the forge would decode differently is not admitted', () => {
  // The table sees the raw path; the forge decodes what it is handed.
  assert.equal(isAdminApiRoute('GET', `${REPO}/git/trees/%2e%2e%2f%2e%2e%2fadmin`), false);
  assert.equal(isAdminApiRoute('GET', `${REPO}/git/trees/main%2f..%2fx`), false);
  assert.equal(isAdminApiRoute('POST', `${REPO}%2fcontents`), false);
  assert.equal(isAdminApiRoute('GET', `${REPO}/git/blobs/%00`), false);
});

test('a blob or tree path cannot smuggle an extra segment past its pattern', () => {
  assert.equal(isAdminApiRoute('GET', `${REPO}/git/blobs/abc/hooks`), false);
  assert.equal(isAdminApiRoute('GET', `${REPO}/git/trees/main:hooks`), true);
});
