// The sign-up form's authority: the address a name may take, the request it
// leaves for the seeder, and the outcome the page reports.
const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { validateSignup, suggestEmail, queueSignup, statusOf, held, slug } = require('../signup');

const DOMAIN = 'talos-cloud.local';
const KEY = 'a-shared-test-key';

function scratch() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'talos-cloud-signup-'));
}

function heldWith(emails = [], orgs = []) {
  return { emails: new Set(emails), orgs: new Set(orgs) };
}

function valid(overrides = {}) {
  return {
    name: 'Ada Lovelace',
    email: 'ada.lovelace@talos-cloud.local',
    recovery: 'ada@example.com',
    password: 'analytic-engine',
    terms: 'on',
    ...overrides,
  };
}

// ── the address a name may take ──────────────────────────────────────────────

test('a name becomes first.last, in the platform own domain', () => {
  assert.deepEqual(suggestEmail('Ada Lovelace', DOMAIN, heldWith()), {
    email: 'ada.lovelace@talos-cloud.local',
  });
});

test('a taken address takes a number, and the number only', () => {
  assert.deepEqual(
    suggestEmail('Ada Lovelace', DOMAIN, heldWith(['ada.lovelace@talos-cloud.local'])),
    { email: 'ada.lovelace.1@talos-cloud.local' },
  );
});

test('a middle name contributes its initial, from the right', () => {
  // `Aaaa Bbbb Cccc Dddd` -> aaaa.dddd, then aaaa.c.dddd, then aaaa.b.c.dddd.
  const name = 'Ada Byron Clara Lovelace';
  assert.equal(suggestEmail(name, DOMAIN, heldWith()).email, 'ada.lovelace@talos-cloud.local');
  assert.equal(
    suggestEmail(name, DOMAIN, heldWith(['ada.lovelace@talos-cloud.local'])).email,
    'ada.c.lovelace@talos-cloud.local',
  );
  assert.equal(
    suggestEmail(
      name,
      DOMAIN,
      heldWith(['ada.lovelace@talos-cloud.local', 'ada.c.lovelace@talos-cloud.local']),
    ).email,
    'ada.b.c.lovelace@talos-cloud.local',
  );
});

test('every address taken leaves a numbered one', () => {
  const held = heldWith([
    'ada.lovelace@talos-cloud.local',
    'ada.c.lovelace@talos-cloud.local',
    'ada.b.c.lovelace@talos-cloud.local',
  ]);
  assert.deepEqual(suggestEmail('Ada Byron Clara Lovelace', DOMAIN, held), {
    email: 'ada.b.c.lovelace.1@talos-cloud.local',
  });
});

test('one name is the whole address, and takes a number when it is held', () => {
  assert.deepEqual(suggestEmail('Ada', DOMAIN, heldWith()), { email: 'ada@talos-cloud.local' });
  assert.deepEqual(suggestEmail('Ada', DOMAIN, heldWith(['ada@talos-cloud.local'])), {
    email: 'ada.1@talos-cloud.local',
  });
  // The single word still obeys the host rules: `auth` is the platform's own.
  assert.deepEqual(suggestEmail('Auth', DOMAIN, heldWith()), { email: 'auth.1@talos-cloud.local' });
});

test('a name with no usable word is refused', () => {
  assert.deepEqual(suggestEmail('   ', DOMAIN, heldWith()), { error: 'name' });
  assert.deepEqual(suggestEmail('!!! ???', DOMAIN, heldWith()), { error: 'name' });
  assert.deepEqual(suggestEmail('!!!', DOMAIN, heldWith()), { error: 'name' });
});

test('an address whose host an organisation owns is skipped, not offered', () => {
  // An organisation answers on `ada-lovelace.talos-cloud.local`; the personal site
  // claims the host first, so the name is passed over.
  assert.deepEqual(suggestEmail('Ada Lovelace', DOMAIN, heldWith([], ['ada-lovelace'])), {
    email: 'ada.lovelace.1@talos-cloud.local',
  });
});

// ── what the form accepts ────────────────────────────────────────────────────

test('a well-formed form is accepted', () => {
  assert.deepEqual(validateSignup(valid(), DOMAIN), {
    values: {
      name: 'Ada Lovelace',
      email: 'ada.lovelace@talos-cloud.local',
      recovery: 'ada@example.com',
      password: 'analytic-engine',
    },
  });
});

test('the address must be one this platform gives out', () => {
  for (const email of ['ada.lovelace@gmail.com', 'ada.lovelace@talos-cloud.dev', 'ada.lovelace']) {
    assert.deepEqual(validateSignup(valid({ email }), DOMAIN), { error: 'email' }, email);
  }
});

test('an address whose host the platform already answers on is refused', () => {
  for (const email of [
    'auth@talos-cloud.local',
    'git@talos-cloud.local',
    'admin@talos-cloud.local',
    'cloud@talos-cloud.local',
    'argocd@talos-cloud.local',
    'mail@talos-cloud.local',
    'mail-admin@talos-cloud.local',
  ]) {
    assert.deepEqual(validateSignup(valid({ email }), DOMAIN), { error: 'email' }, email);
  }
});

test('every host the platform serves through an ingress is reserved', () => {
  const root = path.resolve(__dirname, '../../../..');
  const apps = path.join(root, 'src/apps');
  const labels = new Set();
  for (const app of fs.readdirSync(apps)) {
    const k8s = path.join(apps, app, 'k8s');
    if (!fs.existsSync(k8s)) continue;
    for (const file of fs.readdirSync(k8s)) {
      if (!/\.ya?ml$/.test(file)) continue;
      const text = fs.readFileSync(path.join(k8s, file), 'utf8');
      for (const m of text.matchAll(/host:\s*([a-z0-9-]+)\.\$\{PLATFORM_DOMAIN\}/g)) {
        labels.add(m[1]);
      }
      for (const m of text.matchAll(/match:\s*Host\(`([a-z0-9-]+)\.\$\{PLATFORM_DOMAIN\}`\)/g)) {
        labels.add(m[1]);
      }
    }
  }
  assert.ok(labels.size > 0, 'no base ingress hosts found to cross-check');
  for (const label of labels) {
    assert.deepEqual(
      validateSignup(valid({ email: `${label}@talos-cloud.local` }), DOMAIN),
      { error: 'email' },
      `${label} is a platform ingress host and must be reserved`,
    );
  }
});

test('an address taking an environment name is refused', () => {
  for (const email of ['demo@talos-cloud.local', 'stg@talos-cloud.local', 'qa@talos-cloud.local']) {
    assert.deepEqual(validateSignup(valid({ email }), DOMAIN), { error: 'email' }, email);
  }
  // The suggestion must never offer one either: the reserved name is skipped.
  const held = { emails: new Set(), orgs: new Set() };
  for (const name of ['Demo', 'Stg', 'Qa']) {
    const suggested = suggestEmail(name, DOMAIN, held);
    assert.ok(suggested.email, name);
    assert.notEqual(
      slug(suggested.email.split('@')[0]),
      name.toLowerCase(),
      `${name} must not be suggested as its own host`,
    );
    assert.deepEqual(validateSignup(valid({ email: suggested.email }), DOMAIN)?.error, undefined, name);
  }
});

test('an address that would own another account organisation is refused', () => {
  assert.deepEqual(validateSignup(valid({ email: 'ada-org@talos-cloud.local' }), DOMAIN), {
    error: 'email',
  });
});

test('the recovery address is required, real, and not one of ours', () => {
  // Nothing to send a reset to is a refusal, not a default.
  assert.deepEqual(validateSignup(valid({ recovery: '' }), DOMAIN), { error: 'recovery' });
  assert.deepEqual(validateSignup(valid({ recovery: undefined }), DOMAIN), { error: 'recovery' });
  assert.deepEqual(validateSignup(valid({ recovery: 'not-an-address' }), DOMAIN), {
    error: 'recovery',
  });
  // The address Talos Cloud issues is the login; mailing it would be mailing ourselves.
  assert.deepEqual(validateSignup(valid({ recovery: 'other@talos-cloud.local' }), DOMAIN), {
    error: 'recovery',
  });
  assert.deepEqual(validateSignup(valid({ recovery: 'ada@example.com' }), DOMAIN).values.recovery, 'ada@example.com');
});

test('a short password or a nameless form is refused', () => {
  assert.deepEqual(validateSignup(valid({ password: 'elevenchars' }), DOMAIN), { error: 'password' });
  assert.deepEqual(validateSignup(valid({ name: '   ' }), DOMAIN), { error: 'name' });
});

test('the terms of service must be accepted', () => {
  assert.deepEqual(validateSignup(valid({ terms: undefined }), DOMAIN), { error: 'terms' });
  assert.deepEqual(validateSignup(valid({ terms: '' }), DOMAIN), { error: 'terms' });
  assert.deepEqual(validateSignup(valid({ terms: 'off' }), DOMAIN), { error: 'terms' });
  assert.equal(
    validateSignup(valid({ terms: 'on' }), DOMAIN).values.email,
    'ada.lovelace@talos-cloud.local',
  );
  assert.equal(
    validateSignup(valid({ terms: true }), DOMAIN).values.email,
    'ada.lovelace@talos-cloud.local',
  );
});

// ── the request the portal leaves ────────────────────────────────────────────

test('the request reserves the address and hides the password', () => {
  const dir = scratch();
  const queued = queueSignup(dir, KEY, validateSignup(valid(), DOMAIN).values);
  assert.deepEqual(queued, { ok: true, email: 'ada.lovelace@talos-cloud.local' });

  const file = path.join(dir, 'requests', 'ada.lovelace@talos-cloud.local.json');
  const body = fs.readFileSync(file, 'utf8');
  assert.equal(JSON.parse(body).status, 'creating');
  assert.ok(!body.includes('analytic-engine'), 'the password must never sit in the clear');
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  assert.equal(fs.statSync(file).mode & 0o077, 0, 'only the owning user may read it');

  // what the seeder does: the same key opens it
  const sealed = JSON.parse(body).secret;
  const key = crypto.createHash('sha256').update(KEY).digest();
  const decipher = crypto.createDecipheriv('aes-256-cbc', key, Buffer.from(sealed.iv, 'base64'));
  const opened = Buffer.concat([
    decipher.update(Buffer.from(sealed.data, 'base64')),
    decipher.final(),
  ]).toString('utf8');
  assert.equal(opened, 'analytic-engine');
});

test('a second person asking for the same address is told it is taken', () => {
  const dir = scratch();
  assert.equal(queueSignup(dir, KEY, validateSignup(valid(), DOMAIN).values).ok, true);
  assert.deepEqual(queueSignup(dir, KEY, validateSignup(valid(), DOMAIN).values), {
    error: 'taken',
  });
});

test('a queued request preserves the accepted terms version and timestamp', () => {
  const dir = scratch();
  const checked = validateSignup(valid({ termsVersion: '2026-12-18' }), DOMAIN);
  assert.equal(checked.error, undefined);
  assert.equal(checked.values.termsVersion, '2026-12-18');
  assert.match(checked.values.termsAt, /^\d{4}-\d{2}-\d{2}T/);
  assert.equal(queueSignup(dir, KEY, checked.values).ok, true);
  const file = path.join(dir, 'requests', 'ada.lovelace@talos-cloud.local.json');
  const queued = JSON.parse(fs.readFileSync(file, 'utf8'));
  assert.equal(queued.termsVersion, '2026-12-18');
  assert.equal(queued.termsAt, checked.values.termsAt);
});

test('a queued request without a terms version writes none', () => {
  const dir = scratch();
  const checked = validateSignup(valid(), DOMAIN);
  assert.equal(checked.values.termsVersion, undefined);
  assert.equal(checked.values.termsAt, undefined);
  assert.equal(queueSignup(dir, KEY, checked.values).ok, true);
  const file = path.join(dir, 'requests', 'ada.lovelace@talos-cloud.local.json');
  const queued = JSON.parse(fs.readFileSync(file, 'utf8'));
  assert.equal(queued.termsVersion, undefined);
  assert.equal(queued.termsAt, undefined);
});

test('the outcome is readable, and a failure frees the address again', () => {
  const dir = scratch();
  const email = 'ada.lovelace@talos-cloud.local';
  queueSignup(dir, KEY, validateSignup(valid(), DOMAIN).values);
  assert.deepEqual(statusOf(dir, email), { status: 'creating', reason: undefined });
  assert.ok(held(dir).emails.has(email), 'a waiting request holds its address');

  const file = path.join(dir, 'requests', `${email}.json`);
  fs.writeFileSync(file, JSON.stringify({ status: 'failed', reason: 'taken' }));
  assert.deepEqual(statusOf(dir, email), { status: 'failed', reason: 'taken' });
  assert.ok(!held(dir).emails.has(email), 'a failed request must not hold its address');

  fs.writeFileSync(file, JSON.stringify({ status: 'created', reason: null }));
  assert.deepEqual(statusOf(dir, email), { status: 'created', reason: null });
  assert.ok(held(dir).emails.has(email));
});

test('what the seeder last saw is what the portal offers against', () => {
  const dir = scratch();
  fs.writeFileSync(
    path.join(dir, 'directory.json'),
    JSON.stringify({ emails: ['grace.hopper@talos-cloud.local'], orgs: ['acme'] }),
  );
  assert.deepEqual(suggestEmail('Grace Hopper', DOMAIN, held(dir)), {
    email: 'grace.hopper.1@talos-cloud.local',
  });
  assert.equal(slug('Ada.Lovelace'), 'ada-lovelace');
});

test('an unknown request is not an outcome', () => {
  assert.equal(statusOf(scratch(), 'nobody@talos-cloud.local'), null);
});

// The slug is the account's namespace: its hostname and the lead of every bucket
// it owns. Two logins that reduce to one label would share one storage, so a
// name already served is refused rather than silently merged.
test('a name whose namespace is taken is refused', () => {
  const { validateSignup } = require('../signup');
  const form = (local) => ({
    name: 'Someone',
    email: `${local}@talos-cloud.local`,
    recovery: 'someone@example.com',
    password: 'a-long-enough-password',
    terms: 'on',
  });

  // `a.b` and `a_b` both reduce to `a-b`, which is what makes this matter.
  assert.equal(validateSignup(form('a_b'), 'talos-cloud.local').values.email, 'a_b@talos-cloud.local');
  assert.deepEqual(
    validateSignup(form('a_b'), 'talos-cloud.local', new Set(['a-b'])),
    { error: 'taken' },
  );
  assert.deepEqual(
    validateSignup(form('a.b'), 'talos-cloud.local', new Set(['a-b'])),
    { error: 'taken' },
  );
  // A name whose namespace is free still passes.
  assert.equal(validateSignup(form('a_b'), 'talos-cloud.local', new Set(['bob'])).values.email, 'a_b@talos-cloud.local');
});

// The namespace is reserved by its own file so two requests cannot both take
// `a-b`, and a request that failed hands it back: a person who mistyped their
// address must be able to try again.
test('a queued sign-up holds its namespace, and a failed one gives it back', () => {
  const fs = require('node:fs');
  const os = require('node:os');
  const path = require('node:path');
  const { queueSignup } = require('../signup');

  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'talos-cloud-signup-'));
  const values = (email) => ({ name: 'Someone', email, recovery: 'x@example.com', password: 'a-long-enough-password' });

  assert.equal(queueSignup(dir, 'k', values('a.b@talos-cloud.local')).ok, true);
  // A different address, one namespace: refused while the first is pending.
  assert.deepEqual(queueSignup(dir, 'k', values('a_b@talos-cloud.local')), { error: 'taken' });
  // The same address twice is refused too.
  assert.deepEqual(queueSignup(dir, 'k', values('a.b@talos-cloud.local')), { error: 'taken' });

  // The seeder marks a request failed; its namespace is free again, whichever
  // spelling the person tries next.
  const held = path.join(dir, 'requests', 'a.b@talos-cloud.local.json');
  const failed = JSON.parse(fs.readFileSync(held, 'utf8'));
  failed.status = 'failed';
  failed.reason = 'taken';
  fs.writeFileSync(held, JSON.stringify(failed));
  fs.rmSync(path.join(dir, 'requests', '.slug-a-b'));
  assert.equal(queueSignup(dir, 'k', values('a_b@talos-cloud.local')).ok, true);

  fs.rmSync(dir, { recursive: true, force: true });
});

test('an active request keeps its namespace reservation when another is refused', () => {
  const dir = scratch();
  const requests = path.join(dir, 'requests');
  fs.mkdirSync(requests, { recursive: true });
  fs.writeFileSync(
    path.join(requests, 'a.b@talos-cloud.local.json'),
    JSON.stringify({ status: 'creating' }),
  );
  const values = {
    name: 'Someone',
    email: 'a.b@talos-cloud.local',
    recovery: 'x@example.com',
    password: 'a-long-enough-password',
  };
  assert.deepEqual(queueSignup(dir, 'k', values), { error: 'taken' });
  assert.equal(fs.existsSync(path.join(requests, '.slug-a-b')), true);
  assert.equal(fs.existsSync(path.join(requests, 'a.b@talos-cloud.local.json')), true);
});

test('two concurrent namespace attempts cannot both claim the slot', () => {
  const dir = scratch();
  const values = (email) => ({
    name: 'Someone',
    email,
    recovery: 'x@example.com',
    password: 'a-long-enough-password',
  });
  assert.equal(queueSignup(dir, 'k', values('a.b@talos-cloud.local')).ok, true);
  assert.deepEqual(queueSignup(dir, 'k', values('a_b@talos-cloud.local')), { error: 'taken' });
  const slot = fs.readFileSync(path.join(dir, 'requests', '.slug-a-b'), 'utf8').split('\n');
  assert.equal(slot[0], 'a.b@talos-cloud.local');
  assert.match(slot[1], /^[0-9a-f]{16}$/);
});

test('a failed existing request releases the fresh namespace reservation', () => {
  const dir = scratch();
  const requests = path.join(dir, 'requests');
  fs.mkdirSync(requests, { recursive: true });
  fs.writeFileSync(
    path.join(requests, 'a.b@talos-cloud.local.json'),
    JSON.stringify({ status: 'failed', reason: 'taken' }),
  );
  const values = {
    name: 'Someone',
    email: 'a.b@talos-cloud.local',
    recovery: 'x@example.com',
    password: 'a-long-enough-password',
  };
  assert.deepEqual(queueSignup(dir, 'k', values), { error: 'taken' });
  assert.equal(fs.existsSync(path.join(requests, '.slug-a-b')), false);
});

// A provider that verified the address is the proof of the recovery address:
// the form's own field cannot stand in for it, and the request carries the link.
test('an external identity pins the recovery address and travels with the request', () => {
  const identity = {
    provider: 'google',
    sub: 'google-sub',
    email: 'ada@example.com',
    emailVerified: true,
  };
  assert.deepEqual(validateSignup(valid({ recovery: 'other@example.com', identity }), DOMAIN), {
    error: 'recovery',
  });
  const accepted = validateSignup(valid({ identity }), DOMAIN);
  assert.equal(accepted.values.recovery, 'ada@example.com');
  assert.deepEqual(accepted.values.identity, {
    provider: 'google',
    sub: 'google-sub',
    email: 'ada@example.com',
  });

  const dir = scratch();
  queueSignup(dir, KEY, accepted.values);
  const request = JSON.parse(
    fs.readFileSync(path.join(dir, 'requests', 'ada.lovelace@talos-cloud.local.json'), 'utf8'),
  );
  assert.deepEqual(request.identity, {
    provider: 'google',
    sub: 'google-sub',
    email: 'ada@example.com',
  });
});

test('an identity must be complete and its address verified', () => {
  const base = {
    provider: 'google',
    sub: '1',
    email: 'ada@example.com',
    emailVerified: true,
  };
  assert.deepEqual(validateSignup(valid({ identity: { ...base, emailVerified: false } }), DOMAIN), {
    error: 'provider_unverified',
  });
  assert.deepEqual(validateSignup(valid({ identity: { ...base, sub: '' } }), DOMAIN), {
    error: 'provider',
  });
  assert.deepEqual(validateSignup(valid({ identity: { ...base, provider: '../google' } }), DOMAIN), {
    error: 'provider',
  });
});

test('an identity subject with regex characters is refused', () => {
  const base = {
    provider: 'google',
    sub: 'abc.def-123_ok',
    email: 'ada@example.com',
    emailVerified: true,
  };
  assert.ok(validateSignup(valid({ identity: base }), DOMAIN).values);
  for (const sub of ['a|b', 'a.*', '(x)', 'a+b?', 'a b', '']) {
    assert.deepEqual(validateSignup(valid({ identity: { ...base, sub } }), DOMAIN), {
      error: 'provider',
    });
  }
});
