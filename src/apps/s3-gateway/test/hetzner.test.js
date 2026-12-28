const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { createGateway } = require('../gateway');
const { FakeUpstream } = require('./fake-upstream');
const { s3Request, adminRequest } = require('./client');
const { endpointUrl } = require('../upstream');

const UUID = '550e8400-e29b-41d4-a716-446655440000';
const DEFAULT_BUCKET = `${UUID}-default`;

async function setup({ quotasFile = null } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 's3-gateway-'));
  const fake = new FakeUpstream({ secrets: { operator: 'operator-secret' } });
  const upstreamUrl = await fake.listen();
  const stateFile = path.join(dir, 'state.json');
  let quotas = quotasFile;
  if (!quotas) {
    quotas = path.join(dir, 'bucket-quotas.json');
    fs.writeFileSync(quotas, JSON.stringify({ default: { maxSize: 10737418240, maxObjects: null }, byAccountType: {} }));
  }
  const config = {
    TALOS_CLOUD_ENV: 'staging',
    STATE_FILE: stateFile,
    QUOTAS_FILE: quotas,
    ADMIN_TOKEN: 'admin-token',
    HETZNER_S3_ENDPOINT: upstreamUrl,
    HETZNER_S3_REGION: 'nbg1',
    HETZNER_S3_ACCESS_KEY: 'operator',
    HETZNER_S3_SECRET_KEY: 'operator-secret',
  };
  const gateway = createGateway(config);
  const { adminPort, s3Port } = await gateway.listen({ adminPort: 0, s3Port: 0 });
  return {
    dir,
    fake,
    gateway,
    config,
    stateFile,
    adminPort,
    s3Port,
    async close() {
      await gateway.close();
      await fake.close();
    },
  };
}

async function createMemberBucket(ctx, { name = DEFAULT_BUCKET } = {}) {
  const bucket = await adminRequest(ctx.adminPort, 'CreateBucket', { globalAlias: name });
  assert.equal(bucket.status, 200, bucket.text);
  return bucket.json.id;
}

async function createCredential(ctx, bucketId, { name = 'cred', read = true, write = true, alias } = {}) {
  const key = await adminRequest(ctx.adminPort, 'CreateKey', { name });
  assert.equal(key.status, 200, key.text);
  const grant = await adminRequest(ctx.adminPort, 'AllowBucketKey', {
    bucketId,
    accessKeyId: key.json.accessKeyId,
    permissions: { read, write },
  });
  assert.equal(grant.status, 200, grant.text);
  if (alias) {
    const added = await adminRequest(ctx.adminPort, 'AddBucketAlias', {
      bucketId,
      accessKeyId: key.json.accessKeyId,
      localAlias: alias,
    });
    assert.equal(added.status, 200, added.text);
  }
  return key.json;
}

test('a member bucket, key and alias are served through the admin API and S3 path', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const bucketInfo = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(bucketInfo.status, 200);
    assert.deepEqual(bucketInfo.json.globalAliases, [DEFAULT_BUCKET]);
    assert.deepEqual(bucketInfo.json.keys, []);

    const credential = await createCredential(ctx, bucketId, { name: DEFAULT_BUCKET, alias: 'default' });
    const listed = await adminRequest(ctx.adminPort, 'ListBuckets');
    assert.deepEqual(listed.json, [{ id: bucketId, globalAliases: [DEFAULT_BUCKET] }]);
    const keys = await adminRequest(ctx.adminPort, 'ListKeysInfo');
    assert.equal(keys.json[0].name, DEFAULT_BUCKET);
    assert.equal(keys.json[0].accessKeyId, credential.accessKeyId);
    const withAlias = await adminRequest(ctx.adminPort, 'GetBucketInfo', { globalAlias: DEFAULT_BUCKET });
    assert.deepEqual(withAlias.json.keys[0].bucketLocalAliases, ['default']);

    const put = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/hello.txt',
      credentials: credential,
      body: 'hello',
      headers: { 'content-type': 'text/plain' },
    });
    assert.equal(put.status, 200, put.body);
    const stored = ctx.fake.buckets.get(DEFAULT_BUCKET).objects.get('hello.txt');
    assert.equal(stored.toString(), 'hello');

    const got = await s3Request({
      port: ctx.s3Port,
      method: 'GET',
      path: '/default/hello.txt',
      credentials: credential,
    });
    assert.equal(got.status, 200);
    assert.equal(got.body, 'hello');

    const byName = await s3Request({
      port: ctx.s3Port,
      method: 'HEAD',
      path: `/${DEFAULT_BUCKET}/hello.txt`,
      credentials: credential,
    });
    assert.equal(byName.status, 200);
    assert.equal(byName.headers['content-length'], '5');

    const usage = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(usage.json.bytes, 5);
    assert.equal(usage.json.objects, 1);

    const list = await s3Request({ port: ctx.s3Port, method: 'GET', path: '/', credentials: credential });
    assert.equal(list.status, 200);
    assert.match(list.body, new RegExp(DEFAULT_BUCKET));

    const removed = await s3Request({
      port: ctx.s3Port,
      method: 'DELETE',
      path: '/default/hello.txt',
      credentials: credential,
    });
    assert.equal(removed.status, 204);
    const afterDelete = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(afterDelete.json.bytes, 0);
    assert.equal(afterDelete.json.objects, 0);
  } finally {
    await ctx.close();
  }
});

test('grants are enforced for reads and writes separately', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    await createCredential(ctx, bucketId, { name: 'seed', read: true, write: true });
    const reader = await createCredential(ctx, bucketId, { name: 'reader', read: true, write: false });
    const writer = await createCredential(ctx, bucketId, { name: 'writer', read: false, write: true, alias: 'inbox' });

    const seeded = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: `/${DEFAULT_BUCKET}/file.txt`,
      credentials: reader,
      body: 'x',
    });
    assert.equal(seeded.status, 403);

    const write = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/inbox/file.txt',
      credentials: writer,
      body: 'y',
    });
    assert.equal(write.status, 200, write.body);

    const writeRead = await s3Request({
      port: ctx.s3Port,
      method: 'GET',
      path: `/${DEFAULT_BUCKET}/file.txt`,
      credentials: writer,
    });
    assert.equal(writeRead.status, 403);

    const read = await s3Request({
      port: ctx.s3Port,
      method: 'GET',
      path: `/${DEFAULT_BUCKET}/file.txt`,
      credentials: reader,
    });
    assert.equal(read.status, 200);
    assert.equal(read.body, 'y');

    // A write-only key must not learn the bucket names through ListBuckets.
    const listedForWriter = await s3Request({
      port: ctx.s3Port,
      method: 'GET',
      path: '/',
      credentials: writer,
    });
    assert.equal(listedForWriter.status, 200);
    assert.doesNotMatch(listedForWriter.body, new RegExp(DEFAULT_BUCKET));
    const listedForReader = await s3Request({
      port: ctx.s3Port,
      method: 'GET',
      path: '/',
      credentials: reader,
    });
    assert.match(listedForReader.body, new RegExp(DEFAULT_BUCKET));
  } finally {
    await ctx.close();
  }
});

test('an expired credential and an unknown key are refused', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const past = new Date(Date.now() - 60 * 60 * 1000).toISOString();
    const expired = await adminRequest(ctx.adminPort, 'CreateKey', { name: 'old', expiration: past });
    await adminRequest(ctx.adminPort, 'AllowBucketKey', {
      bucketId,
      accessKeyId: expired.json.accessKeyId,
      permissions: { read: true, write: true },
    });
    const answer = await s3Request({
      port: ctx.s3Port,
      method: 'GET',
      path: '/',
      credentials: expired.json,
    });
    assert.equal(answer.status, 403);
    const unknown = await s3Request({
      port: ctx.s3Port,
      method: 'GET',
      path: '/',
      credentials: { accessKeyId: 'GKUNKNOWN', secretAccessKey: 'nope' },
    });
    assert.equal(unknown.status, 403);
  } finally {
    await ctx.close();
  }
});

test('the bucket quota is enforced on size and object count', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const credential = await createCredential(ctx, bucketId, { alias: 'default' });
    const quota = await adminRequest(ctx.adminPort, 'UpdateBucket', {
      id: bucketId,
      quotas: { maxSize: 10, maxObjects: 1 },
    });
    assert.equal(quota.status, 200, quota.text);

    const first = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/a.txt',
      credentials: credential,
      body: '0123456789',
    });
    assert.equal(first.status, 200, first.body);

    const second = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/b.txt',
      credentials: credential,
      body: 'x',
    });
    assert.equal(second.status, 403);
    assert.match(second.body, /QuotaExceeded/);

    const overwrite = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/a.txt',
      credentials: credential,
      body: '0123456789',
    });
    assert.equal(overwrite.status, 200, overwrite.body);

    const tooBig = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/a.txt',
      credentials: credential,
      body: '01234567890',
    });
    assert.equal(tooBig.status, 403);
    assert.match(tooBig.body, /QuotaExceeded/);

    const removed = await s3Request({
      port: ctx.s3Port,
      method: 'DELETE',
      path: '/default/a.txt',
      credentials: credential,
    });
    assert.equal(removed.status, 204);

    const accepted = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/b.txt',
      credentials: credential,
      body: 'x',
    });
    assert.equal(accepted.status, 200, accepted.body);
  } finally {
    await ctx.close();
  }
});

test('copy, multipart quotas and batch delete update usage', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const credential = await createCredential(ctx, bucketId, { alias: 'default' });
    const source = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/source.txt',
      credentials: credential,
      body: 'copyme',
    });
    assert.equal(source.status, 200);
    for (const source of ['/default/../other/key.txt', '/default/a/./b', '/default/..%2fother']) {
      const refused = await s3Request({
        port: ctx.s3Port,
        method: 'PUT',
        path: '/default/badcopy.txt',
        credentials: credential,
        headers: { 'x-amz-copy-source': source },
      });
      assert.equal(refused.status, 400, source);
      assert.match(refused.body, /InvalidArgument/);
    }
    const copy = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/copy.txt',
      credentials: credential,
      headers: { 'x-amz-copy-source': '/default/source.txt' },
    });
    assert.equal(copy.status, 200, copy.body);
    assert.equal(ctx.fake.buckets.get(DEFAULT_BUCKET).objects.get('copy.txt').toString(), 'copyme');
    const afterCopy = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(afterCopy.json.bytes, 12);
    assert.equal(afterCopy.json.objects, 2);

    const init = await s3Request({
      port: ctx.s3Port,
      method: 'POST',
      path: '/default/big.bin',
      query: 'uploads',
      credentials: credential,
    });
    assert.equal(init.status, 200, init.body);
    const uploadId = /<UploadId>([^<]+)<\/UploadId>/.exec(init.body)[1];
    const partOne = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/big.bin',
      query: `partNumber=1&uploadId=${uploadId}`,
      credentials: credential,
      body: '12345',
    });
    assert.equal(partOne.status, 200, partOne.body);
    const partTwo = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/big.bin',
      query: `partNumber=2&uploadId=${uploadId}`,
      credentials: credential,
      body: '67890',
    });
    assert.equal(partTwo.status, 200, partTwo.body);
    await adminRequest(ctx.adminPort, 'UpdateBucket', { id: bucketId, quotas: { maxSize: 20, maxObjects: null } });
    const tooLarge = await s3Request({
      port: ctx.s3Port,
      method: 'POST',
      path: '/default/big.bin',
      query: `uploadId=${uploadId}`,
      credentials: credential,
      body: '<CompleteMultipartUpload><Part><PartNumber>1</PartNumber></Part><Part><PartNumber>2</PartNumber></Part></CompleteMultipartUpload>',
    });
    assert.equal(tooLarge.status, 403);
    assert.match(tooLarge.body, /QuotaExceeded/);
    assert.equal(ctx.fake.buckets.get(DEFAULT_BUCKET).objects.has('big.bin'), false);

    await adminRequest(ctx.adminPort, 'UpdateBucket', { id: bucketId, quotas: { maxSize: 30, maxObjects: null } });
    const complete = await s3Request({
      port: ctx.s3Port,
      method: 'POST',
      path: '/default/big.bin',
      query: `uploadId=${uploadId}`,
      credentials: credential,
      body: '<CompleteMultipartUpload><Part><PartNumber>1</PartNumber></Part><Part><PartNumber>2</PartNumber></Part></CompleteMultipartUpload>',
    });
    assert.equal(complete.status, 200, complete.body);
    assert.equal(ctx.fake.buckets.get(DEFAULT_BUCKET).objects.get('big.bin').toString(), '1234567890');
    const afterMultipart = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(afterMultipart.json.bytes, 22);
    assert.equal(afterMultipart.json.objects, 3);

    const batch = await s3Request({
      port: ctx.s3Port,
      method: 'POST',
      path: '/default',
      query: 'delete',
      credentials: credential,
      body: '<Delete><Object><Key>copy.txt</Key></Object><Object><Key>big.bin</Key></Object></Delete>',
    });
    assert.equal(batch.status, 200, batch.body);
    const afterBatch = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(afterBatch.json.bytes, 6);
    assert.equal(afterBatch.json.objects, 1);
  } finally {
    await ctx.close();
  }
});

test('a bucket that is not empty is refused, and the state survives a restart', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const credential = await createCredential(ctx, bucketId, { alias: 'default' });
    await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/a.txt',
      credentials: credential,
      body: 'data',
    });
    const refused = await adminRequest(ctx.adminPort, 'DeleteBucket', { id: bucketId });
    assert.equal(refused.status, 400);
    assert.match(refused.text, /not empty/i);

    await s3Request({
      port: ctx.s3Port,
      method: 'DELETE',
      path: '/default/a.txt',
      credentials: credential,
    });

    await ctx.gateway.close();
    const next = createGateway(ctx.config);
    const ports = await next.listen({ adminPort: 0, s3Port: 0 });

    const listed = await adminRequest(ports.adminPort, 'ListBuckets');
    assert.equal(listed.json.length, 1);
    const info = await adminRequest(ports.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(info.json.keys[0].accessKeyId, credential.accessKeyId);
    const read = await s3Request({
      port: ports.s3Port,
      method: 'GET',
      path: '/default/a.txt',
      credentials: credential,
    });
    assert.equal(read.status, 404);
    const deleted = await adminRequest(ports.adminPort, 'DeleteBucket', { id: bucketId });
    assert.equal(deleted.status, 204, deleted.text);
    await next.close();
  } finally {
    await ctx.fake.close();
  }
});

test('administration needs the bearer token and known endpoints', async () => {
  const ctx = await setup();
  try {
    const unauthorized = await adminRequest(ctx.adminPort, 'ListBuckets', {}, 'wrong');
    assert.equal(unauthorized.status, 401);
    // Same UTF-16 length, more bytes: must answer 401, never crash.
    const multibyte = await fetch(`http://127.0.0.1:${ctx.adminPort}/v2/ListBuckets`, {
      method: 'POST',
      headers: { authorization: 'Bearer \u00e9dmin-token', 'content-type': 'application/json' },
      body: '{}',
    });
    assert.equal(multibyte.status, 401);
    const unknown = await adminRequest(ctx.adminPort, 'Nope', {});
    assert.equal(unknown.status, 404);
  } finally {
    await ctx.close();
  }
});

test('GET may read only; mutating admin endpoints need POST', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const key = await adminRequest(ctx.adminPort, 'CreateKey', { name: 'one' });
    const getAdmin = async (endpoint, query) => {
      const answer = await fetch(`http://127.0.0.1:${ctx.adminPort}/v2/${endpoint}?${query}`, {
        headers: { authorization: 'Bearer admin-token' },
      });
      return { status: answer.status, text: await answer.text() };
    };
    const created = await getAdmin('CreateKey', 'name=evil');
    assert.equal(created.status, 405);
    const deletedKey = await getAdmin('DeleteKey', `id=${key.json.accessKeyId}`);
    assert.equal(deletedKey.status, 405);
    const deletedBucket = await getAdmin('DeleteBucket', `id=${bucketId}`);
    assert.equal(deletedBucket.status, 405);
    const keys = await adminRequest(ctx.adminPort, 'ListKeysInfo');
    assert.equal(keys.json.length, 1);
    const buckets = await adminRequest(ctx.adminPort, 'ListBuckets');
    assert.equal(buckets.json.length, 1);
  } finally {
    await ctx.close();
  }
});

test('the admin lists paginate with limit and offset', async () => {
  const ctx = await setup();
  try {
    for (const suffix of ['one', 'two', 'three']) {
      await createMemberBucket(ctx, { name: `${UUID}-${suffix}` });
    }
    const first = await adminRequest(ctx.adminPort, 'ListBuckets', { limit: 2 });
    assert.equal(first.status, 200);
    assert.equal(first.json.length, 2);
    const next = await adminRequest(ctx.adminPort, 'ListBuckets', {
      limit: 2,
      offset: first.json[first.json.length - 1].id,
    });
    assert.equal(next.json.length, 1);
    const past = await adminRequest(ctx.adminPort, 'ListBuckets', { limit: 2, offset: 'missing' });
    assert.deepEqual(past.json, []);
  } finally {
    await ctx.close();
  }
});

test('a bucket created without an explicit update takes the policy default', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 's3-gateway-quota-'));
  const quotasFile = path.join(dir, 'bucket-quotas.json');
  fs.writeFileSync(quotasFile, JSON.stringify({ default: { maxSize: 5, maxObjects: 2 }, byAccountType: {} }));
  const ctx = await setup({ quotasFile });
  try {
    const bucketId = await createMemberBucket(ctx);
    const info = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.deepEqual(info.json.quotas, { maxSize: 5, maxObjects: 2 });
    const credential = await createCredential(ctx, bucketId, { alias: 'default' });
    const tooBig = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/big.txt',
      credentials: credential,
      body: '123456',
    });
    assert.equal(tooBig.status, 403);
    assert.match(tooBig.body, /QuotaExceeded/);
    for (const key of ['a.txt', 'b.txt']) {
      const put = await s3Request({
        port: ctx.s3Port,
        method: 'PUT',
        path: `/default/${key}`,
        credentials: credential,
        body: '1',
      });
      assert.equal(put.status, 200, put.body);
    }
    const tooMany = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/c.txt',
      credentials: credential,
      body: '1',
    });
    assert.equal(tooMany.status, 403);
    assert.match(tooMany.body, /QuotaExceeded/);
  } finally {
    await ctx.close();
  }
});

test('part copies and partial completions charge the object once; duplicate deletes subtract once', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const credential = await createCredential(ctx, bucketId, { alias: 'default' });
    const source = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/source.txt',
      credentials: credential,
      body: 'abcdef',
    });
    assert.equal(source.status, 200);
    const init = await s3Request({
      port: ctx.s3Port,
      method: 'POST',
      path: '/default/copied.bin',
      query: 'uploads',
      credentials: credential,
    });
    const uploadId = /<UploadId>([^<]+)<\/UploadId>/.exec(init.body)[1];
    const partCopy = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/copied.bin',
      query: `partNumber=1&uploadId=${uploadId}`,
      credentials: credential,
      headers: { 'x-amz-copy-source': '/default/source.txt' },
    });
    assert.equal(partCopy.status, 200, partCopy.body);
    const partTwo = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/copied.bin',
      query: `partNumber=2&uploadId=${uploadId}`,
      credentials: credential,
      body: 'zz',
    });
    assert.equal(partTwo.status, 200, partTwo.body);
    const beforeComplete = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(beforeComplete.json.bytes, 6, 'uploaded parts are not charged before completion');
    assert.equal(beforeComplete.json.objects, 1);
    const complete = await s3Request({
      port: ctx.s3Port,
      method: 'POST',
      path: '/default/copied.bin',
      query: `uploadId=${uploadId}`,
      credentials: credential,
      body: '<CompleteMultipartUpload><Part><PartNumber>1</PartNumber></Part></CompleteMultipartUpload>',
    });
    assert.equal(complete.status, 200, complete.body);
    const copied = await s3Request({
      port: ctx.s3Port,
      method: 'GET',
      path: '/default/copied.bin',
      credentials: credential,
    });
    assert.equal(copied.body, 'abcdef');
    const afterComplete = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(afterComplete.json.bytes, 12);
    assert.equal(afterComplete.json.objects, 2);
    const batch = await s3Request({
      port: ctx.s3Port,
      method: 'POST',
      path: '/default',
      query: 'delete',
      credentials: credential,
      body: '<Delete><Object><Key>copied.bin</Key></Object><Object><Key>copied.bin</Key></Object></Delete>',
    });
    assert.equal(batch.status, 200, batch.body);
    const afterBatch = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(afterBatch.json.bytes, 6, 'a repeated key subtracts once');
    assert.equal(afterBatch.json.objects, 1);
  } finally {
    await ctx.close();
  }
});

test('object keys with dot segments are refused before the backend', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const credential = await createCredential(ctx, bucketId, { alias: 'default' });
    for (const path of ['/default/a/../b', '/default/a/./b', '/default/%2e%2e/x']) {
      const answer = await s3Request({
        port: ctx.s3Port,
        method: 'PUT',
        path,
        credentials: credential,
        body: 'x',
      });
      assert.equal(answer.status, 400, path);
      assert.match(answer.body, /InvalidArgument/);
    }
    const put = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/keep.txt',
      credentials: credential,
      body: 'x',
    });
    assert.equal(put.status, 200, put.body);
    const batch = await s3Request({
      port: ctx.s3Port,
      method: 'POST',
      path: '/default',
      query: 'delete',
      credentials: credential,
      body: '<Delete><Object><Key>../other/x</Key></Object></Delete>',
    });
    assert.equal(batch.status, 400);
    assert.match(batch.body, /InvalidArgument/);
    assert.equal(ctx.fake.buckets.get(DEFAULT_BUCKET).objects.has('keep.txt'), true);
  } finally {
    await ctx.close();
  }
});

test('a partially failed batch delete subtracts only the deleted objects', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const credential = await createCredential(ctx, bucketId, { alias: 'default' });
    for (const key of ['a.txt', 'b.txt']) {
      const put = await s3Request({
        port: ctx.s3Port,
        method: 'PUT',
        path: `/default/${key}`,
        credentials: credential,
        body: '12345',
      });
      assert.equal(put.status, 200, put.body);
    }
    ctx.fake.failDeleteKeys.add('b.txt');
    const batch = await s3Request({
      port: ctx.s3Port,
      method: 'POST',
      path: '/default',
      query: 'delete',
      credentials: credential,
      body: '<Delete><Object><Key>a.txt</Key></Object><Object><Key>b.txt</Key></Object></Delete>',
    });
    assert.equal(batch.status, 200, batch.body);
    assert.match(batch.body, /<Error><Key>b\.txt<\/Key>/);
    const info = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(info.json.bytes, 5);
    assert.equal(info.json.objects, 1);
    assert.equal(ctx.fake.buckets.get(DEFAULT_BUCKET).objects.has('b.txt'), true);
  } finally {
    await ctx.close();
  }
});

test('copy quota accounting reconciles a source that grew before the copy', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const credential = await createCredential(ctx, bucketId, { alias: 'default' });
    await adminRequest(ctx.adminPort, 'UpdateBucket', { id: bucketId, quotas: { maxSize: 30, maxObjects: null } });
    const source = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/source.txt',
      credentials: credential,
      body: '1234',
    });
    assert.equal(source.status, 200, source.body);
    ctx.fake.copySourceGrowth = 10;
    const copy = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/dest.txt',
      headers: { 'x-amz-copy-source': '/default/source.txt' },
      credentials: credential,
    });
    assert.equal(copy.status, 200, copy.body);
    const afterCopy = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(afterCopy.json.bytes, 18, 'the copied object is charged at the size that landed');
    assert.equal(afterCopy.json.objects, 2);
    const init = await s3Request({
      port: ctx.s3Port,
      method: 'POST',
      path: '/default/part.bin',
      query: 'uploads',
      credentials: credential,
    });
    const uploadId = /<UploadId>([^<]+)<\/UploadId>/.exec(init.body)[1];
    const partCopy = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/part.bin',
      query: `partNumber=1&uploadId=${uploadId}`,
      headers: { 'x-amz-copy-source': '/default/source.txt' },
      credentials: credential,
    });
    assert.equal(partCopy.status, 200, partCopy.body);
    ctx.fake.copySourceGrowth = 0;
    const blocked = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/other.txt',
      credentials: credential,
      body: 'x',
    });
    assert.equal(blocked.status, 403, 'the copied part reserves its landed size');
    const abort = await s3Request({
      port: ctx.s3Port,
      method: 'DELETE',
      path: '/default/part.bin',
      query: `uploadId=${uploadId}`,
      credentials: credential,
    });
    assert.equal(abort.status, 204, abort.body);
    const allowed = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/other.txt',
      credentials: credential,
      body: '12',
    });
    assert.equal(allowed.status, 200, allowed.body);
    const info = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(info.json.bytes, 20);
    assert.equal(info.json.objects, 3);
  } finally {
    await ctx.close();
  }
});

test('in-progress multipart bytes count against the bucket quota', async () => {
  const ctx = await setup();
  let next = null;
  try {
    const bucketId = await createMemberBucket(ctx);
    const credential = await createCredential(ctx, bucketId, { alias: 'default' });
    await adminRequest(ctx.adminPort, 'UpdateBucket', { id: bucketId, quotas: { maxSize: 10, maxObjects: null } });
    const init = await s3Request({
      port: ctx.s3Port,
      method: 'POST',
      path: '/default/pending.bin',
      query: 'uploads',
      credentials: credential,
    });
    const uploadId = /<UploadId>([^<]+)<\/UploadId>/.exec(init.body)[1];
    const partOne = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/pending.bin',
      query: `partNumber=1&uploadId=${uploadId}`,
      credentials: credential,
      body: '12345678',
    });
    assert.equal(partOne.status, 200, partOne.body);
    const partTwo = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/pending.bin',
      query: `partNumber=2&uploadId=${uploadId}`,
      credentials: credential,
      body: '123',
    });
    assert.equal(partTwo.status, 403);
    assert.match(partTwo.body, /QuotaExceeded/);
    const smaller = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/pending.bin',
      query: `partNumber=1&uploadId=${uploadId}`,
      credentials: credential,
      body: '1234',
    });
    assert.equal(smaller.status, 200, smaller.body);
    const object = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/obj.txt',
      credentials: credential,
      body: '12345',
    });
    assert.equal(object.status, 200, object.body);
    const blocked = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/obj2.txt',
      credentials: credential,
      body: '12',
    });
    assert.equal(blocked.status, 403, 'pending part bytes plus objects must fit maxSize');
    await ctx.gateway.close();
    next = createGateway(ctx.config);
    const ports = await next.listen({ adminPort: 0, s3Port: 0 });
    const stillBlocked = await s3Request({
      port: ports.s3Port,
      method: 'PUT',
      path: '/default/obj2.txt',
      credentials: credential,
      body: '12',
    });
    assert.equal(stillBlocked.status, 403, 'reconciliation keeps the tracked parts against the quota');
    const abort = await s3Request({
      port: ports.s3Port,
      method: 'DELETE',
      path: '/default/pending.bin',
      query: `uploadId=${uploadId}`,
      credentials: credential,
    });
    assert.equal(abort.status, 204, abort.body);
    const allowed = await s3Request({
      port: ports.s3Port,
      method: 'PUT',
      path: '/default/obj2.txt',
      credentials: credential,
      body: '12',
    });
    assert.equal(allowed.status, 200, allowed.body);
    const info = await adminRequest(ports.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(info.json.bytes, 7);
    assert.equal(info.json.objects, 2);
    // A failed part upload rolls its reservation back, freeing the quota.
    const retry = await s3Request({
      port: ports.s3Port,
      method: 'POST',
      path: '/default/retry.bin',
      query: 'uploads',
      credentials: credential,
    });
    const retryId = /<UploadId>([^<]+)<\/UploadId>/.exec(retry.body)[1];
    ctx.fake.failUploadPart = true;
    const failed = await s3Request({
      port: ports.s3Port,
      method: 'PUT',
      path: '/default/retry.bin',
      query: `partNumber=1&uploadId=${retryId}`,
      credentials: credential,
      body: '12',
    });
    assert.equal(failed.status, 500);
    ctx.fake.failUploadPart = false;
    const room = await s3Request({
      port: ports.s3Port,
      method: 'PUT',
      path: '/default/room.txt',
      credentials: credential,
      body: '1',
    });
    assert.equal(room.status, 200, 'the failed part reservation was released');
    await next.close();
    next = null;
  } finally {
    if (next) await next.close();
    await ctx.fake.close();
  }
});

test('readiness checks the selected backend credentials', async () => {
  const ctx = await setup();
  try {
    const ok = await fetch(`http://127.0.0.1:${ctx.adminPort}/healthz`);
    assert.equal(ok.status, 200);
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 's3-gateway-unready-'));
    const quotasFile = path.join(dir, 'bucket-quotas.json');
    fs.writeFileSync(quotasFile, JSON.stringify({ default: { maxSize: 10, maxObjects: null }, byAccountType: {} }));
    const unreadyConfig = { ...ctx.config };
    delete unreadyConfig.HETZNER_S3_ACCESS_KEY;
    delete unreadyConfig.HETZNER_S3_SECRET_KEY;
    unreadyConfig.STATE_FILE = path.join(dir, 'state.json');
    unreadyConfig.QUOTAS_FILE = quotasFile;
    const unready = createGateway(unreadyConfig);
    const ports = await unready.listen({ adminPort: 0, s3Port: 0 });
    const refused = await fetch(`http://127.0.0.1:${ports.adminPort}/healthz`);
    assert.equal(refused.status, 503);
    await unready.close();
  } finally {
    await ctx.close();
  }
});

test('unsupported POST operations are refused rather than forwarded', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const credential = await createCredential(ctx, bucketId, { alias: 'default' });
    const formPost = await s3Request({
      port: ctx.s3Port,
      method: 'POST',
      path: '/default/direct.txt',
      credentials: credential,
      body: '<PostData/>',
    });
    assert.equal(formPost.status, 501);
    assert.match(formPost.body, /NotImplemented/);
    assert.equal(ctx.fake.buckets.get(DEFAULT_BUCKET).objects.size, 0);
    const info = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(info.json.bytes, 0);
    assert.equal(info.json.objects, 0);
  } finally {
    await ctx.close();
  }
});

test('unsupported methods are refused before grant checks', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const credential = await createCredential(ctx, bucketId, { alias: 'default', read: true, write: false });
    const patchMethod = await s3Request({
      port: ctx.s3Port,
      method: 'PATCH',
      path: '/default/file.txt',
      credentials: credential,
      body: 'x',
    });
    assert.equal(patchMethod.status, 405);
    assert.match(patchMethod.body, /MethodNotAllowed/);
  } finally {
    await ctx.close();
  }
});

test('batch delete keeps raw request keys and refuses quiet mode', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const credential = await createCredential(ctx, bucketId, { alias: 'default' });
    const put = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/foo%252Fbar',
      credentials: credential,
      body: '1234',
    });
    assert.equal(put.status, 200, put.body);
    assert.equal(ctx.fake.buckets.get(DEFAULT_BUCKET).objects.get('foo%2Fbar').toString(), '1234');
    const quiet = await s3Request({
      port: ctx.s3Port,
      method: 'POST',
      path: '/default',
      query: 'delete',
      credentials: credential,
      body: '<Delete><Quiet>true</Quiet><Object><Key>foo%2Fbar</Key></Object></Delete>',
    });
    assert.equal(quiet.status, 501);
    const before = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(before.json.bytes, 4);
    const batch = await s3Request({
      port: ctx.s3Port,
      method: 'POST',
      path: '/default',
      query: 'delete&encoding-type=url',
      credentials: credential,
      body: '<Delete><Object><Key>foo%2Fbar</Key></Object></Delete>',
    });
    assert.equal(batch.status, 200, batch.body);
    const after = await adminRequest(ctx.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(after.json.bytes, 0);
    assert.equal(after.json.objects, 0);
    assert.equal(ctx.fake.buckets.get(DEFAULT_BUCKET).objects.size, 0);
  } finally {
    await ctx.close();
  }
});

test('control subresources are refused rather than forwarded', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const credential = await createCredential(ctx, bucketId, { alias: 'default' });
    const putPolicy = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default',
      query: 'policy',
      credentials: credential,
      body: '<Policy/>',
    });
    assert.equal(putPolicy.status, 403);
    assert.match(putPolicy.body, /AccessDenied/);
    const deletePolicy = await s3Request({
      port: ctx.s3Port,
      method: 'DELETE',
      path: '/default',
      query: 'policy',
      credentials: credential,
    });
    assert.equal(deletePolicy.status, 403);
    const objectTagging = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/file.txt',
      query: 'tagging',
      credentials: credential,
      body: '<Tagging/>',
    });
    assert.equal(objectTagging.status, 403);
    const versioning = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default',
      query: 'versioning',
      credentials: credential,
      body: '<VersioningConfiguration/>',
    });
    assert.equal(versioning.status, 403);
    assert.match(versioning.body, /AccessDenied/);
    assert.equal(ctx.fake.buckets.get(DEFAULT_BUCKET).objects.size, 0);
  } finally {
    await ctx.close();
  }
});

test('acl and grant headers are refused before reaching the backend', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const credential = await createCredential(ctx, bucketId, { alias: 'default' });
    for (const [name, value] of [
      ['x-amz-acl', 'public-read'],
      ['x-amz-grant-read', 'uri="http://acs.amazonaws.com/groups/global/AllUsers"'],
    ]) {
      const answer = await s3Request({
        port: ctx.s3Port,
        method: 'PUT',
        path: '/default/file.txt',
        credentials: credential,
        headers: { [name]: value },
        body: 'x',
      });
      assert.equal(answer.status, 403, name);
      assert.match(answer.body, /AccessDenied/);
    }
    assert.equal(ctx.fake.buckets.get(DEFAULT_BUCKET).objects.size, 0);
  } finally {
    await ctx.close();
  }
});

test('usage counters are reconciled from the backend on restart', async () => {
  const ctx = await setup();
  try {
    const bucketId = await createMemberBucket(ctx);
    const credential = await createCredential(ctx, bucketId, { alias: 'default' });
    const first = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/one.txt',
      credentials: credential,
      body: 'x',
    });
    assert.equal(first.status, 200, first.body);
    // Simulate a backend write that never reached the state file.
    ctx.fake.buckets.get(DEFAULT_BUCKET).objects.set('orphan.txt', Buffer.alloc(400, 'y'));
    await adminRequest(ctx.adminPort, 'UpdateBucket', { id: bucketId, quotas: { maxSize: 500, maxObjects: null } });
    await ctx.gateway.close();
    const next = createGateway(ctx.config);
    const ports = await next.listen({ adminPort: 0, s3Port: 0 });
    const info = await adminRequest(ports.adminPort, 'GetBucketInfo', { id: bucketId });
    assert.equal(info.json.bytes, 401);
    assert.equal(info.json.objects, 2);
    const tooBig = await s3Request({
      port: ports.s3Port,
      method: 'PUT',
      path: '/default/two.txt',
      credentials: credential,
      body: 'z'.repeat(200),
    });
    assert.equal(tooBig.status, 403);
    assert.match(tooBig.body, /QuotaExceeded/);
    await next.close();
  } finally {
    await ctx.fake.close();
  }
});

test('a hostname-only endpoint is normalized to an https URL', () => {
  const normalized = endpointUrl('nbg1.your-objectstorage.com', '/bucket', 'list-type=2');
  assert.equal(normalized.origin, 'https://nbg1.your-objectstorage.com');
  assert.equal(normalized.pathname, '/bucket');
  assert.equal(normalized.search, '?list-type=2');
  assert.equal(endpointUrl('http://garage:3900', '/bucket', '').origin, 'http://garage:3900');
});

test('an ambiguous part transport error keeps the reservation', async () => {
  const ctx = await setup();
  let next = null;
  try {
    const bucketId = await createMemberBucket(ctx);
    const credential = await createCredential(ctx, bucketId, { alias: 'default' });
    await adminRequest(ctx.adminPort, 'UpdateBucket', { id: bucketId, quotas: { maxSize: 10, maxObjects: null } });
    const init = await s3Request({
      port: ctx.s3Port,
      method: 'POST',
      path: '/default/lost.bin',
      query: 'uploads',
      credentials: credential,
    });
    const uploadId = /<UploadId>([^<]+)<\/UploadId>/.exec(init.body)[1];
    ctx.fake.dropUploadPartResponse = true;
    const lost = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/lost.bin',
      query: `partNumber=1&uploadId=${uploadId}`,
      credentials: credential,
      body: '123456',
    });
    assert.equal(lost.status, 502);
    ctx.fake.dropUploadPartResponse = false;
    // The part reached the backend; its six bytes still reserve quota.
    const blocked = await s3Request({
      port: ctx.s3Port,
      method: 'PUT',
      path: '/default/other.txt',
      credentials: credential,
      body: '12345',
    });
    assert.equal(blocked.status, 403, blocked.body);
    assert.match(blocked.body, /QuotaExceeded/);
    // A restart reconciles the same reservation from the backend.
    await ctx.gateway.close();
    next = createGateway(ctx.config);
    const ports = await next.listen({ adminPort: 0, s3Port: 0 });
    const stillBlocked = await s3Request({
      port: ports.s3Port,
      method: 'PUT',
      path: '/default/other.txt',
      credentials: credential,
      body: '12345',
    });
    assert.equal(stillBlocked.status, 403);
    const allowed = await s3Request({
      port: ports.s3Port,
      method: 'PUT',
      path: '/default/other.txt',
      credentials: credential,
      body: '12',
    });
    assert.equal(allowed.status, 200, allowed.body);
    await next.close();
    next = null;
  } finally {
    if (next) await next.close();
    await ctx.fake.close();
  }
});

test('the gateway refuses to start without the quota policy', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 's3-gateway-noquota-'));
  assert.throws(
    () =>
      createGateway({
        TALOS_CLOUD_ENV: 'staging',
        ADMIN_TOKEN: 'admin-token',
        STATE_FILE: path.join(dir, 'state.json'),
        QUOTAS_FILE: path.join(dir, 'missing.json'),
      }),
    /cannot read/,
  );
});
