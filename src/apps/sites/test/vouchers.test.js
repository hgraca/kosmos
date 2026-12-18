const test = require('node:test');
const assert = require('node:assert/strict');

const {
  SCHEMA,
  DEFAULT_PAGE_SIZE,
  ensureSchema,
  validateCount,
  createVouchers,
  listVouchers,
} = require('../vouchers');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

function fakePool({ total = 0, rows = [] } = {}) {
  const calls = [];
  return {
    calls,
    async query(sql, params) {
      calls.push([sql, params]);
      if (sql.startsWith('CREATE TABLE')) return { rowCount: 0, rows: [] };
      if (sql.startsWith('INSERT INTO vouchers')) {
        return {
          rowCount: params[0].length,
          rows: params[0].map((id) => ({
            id,
            created_at: '2026-01-01T00:00:00.000Z',
            used_at: null,
            used_by: null,
          })),
        };
      }
      if (sql.startsWith('SELECT count(*)')) return { rows: [{ total }] };
      if (sql.startsWith('SELECT id')) return { rows };
      return { rows: [] };
    },
  };
}

test('the schema keeps the code, its mint time and who spent it', async () => {
  assert.match(SCHEMA, /CREATE TABLE IF NOT EXISTS vouchers/);
  assert.match(SCHEMA, /id uuid PRIMARY KEY/);
  assert.match(SCHEMA, /created_at timestamptz NOT NULL DEFAULT now\(\)/);
  assert.match(SCHEMA, /used_at timestamptz/);
  assert.match(SCHEMA, /used_by uuid/);
  assert.match(SCHEMA, /CREATE INDEX IF NOT EXISTS vouchers_used_by_idx ON vouchers \(used_by\)/);
  const pool = fakePool();
  await ensureSchema(pool);
  assert.equal(pool.calls[0][0], SCHEMA);
});

test('a batch count is a whole number from 1 to 1000', () => {
  assert.deepEqual(validateCount('1'), { count: 1 });
  assert.deepEqual(validateCount('25'), { count: 25 });
  assert.deepEqual(validateCount(1000), { count: 1000 });
  for (const bad of ['0', '1001', '-1', '1.5', 'abc', '', null, undefined]) {
    assert.deepEqual(validateCount(bad), { error: 'count' }, String(bad));
  }
});

test('a batch is minted as UUIDv7 codes and inserted in one statement', async () => {
  const pool = fakePool();
  const answer = await createVouchers(pool, '3');
  assert.equal(pool.calls.length, 1);
  const [sql, params] = pool.calls[0];
  assert.match(sql, /INSERT INTO vouchers \(id\)/);
  assert.match(sql, /unnest\(\$1::uuid\[\]\)/);
  assert.equal(params[0].length, 3);
  for (const id of params[0]) {
    assert.match(id, UUID);
    assert.equal(id[14], '7');
  }
  assert.equal(answer.vouchers.length, 3);
});

test('an invalid batch count never reaches the database', async () => {
  const pool = fakePool();
  assert.deepEqual(await createVouchers(pool, '0'), { error: 'count' });
  assert.deepEqual(await createVouchers(pool, '5000'), { error: 'count' });
  assert.equal(pool.calls.length, 0);
});

test('an unfiltered query pages newest first, 30 per page by default', async () => {
  const pool = fakePool({ total: 31, rows: [] });
  const answer = await listVouchers(pool, {});
  assert.equal(DEFAULT_PAGE_SIZE, 30);
  assert.equal(pool.calls.length, 2);
  assert.match(pool.calls[0][0], /SELECT count\(\*\)::int AS total FROM vouchers$/);
  assert.deepEqual(pool.calls[0][1], []);
  assert.match(pool.calls[1][0], /ORDER BY id DESC/);
  assert.match(pool.calls[1][0], /LIMIT \$1 OFFSET \$2/);
  assert.deepEqual(pool.calls[1][1], [30, 0]);
  assert.equal(answer.total, 31);
  assert.equal(answer.page, 1);
  assert.equal(answer.pageSize, 30);
  assert.equal(answer.pages, 2);
});

test('the page and size select the offset and the page count', async () => {
  const pool = fakePool({ total: 90, rows: [] });
  const answer = await listVouchers(pool, { page: '3' });
  assert.deepEqual(pool.calls[1][1], [30, 60]);
  assert.equal(answer.page, 3);
  assert.equal(answer.pages, 3);
});

test('the id, user and state filters are parameterised into the where clause', async () => {
  const voucherId = '0193a5c4-7b1e-7c2a-8f00-1234567890ab';
  const userId = '0193a5c4-7b1e-7c2a-8f00-abcdef123456';
  const pool = fakePool({ total: 1, rows: [{ id: voucherId }] });
  const answer = await listVouchers(pool, { id: voucherId, userId, state: 'used' });
  const [countSql, countParams] = pool.calls[0];
  assert.match(countSql, /WHERE id = \$1 AND used_by = \$2 AND used_at IS NOT NULL/);
  assert.deepEqual(countParams, [voucherId, userId]);
  const [listSql, listParams] = pool.calls[1];
  assert.match(listSql, /WHERE id = \$1 AND used_by = \$2 AND used_at IS NOT NULL/);
  assert.match(listSql, /LIMIT \$3 OFFSET \$4/);
  assert.deepEqual(listParams, [voucherId, userId, 30, 0]);
  assert.equal(answer.vouchers[0].id, voucherId);
});

test('the unused state asks for a null used_at', async () => {
  const pool = fakePool();
  await listVouchers(pool, { state: 'unused' });
  assert.match(pool.calls[0][0], /WHERE used_at IS NULL/);
  assert.deepEqual(pool.calls[0][1], []);
});

test('an empty table still has a first page', async () => {
  const pool = fakePool({ total: 0 });
  const answer = await listVouchers(pool, {});
  assert.equal(answer.total, 0);
  assert.equal(answer.page, 1);
  assert.equal(answer.pages, 1);
});

test('bad filters and paging are refused before touching the database', async () => {
  const pool = fakePool();
  assert.deepEqual(await listVouchers(pool, { id: 'not-a-uuid' }), { error: 'id' });
  assert.deepEqual(await listVouchers(pool, { userId: 'not-a-uuid' }), { error: 'userId' });
  assert.deepEqual(await listVouchers(pool, { state: 'sometimes' }), { error: 'state' });
  assert.deepEqual(await listVouchers(pool, { page: '0' }), { error: 'page' });
  assert.deepEqual(await listVouchers(pool, { page: 'x' }), { error: 'page' });
  assert.deepEqual(await listVouchers(pool, { pageSize: '0' }), { error: 'pageSize' });
  assert.deepEqual(await listVouchers(pool, { pageSize: '101' }), { error: 'pageSize' });
  assert.deepEqual(await listVouchers(pool, { pageSize: 'nope' }), { error: 'pageSize' });
  assert.equal(pool.calls.length, 0);
});
