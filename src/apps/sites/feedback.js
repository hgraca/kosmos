// Members' feedback: suggestions and bug reports with their threads, kept in
// the shared talos-cloud-core database. The portal serves every route; this module
// decides what a report looks like and how it is read and written.
const { uuidv7 } = require('./uuidv7');

const TYPES = ['suggestion', 'bug'];
const STATUSES = ['new', 'approved', 'rejected', 'done'];
const SEVERITIES = ['blocker', 'major', 'minor'];
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const MAX_TITLE = 120;
const MAX_DESCRIPTION = 4000;
const MAX_COMMENT = 2000;
const MAX_SCREENSHOTS = 3;
const MAX_SCREENSHOT_BYTES = 5 * 1024 * 1024;
// A multipart body carries the three files plus their headers and the fields.
const MULTIPART_BODY_LIMIT = MAX_SCREENSHOTS * MAX_SCREENSHOT_BYTES + 64 * 1024;
const MAX_FILENAME = 120;
const DEFAULT_PAGE_SIZE = 30;

const IMAGE_EXTENSIONS = {
  'image/png': 'png',
  'image/jpeg': 'jpg',
  'image/webp': 'webp',
};

const SCHEMA = `CREATE TABLE IF NOT EXISTS feedback (
  id uuid PRIMARY KEY,
  type text NOT NULL CHECK (type IN ('suggestion', 'bug')),
  author_sub uuid NOT NULL,
  author_login text NOT NULL,
  title text NOT NULL,
  description text NOT NULL,
  status text NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'approved', 'rejected', 'done')),
  severity text CHECK (severity IN ('blocker', 'major', 'minor')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((type = 'bug') = (severity IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS feedback_type_idx ON feedback (type, id DESC);
CREATE TABLE IF NOT EXISTS feedback_comments (
  id uuid PRIMARY KEY,
  feedback_id uuid NOT NULL REFERENCES feedback (id) ON DELETE CASCADE,
  author_sub uuid NOT NULL,
  author_login text NOT NULL,
  author_admin boolean NOT NULL DEFAULT false,
  body text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS feedback_comments_feedback_idx ON feedback_comments (feedback_id, id);
CREATE TABLE IF NOT EXISTS feedback_attachments (
  id uuid PRIMARY KEY,
  feedback_id uuid NOT NULL REFERENCES feedback (id) ON DELETE CASCADE,
  object_key text NOT NULL UNIQUE,
  filename text NOT NULL,
  content_type text NOT NULL,
  size integer NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS feedback_attachments_feedback_idx ON feedback_attachments (feedback_id, id);
CREATE TABLE IF NOT EXISTS feedback_erasures (
  subject uuid PRIMARY KEY,
  erased_at timestamptz NOT NULL DEFAULT now()
)`;

function validUuid(value) {
  return typeof value === 'string' && UUID_PATTERN.test(value);
}

function localPart(login) {
  const value = String(login || '');
  return value.includes('@') ? value.slice(0, value.indexOf('@')) : value;
}

async function ensureSchema(pool) {
  await pool.query(SCHEMA);
}

function validateType(input) {
  const type = String(input ?? '').trim().toLowerCase();
  if (!type) return { type: '' };
  if (!TYPES.includes(type)) return { error: 'type' };
  return { type };
}

function validateStatus(input) {
  const status = String(input ?? '').trim().toLowerCase();
  if (!STATUSES.includes(status)) return { error: 'status' };
  return { status };
}

function validateFeedback(input) {
  if (!input || typeof input !== 'object') return { error: 'type' };
  const type = String(input.type ?? '').trim().toLowerCase();
  if (!TYPES.includes(type)) return { error: 'type' };
  const title = String(input.title ?? '').trim();
  if (!title || title.length > MAX_TITLE || /[\r\n]/.test(title)) return { error: 'title' };
  const description = String(input.description ?? '').trim();
  if (!description || description.length > MAX_DESCRIPTION) return { error: 'description' };
  let severity = null;
  if (type === 'bug') {
    const chosen = String(input.severity ?? '').trim().toLowerCase();
    if (!SEVERITIES.includes(chosen)) return { error: 'severity' };
    severity = chosen;
  }
  return { values: { type, title, description, severity } };
}

function validateComment(input) {
  const body = String(input ?? '').trim();
  if (!body || body.length > MAX_COMMENT) return { error: 'body' };
  return { body };
}

function imageType(bytes) {
  if (!Buffer.isBuffer(bytes) || bytes.length < 12) return null;
  if (
    bytes[0] === 0x89 &&
    bytes[1] === 0x50 &&
    bytes[2] === 0x4e &&
    bytes[3] === 0x47 &&
    bytes[4] === 0x0d &&
    bytes[5] === 0x0a &&
    bytes[6] === 0x1a &&
    bytes[7] === 0x0a
  ) {
    return 'image/png';
  }
  if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return 'image/jpeg';
  if (bytes.subarray(0, 4).toString('ascii') === 'RIFF' && bytes.subarray(8, 12).toString('ascii') === 'WEBP') {
    return 'image/webp';
  }
  return null;
}

function cleanFilename(name, extension) {
  const base = String(name || '')
    .replace(/\\/g, '/')
    .split('/')
    .pop()
    .replace(/[^\w.\- ()[\]]/g, '')
    .trim()
    .slice(0, MAX_FILENAME);
  return base && /\.[a-z0-9]+$/i.test(base) ? base : `screenshot.${extension}`;
}

function parsePage(input) {
  if (input === undefined || input === null || String(input).trim() === '') return 1;
  const text = String(input).trim();
  if (!/^\d+$/.test(text)) return NaN;
  return Number(text);
}

function detailView(row) {
  return {
    id: row.id,
    type: row.type,
    author: localPart(row.author_login),
    title: row.title,
    description: row.description,
    status: row.status,
    severity: row.severity || null,
    created_at: row.created_at,
    updated_at: row.updated_at,
  };
}

function listView(row) {
  return {
    id: row.id,
    type: row.type,
    author: localPart(row.author_login),
    title: row.title,
    status: row.status,
    severity: row.severity || null,
    created_at: row.created_at,
  };
}

function commentView(row) {
  return {
    id: row.id,
    author: localPart(row.author_login),
    admin: Boolean(row.author_admin),
    body: row.body,
    created_at: row.created_at,
  };
}

async function createFeedback(pool, input) {
  const id = uuidv7();
  const attachments = Array.isArray(input.attachments) ? input.attachments : [];
  // One statement: the report and its attachment rows commit or refuse together
  // (files reads report.id, so it cannot run before its parent), and an erased
  // subject can no longer write one.
  const inserted = await pool.query(
    `WITH report AS (
       INSERT INTO feedback (id, type, author_sub, author_login, title, description, severity)
       SELECT $1, $2, $3, $4, $5, $6, $7
       WHERE NOT EXISTS (SELECT 1 FROM feedback_erasures WHERE subject = $3)
       RETURNING id, type, author_login, title, description, status, severity, created_at, updated_at
     ), files AS (
       INSERT INTO feedback_attachments (id, feedback_id, object_key, filename, content_type, size)
       SELECT f.id, report.id, f.object_key, f.filename, f.content_type, f.size
       FROM report,
            unnest($8::uuid[], $9::text[], $10::text[], $11::text[], $12::int[])
              AS f(id, object_key, filename, content_type, size)
       RETURNING id
     )
     SELECT * FROM report`,
    [
      id,
      input.type,
      input.authorSub,
      input.authorLogin,
      input.title,
      input.description,
      input.severity,
      attachments.map((each) => each.id),
      attachments.map((each) => each.objectKey),
      attachments.map((each) => each.filename),
      attachments.map((each) => each.contentType),
      attachments.map((each) => each.size),
    ],
  );
  const row = inserted.rows && inserted.rows[0];
  if (!row) return { erased: true };
  return { feedback: detailView(row) };
}

async function listFeedback(pool, query = {}) {
  const typeCheck = validateType(query.type);
  if (typeCheck.error) return typeCheck;
  const page = parsePage(query.page);
  if (!Number.isInteger(page) || page < 1) return { error: 'page' };

  const filters = [];
  const clauses = [];
  if (typeCheck.type) {
    filters.push(typeCheck.type);
    clauses.push(`type = $${filters.length}`);
  }
  const where = clauses.length ? ` WHERE ${clauses.join(' AND ')}` : '';
  const pageSize = DEFAULT_PAGE_SIZE;

  const counted = await pool.query(`SELECT count(*)::int AS total FROM feedback${where}`, filters);
  const total = Number((counted.rows && counted.rows[0] && counted.rows[0].total) || 0);
  const pages = Math.max(1, Math.ceil(total / pageSize));
  const offset = (page - 1) * pageSize;
  const listed = await pool.query(
    `SELECT id, type, author_login, title, status, severity, created_at
     FROM feedback${where}
     ORDER BY id DESC
     LIMIT $${filters.length + 1} OFFSET $${filters.length + 2}`,
    [...filters, pageSize, offset],
  );
  return {
    feedback: (listed.rows || []).map(listView),
    total,
    page,
    pageSize,
    pages,
  };
}

async function readFeedback(pool, id) {
  if (!validUuid(id)) return { error: 'notFound' };
  const wanted = id.toLowerCase();
  const found = await pool.query(
    `SELECT id, type, author_sub, author_login, title, description, status, severity, created_at, updated_at
     FROM feedback WHERE id = $1`,
    [wanted],
  );
  const row = found.rows && found.rows[0];
  if (!row) return { error: 'notFound' };
  const comments = await pool.query(
    `SELECT id, author_login, author_admin, body, created_at
     FROM feedback_comments WHERE feedback_id = $1 ORDER BY id`,
    [wanted],
  );
  const attachments = await pool.query(
    `SELECT id, filename, content_type, size
     FROM feedback_attachments WHERE feedback_id = $1 ORDER BY id`,
    [wanted],
  );
  return {
    feedback: detailView(row),
    authorSub: row.author_sub,
    authorLogin: row.author_login,
    comments: (comments.rows || []).map(commentView),
    attachments: (attachments.rows || []).map((each) => ({
      id: each.id,
      filename: each.filename,
      contentType: each.content_type,
      size: Number(each.size),
    })),
  };
}

async function addComment(pool, feedbackId, input) {
  const checked = validateComment(input && input.body);
  if (checked.error) return checked;
  const id = uuidv7();
  const inserted = await pool.query(
    `INSERT INTO feedback_comments (id, feedback_id, author_sub, author_login, author_admin, body)
     SELECT $1, $2, $3, $4, $5, $6
     WHERE NOT EXISTS (SELECT 1 FROM feedback_erasures WHERE subject = $3)
     RETURNING id, author_login, author_admin, body, created_at`,
    [
      id,
      String(feedbackId).toLowerCase(),
      input.authorSub,
      input.authorLogin,
      Boolean(input.authorAdmin),
      checked.body,
    ],
  );
  const row = inserted.rows && inserted.rows[0];
  if (!row) return { erased: true };
  return { comment: commentView(row) };
}

async function setStatus(pool, feedbackId, status) {
  const checked = validateStatus(status);
  if (checked.error) return checked;
  if (!validUuid(feedbackId)) return { error: 'notFound' };
  // The change and the decision to mail are one statement: a concurrent request
  // that asks for the same status matches nothing, so only one of them mails it.
  const updated = await pool.query(
    `UPDATE feedback SET status = $2, updated_at = now()
     WHERE id = $1 AND status <> $2
     RETURNING id, type, author_login, title, description, status, severity, created_at, updated_at`,
    [String(feedbackId).toLowerCase(), checked.status],
  );
  const row = updated.rows && updated.rows[0];
  if (!row) return { changed: false };
  return { changed: true, feedback: detailView(row), authorLogin: row.author_login };
}

async function readAttachment(pool, feedbackId, attachmentId) {
  if (!validUuid(feedbackId) || !validUuid(attachmentId)) return { error: 'notFound' };
  const found = await pool.query(
    `SELECT id, object_key, filename, content_type, size
     FROM feedback_attachments WHERE id = $1 AND feedback_id = $2`,
    [String(attachmentId).toLowerCase(), String(feedbackId).toLowerCase()],
  );
  const row = found.rows && found.rows[0];
  if (!row) return { error: 'notFound' };
  return {
    attachment: {
      id: row.id,
      objectKey: row.object_key,
      filename: row.filename,
      contentType: row.content_type,
      size: Number(row.size),
    },
  };
}

module.exports = {
  SCHEMA,
  TYPES,
  STATUSES,
  SEVERITIES,
  IMAGE_EXTENSIONS,
  MAX_TITLE,
  MAX_DESCRIPTION,
  MAX_COMMENT,
  MAX_SCREENSHOTS,
  MAX_SCREENSHOT_BYTES,
  MULTIPART_BODY_LIMIT,
  DEFAULT_PAGE_SIZE,
  ensureSchema,
  validUuid,
  localPart,
  cleanFilename,
  validateType,
  validateStatus,
  validateFeedback,
  validateComment,
  imageType,
  createFeedback,
  listFeedback,
  readFeedback,
  addComment,
  setStatus,
  readAttachment,
};
