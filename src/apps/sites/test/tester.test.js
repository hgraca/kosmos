// Tester sign-ups: the address the landing page accepts, the row it keeps with
// its creation date, and the Talos Cloud-styled mail that tells the person we will
// notify them when the testing phase starts.
const test = require('node:test');
const assert = require('node:assert/strict');
const net = require('node:net');

const {
  SCHEMA,
  validateTesterEmail,
  ensureSchema,
  recordTesterSignup,
  testerEmail,
} = require('../tester');
const { buildMessage, deliver, createMailer } = require('../mail');

function fakePool({ inserted = 1, notifiedAt = new Date().toISOString(), markFails = false } = {}) {
  const calls = [];
  return {
    calls,
    async query(sql, params) {
      calls.push([sql, params]);
      if (sql.startsWith('INSERT')) {
        return { rowCount: inserted, rows: inserted ? [{ email: params[0] }] : [] };
      }
      if (sql.startsWith('UPDATE tester_signups SET claimed_at = now()')) {
        return { rowCount: notifiedAt === null ? 1 : 0, rows: [] };
      }
      if (sql.startsWith('UPDATE tester_signups SET notified_at')) {
        if (markFails) throw new Error('update failed');
        return { rowCount: 1, rows: [] };
      }
      if (sql.startsWith('UPDATE tester_signups SET consent_notice_claimed_at = now()')) {
        return { rowCount: 0, rows: [] };
      }
      return { rowCount: 1, rows: [] };
    },
  };
}

function fakeSmtp({ rcpt = 250 } = {}) {
  return new Promise((resolve) => {
    const received = { commands: [], data: '' };
    const server = net.createServer((socket) => {
      socket.write('220 smtp4dev ESMTP\r\n');
      let inData = false;
      let buffer = '';
      socket.on('data', (chunk) => {
        buffer += chunk.toString('utf8');
        let at;
        while ((at = buffer.indexOf('\r\n')) !== -1) {
          const line = buffer.slice(0, at);
          buffer = buffer.slice(at + 2);
          if (inData) {
            if (line === '.') {
              inData = false;
              socket.write('250 OK\r\n');
            } else {
              received.data += `${line}\r\n`;
            }
            continue;
          }
          received.commands.push(line);
          if (line.startsWith('EHLO')) socket.write('250-smtp4dev\r\n250 OK\r\n');
          else if (line.startsWith('MAIL FROM')) socket.write('250 OK\r\n');
          else if (line.startsWith('RCPT TO')) {
            socket.write(rcpt === 250 ? '250 OK\r\n' : `${rcpt} refused\r\n`);
          } else if (line === 'DATA') {
            inData = true;
            socket.write('354 End data with <CR><LF>.<CR><LF>\r\n');
          } else if (line === 'QUIT') {
            socket.write('221 Bye\r\n');
            socket.end();
          }
        }
      });
    });
    server.listen(0, '127.0.0.1', () =>
      resolve({ server, received, port: server.address().port }),
    );
  });
}

// ── the address ──────────────────────────────────────────────────────────────

test('a well-formed address is trimmed and lowercased', () => {
  assert.deepEqual(validateTesterEmail('  Tester@Example.COM \n'), {
    email: 'tester@example.com',
  });
});

test('an empty or malformed address is refused', () => {
  for (const value of [
    '',
    '   ',
    'not-an-address',
    'a@b',
    'a b@example.com',
    'a>b@example.com',
    '.person@example.com',
    'person.@example.com',
    'per..son@example.com',
    'a@example.com\r\nBcc: x@y.z',
    'tést@example.com',
  ]) {
    assert.deepEqual(validateTesterEmail(value), { error: 'email' }, JSON.stringify(value));
  }
  assert.deepEqual(validateTesterEmail(undefined), { error: 'email' });
  assert.deepEqual(validateTesterEmail(`${'a'.repeat(250)}@example.com`), { error: 'email' });
});

// ── the row ──────────────────────────────────────────────────────────────────

test('the schema names the table and keeps a creation date', async () => {
  assert.match(SCHEMA, /CREATE TABLE IF NOT EXISTS tester_signups/);
  assert.match(SCHEMA, /email text PRIMARY KEY/);
  assert.match(SCHEMA, /created_at timestamptz NOT NULL DEFAULT now\(\)/);
  assert.match(SCHEMA, /notified_at timestamptz/);
  assert.match(SCHEMA, /claimed_at timestamptz/);
  assert.match(SCHEMA, /DELETE FROM tester_signups WHERE consent_at IS NULL OR consent_version IS NULL/);
  const pool = fakePool();
  await ensureSchema(pool);
  assert.deepEqual(pool.calls, [[SCHEMA, undefined]]);
});

test('a new address is stored once and answered with the mail', async () => {
  const pool = fakePool({ inserted: 1 });
  const sent = [];
  const result = await recordTesterSignup(pool, async (message) => sent.push(message), 'tester@example.com');
  assert.deepEqual(result, { status: 'joined' });
  assert.match(pool.calls[0][0], /^INSERT INTO tester_signups \(email, claimed_at, consent_at, consent_version\)/);
  assert.equal(pool.calls[0][1][0], 'tester@example.com');
  assert.match(pool.calls[0][1][1], /^\d{4}-\d{2}-\d{2}T/);
  assert.equal(pool.calls[0][1][2], 'unknown');
  assert.match(
    pool.calls[1][0],
    /SET notified_at = now\(\), consent_notice_at = coalesce\(consent_notice_at, now\(\)\)/,
  );
  assert.equal(sent.length, 1);
  assert.equal(sent[0].subject, testerEmail().subject);
});

test('a repeat address sends no second mail', async () => {
  const pool = fakePool({ inserted: 0 });
  const sent = [];
  const result = await recordTesterSignup(pool, async (message) => sent.push(message), 'tester@example.com');
  assert.deepEqual(result, { status: 'already' });
  assert.equal(sent.length, 0);
  assert.equal(pool.calls.length, 4);
  assert.match(pool.calls[1][0], /SET consent_at = coalesce\(consent_at, \$2\)/);
  assert.match(pool.calls[2][0], /SET consent_notice_claimed_at = now\(\)/);
});

test('a legacy row gains consent when its owner resubmits, keeping its state', async () => {
  const pool = fakePool({ inserted: 0, notifiedAt: '2026-01-01T00:00:00.000Z' });
  const sent = [];
  const result = await recordTesterSignup(pool, async (message) => sent.push(message), 'tester@example.com', {
    consentAt: '2026-12-19T10:00:00.000Z',
    consentVersion: '2026-12-18',
  });
  assert.deepEqual(result, { status: 'already' });
  const consent = pool.calls.find(([sql]) => sql.includes('consent_at = coalesce'));
  assert.ok(consent, 'the consent proof must be recorded for the existing row');
  assert.deepEqual(consent[1], ['tester@example.com', '2026-12-19T10:00:00.000Z', '2026-12-18']);
  assert.equal(
    pool.calls.some(([sql]) => /SET notified_at = now\(\)/.test(sql)),
    false,
    'recording consent must not mark the row notified',
  );
});

function noticePool({ consentNoticeAt = null } = {}) {
  const state = {
    notified_at: '2026-01-01T00:00:00.000Z',
    consent_notice_at: consentNoticeAt,
    consent_notice_claimed_at: null,
  };
  const calls = [];
  return {
    state,
    calls,
    async query(sql, params) {
      calls.push([sql, params]);
      if (sql.startsWith('INSERT')) return { rowCount: 0, rows: [] };
      if (sql.includes('SET consent_at = coalesce')) return { rowCount: 1, rows: [] };
      if (sql.includes('SET consent_notice_claimed_at = now()')) {
        if (state.notified_at && !state.consent_notice_at && !state.consent_notice_claimed_at) {
          state.consent_notice_claimed_at = 'claimed';
          return { rowCount: 1, rows: [{ email: params[0] }] };
        }
        return { rowCount: 0, rows: [] };
      }
      if (sql.includes('SET consent_notice_claimed_at = NULL')) {
        state.consent_notice_claimed_at = null;
        return { rowCount: 1, rows: [] };
      }
      if (sql.includes('SET consent_notice_at = now()')) {
        state.consent_notice_at = 'recorded';
        state.consent_notice_claimed_at = null;
        return { rowCount: 1, rows: [] };
      }
      if (sql.includes('SET claimed_at = now()')) {
        return { rowCount: state.notified_at === null ? 1 : 0, rows: [] };
      }
      return { rowCount: 1, rows: [] };
    },
  };
}

test('an already-notified legacy row receives one unsubscribe notice', async () => {
  const pool = noticePool();
  const sent = [];
  const result = await recordTesterSignup(pool, async (message) => sent.push(message), 'tester@example.com', {
    siteUrl: 'https://talos-cloud.local',
    unsubscribeUrl: 'https://talos-cloud.local/tester-signups/unsubscribe?email=tester%40example.com&token=abc',
    consentVersion: '2026-12-18',
  });
  assert.deepEqual(result, { status: 'already' });
  assert.equal(sent.length, 1);
  assert.notEqual(sent[0].subject, testerEmail().subject);
  assert.match(sent[0].text, /Unsubscribe: https:\/\/talos-cloud\.local\/tester-signups\/unsubscribe\?email=/);
  assert.match(sent[0].html, /Unsubscribe/);
  assert.equal(pool.state.consent_notice_at, 'recorded');
});

test('a legacy row with consent already recorded sends no notice', async () => {
  const pool = noticePool({ consentNoticeAt: '2026-12-18T09:00:00.000Z' });
  const sent = [];
  const result = await recordTesterSignup(pool, async (message) => sent.push(message), 'tester@example.com');
  assert.deepEqual(result, { status: 'already' });
  assert.equal(sent.length, 0);
});

test('a failed notice send is reported and retried on the next submission', async () => {
  const pool = noticePool();
  await assert.rejects(
    recordTesterSignup(
      pool,
      async () => {
        throw new Error('smtp down');
      },
      'tester@example.com',
      { consentVersion: '2026-12-18' },
    ),
    /could not send the consent notice/,
  );
  assert.equal(pool.state.consent_notice_claimed_at, null);
  assert.equal(pool.state.consent_notice_at, null);
  const delivered = [];
  const retried = await recordTesterSignup(pool, async (message) => delivered.push(message), 'tester@example.com', {
    consentVersion: '2026-12-18',
  });
  assert.deepEqual(retried, { status: 'already' });
  assert.equal(delivered.length, 1);
  assert.equal(pool.state.consent_notice_at, 'recorded');
});

test('concurrent resubmissions send the notice once', async () => {
  const pool = noticePool();
  const sent = [];
  let sending;
  const started = new Promise((resolve) => {
    sending = resolve;
  });
  let release;
  const gate = new Promise((resolve) => {
    release = resolve;
  });
  const first = recordTesterSignup(
    pool,
    async (message) => {
      sending();
      await gate;
      sent.push(message);
    },
    'tester@example.com',
    { consentVersion: '2026-12-18' },
  );
  await started;
  const second = await recordTesterSignup(
    pool,
    async (message) => sent.push(message),
    'tester@example.com',
    { consentVersion: '2026-12-18' },
  );
  assert.deepEqual(second, { status: 'already' });
  assert.equal(sent.length, 0, 'the second submission must not send while the claim is held');
  release();
  assert.deepEqual(await first, { status: 'already' });
  assert.equal(sent.length, 1);
});

test('a pending row left by a crash is claimed atomically and retried', async () => {
  const pool = fakePool({ inserted: 0, notifiedAt: null });
  const sent = [];
  const result = await recordTesterSignup(pool, async (message) => sent.push(message), 'tester@example.com');
  assert.deepEqual(result, { status: 'joined' });
  assert.equal(sent.length, 1);
  assert.match(pool.calls[3][0], /^UPDATE tester_signups SET claimed_at = now\(\)/);
  assert.match(pool.calls[4][0], /^UPDATE tester_signups SET notified_at/);
});

test('a second concurrent submission cannot claim the row again', async () => {
  let claims = 0;
  const sent = [];
  const pool = {
    async query(sql) {
      if (sql.startsWith('INSERT')) return { rowCount: 0, rows: [] };
      if (sql.startsWith('UPDATE tester_signups SET claimed_at = now()')) {
        claims += 1;
        return { rowCount: claims === 1 ? 1 : 0, rows: [] };
      }
      if (sql.includes('consent_notice_claimed_at')) return { rowCount: 0, rows: [] };
      return { rowCount: 1, rows: [] };
    },
  };
  const send = async (message) => sent.push(message);
  const first = await recordTesterSignup(pool, send, 'tester@example.com');
  const second = await recordTesterSignup(pool, send, 'tester@example.com');
  assert.deepEqual(first, { status: 'joined' });
  assert.deepEqual(second, { status: 'already' });
  assert.equal(sent.length, 1);
});

test('a failed mail takes the new row back', async () => {
  const pool = fakePool({ inserted: 1 });
  await assert.rejects(
    recordTesterSignup(
      pool,
      async () => {
        throw new Error('smtp down');
      },
      'tester@example.com',
    ),
    /smtp down/,
  );
  assert.equal(pool.calls.length, 2);
  assert.match(pool.calls[1][0], /^DELETE FROM tester_signups WHERE email = \$1$/);
  assert.deepEqual(pool.calls[1][1], ['tester@example.com']);
});

test('a mailer that reports no transport takes the new row back', async () => {
  const pool = fakePool({ inserted: 1 });
  await assert.rejects(
    recordTesterSignup(pool, async () => false, 'tester@example.com'),
    /no mail transport configured/,
  );
  assert.match(pool.calls[1][0], /^DELETE FROM tester_signups WHERE email = \$1$/);
});

test('a failed mail on a pending row releases the claim for a retry', async () => {
  const pool = fakePool({ inserted: 0, notifiedAt: null });
  await assert.rejects(
    recordTesterSignup(pool, async () => {
      throw new Error('smtp down');
    }, 'tester@example.com'),
    /smtp down/,
  );
  assert.match(pool.calls.at(-1)[0], /^UPDATE tester_signups SET claimed_at = NULL WHERE email = \$1$/);
});

test('a failed notified update is surfaced instead of treated as complete', async () => {
  const pool = fakePool({ inserted: 1, markFails: true });
  await assert.rejects(
    recordTesterSignup(pool, async () => true, 'tester@example.com'),
    /could not mark the sign-up notified/,
  );
  assert.equal(pool.calls.some(([sql]) => sql.startsWith('DELETE')), false);
});

// ── the message ──────────────────────────────────────────────────────────────

test('the mail says we will notify when the testing phase starts, in Talos Cloud style', () => {
  const { subject, text, html } = testerEmail();
  assert.match(subject, /tester/i);
  assert.match(text, /We will notify you when the testing phase starts\./);
  assert.match(html, /We will notify you when the testing phase starts\./);
  assert.match(html, /Talos Cloud/);
  assert.match(html, /background:#fbfcfd/);
  assert.match(html, /background:#f4f6f8/);
  assert.match(html, /background:#215da5/);
  assert.match(html, /<!doctype html>/i);
});

test('the mail links to the instance that sent it', () => {
  const { text, html } = testerEmail({ siteUrl: 'https://qa-feature.talos-cloud.local' });
  assert.match(text, /Visit https:\/\/qa-feature\.talos-cloud\.local\//);
  assert.match(html, /href="https:\/\/qa-feature\.talos-cloud\.local\/"/);
});

test('the MIME message carries both the text and the html alternative', () => {
  const message = testerEmail();
  const raw = buildMessage({
    from: 'Talos Cloud <no-reply@talos-cloud.local>',
    to: 'tester@example.com',
    ...message,
  });
  assert.match(raw, /^From: Talos Cloud <no-reply@talos-cloud\.local>$/m);
  assert.match(raw, /^To: tester@example\.com$/m);
  assert.match(raw, /^Message-ID: <[0-9a-f]+@talos-cloud\.local>$/m);
  assert.match(raw, /Content-Type: multipart\/alternative/);
  assert.match(raw, /Content-Type: text\/plain; charset=utf-8/);
  assert.match(raw, /Content-Type: text\/html; charset=utf-8/);
});

test('a header value cannot break out into another header', () => {
  const raw = buildMessage({
    from: 'Talos Cloud <no-reply@talos-cloud.local>',
    to: 'tester@example.com',
    subject: 'Hello\r\nBcc: someone@example.com\r\nX-Injected: yes',
    text: 'body',
    html: '<p>body</p>',
  });
  assert.match(raw, /^Subject: Hello Bcc: someone@example\.com X-Injected: yes$/m);
  assert.doesNotMatch(raw, /^Bcc:/m);
  assert.doesNotMatch(raw, /^X-Injected:/m);
  const head = raw.split('\r\n\r\n')[0];
  assert.equal(
    head.split('\r\n').filter((line) => line.startsWith('Subject:')).length,
    1,
  );
});

// ── the SMTP transport ───────────────────────────────────────────────────────

test('deliver speaks SMTP and sends the message smtp4dev receives', async () => {
  const { server, received, port } = await fakeSmtp();
  try {
    await deliver({
      host: '127.0.0.1',
      port,
      from: 'Talos Cloud <no-reply@talos-cloud.local>',
      to: 'tester@example.com',
      ...testerEmail(),
    });
  } finally {
    server.close();
  }
  assert.match(received.commands[0], /^EHLO /);
  assert.ok(received.commands.includes('MAIL FROM:<no-reply@talos-cloud.local>'));
  assert.ok(received.commands.includes('RCPT TO:<tester@example.com>'));
  assert.ok(received.commands.includes('DATA'));
  assert.ok(received.commands.includes('QUIT'));
  assert.match(received.data, /^Subject: .*Talos Cloud/m);
  const decoded = [...received.data.matchAll(/Content-Transfer-Encoding: base64\r\n\r\n([A-Za-z0-9+/=\r\n]+?)\r\n--/g)]
    .map((match) => Buffer.from(match[1].replace(/\r\n/g, ''), 'base64').toString('utf8'));
  assert.equal(decoded.length, 2);
  assert.match(decoded[0], /We will notify you when the testing phase starts\./);
  assert.match(decoded[1], /background:#f4f6f8/);
});

test('a refused recipient rejects the send instead of pretending it left', async () => {
  const { server, port } = await fakeSmtp({ rcpt: 550 });
  try {
    await assert.rejects(
      deliver({
        host: '127.0.0.1',
        port,
        from: 'Talos Cloud <no-reply@talos-cloud.local>',
        to: 'tester@example.com',
        ...testerEmail(),
      }),
      /expected 250\/251 but got 550/,
    );
  } finally {
    server.close();
  }
});

test('a peer that closes mid-session rejects instead of hanging', async () => {
  const server = net.createServer((socket) => {
    socket.write('220 ready\r\n');
    socket.once('data', () => socket.end());
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  try {
    await assert.rejects(
      deliver({
        host: '127.0.0.1',
        port: server.address().port,
        from: 'Talos Cloud <no-reply@talos-cloud.local>',
        to: 'tester@example.com',
        ...testerEmail(),
        timeoutMs: 2000,
      }),
      /SMTP connection closed/,
    );
  } finally {
    server.close();
  }
});

test('without a mail host the mailer stores nothing and says it did not send', async () => {
  const send = createMailer({ host: '', from: 'Talos Cloud <no-reply@talos-cloud.local>' });
  assert.equal(await send('tester@example.com', testerEmail()), false);
});
