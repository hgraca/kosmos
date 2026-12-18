const { uuidv7 } = require('./uuidv7');

const DEFAULT_PAGE_SIZE = 30;
const MAX_PAGE_SIZE = 100;
const MAX_BATCH = 1000;
const STATES = new Set(['all', 'used', 'unused']);
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const SCHEMA = `CREATE TABLE IF NOT EXISTS vouchers (
  id uuid PRIMARY KEY,
  created_at timestamptz NOT NULL DEFAULT now(),
  used_at timestamptz,
  used_by uuid
);
CREATE INDEX IF NOT EXISTS vouchers_used_by_idx ON vouchers (used_by)`;

function validUuid(value) {
  return typeof value === 'string' && UUID_PATTERN.test(value);
}

async function ensureSchema(pool) {
  await pool.query(SCHEMA);
}

function validateCount(input) {
  const text = String(input ?? '').trim();
  if (!/^\d+$/.test(text)) return { error: 'count' };
  const count = Number(text);
  if (count < 1 || count > MAX_BATCH) return { error: 'count' };
  return { count };
}

function parseInteger(input, fallback) {
  if (input === undefined || input === null || String(input).trim() === '') return fallback;
  const text = String(input).trim();
  if (!/^\d+$/.test(text)) return NaN;
  return Number(text);
}

async function createVouchers(pool, input) {
  const checked = validateCount(input);
  if (checked.error) return checked;
  const ids = Array.from({ length: checked.count }, () => uuidv7());
  const result = await pool.query(
    `INSERT INTO vouchers (id)
     SELECT unnest($1::uuid[])
     RETURNING id, created_at, used_at, used_by`,
    [ids],
  );
  return { vouchers: result.rows || [] };
}

async function listVouchers(pool, query = {}) {
  const id = String(query.id ?? '').trim();
  if (id && !validUuid(id)) return { error: 'id' };
  const userId = String(query.userId ?? '').trim();
  if (userId && !validUuid(userId)) return { error: 'userId' };
  const state = String(query.state ?? 'all').trim().toLowerCase() || 'all';
  if (!STATES.has(state)) return { error: 'state' };
  const page = parseInteger(query.page, 1);
  if (!Number.isInteger(page) || page < 1) return { error: 'page' };
  const pageSize = parseInteger(query.pageSize, DEFAULT_PAGE_SIZE);
  if (!Number.isInteger(pageSize) || pageSize < 1 || pageSize > MAX_PAGE_SIZE) {
    return { error: 'pageSize' };
  }

  const clauses = [];
  const filters = [];
  if (id) {
    filters.push(id.toLowerCase());
    clauses.push(`id = $${filters.length}`);
  }
  if (userId) {
    filters.push(userId.toLowerCase());
    clauses.push(`used_by = $${filters.length}`);
  }
  if (state === 'used') clauses.push('used_at IS NOT NULL');
  if (state === 'unused') clauses.push('used_at IS NULL');
  const where = clauses.length ? ` WHERE ${clauses.join(' AND ')}` : '';

  const counted = await pool.query(`SELECT count(*)::int AS total FROM vouchers${where}`, filters);
  const total = Number((counted.rows && counted.rows[0] && counted.rows[0].total) || 0);
  const pages = Math.max(1, Math.ceil(total / pageSize));
  const offset = (page - 1) * pageSize;
  const listed = await pool.query(
    `SELECT id, created_at, used_at, used_by
     FROM vouchers${where}
     ORDER BY id DESC
     LIMIT $${filters.length + 1} OFFSET $${filters.length + 2}`,
    [...filters, pageSize, offset],
  );
  return { vouchers: listed.rows || [], total, page, pageSize, pages };
}

module.exports = {
  SCHEMA,
  DEFAULT_PAGE_SIZE,
  MAX_PAGE_SIZE,
  MAX_BATCH,
  validUuid,
  ensureSchema,
  validateCount,
  createVouchers,
  listVouchers,
};
