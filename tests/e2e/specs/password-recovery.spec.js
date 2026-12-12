// A person who lost their password recovers it through the address on file.
//
// The "Forgot Password?" link is the provider's own: it mails a one-time link to
// the realm's `email` attribute — the recovery address, never the issued login —
// and the link both sets a new password and signs the person in.
//
// Local only: staging and production carry resetPasswordAllowed=false, because no
// mail transport owns those environments, so there is nothing to send and no
// link to follow.
const { test, expect } = require('@playwright/test');
const { credentials, openSignIn } = require('../helpers/auth');
const { ensureAccount, recoveryAddress, setPassword } = require('../helpers/keycloak-admin');
const { waitForResetLink } = require('../helpers/mailpit');

const isLocal = (process.env.KOSMOS_ENV || 'local') === 'local';

const personas = [
  { kind: 'user', who: 'a member' },
  { kind: 'admin', who: 'the platform admin' },
];

for (const persona of personas) {
  test(`${persona.who} recovers a lost password by email`, async ({ page, request }) => {
    test.skip(!isLocal, 'password reset is wired in local only');
    // The mail arrives asynchronously; the default 60s cannot hold the wait.
    test.setTimeout(120_000);

    const account = credentials(persona.kind);
    const recovered = `recovered-${Date.now().toString(36)}`;

    // A previous run may have died before its own cleanup.
    await ensureAccount(request, account);
    // Where the realm will mail the link — its `email`, not the login.
    const recovery = await recoveryAddress(request, account);

    try {
      // ── the login page offers the reset, and asks for the login ────────────
      await page.goto('https://kosmos.local/');
      const popup = await openSignIn(page);
      await popup.getByRole('link', { name: /forgot password/i }).click();
      await expect(popup.locator('#kc-reset-password-form')).toBeVisible();
      await popup.fill('#username', account.username);

      const since = new Date(Date.now() - 2_000);
      await popup.getByRole('button', { name: /submit/i }).click();
      await expect(popup.locator('#kc-reset-password-form')).toHaveCount(0, { timeout: 20_000 });

      // ── the mail went to the recovery address, not the issued login ────────
      const { url } = await waitForResetLink(request, { to: recovery, since });

      // ── the link sets the new password ─────────────────────────────────────
      await popup.goto(url);
      await expect(popup.locator('#kc-passwd-update-form')).toBeVisible({ timeout: 20_000 });
      await popup.fill('#password-new', recovered);
      await popup.fill('#password-confirm', recovered);
      await popup.locator('#kc-submit').click();
      await popup.waitForLoadState('domcontentloaded').catch(() => {});

      // ── as a fresh sign-in: the new password is the one that opens the door.
      // The action token signs the person in through the portal callback, so end
      // that session first — otherwise the check below would pass without it.
      await page.goto('https://kosmos.local/');
      await page.waitForLoadState('networkidle').catch(() => {});
      if (await page.getByRole('button', { name: 'Sign out' }).isVisible()) {
        await page.getByRole('button', { name: 'Sign out' }).click();
        await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible({ timeout: 30_000 });
      }

      const again = await openSignIn(page);
      await again.fill('#username', account.username);
      await again.fill('#password', recovered);
      await again.click('#kc-login');
      await expect(page.getByRole('button', { name: 'Sign out' })).toBeVisible({ timeout: 30_000 });
    } finally {
      await setPassword(request, account, account.password);
    }
  });
}
