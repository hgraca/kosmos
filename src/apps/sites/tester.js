// Tester sign-ups: one address kept with its creation date, and the Talos Cloud-styled
// mail that answers it. The database owns the row; the message is the courtesy.
const { isEmail } = require('./signup');

const SCHEMA = `CREATE TABLE IF NOT EXISTS tester_signups (
  email text PRIMARY KEY,
  created_at timestamptz NOT NULL DEFAULT now(),
  notified_at timestamptz,
  claimed_at timestamptz,
  consent_at timestamptz,
  consent_version text,
  consent_notice_at timestamptz,
  consent_notice_claimed_at timestamptz
);
ALTER TABLE tester_signups ADD COLUMN IF NOT EXISTS notified_at timestamptz;
ALTER TABLE tester_signups ADD COLUMN IF NOT EXISTS claimed_at timestamptz;
ALTER TABLE tester_signups ADD COLUMN IF NOT EXISTS consent_at timestamptz;
ALTER TABLE tester_signups ADD COLUMN IF NOT EXISTS consent_version text;
ALTER TABLE tester_signups ADD COLUMN IF NOT EXISTS consent_notice_at timestamptz;
ALTER TABLE tester_signups ADD COLUMN IF NOT EXISTS consent_notice_claimed_at timestamptz;
-- Hashes of addresses being (or already) erased: tester inserts and claims for
-- a guarded address cannot proceed, so no row can slip past the erasure purge.
CREATE TABLE IF NOT EXISTS erasure_guard (
  email_hash text PRIMARY KEY,
  created_at timestamptz NOT NULL DEFAULT now()
);
-- Subscribers from before consent was recorded have no proof and no unsubscribe
-- link; retire them so only consented sign-ups remain on the list.
DELETE FROM tester_signups WHERE consent_at IS NULL OR consent_version IS NULL`;

function validateTesterConsent(input) {
  return input === true || input === 'on' || input === 'true'
    ? { ok: true }
    : { error: 'consent' };
}

async function removeTesterSignup(pool, email) {
  const checked = validateTesterEmail(email);
  if (checked.error) return checked;
  await pool.query('DELETE FROM tester_signups WHERE email = $1', [checked.email]);
  return { ok: true };
}

function validateTesterEmail(input) {
  const email = String(input || '').trim().toLowerCase();
  if (!email || !isEmail(email)) return { error: 'email' };
  return { email };
}

async function ensureSchema(pool) {
  await pool.query(SCHEMA);
}

const CLAIM_LEASE_MINUTES = 5;

async function releaseClaim(pool, email, created) {
  const sql = created
    ? 'DELETE FROM tester_signups WHERE email = $1'
    : 'UPDATE tester_signups SET claimed_at = NULL WHERE email = $1';
  await pool.query(sql, [email]).catch((error) => {
    console.error('[tester] could not release the sign-up claim:', error.message);
  });
}

/**
 * Stores the address once and claims it before sending, so concurrent
 * submissions send one mail. A pending row (a crash after insert, or a claim
 * older than the lease) is retried; a failed send releases the claim.
 */
async function recordTesterSignup(pool, send, email, options = {}) {
  const consentAt = options.consentAt || new Date().toISOString();
  const consentVersion = options.consentVersion || 'unknown';
  const guard = `NOT EXISTS (
    SELECT 1 FROM erasure_guard
    WHERE email_hash = encode(sha256(convert_to(lower($1), 'UTF8')), 'hex')
  )`;
  const inserted = await pool.query(
    `INSERT INTO tester_signups (email, claimed_at, consent_at, consent_version)
     SELECT $1, now(), $2, $3
     WHERE ${guard}
     ON CONFLICT (email) DO NOTHING RETURNING email`,
    [email, consentAt, consentVersion],
  );
  let created = Boolean(inserted && inserted.rowCount > 0);
  let claimed = created;
  if (!created) {
    // A row from before consent was recorded still gains the proof when its
    // owner submits the form again; its claim and notification state stay as
    // they are. An already-notified subscriber gets one message carrying the
    // unsubscribe link, so the newly recorded consent is actionable without
    // repeating the sign-up notification.
    await pool.query(
      `UPDATE tester_signups
       SET consent_at = coalesce(consent_at, $2),
           consent_version = coalesce(consent_version, $3)
       WHERE email = $1
         AND ${guard}`,
      [email, consentAt, consentVersion],
    );
    // Claim the one-time unsubscribe notice atomically so concurrent
    // resubmissions cannot both send it; a failed send releases the claim and
    // throws, so the next resubmission retries.
    const claimedNotice = await pool.query(
      `UPDATE tester_signups SET consent_notice_claimed_at = now()
       WHERE email = $1 AND notified_at IS NOT NULL AND consent_notice_at IS NULL
         AND (consent_notice_claimed_at IS NULL
              OR consent_notice_claimed_at < now() - interval '${CLAIM_LEASE_MINUTES} minutes')
         AND ${guard}
       RETURNING email`,
      [email],
    );
    if (claimedNotice && claimedNotice.rowCount > 0) {
      let sentNotice;
      try {
        sentNotice = await send(testerConsentEmail(options));
        if (sentNotice === false) throw new Error('no mail transport configured');
      } catch (error) {
        console.error('[tester] the consent notice could not be sent:', error.message);
        await pool
          .query('UPDATE tester_signups SET consent_notice_claimed_at = NULL WHERE email = $1', [email])
          .catch(() => {});
        throw new Error('could not send the consent notice');
      }
      const markedNotice = await pool
        .query(
          'UPDATE tester_signups SET consent_notice_at = now(), consent_notice_claimed_at = NULL WHERE email = $1',
          [email],
        )
        .catch((error) => {
          console.error('[tester] could not record the consent notice:', error.message);
          return null;
        });
      if (!markedNotice) throw new Error('could not record the consent notice');
    }
  }
  if (!claimed) {
    const taken = await pool.query(
      `UPDATE tester_signups SET claimed_at = now()
       WHERE email = $1 AND notified_at IS NULL
         AND (claimed_at IS NULL OR claimed_at < now() - interval '${CLAIM_LEASE_MINUTES} minutes')
         AND ${guard}
       RETURNING email`,
      [email],
    );
    claimed = Boolean(taken && taken.rowCount > 0);
  }
  if (!claimed) return { status: 'already' };
  let sent;
  try {
    sent = await send(testerEmail(options));
  } catch (error) {
    await releaseClaim(pool, email, created);
    throw error;
  }
  if (sent === false) {
    await releaseClaim(pool, email, created);
    throw new Error('no mail transport configured');
  }
  const marked = await pool
    .query(
      'UPDATE tester_signups SET notified_at = now(), consent_notice_at = coalesce(consent_notice_at, now()), claimed_at = NULL WHERE email = $1',
      [email],
    )
    .catch((error) => {
      console.error('[tester] could not mark the sign-up notified:', error.message);
      return null;
    });
  if (!marked) throw new Error('could not mark the sign-up notified');
  return { status: 'joined' };
}

// Slate light, the design system's default variant. Email clients do not parse
// oklch, so the palette is spelled out in hex here (see tokens/variants/slate.json).
const SLATE = {
  background: '#fbfcfd',
  surface: '#f4f6f8',
  raised: '#ffffff',
  foreground: '#1b222b',
  muted: '#565e69',
  primary: '#215da5',
  primaryForeground: '#fafcff',
  border: '#dadee3',
};

const SANS = "Inter,system-ui,-apple-system,'Segoe UI',Roboto,sans-serif";
const MONO = "ui-monospace,SFMono-Regular,Menlo,monospace";

function testerEmail({ siteUrl = 'https://talos-cloud.local', unsubscribeUrl = '' } = {}) {
  const base = String(siteUrl).replace(/\/+$/, '');
  const subject = "You're on the tester list - Talos Cloud";
  const text = [
    'Hi,',
    '',
    'Thanks for signing up as a tester to use Talos Cloud for free while testing.',
    'We will notify you when the testing phase starts.',
    '',
    `Unsubscribe: ${unsubscribeUrl || `${base}/`}`,
    '',
    `Visit ${base}/`,
    '',
    'Talos Cloud — The European Cloud SaaS',
  ].join('\n');

  const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${subject}</title>
</head>
<body style="margin:0;padding:0;background:${SLATE.background};color:${SLATE.foreground};font-family:${SANS};-webkit-text-size-adjust:100%;">
  <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="background:${SLATE.background};">
    <tr>
      <td align="center" style="padding:32px 16px;">
        <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="max-width:560px;background:${SLATE.raised};border:1px solid ${SLATE.border};border-radius:12px;overflow:hidden;">
          <tr>
            <td style="padding:20px 32px;background:${SLATE.surface};border-bottom:1px solid ${SLATE.border};">
              <span style="font-size:18px;font-weight:600;letter-spacing:-0.01em;color:${SLATE.foreground};">Talos Cloud</span>
              <span style="font-family:${MONO};font-size:11px;letter-spacing:0.16em;text-transform:uppercase;color:${SLATE.muted};margin-left:12px;">The European Cloud SaaS</span>
            </td>
          </tr>
          <tr>
            <td style="padding:32px;">
              <p style="margin:0 0 8px;font-family:${MONO};font-size:11px;line-height:1.4;letter-spacing:0.16em;text-transform:uppercase;color:${SLATE.primary};">Testing phase</p>
              <h1 style="margin:0 0 16px;font-size:24px;line-height:1.2;letter-spacing:-0.01em;color:${SLATE.foreground};">You are on the tester list</h1>
              <p style="margin:0 0 16px;font-size:16px;line-height:1.6;color:${SLATE.foreground};">Thanks for signing up as a tester to use Talos Cloud for free while testing.</p>
              <p style="margin:0 0 24px;font-size:16px;line-height:1.6;color:${SLATE.foreground};">We will notify you when the testing phase starts. <a href="${unsubscribeUrl || ''}" style="color:${SLATE.primary};">Unsubscribe</a></p>
              <a href="${base}/" style="display:inline-block;border-radius:6px;background:${SLATE.primary};padding:10px 16px;font-size:14px;font-weight:500;line-height:1.4;color:${SLATE.primaryForeground};text-decoration:none;">Visit Talos Cloud</a>
            </td>
          </tr>
          <tr>
            <td style="padding:16px 32px;background:${SLATE.surface};border-top:1px solid ${SLATE.border};font-size:12px;line-height:1.5;color:${SLATE.muted};">Talos Cloud — The European Cloud SaaS. Built in Europe on free software.</td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>`;

  return { subject, text, html };
}

function testerConsentEmail({ siteUrl = 'https://talos-cloud.local', unsubscribeUrl = '' } = {}) {
  const base = String(siteUrl).replace(/\/+$/, '');
  const subject = 'Your Talos Cloud tester subscription';
  const link = unsubscribeUrl || base;
  const text = [
    'Hi,',
    '',
    'You are on the Talos Cloud tester list and we have recorded your consent.',
    '',
    `Unsubscribe: ${link}`,
    '',
    `Visit ${base}/`,
    '',
    'Talos Cloud — The European Cloud SaaS',
  ].join('\n');
  const html = `<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><title>${subject}</title></head>
<body style="margin:0;padding:24px;background:${SLATE.background};color:${SLATE.foreground};font-family:${SANS};">
  <p style="margin:0 0 16px;font-size:16px;line-height:1.6;">You are on the Talos Cloud tester list and we have recorded your consent.</p>
  <p style="margin:0 0 16px;font-size:16px;line-height:1.6;"><a href="${link}" style="color:${SLATE.primary};">Unsubscribe</a> or visit <a href="${base}/" style="color:${SLATE.primary};">${base}</a>.</p>
  <p style="margin:0;font-size:12px;color:${SLATE.muted};">Talos Cloud — The European Cloud SaaS</p>
</body>
</html>`;
  return { subject, text, html };
}

module.exports = {
  validateTesterConsent,
  removeTesterSignup,
  SCHEMA,
  SLATE,
  SANS,
  MONO,
  validateTesterEmail,
  ensureSchema,
  recordTesterSignup,
  testerEmail,
  testerConsentEmail,
};
