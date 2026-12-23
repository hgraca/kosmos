const test = require('node:test');
const assert = require('node:assert/strict');

const {
  FIELDS,
  SEED,
  SCHEMA,
  MAX_LENGTH,
  FORM_BODY_LIMIT,
  ensureSchema,
  validateProfile,
  getProfile,
  saveProfile,
} = require('../compliance');

const ROW = {
  controller_identity: 'Talos Cloud B.V.',
  updated_at: '2026-12-18T00:00:00.000Z',
  updated_by: 'talos-cloud-admin@talos-cloud.local',
};

function fakePool({ rows = [] } = {}) {
  const calls = [];
  return {
    calls,
    async query(sql, params) {
      calls.push([sql, params]);
      if (sql.startsWith('CREATE TABLE')) return { rowCount: 0, rows: [] };
      if (sql.includes('DO NOTHING')) return { rowCount: 1, rows: [] };
      if (sql.includes('RETURNING')) return { rows: rows.length ? rows : [ROW] };
      if (sql.startsWith('SELECT')) return { rows };
      return { rows: [] };
    },
  };
}

function validInput(overrides = {}) {
  const input = {};
  for (const field of FIELDS) input[field] = `value for ${field}`;
  return { ...input, ...overrides };
}

test('the schema is a singleton row with one text column per input', async () => {
  assert.match(SCHEMA, /CREATE TABLE IF NOT EXISTS compliance_profile/);
  assert.match(SCHEMA, /id smallint PRIMARY KEY DEFAULT 1 CHECK \(id = 1\)/);
  for (const field of FIELDS) {
    assert.match(SCHEMA, new RegExp(`${field} text NOT NULL DEFAULT ''`));
  }
  assert.match(SCHEMA, /updated_at timestamptz NOT NULL DEFAULT now\(\)/);
  assert.match(SCHEMA, /updated_by text/);
  const pool = fakePool();
  await ensureSchema(pool);
  assert.equal(pool.calls[0][0], SCHEMA);
  assert.match(pool.calls[1][0], /INSERT INTO compliance_profile/);
  assert.match(pool.calls[1][0], /ON CONFLICT \(id\) DO NOTHING/);
  assert.deepEqual(pool.calls[1][1], FIELDS.map((field) => SEED[field]));
});

test('eleven inputs are seeded with the Dutch examples', () => {
  assert.equal(FIELDS.length, 11);
  assert.deepEqual(FIELDS, [
    'controller_identity',
    'supervisory_authority',
    'eu_representative',
    'jurisdiction_languages',
    'imprint_fields',
    'dpo_decision',
    'retention_periods',
    'privacy_contact',
    'legal_reviewer',
    'lawful_basis_dpia_signoff',
    'hosting_launch_scope',
  ]);
  for (const field of FIELDS) {
    assert.equal(typeof SEED[field], 'string', `${field} has a seed value`);
    assert.ok(SEED[field].length > 0, `${field} seed is not empty`);
  }
  assert.match(SEED.controller_identity, /Talos Cloud B\.V\..*Amsterdam.*hallo@talos-cloud\.eu/);
  assert.match(SEED.supervisory_authority, /Autoriteit Persoonsgegevens/);
  assert.match(SEED.privacy_contact, /privacy@talos-cloud\.eu/);
});

test('the form body cap covers the validator worst case', () => {
  assert.ok(FORM_BODY_LIMIT >= FIELDS.length * MAX_LENGTH * 12);
  assert.ok(FORM_BODY_LIMIT < 300000);
});

test('a profile is trimmed and length-checked per field', () => {
  const ok = validateProfile(validInput({ controller_identity: '  Talos Cloud B.V.  ' }));
  assert.equal(ok.values.controller_identity, 'Talos Cloud B.V.');
  assert.equal(ok.values.dpo_decision, 'value for dpo_decision');

  assert.deepEqual(validateProfile(null), { error: 'profile' });
  assert.deepEqual(validateProfile(validInput({ controller_identity: undefined })), {
    error: 'controller_identity',
  });
  assert.deepEqual(validateProfile(validInput({ dpo_decision: 42 })), { error: 'dpo_decision' });
  assert.deepEqual(validateProfile(validInput({ privacy_contact: 'x'.repeat(MAX_LENGTH + 1) })), {
    error: 'privacy_contact',
  });
  const empty = validateProfile(validInput({ imprint_fields: '' }));
  assert.equal(empty.values.imprint_fields, '');
});

test('the profile read asks for the singleton row and its audit fields', async () => {
  const pool = fakePool({ rows: [ROW] });
  const answer = await getProfile(pool);
  assert.equal(pool.calls.length, 1);
  assert.match(pool.calls[0][0], /SELECT .*updated_at, updated_by FROM compliance_profile WHERE id = 1/);
  assert.deepEqual(pool.calls[0][1], undefined);
  assert.deepEqual(answer, { profile: ROW });
});

test('an empty profile reads as null', async () => {
  const pool = fakePool({ rows: [] });
  assert.deepEqual(await getProfile(pool), { profile: null });
});

test('saving a profile is a parameterised upsert with the editor login', async () => {
  const pool = fakePool({ rows: [ROW] });
  const answer = await saveProfile(pool, validInput(), '  talos-cloud-admin@talos-cloud.local  ');
  assert.equal(pool.calls.length, 1);
  const [sql, params] = pool.calls[0];
  assert.match(sql, /INSERT INTO compliance_profile/);
  assert.match(sql, /ON CONFLICT \(id\) DO UPDATE SET/);
  assert.match(sql, /updated_at = now\(\)/);
  assert.match(sql, /RETURNING .*updated_at, updated_by/);
  assert.equal(params.length, FIELDS.length + 1);
  assert.equal(params[11], 'talos-cloud-admin@talos-cloud.local');
  for (const field of FIELDS) {
    assert.equal(params[FIELDS.indexOf(field)], `value for ${field}`);
  }
  assert.equal(answer.profile, ROW);
});

test('an invalid or missing profile never reaches the database', async () => {
  const pool = fakePool();
  assert.deepEqual(await saveProfile(pool, validInput({ dpo_decision: 7 }), 'admin'), {
    error: 'dpo_decision',
  });
  assert.deepEqual(await saveProfile(pool, {}, 'admin'), { error: 'controller_identity' });
  assert.equal(pool.calls.length, 0);
});

test('a missing editor login stores null rather than a blank string', async () => {
  const pool = fakePool();
  await saveProfile(pool, validInput(), '   ');
  assert.equal(pool.calls[0][1][FIELDS.length], null);
});
