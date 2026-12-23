const test = require('node:test');
const assert = require('node:assert/strict');

const {
  SCHEMA,
  TYPES,
  STATUSES,
  SEVERITIES,
  MAX_TITLE,
  MAX_DESCRIPTION,
  MAX_COMMENT,
  MAX_SCREENSHOTS,
  MAX_SCREENSHOT_BYTES,
  DEFAULT_PAGE_SIZE,
  ensureSchema,
  validUuid,
  localPart,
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
} = require('../feedback');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const ID = '0193a5c4-7b1e-7c2a-8f00-1234567890ab';
const SUB = '0193a5c4-7b1e-7c2a-8f00-abcdef123456';

function fakePool(handler) {
  const calls = [];
  return {
    calls,
    async query(sql, params) {
      calls.push([sql, params]);
      if (handler) return handler(sql, params, calls.length) || { rows: [], rowCount: 0 };
      return { rows: [], rowCount: 0 };
    },
  };
}

test('the schema holds reports, their thread and screenshot metadata', async () => {
  assert.match(SCHEMA, /CREATE TABLE IF NOT EXISTS feedback/);
  assert.match(SCHEMA, /type text NOT NULL CHECK \(type IN \('suggestion', 'bug'\)\)/);
  assert.match(SCHEMA, /status text NOT NULL DEFAULT 'new'/);
  assert.match(SCHEMA, /severity text/);
  assert.match(SCHEMA, /\(type = 'bug'\) = \(severity IS NOT NULL\)/);
  assert.match(SCHEMA, /CREATE TABLE IF NOT EXISTS feedback_comments/);
  assert.match(SCHEMA, /feedback_id uuid NOT NULL REFERENCES feedback \(id\)/);
  assert.match(SCHEMA, /author_admin boolean NOT NULL DEFAULT false/);
  assert.match(SCHEMA, /CREATE TABLE IF NOT EXISTS feedback_attachments/);
  assert.match(SCHEMA, /object_key text NOT NULL UNIQUE/);
  assert.match(SCHEMA, /CREATE INDEX IF NOT EXISTS feedback_type_idx ON feedback \(type, id DESC\)/);
  assert.match(SCHEMA, /CREATE TABLE IF NOT EXISTS feedback_erasures/);
  const pool = fakePool();
  await ensureSchema(pool);
  assert.equal(pool.calls[0][0], SCHEMA);
});

test('a suggestion needs a title and description, and no severity', () => {
  const checked = validateFeedback({
    type: 'suggestion',
    title: '  Add a status page  ',
    description: '  One page that says whether each app is up.  ',
  });
  assert.deepEqual(checked, {
    values: {
      type: 'suggestion',
      title: 'Add a status page',
      description: 'One page that says whether each app is up.',
      severity: null,
    },
  });
  // A severity supplied for a suggestion is ignored, never stored.
  const supplied = validateFeedback({
    type: 'suggestion',
    title: 't',
    description: 'd',
    severity: 'blocker',
  });
  assert.equal(supplied.values.severity, null);
});

test('a bug report must name one of the three severities', () => {
  const checked = validateFeedback({
    type: 'bug',
    title: 'Upload fails',
    description: 'It fails.',
    severity: 'major',
  });
  assert.equal(checked.values.type, 'bug');
  assert.equal(checked.values.severity, 'major');
  for (const bad of ['', undefined, 'urgent', 'critical']) {
    assert.deepEqual(
      validateFeedback({ type: 'bug', title: 't', description: 'd', severity: bad }),
      { error: 'severity' },
      String(bad),
    );
  }
  assert.deepEqual(TYPES, ['suggestion', 'bug']);
  assert.deepEqual(SEVERITIES, ['blocker', 'major', 'minor']);
});

test('title, description and type are bounded', () => {
  assert.deepEqual(validateFeedback({ type: 'feature', title: 't', description: 'd' }), {
    error: 'type',
  });
  assert.deepEqual(validateFeedback({ type: 'suggestion', title: '', description: 'd' }), {
    error: 'title',
  });
  assert.deepEqual(
    validateFeedback({ type: 'suggestion', title: 't', description: '   ' }),
    { error: 'description' },
  );
  assert.equal(
    validateFeedback({ type: 'suggestion', title: 'x'.repeat(MAX_TITLE), description: 'd' }).error,
    undefined,
  );
  assert.deepEqual(
    validateFeedback({ type: 'suggestion', title: 'one\ntwo', description: 'd' }),
    { error: 'title' },
    'a title cannot carry a line break into a mail header',
  );
  assert.deepEqual(
    validateFeedback({ type: 'suggestion', title: 'x'.repeat(MAX_TITLE + 1), description: 'd' }),
    { error: 'title' },
  );
  assert.deepEqual(
    validateFeedback({ type: 'suggestion', title: 't', description: 'x'.repeat(MAX_DESCRIPTION + 1) }),
    { error: 'description' },
  );
  assert.equal(MAX_TITLE, 120);
  assert.equal(MAX_DESCRIPTION, 4000);
});

test('a comment is trimmed text of at most 2000 characters', () => {
  assert.deepEqual(validateComment('  hello  '), { body: 'hello' });
  assert.deepEqual(validateComment(''), { error: 'body' });
  assert.deepEqual(validateComment('  '), { error: 'body' });
  assert.deepEqual(validateComment(null), { error: 'body' });
  assert.deepEqual(validateComment('x'.repeat(MAX_COMMENT + 1)), { error: 'body' });
  assert.equal(validateComment('x'.repeat(MAX_COMMENT)).body.length, MAX_COMMENT);
});

test('a status is one of the four the board shows', () => {
  for (const status of ['new', 'approved', 'rejected', 'done']) {
    assert.deepEqual(validateStatus(status), { status });
  }
  for (const bad of ['', 'pending', 'closed', null]) {
    assert.deepEqual(validateStatus(bad), { error: 'status' }, String(bad));
  }
  assert.deepEqual(STATUSES, ['new', 'approved', 'rejected', 'done']);
});

test('screenshots are recognised by their bytes, not their name', () => {
  assert.equal(imageType(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0])), 'image/png');
  assert.equal(imageType(Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0, 0, 0, 0, 0, 0, 0, 0])), 'image/jpeg');
  assert.equal(imageType(Buffer.from('RIFF0000WEBPmore-bytes', 'ascii')), 'image/webp');
  assert.equal(imageType(Buffer.from('<svg xmlns="http://www.w3.org/2000/svg"></svg>')), null);
  assert.equal(imageType(Buffer.from('RIFF0000WAVE', 'ascii')), null);
  assert.equal(imageType(Buffer.from('short')), null);
  assert.equal(imageType(null), null);
  assert.equal(MAX_SCREENSHOTS, 3);
  assert.equal(MAX_SCREENSHOT_BYTES, 5 * 1024 * 1024);
});

test('the author display name is the local part of the login', () => {
  assert.equal(localPart('user1@talos-cloud.local'), 'user1');
  assert.equal(localPart('aaaa.dddd@talos-cloud.local'), 'aaaa.dddd');
  assert.equal(localPart(''), '');
});

test('creating feedback stores the report and its screenshots in one statement', async () => {
  const pool = fakePool((sql) => {
    if (sql.startsWith('WITH report AS (')) {
      return {
        rows: [
          {
            id: ID,
            type: 'bug',
            author_login: 'user1@talos-cloud.local',
            title: 'Upload fails',
            description: 'It fails.',
            status: 'new',
            severity: 'major',
            created_at: '2026-01-01T00:00:00.000Z',
            updated_at: '2026-01-01T00:00:00.000Z',
          },
        ],
      };
    }
    return { rows: [] };
  });
  const answer = await createFeedback(pool, {
    type: 'bug',
    title: 'Upload fails',
    description: 'It fails.',
    severity: 'major',
    authorSub: SUB,
    authorLogin: 'user1@talos-cloud.local',
    attachments: [
      { id: ID, objectKey: `${ID}.png`, filename: 'shot.png', contentType: 'image/png', size: 128 },
    ],
  });
  assert.equal(pool.calls.length, 1, 'one statement, so nothing can stop between the two inserts');
  const [sql, params] = pool.calls[0];
  assert.match(sql, /WITH report AS \(/);
  assert.match(sql, /INSERT INTO feedback \(id, type, author_sub/);
  assert.match(sql, /WHERE NOT EXISTS \(SELECT 1 FROM feedback_erasures WHERE subject = \$3\)/);
  assert.match(sql, /files AS \(/);
  assert.match(sql, /INSERT INTO feedback_attachments \(id, feedback_id/);
  assert.match(sql, /SELECT f\.id, report\.id, f\.object_key/);
  assert.match(sql, /FROM report,\s+unnest\(\$8::uuid\[/);
  assert.doesNotMatch(sql, /DELETE FROM feedback/);
  assert.match(params[0], UUID);
  assert.equal(params[0][14], '7');
  assert.equal(params[1], 'bug');
  assert.equal(params[2], SUB);
  assert.equal(params[3], 'user1@talos-cloud.local');
  assert.deepEqual(params.slice(7), [
    [ID],
    [`${ID}.png`],
    ['shot.png'],
    ['image/png'],
    [128],
  ]);
  assert.equal(answer.feedback.id, ID);
  assert.equal(answer.feedback.author, 'user1');
  assert.equal(answer.feedback.author_sub, undefined, 'the subject is not part of the public view');
});

test('a refused report insert leaves nothing else to clean up', async () => {
  const pool = fakePool((sql) => {
    if (sql.startsWith('WITH report AS (')) throw new Error('insert refused');
    return { rows: [] };
  });
  await assert.rejects(
    createFeedback(pool, {
      type: 'bug',
      title: 't',
      description: 'd',
      severity: 'minor',
      authorSub: SUB,
      authorLogin: 'user1@talos-cloud.local',
      attachments: [{ id: ID, objectKey: `${ID}.png`, filename: 'a.png', contentType: 'image/png', size: 1 }],
    }),
    /insert refused/,
  );
  assert.equal(pool.calls.length, 1, 'the one statement is the whole write');
});

test('a report without screenshots sends empty attachment arrays', async () => {
  const pool = fakePool((sql) => {
    if (sql.startsWith('WITH report AS (')) {
      return { rows: [{ id: ID, type: 'suggestion', author_login: 'user1@talos-cloud.local' }] };
    }
    return { rows: [] };
  });
  await createFeedback(pool, {
    type: 'suggestion',
    title: 't',
    description: 'd',
    severity: null,
    authorSub: SUB,
    authorLogin: 'user1@talos-cloud.local',
  });
  assert.equal(pool.calls.length, 1);
  assert.deepEqual(pool.calls[0][1].slice(7), [[], [], [], [], []]);
});

test('an erased subject can no longer create a report', async () => {
  const pool = fakePool((sql) => {
    if (sql.startsWith('WITH report AS (')) return { rows: [] };
    return { rows: [] };
  });
  const answer = await createFeedback(pool, {
    type: 'suggestion',
    title: 't',
    description: 'd',
    severity: null,
    authorSub: SUB,
    authorLogin: 'user1@talos-cloud.local',
  });
  assert.deepEqual(answer, { erased: true });
  assert.equal(pool.calls.length, 1);
});

test('the list pages newest first, 30 per page, and filters by type', async () => {
  assert.equal(DEFAULT_PAGE_SIZE, 30);
  const pool = fakePool((sql) => {
    if (sql.startsWith('SELECT count(*)')) return { rows: [{ total: 31 }] };
    if (sql.startsWith('SELECT id, type')) {
      return {
        rows: [
          {
            id: ID,
            type: 'suggestion',
            author_login: 'user1@talos-cloud.local',
            title: 't',
            status: 'new',
            severity: null,
            created_at: '2026-01-01T00:00:00.000Z',
          },
        ],
      };
    }
    return { rows: [] };
  });
  const answer = await listFeedback(pool, {});
  assert.equal(pool.calls.length, 2);
  assert.match(pool.calls[0][0], /SELECT count\(\*\)::int AS total FROM feedback$/);
  assert.match(pool.calls[1][0], /ORDER BY id DESC/);
  assert.match(pool.calls[1][0], /LIMIT \$1 OFFSET \$2/);
  assert.deepEqual(pool.calls[1][1], [30, 0]);
  assert.equal(answer.total, 31);
  assert.equal(answer.page, 1);
  assert.equal(answer.pageSize, 30);
  assert.equal(answer.pages, 2);
  assert.equal(answer.feedback[0].author, 'user1');

  const filtered = await listFeedback(pool, { type: 'bug', page: '2' });
  assert.match(pool.calls[2][0], /WHERE type = \$1/);
  assert.deepEqual(pool.calls[2][1], ['bug']);
  assert.match(pool.calls[3][0], /WHERE type = \$1/);
  assert.match(pool.calls[3][0], /LIMIT \$2 OFFSET \$3/);
  assert.deepEqual(pool.calls[3][1], ['bug', 30, 30]);
  assert.equal(filtered.page, 2);
});

test('an empty board still has a first page', async () => {
  const pool = fakePool((sql) => {
    if (sql.startsWith('SELECT count(*)')) return { rows: [{ total: 0 }] };
    return { rows: [] };
  });
  const answer = await listFeedback(pool, {});
  assert.equal(answer.total, 0);
  assert.equal(answer.page, 1);
  assert.equal(answer.pages, 1);
  assert.deepEqual(answer.feedback, []);
});

test('bad filters and pages are refused before touching the database', async () => {
  const pool = fakePool();
  assert.deepEqual(validateType('suggestion'), { type: 'suggestion' });
  assert.deepEqual(validateType(''), { type: '' });
  assert.deepEqual(validateType('bug'), { type: 'bug' });
  assert.deepEqual(validateType('other'), { error: 'type' });
  assert.deepEqual(await listFeedback(pool, { type: 'other' }), { error: 'type' });
  assert.deepEqual(await listFeedback(pool, { page: '0' }), { error: 'page' });
  assert.deepEqual(await listFeedback(pool, { page: 'x' }), { error: 'page' });
  assert.equal(pool.calls.length, 0);
});

test('reading one report returns its thread and attachment names', async () => {
  const pool = fakePool((sql) => {
    if (sql.startsWith('SELECT id, type, author_sub')) {
      return {
        rows: [
          {
            id: ID,
            type: 'bug',
            author_sub: SUB,
            author_login: 'user1@talos-cloud.local',
            title: 'Upload fails',
            description: 'It fails.',
            status: 'approved',
            severity: 'major',
            created_at: '2026-01-01T00:00:00.000Z',
            updated_at: '2026-01-02T00:00:00.000Z',
          },
        ],
      };
    }
    if (sql.startsWith('SELECT id, author_login, author_admin')) {
      return {
        rows: [
          {
            id: '0193a5c4-7b1e-7c2a-8f00-000000000001',
            author_login: 'talos-cloud-admin@talos-cloud.local',
            author_admin: true,
            body: 'Looking into it.',
            created_at: '2026-01-02T00:00:00.000Z',
          },
        ],
      };
    }
    if (sql.startsWith('SELECT id, filename')) {
      return { rows: [{ id: '0193a5c4-7b1e-7c2a-8f00-000000000002', filename: 'shot.png', content_type: 'image/png', size: 128 }] };
    }
    return { rows: [] };
  });
  const answer = await readFeedback(pool, ID);
  assert.equal(answer.feedback.id, ID);
  assert.equal(answer.feedback.author, 'user1');
  assert.equal(answer.authorSub, SUB);
  assert.equal(answer.authorLogin, 'user1@talos-cloud.local');
  assert.equal(answer.feedback.author_sub, undefined, 'the subject is not part of the public view');
  assert.equal(answer.comments[0].author, 'talos-cloud-admin');
  assert.equal(answer.comments[0].admin, true);
  assert.match(pool.calls[1][0], /FROM feedback_comments WHERE feedback_id = \$1 ORDER BY id/);
  assert.deepEqual(pool.calls[1][1], [ID]);
  assert.deepEqual(answer.attachments[0], {
    id: '0193a5c4-7b1e-7c2a-8f00-000000000002',
    filename: 'shot.png',
    contentType: 'image/png',
    size: 128,
  });
});

test('reading a report refuses an unknown id or a missing one', async () => {
  const pool = fakePool();
  assert.deepEqual(await readFeedback(pool, 'not-a-uuid'), { error: 'notFound' });
  assert.equal(pool.calls.length, 0);
  assert.deepEqual(await readFeedback(pool, ID), { error: 'notFound' });
});

test('a comment is stored with its author and admin flag', async () => {
  const pool = fakePool((sql) => {
    if (sql.startsWith('INSERT INTO feedback_comments')) {
      return {
        rows: [
          {
            id: ID,
            author_login: 'user1@talos-cloud.local',
            author_admin: false,
            body: 'More details.',
            created_at: '2026-01-02T00:00:00.000Z',
          },
        ],
      };
    }
    return { rows: [] };
  });
  assert.deepEqual(await addComment(pool, ID, { body: '   ' }), { error: 'body' });
  assert.equal(pool.calls.length, 0);
  const answer = await addComment(pool, ID, {
    authorSub: SUB,
    authorLogin: 'user1@talos-cloud.local',
    authorAdmin: false,
    body: '  More details.  ',
  });
  assert.match(pool.calls[0][0], /INSERT INTO feedback_comments/);
  assert.match(pool.calls[0][0], /WHERE NOT EXISTS \(SELECT 1 FROM feedback_erasures WHERE subject = \$3\)/);
  assert.equal(pool.calls[0][1][1], ID);
  assert.equal(pool.calls[0][1][2], SUB);
  assert.equal(pool.calls[0][1][3], 'user1@talos-cloud.local');
  assert.equal(pool.calls[0][1][4], false);
  assert.equal(pool.calls[0][1][5], 'More details.');
  assert.equal(answer.comment.author, 'user1');
  assert.equal(answer.comment.admin, false);
});

test('an erased subject can no longer add a comment', async () => {
  const pool = fakePool(() => ({ rows: [] }));
  const answer = await addComment(pool, ID, {
    authorSub: SUB,
    authorLogin: 'user1@talos-cloud.local',
    authorAdmin: false,
    body: 'Late comment.',
  });
  assert.deepEqual(answer, { erased: true });
});

test('setting a status updates the report and refuses a bad value', async () => {
  const pool = fakePool((sql) => {
    if (sql.startsWith('UPDATE feedback SET status')) {
      return {
        rows: [
          {
            id: ID,
            type: 'suggestion',
            author_login: 'user1@talos-cloud.local',
            title: 't',
            description: 'd',
            status: 'approved',
            severity: null,
            created_at: '2026-01-01T00:00:00.000Z',
            updated_at: '2026-01-02T00:00:00.000Z',
          },
        ],
      };
    }
    return { rows: [] };
  });
  assert.deepEqual(await setStatus(pool, ID, 'pending'), { error: 'status' });
  assert.equal(pool.calls.length, 0);
  const answer = await setStatus(pool, ID, 'approved');
  assert.match(
    pool.calls[0][0],
    /UPDATE feedback SET status = \$2, updated_at = now\(\)\s+WHERE id = \$1 AND status <> \$2/,
  );
  assert.deepEqual(pool.calls[0][1], [ID, 'approved']);
  assert.equal(answer.changed, true);
  assert.equal(answer.feedback.status, 'approved');
  assert.equal(answer.feedback.author, 'user1');
  assert.equal(answer.authorLogin, 'user1@talos-cloud.local');
  assert.deepEqual(await setStatus(pool, 'not-a-uuid', 'done'), { error: 'notFound' });
});

test('a status already in place is not changed and not mailed', async () => {
  const pool = fakePool();
  const answer = await setStatus(pool, ID, 'approved');
  assert.equal(pool.calls.length, 1);
  assert.match(pool.calls[0][0], /AND status <> \$2/);
  assert.deepEqual(answer, { changed: false });
});

test('an attachment is looked up by both its report and its own id', async () => {
  const attachmentId = '0193a5c4-7b1e-7c2a-8f00-000000000002';
  const pool = fakePool((sql) => {
    if (sql.startsWith('SELECT id, object_key')) {
      return {
        rows: [
          {
            id: attachmentId,
            object_key: `${attachmentId}.png`,
            filename: 'shot.png',
            content_type: 'image/png',
            size: 128,
          },
        ],
      };
    }
    return { rows: [] };
  });
  assert.deepEqual(await readAttachment(pool, ID, 'not-a-uuid'), { error: 'notFound' });
  assert.equal(pool.calls.length, 0);
  const answer = await readAttachment(pool, ID, attachmentId);
  assert.match(pool.calls[0][0], /FROM feedback_attachments WHERE id = \$1 AND feedback_id = \$2/);
  assert.deepEqual(pool.calls[0][1], [attachmentId, ID]);
  assert.deepEqual(answer.attachment, {
    id: attachmentId,
    objectKey: `${attachmentId}.png`,
    filename: 'shot.png',
    contentType: 'image/png',
    size: 128,
  });
  assert.deepEqual(await readAttachment(fakePool(), ID, attachmentId), { error: 'notFound' });
});

test('a uuid filter accepts only the real shape', () => {
  assert.equal(validUuid(ID), true);
  assert.equal(validUuid('not-a-uuid'), false);
  assert.equal(validUuid(null), false);
});
