// The second factor is a six-digit code from an authenticator app.
//
// Setting it up arms the provider's own CONFIGURE_TOTP required action; the next
// sign-in shows the provider's enrolment page, whose manual mode prints the
// secret. This spec reads that secret and answers the challenge the way an app
// would, and asserts the code is *demanded* — the password alone stops here.
//
// The provider refuses a code it has already seen: a used code is spent for
// `period × (2 × lookAheadWindow + 1)` seconds unless the policy makes codes
// reusable. So the challenge takes a code from a later window than the one that
// enrolled, and only submits with enough of that window left to finish.
const { test, expect } = require('@playwright/test');
const { credentials, openSignIn, signInAtPortal } = require('../helpers/auth');
const { ensureAccount } = require('../helpers/keycloak-admin');
const { totp } = require('../helpers/totp');

const PERIOD = 30_000;

const personas = [
  { kind: 'user', who: 'a member' },
  { kind: 'admin', who: 'the platform admin' },
];

async function signOut(page) {
  await page.getByRole('button', { name: 'Sign out' }).click();
  await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible({ timeout: 30_000 });
}

// Waits for a window whose code the provider has not seen, and that leaves room
// to submit inside it: a code is single-use, and a submit that crosses the
// boundary belongs to no window the provider accepts.
async function unusedCode(secret, spent) {
  const deadline = Date.now() + 4 * PERIOD;
  for (;;) {
    const intoWindow = Date.now() % PERIOD;
    if (intoWindow < PERIOD - 5_000) {
      const code = totp(secret);
      if (!spent.includes(code)) return code;
    }
    if (Date.now() > deadline) throw new Error('no unused code window became available');
    await new Promise((resolve) => setTimeout(resolve, PERIOD - intoWindow + 500));
  }
}

for (const persona of personas) {
  test(`${persona.who} enrols a TOTP second factor and must present a code`, async ({
    page,
    request,
  }) => {
    // Two sign-ins plus a possible wait for a fresh code window.
    test.setTimeout(180_000);

    const account = credentials(persona.kind);

    // A previous run may have died before its own cleanup.
    await ensureAccount(request, account);

    try {
      // ── the account page arms the provider's own enrolment ─────────────────
      await signInAtPortal(page, account);
      await page.goto('https://kosmos.local/account');
      await page.locator('[data-second-factor]').click();
      await expect(page.locator('[data-second-factor-note]')).toContainText(/sign out/i);
      await signOut(page);

      // ── the next sign-in runs the required action and reveals the secret ───
      const enrolment = await openSignIn(page);
      await enrolment.fill('#username', account.username);
      await enrolment.fill('#password', account.password);
      await enrolment.click('#kc-login');
      await expect(enrolment.locator('#kc-totp-settings-form')).toBeVisible({ timeout: 30_000 });

      // The hidden `#totpSecret` is an opaque token the provider keeps for the
      // POST; the secret a person types into an app is the manual-mode one.
      await enrolment.locator('#mode-manual').click();
      const secret = (await enrolment.locator('#kc-totp-secret-key').textContent()).trim();
      expect(secret).toMatch(/^[A-Z2-7 ]+$/i);

      const enrolling = await unusedCode(secret, []);
      await enrolment.fill('#totp', enrolling);
      await enrolment.fill('#userLabel', 'e2e authenticator');
      await enrolment.click('#saveTOTPBtn');
      await expect(page.getByRole('button', { name: 'Sign out' })).toBeVisible({ timeout: 30_000 });

      // ── the factor is now demanded: the password alone stops here ──────────
      await signOut(page);
      const challenged = await openSignIn(page);
      await challenged.fill('#username', account.username);
      await challenged.fill('#password', account.password);
      await challenged.click('#kc-login');
      await expect(challenged.locator('#kc-otp-login-form')).toBeVisible({ timeout: 30_000 });
      await expect(page.getByRole('button', { name: 'Sign out' })).toHaveCount(0);

      // ── and a code from the app completes the sign-in ──────────────────────
      await challenged.fill('#otp', await unusedCode(secret, [enrolling]));
      await challenged.click('#kc-login');
      await expect(page.getByRole('button', { name: 'Sign out' })).toBeVisible({ timeout: 30_000 });
    } finally {
      // Undo everything this test armed — the CONFIGURE_TOTP required action, an
      // OTP credential, a password — on an account the rest of the suite shares.
      await ensureAccount(request, account);
    }
  });
}
