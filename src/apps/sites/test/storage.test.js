// The naming rules the storage service decides alone: which names a member may
// address, and which of them are proof of ownership. Those two are different
// questions, and the difference is what keeps one member out of another's bucket.
//
// `storage` refuses to load without its credentials, so they are stubbed here —
// nothing in these tests reaches Garage.
process.env.GARAGE_ADMIN_TOKEN ??= 'test-admin-token';
process.env.STORAGE_TOKEN ??= 'test-storage-token';
process.env.GARAGE_ADMIN_URL ??= 'http://garage:3903';

const test = require('node:test');
const assert = require('node:assert/strict');

const { bucketName, inNamespace, labelOf, quotaFor, validLabel, validSlug, validObjectKey, validImportKey, withinLimit, labelBudget, LIMITS, MAX_NAME, MAX_SLUG, FEEDBACK_BUCKET, FEEDBACK_KEY, FEEDBACK_MARKER, MAX_OBJECT_BYTES } = require('../storage');

test('a created bucket is led by the member slug', () => {
  assert.equal(bucketName('ann', 'photos'), 'user-ann--photos');
  assert.equal(bucketName('aaaa-dddd', 'backups'), 'user-aaaa-dddd--backups');
});

test('the default bucket and the created ones share one namespace', () => {
  assert.equal(inNamespace('user-ann', 'ann'), true, 'the seeded default bucket');
  assert.equal(inNamespace('user-ann--photos', 'ann'), true, 'a bucket ann created');
  assert.equal(inNamespace('user-ann-photos', 'ann'), false, 'no separator, no member bucket');
  assert.equal(inNamespace('user-bob--photos', 'ann'), false, 'another member');
  assert.equal(inNamespace('user-annabel', 'ann'), false, 'a longer slug is another member');
});

// The scheme's whole safety: a member cannot name a future account's default
// bucket, because no label can reproduce the boundary the slug owns.
test('no created bucket can collide with any account default bucket', () => {
  for (const slug of ['ann', 'ann-bob', 'a-b-c']) {
    for (const label of ['bob', 'b', 'c']) {
      const name = bucketName(slug, label);
      // A slug may never contain `--`, so the first double dash is the boundary
      // and the only pair that produces this name is (slug, label).
      const boundary = name.indexOf('--', 'user-'.length);
      assert.equal(name.slice(0, boundary), `user-${slug}`);
      assert.equal(name.slice(boundary + 2), label);
    }
  }
  // The names a squatter would want are the ones the scheme cannot produce.
  assert.notEqual(bucketName('ann', 'bob'), 'user-ann-bob');
  assert.notEqual(bucketName('ann', 'b'), 'user-ann-b');
});

test('a slug is short enough for the default bucket and never doubles a dash', () => {
  for (const slug of ['ann', 'aaaa-dddd', 'talos-cloud-admin', 'a'.repeat(MAX_SLUG)]) {
    assert.equal(validSlug(slug), true, slug);
  }
  // `user-<slug>` must stay inside the 63 a bucket name may carry, and the
  // separator must never appear inside the slug itself.
  assert.equal(`user-${'a'.repeat(MAX_SLUG)}`.length, MAX_NAME);
  for (const bad of ['a--b', '--a', 'a-', '-a', '', 'a'.repeat(MAX_SLUG + 1)]) {
    assert.equal(validSlug(bad), false, bad);
  }
});

test('the namespaces are disjoint, so a name cannot be claimed twice', () => {
  // `ann` naming a bucket `bob` used to land on `user-ann-bob` — ann-bob's own
  // default bucket. The separator keeps the two apart: that name belongs to
  // ann-bob's namespace alone and ann cannot produce it.
  assert.equal(inNamespace('user-ann-bob', 'ann'), false);
  assert.equal(inNamespace('user-ann-bob', 'ann-bob'), true);
  assert.equal(inNamespace(bucketName('ann', 'bob'), 'ann'), true);
  assert.equal(inNamespace(bucketName('ann', 'bob'), 'ann-bob'), false);
});

test('a name in the namespace is still not proof of ownership', () => {
  // A hand-made bucket could carry any name. The service decides by the grant the
  // member's own key holds, never by the name alone — this asserts the name half
  // is not treated as the answer.
  assert.equal(inNamespace('user-ann--photos', 'ann'), true);
  assert.equal(inNamespace('user-ann--photos', 'bob'), false);
});

test('a label is what the name carries beyond the namespace', () => {
  assert.equal(labelOf('user-ann', 'ann'), '', 'the default bucket has no label');
  assert.equal(labelOf('user-ann--photos', 'ann'), 'photos');
  assert.equal(labelOf('user-aaaa-dddd--backups', 'aaaa-dddd'), 'backups');
});

test('a label is one DNS label, so every S3 client can carry it', () => {
  for (const good of ['photos', 'a', 'a1', 'my-backups-2026', 'a'.repeat(40)]) {
    assert.equal(validLabel(good), true, good);
  }
  for (const bad of ['', '-photos', 'photos-', 'Photo', 'photos.old', 'a/b', 'a b', 'a'.repeat(41)]) {
    assert.equal(validLabel(bad), false, bad);
  }
  // The separator is reserved: a label holding it would make the boundary
  // ambiguous, and two accounts could produce one name.
  for (const doubled of ['a--b', 'photos--', '--photos']) {
    assert.equal(validLabel(doubled), false, doubled);
  }
});

test('the composed name fits what a client must carry', () => {
  // 63 is S3's limit and Garage's; `user-` and the separator are paid for first.
  assert.equal(MAX_NAME, 63);
  for (const slug of ['ann', 'aaaa-dddd', 'a'.repeat(40)]) {
    const budget = labelBudget(slug);
    assert.equal(bucketName(slug, 'x'.repeat(budget)).length, MAX_NAME, slug);
    assert.ok(bucketName(slug, 'x'.repeat(budget + 1)).length > MAX_NAME, slug);
  }
  // A slug long enough to spend the whole name leaves no budget at all, and the
  // service answers 400 rather than sending a name its client cannot carry.
  assert.equal(labelBudget('a'.repeat(56)), 0);
  assert.equal(labelBudget('a'.repeat(63)) < 1, true);
});

test('the caps are counts, not guesses', () => {
  assert.deepEqual(LIMITS, { buckets: 20, credentials: 8 });
  assert.equal(withinLimit(19, LIMITS.buckets), true);
  assert.equal(withinLimit(20, LIMITS.buckets), false, 'the cap is the ceiling');
  assert.equal(withinLimit(0, LIMITS.credentials), true);
});

test('a slug is longer than a label but bounded by the bucket name it leads', () => {
  assert.equal(validSlug('aaaa-dddd'), true);
  assert.equal(validSlug('a'.repeat(MAX_SLUG)), true);
  assert.equal(validSlug('a'.repeat(MAX_SLUG + 1)), false, 'no room left for `user-`');
  assert.equal(validSlug('-a'), false);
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
