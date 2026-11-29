// The CMS gets the five endpoints it calls and nothing else. The point of the
// table is what it refuses: a webhook, a deploy key or a collaborator edit is not
// an editorial action, and each of them would otherwise run with the server's own
// forge token.
const test = require('node:test');
const assert = require('node:assert/strict');

const { isAdminApiRoute } = require('../server');

const REPO = 'repos/kosmos/website';

test('the five endpoints Decap calls are admitted', () => {
  assert.equal(isAdminApiRoute('GET', REPO), true, 'the repository, for permissions');
  assert.equal(isAdminApiRoute('GET', `${REPO}/commits`), true, 'last author and date');
  assert.equal(isAdminApiRoute('GET', `${REPO}/git/blobs/abc123`), true, 'file content');
  assert.equal(isAdminApiRoute('GET', `${REPO}/git/trees/main:src/content`), true, 'listing');
  assert.equal(isAdminApiRoute('POST', `${REPO}/contents`), true, 'the batch write');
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

test('the write endpoint admits only the batch POST', () => {
  assert.equal(isAdminApiRoute('PUT', `${REPO}/contents/x.md`), false);
  assert.equal(isAdminApiRoute('DELETE', `${REPO}/contents/x.md`), false);
  assert.equal(isAdminApiRoute('GET', `${REPO}/contents`), false);
});

test('a path that leaves the repository is not a route', () => {
  assert.equal(isAdminApiRoute('GET', 'repos/kosmos/website/../admin/users'), false);
  assert.equal(isAdminApiRoute('GET', 'users'), false);
  assert.equal(isAdminApiRoute('POST', 'orgs/kosmos/teams'), false);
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
