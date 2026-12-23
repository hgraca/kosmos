// The compliance profile: the operator's legal identity and data-protection
// decisions, kept in one row of the talos-cloud-core database. The portal writes it
// only through the talos-cloud-admins backoffice.
const FIELDS = [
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
];

const MAX_LENGTH = 2000;
// A percent-encoded code unit takes at most 12 characters, plus room for names.
const FORM_BODY_LIMIT = FIELDS.length * MAX_LENGTH * 12 + 4096;
const COLUMNS = FIELDS.join(', ');

// Dutch example values seeded when the profile row is first created.
const SEED = {
  controller_identity:
    'Talos Cloud B.V., Keizersgracht 123, 1015 CJ Amsterdam, Nederland, hallo@talos-cloud.eu',
  supervisory_authority:
    'Autoriteit Persoonsgegevens, Postbus 93374, 2509 AJ Den Haag, https://www.autoriteitpersoonsgegevens.nl',
  eu_representative: 'Gevestigd in Nederland — geen EU-vertegenwoordiger (Art. 27) nodig',
  jurisdiction_languages:
    "Nederlands recht; geen Duitse §5 DDG-impressum; pagina's in Nederlands en Engels",
  imprint_fields:
    'B.V., KVK 12345678, btw NL123456789B01, vertegenwoordigd door Jan Jansen, +31 20 123 4567',
  dpo_decision: 'Geen FG vereist; privacyverzoeken naar privacy@talos-cloud.eu',
  retention_periods:
    'Back-ups 30d, testerlijst 12m, tombstones 30d, Keycloak-events 90d, aanmeldingen/exports 24u, auditlog 12m',
  privacy_contact: 'privacy@talos-cloud.eu, beheerd door de ops-mailbox; mailto:-link op /privacy',
  legal_reviewer: 'In-house jurist / advocatenkantoor X; controle vóór eerste echte aanmelding',
  lawful_basis_dpia_signoff:
    'Akkoord: overeenkomst voor kern, toestemming voor testerlijst, gerechtvaardigd belang voor auditlogs; DPIA niet vereist',
  hosting_launch_scope: 'Productie bij Leaseweb Amsterdam (NL/EEA); publieke testerlancering',
};

const SCHEMA = `CREATE TABLE IF NOT EXISTS compliance_profile (
  id smallint PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  controller_identity text NOT NULL DEFAULT '',
  supervisory_authority text NOT NULL DEFAULT '',
  eu_representative text NOT NULL DEFAULT '',
  jurisdiction_languages text NOT NULL DEFAULT '',
  imprint_fields text NOT NULL DEFAULT '',
  dpo_decision text NOT NULL DEFAULT '',
  retention_periods text NOT NULL DEFAULT '',
  privacy_contact text NOT NULL DEFAULT '',
  legal_reviewer text NOT NULL DEFAULT '',
  lawful_basis_dpia_signoff text NOT NULL DEFAULT '',
  hosting_launch_scope text NOT NULL DEFAULT '',
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by text
)`;

async function ensureSchema(pool) {
  await pool.query(SCHEMA);
  const placeholders = FIELDS.map((_, index) => `$${index + 1}`).join(', ');
  await pool.query(
    `INSERT INTO compliance_profile (id, ${COLUMNS})
     VALUES (1, ${placeholders})
     ON CONFLICT (id) DO NOTHING`,
    FIELDS.map((field) => SEED[field]),
  );
}

function validateProfile(input) {
  if (!input || typeof input !== 'object') return { error: 'profile' };
  const values = {};
  for (const field of FIELDS) {
    const raw = input[field];
    if (typeof raw !== 'string') return { error: field };
    const text = raw.trim();
    if (text.length > MAX_LENGTH) return { error: field };
    values[field] = text;
  }
  return { values };
}

async function getProfile(pool) {
  const answer = await pool.query(
    `SELECT ${COLUMNS}, updated_at, updated_by FROM compliance_profile WHERE id = 1`,
  );
  return { profile: (answer.rows && answer.rows[0]) || null };
}

async function saveProfile(pool, input, updatedBy) {
  const checked = validateProfile(input);
  if (checked.error) return checked;
  const values = FIELDS.map((field) => checked.values[field]);
  values.push(typeof updatedBy === 'string' && updatedBy.trim() ? updatedBy.trim() : null);
  const placeholders = FIELDS.map((_, index) => `$${index + 1}`).join(', ');
  const assignments = FIELDS.map((field) => `${field} = EXCLUDED.${field}`).join(', ');
  const answer = await pool.query(
    `INSERT INTO compliance_profile (id, ${COLUMNS}, updated_at, updated_by)
     VALUES (1, ${placeholders}, now(), $${FIELDS.length + 1})
     ON CONFLICT (id) DO UPDATE SET
       ${assignments},
       updated_at = now(),
       updated_by = EXCLUDED.updated_by
     RETURNING ${COLUMNS}, updated_at, updated_by`,
    values,
  );
  return { profile: (answer.rows && answer.rows[0]) || null };
}

module.exports = {
  FIELDS,
  SEED,
  SCHEMA,
  MAX_LENGTH,
  FORM_BODY_LIMIT,
  ensureSchema,
  validateProfile,
  getProfile,
  saveProfile,
};
