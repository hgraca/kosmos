// The naming rules the storage service decides alone: which names a member may
// address, and which of them are proof of ownership. Those two are different
// questions, and the difference is what keeps one member out of another's bucket.
//
// `storage` refuses to load without its credentials, so they are stubbed here —
// nothing in these tests reaches the gateway.
process.env.STORAGE_ADMIN_TOKEN ??= 'test-admin-token';
process.env.STORAGE_TOKEN ??= 'test-storage-token';
process.env.STORAGE_ADMIN_URL ??= 'http://s3-gateway:9001';

const test = require('node:test');
const assert = require('node:assert/strict');

const { bucketName, defaultBucketName, inNamespace, labelOf, quotaFor, validLabel, validCredentialName, validNamespace, validObjectKey, validImportKey, withinLimit, labelBudget, LIMITS, MAX_NAME, MAX_LABEL, MAX_CREDENTIAL, DEFAULT_LABEL, FEEDBACK_BUCKET, FEEDBACK_KEY, FEEDBACK_MARKER, MAX_OBJECT_BYTES } = require('../storage');

const UUID = '550e8400-e29b-41d4-a716-446655440000';
const OTHER = '550e8400-e29b-41d4-a716-446655440001';

test('a created bucket is led by the member uuid', () => {
  assert.equal(bucketName(UUID, 'photos'), `${UUID}-photos`);
  assert.equal(bucketName(UUID, ''), `${UUID}-default`);
  assert.equal(defaultBucketName(UUID), `${UUID}-default`);
  assert.equal(DEFAULT_LABEL, 'default');
});

test('the default bucket and the created ones share one namespace', () => {
  assert.equal(inNamespace(`${UUID}-default`, UUID), true, 'the seeded default bucket');
  assert.equal(inNamespace(`${UUID}-photos`, UUID), true, 'a bucket the member created');
  assert.equal(inNamespace(OTHER, UUID), false, 'another member');
  assert.equal(inNamespace(`${OTHER}-photos`, UUID), false, 'another member bucket');
  assert.equal(inNamespace(`${UUID}photos`, UUID), false, 'no separator, no member bucket');
});

test('another namespace can never produce the same bucket name', () => {
  for (const label of ['default', 'photos', 'bob']) {
    assert.equal(inNamespace(bucketName(UUID, label), UUID), true);
    assert.equal(inNamespace(bucketName(UUID, label), OTHER), false);
  }
});

test('the namespace is the Keycloak user id, a canonical uuid', () => {
  assert.equal(validNamespace(UUID), true);
  assert.equal(validNamespace(UUID.toUpperCase()), false, 'bucket names are lowercase');
  for (const bad of ['ann', 'aaaa-dddd', '', UUID.slice(0, 35), `${UUID}0`, `${UUID}-extra`]) {
    assert.equal(validNamespace(bad), false, bad);
  }
});

test('a label is what the name carries beyond the namespace', () => {
  assert.equal(labelOf(`${UUID}-default`, UUID), 'default');
  assert.equal(labelOf(`${UUID}-photos`, UUID), 'photos');
  assert.equal(labelOf(`${OTHER}-photos`, UUID), '');
});

test('a label is one DNS label, so every S3 client can carry it', () => {
  assert.equal(MAX_LABEL, 26);
  for (const good of ['default', 'photos', 'a', 'a1', 'my-backups-2026', 'a'.repeat(MAX_LABEL)]) {
    assert.equal(validLabel(good), true, good);
  }
  for (const bad of ['', '-photos', 'photos-', 'Photo', 'photos.old', 'a/b', 'a b', 'a'.repeat(MAX_LABEL + 1)]) {
    assert.equal(validLabel(bad), false, bad);
  }
  for (const doubled of ['a--b', 'photos--', '--photos']) {
    assert.equal(validLabel(doubled), false, doubled);
  }
});

test('the composed name fits what a client must carry', () => {
  assert.equal(MAX_NAME, 63);
  const budget = labelBudget(UUID);
  assert.equal(budget, MAX_LABEL);
  assert.equal(bucketName(UUID, 'x'.repeat(budget)).length, MAX_NAME);
  assert.ok(bucketName(UUID, 'x'.repeat(budget + 1)).length > MAX_NAME);
});

test('a credential name keeps its own bound, so an import name fits', () => {
  const importName = `import-${'a'.repeat(24)}-${'b'.repeat(8)}`;
  assert.equal(importName.length, 40);
  assert.equal(MAX_CREDENTIAL, 40);
  assert.equal(validCredentialName(importName), true);
  assert.equal(validCredentialName('a'.repeat(MAX_CREDENTIAL)), true);
  assert.equal(validCredentialName('a'.repeat(MAX_CREDENTIAL + 1)), false);
  assert.equal(validCredentialName('Bad Slug'), false);
  // A bucket label is still bounded by the uuid prefix.
  assert.equal(validLabel(importName), false);
});

test('the caps are counts, not guesses', () => {
  assert.deepEqual(LIMITS, { buckets: 20, credentials: 8 });
  assert.equal(withinLimit(19, LIMITS.buckets), true);
  assert.equal(withinLimit(20, LIMITS.buckets), false, 'the cap is the ceiling');
  assert.equal(withinLimit(0, LIMITS.credentials), true);
});

test('the quota policy has one default and refuses a missing one', () => {
  assert.deepEqual(quotaFor({ default: { maxSize: 104857600, maxObjects: null } }), {
    maxSize: 104857600,
    maxObjects: null,
  });
  assert.deepEqual(quotaFor({ default: { maxSize: 1024, maxObjects: 10 } }), {
    maxSize: 1024,
    maxObjects: 10,
  });
  assert.throws(() => quotaFor({}), /maxSize/);
  assert.throws(() => quotaFor({ default: { maxSize: 0 } }), /maxSize/);
  assert.throws(() => quotaFor({ default: { maxSize: 'lots' } }), /maxSize/);
  assert.throws(() => quotaFor({ default: { maxSize: 10, maxObjects: 0 } }), /maxObjects/);
});

// The platform's own feedback bucket is outside the member namespace: one
// fixed name and one fixed key, and only UUID-shaped image keys are accepted.
test('the feedback object keys are UUID images and nothing else', () => {
  assert.equal(FEEDBACK_BUCKET, 'feedback-attachments');
  assert.equal(FEEDBACK_KEY, 'sites-feedback');
  assert.equal(FEEDBACK_MARKER, 'owner-feedback-attachments');
  assert.equal(MAX_OBJECT_BYTES, 5 * 1024 * 1024);
  const id = '0193a5c4-7b1e-7c2a-8f00-1234567890ab';
  for (const ext of ['png', 'jpg', 'webp']) {
    assert.equal(validObjectKey(`${id}.${ext}`), true, ext);
  }
  for (const bad of [
    `${id}.gif`,
    `${id}`,
    `../${id}.png`,
    `user-ann/${id}.png`,
    `${id}.png/extra`,
    `${id.toUpperCase()}.png`,
    '',
    null,
  ]) {
    assert.equal(validObjectKey(bad), false, String(bad));
  }
});

test('import destinations accept arbitrary path segments and reject traversal', () => {
  assert.equal(validImportKey('Google Drive/Docs/Plan.odt'), true);
  assert.equal(validImportKey('OneDrive/photo (1).jpg'), true);
  assert.equal(validImportKey('Google Drive/../escape.txt'), false);
  assert.equal(validImportKey('/absolute'), false);
  assert.equal(validImportKey('a//b'), false);
  assert.equal(validImportKey('a\\b'), false);
  assert.equal(validImportKey(''), false);
});
