const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { createGateway } = require('../gateway');
const { FakeUpstream } = require('./fake-upstream');
const { s3Request, adminRequest } = require('./client');

const UUID = '550e8400-e29b-41d4-a716-446655440000';
const DEFAULT_BUCKET = `${UUID}-default`;

async function setup() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 's3-gateway-garage-'));
  const fake = new FakeUpstream({ garage: true });
  const url = await fake.listen();
  const quotasFile = path.join(dir, 'bucket-quotas.json');
  fs.writeFileSync(quotasFile, JSON.stringify({ default: { maxSize: 10737418240, maxObjects: null }, byAccountType: {} }));
  const config = {
    TALOS_CLOUD_ENV: 'local',
    GATEWAY_BACKEND: 'garage',
    STATE_FILE: path.join(dir, 'state.json'),
    QUOTAS_FILE: quotasFile,
    ADMIN_TOKEN: 'admin-token',
    GARAGE_ADMIN_URL: url,
    GARAGE_ADMIN_TOKEN: 'garage-admin-token',
    GARAGE_S3_URL: url,
    GARAGE_S3_REGION: 'garage',
  };
  const gateway = createGateway(config);
  const ports = await gateway.listen({ adminPort: 0, s3Port: 0 });
  return { fake, config, gateway, ports, async close() { await gateway.close(); await fake.close(); } };
}

test('the garage backend mirrors buckets and grants its upstream key', async () => {
  const ctx = await setup();
  try {
    const bucket = await adminRequest(ctx.ports.adminPort, 'CreateBucket', { globalAlias: DEFAULT_BUCKET });
    assert.equal(bucket.status, 200, bucket.text);
    const bucketId = bucket.json.id;

    const keys = [...ctx.fake.adminKeys.values()];
    assert.equal(keys.length, 1);
    assert.equal(keys[0].name, 's3-gateway-upstream');
    const garageBucket = [...ctx.fake.adminBuckets.values()][0];
    assert.equal(garageBucket.name, DEFAULT_BUCKET);
    assert.deepEqual([...garageBucket.grants.keys()], [keys[0].accessKeyId]);

    const credential = await adminRequest(ctx.ports.adminPort, 'CreateKey', { name: `${DEFAULT_BUCKET}.member` });
    assert.equal(credential.status, 200, credential.text);
    const member = credential.json;
    assert.equal(
      (
        await adminRequest(ctx.ports.adminPort, 'AllowBucketKey', {
          bucketId,
          accessKeyId: member.accessKeyId,
          permissions: { read: true, write: true },
        })
      ).status,
      200,
    );
    assert.equal(
      (
        await adminRequest(ctx.ports.adminPort, 'AddBucketAlias', {
          bucketId,
          accessKeyId: member.accessKeyId,
          localAlias: 'default',
        })
      ).status,
      200,
    );

    const put = await s3Request({
      port: ctx.ports.s3Port,
      method: 'PUT',
      path: '/default/note.txt',
      credentials: member,
      body: 'through garage',
    });
    assert.equal(put.status, 200, put.body);
    assert.equal(ctx.fake.buckets.get(DEFAULT_BUCKET).objects.get('note.txt').toString(), 'through garage');

    const read = await s3Request({
      port: ctx.ports.s3Port,
      method: 'GET',
      path: '/default/note.txt',
      credentials: member,
    });
    assert.equal(read.status, 200);
    assert.equal(read.body, 'through garage');

    const refused = await adminRequest(ctx.ports.adminPort, 'DeleteBucket', { id: bucketId });
    assert.equal(refused.status, 400);
    assert.match(refused.text, /not empty/i);

    const removed = await s3Request({
      port: ctx.ports.s3Port,
      method: 'DELETE',
      path: '/default/note.txt',
      credentials: member,
    });
    assert.equal(removed.status, 204);
    const deleted = await adminRequest(ctx.ports.adminPort, 'DeleteBucket', { id: bucketId });
    assert.equal(deleted.status, 204, deleted.text);
    assert.equal(ctx.fake.buckets.has(DEFAULT_BUCKET), false);
    const deleteCall = ctx.fake.requests.find((entry) => entry.url.startsWith('/v2/DeleteBucket'));
    assert.equal(deleteCall.method, 'POST', 'Garage only routes DeleteBucket as POST');
  } finally {
    await ctx.close();
  }
});

test('a failed upstream key preparation leaves no Garage bucket behind', async () => {
  const ctx = await setup();
  try {
    ctx.fake.failCreateKey = true;
    const refused = await adminRequest(ctx.ports.adminPort, 'CreateBucket', { globalAlias: DEFAULT_BUCKET });
    assert.equal(refused.status, 502);
    assert.equal(ctx.fake.adminBuckets.size, 0, 'no upstream bucket may exist without gateway state');
    ctx.fake.failCreateKey = false;
    const created = await adminRequest(ctx.ports.adminPort, 'CreateBucket', { globalAlias: DEFAULT_BUCKET });
    assert.equal(created.status, 200, created.text);
    assert.equal(ctx.fake.adminBuckets.size, 1);
  } finally {
    await ctx.close();
  }
});

test('a restarted gateway reuses the garage upstream key', async () => {
  const ctx = await setup();
  try {
    await adminRequest(ctx.ports.adminPort, 'CreateBucket', { globalAlias: `${UUID}-one` });
    await ctx.gateway.close();
    const next = createGateway(ctx.config);
    const ports = await next.listen({ adminPort: 0, s3Port: 0 });
    const second = await adminRequest(ports.adminPort, 'CreateBucket', { globalAlias: `${UUID}-two` });
    assert.equal(second.status, 200, second.text);
    assert.equal([...ctx.fake.adminKeys.values()].length, 1);
    await next.close();
  } finally {
    await ctx.fake.close();
  }
});
