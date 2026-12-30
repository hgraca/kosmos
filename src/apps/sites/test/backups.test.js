'use strict';

// The backups bucket client against a stub fetch: delimited listings (the signed
// query must keep SigV4's sorted order on every page, and the objects/ tree is
// a single CommonPrefix, never listed), the COMPLETE flag, sizes and MANIFEST.
const test = require('node:test');
const assert = require('node:assert/strict');
const { listSnapshots, canonicalQuery, validStamp, configured } = require('../backups');

const ENV = {
  BACKUP_S3_BUCKET: 'talos-cloud-test-backups',
  BACKUP_S3_ACCESS_KEY: 'AK',
  BACKUP_S3_SECRET_KEY: 'SK',
  BACKUP_S3_ENDPOINT: 's3.example',
  BACKUP_S3_REGION: 'test',
  TALOS_CLOUD_ENV: 'test',
};

function xmlPage({ contents = [], prefixes = [] }, token = '') {
  const body =
    contents.map(({ key, size }) => `<Contents><Key>${key}</Key><Size>${size}</Size></Contents>`).join('') +
    prefixes.map((prefix) => `<CommonPrefixes><Prefix>${prefix}</Prefix></CommonPrefixes>`).join('');
  const truncated = token
    ? `<IsTruncated>true</IsTruncated><NextContinuationToken>${token}</NextContinuationToken>`
    : '<IsTruncated>false</IsTruncated>';
  return `<?xml version="1.0"?><ListBucketResult>${body}${truncated}</ListBucketResult>`;
}

test('validStamp accepts only a stamp', () => {
  assert.equal(validStamp('20261230T070456Z'), true);
  assert.equal(validStamp('../x'), false);
  assert.equal(validStamp(''), false);
});

test('configured needs the bucket, key pair and environment', () => {
  assert.equal(configured(ENV), true);
  assert.equal(configured({ ...ENV, BACKUP_S3_BUCKET: '' }), false);
  assert.equal(configured({ ...ENV, TALOS_CLOUD_ENV: '' }), false);
});

test('canonicalQuery sorts by parameter name and encodes RFC 3986', () => {
  assert.equal(
    canonicalQuery({ prefix: 'test/', 'max-keys': '1000', 'list-type': '2', 'continuation-token': 'abc' }),
    'continuation-token=abc&list-type=2&max-keys=1000&prefix=test%2F',
  );
  assert.equal(canonicalQuery({ 'continuation-token': "a!'()*b" }), 'continuation-token=a%21%27%28%29%2Ab');
});

test('a two-page listing keeps the signed query sorted on page two and groups snapshots', async () => {
  const seen = [];
  const fetchImpl = async (url) => {
    const text = String(url);
    if (text.includes('/MANIFEST')) return new Response('taken-at: now\n', { status: 200 });
    seen.push(text);
    const parsed = new URL(text);
    const prefix = parsed.searchParams.get('prefix') || '';
    const token = parsed.searchParams.get('continuation-token') || '';
    if (prefix === 'test/') {
      return new Response(
        token
          ? xmlPage({ prefixes: ['test/20261229T070456Z/'] })
          : xmlPage({ prefixes: ['test/20261230T070456Z/'] }, 'page2'),
        { status: 200 },
      );
    }
    if (prefix === 'test/20261230T070456Z/') {
      return new Response(
        xmlPage({
          contents: [
            { key: 'test/20261230T070456Z/postgres.dump', size: 1000 },
            { key: 'test/20261230T070456Z/COMPLETE', size: 0 },
          ],
          prefixes: ['test/20261230T070456Z/objects/'],
        }),
        { status: 200 },
      );
    }
    return new Response(
      xmlPage({
        contents: [{ key: 'test/20261229T070456Z/postgres.dump', size: 500 }],
        prefixes: ['test/20261229T070456Z/objects/'],
      }),
      { status: 200 },
    );
  };

  const snapshots = await listSnapshots(ENV, fetchImpl);

  const top = seen.filter((url) => /prefix=test%2F(&|$)/.test(url));
  assert.equal(top.length, 2);
  assert.match(top[0], /\?delimiter=%2F&list-type=2&max-keys=1000&prefix=test%2F$/);
  assert.match(top[1], /\?continuation-token=page2&delimiter=%2F&list-type=2&max-keys=1000&prefix=test%2F$/);
  assert.equal(snapshots.length, 2);
  assert.equal(snapshots[0].stamp, '20261230T070456Z');
  assert.equal(snapshots[0].complete, true);
  assert.equal(snapshots[0].size, 1000);
  assert.equal(snapshots[0].objects, true);
  assert.equal(snapshots[1].stamp, '20261229T070456Z');
  assert.equal(snapshots[1].complete, false);
  assert.equal(snapshots[1].size, 500);
  // the inner listing is delimited too: objects/ never walked per object
  assert.ok(seen.every((url) => url.includes('delimiter=%2F')));
});

test('a listing that does not end fails rather than returning a partial set', async () => {
  const fetchImpl = async (url) =>
    String(url).includes('/MANIFEST')
      ? new Response('taken-at: now\n', { status: 200 })
      : new Response(xmlPage({ prefixes: ['test/20261230T070456Z/'] }, 'again'), { status: 200 });
  await assert.rejects(() => listSnapshots(ENV, fetchImpl));
});
