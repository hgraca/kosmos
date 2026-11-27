// A visitor signs themselves up.
//
// The header's Sign Up button opens a form; the portal creates the account; the
// account then owns a forge account and a site of its own. The site appears only
// after the in-cluster seeder has reconciled the realm, so the end of this spec
// waits for it rather than asserting it immediately.
//
// Every run creates one account and keeps it: the seeder provisions whatever the
// realm holds, so this belongs on a development cluster that `make purge` resets.
//
// Run `make sites-publish` first: the platform site is served from
// `kosmos/website`, so a new page reaches the cluster only through that step.
const { test, expect } = require('@playwright/test');

const PROVIDER = /auth\.kosmos\.local\/realms\/kosmos\/protocol\/openid-connect\/auth/;

test('a visitor creates an account and gets a site of their own', async ({ page }) => {
  // The suite's 60s default cannot hold a wait for the seeder plus a first build.
  test.setTimeout(360_000);

  // One login per run: the realm keeps the previous ones.
  const login = `e2e-${Date.now().toString(36)}`;
  const password = `pw-${login}-secret`;
  const name = 'E2E Visitor';

  // ── the button leads to the form ──────────────────────────────────────────
  await page.goto('https://kosmos.local/');
  await page.getByRole('link', { name: 'Sign Up' }).click();
  await expect(page).toHaveURL(/^https:\/\/kosmos\.local\/signup\/?$/);

  // ── the form names the address the account will own ───────────────────────
  await page.fill('#name', name);
  await page.fill('#email', `${login}@example.test`);
  await page.fill('#username', login);
  await expect(page.locator('[data-address]')).toHaveText(`${login}.kosmos.local`);
  await page.fill('#password', password);
  await page.getByRole('button', { name: 'Create account' }).click();

  // ── the success page, naming the site ─────────────────────────────────────
  await expect(page).toHaveURL(new RegExp(`/signup/done/\\?login=${login}$`));
  await expect(page.getByRole('heading', { name: 'Your account is ready' })).toBeVisible();
  await expect(page.locator('[data-site]')).toHaveText(`${login}.kosmos.local`);

  // ── the account signs in at the front door ────────────────────────────────
  await page.goto('https://kosmos.local/');
  const [popup] = await Promise.all([
    page.waitForEvent('popup'),
    page.getByRole('button', { name: 'Sign In' }).click(),
  ]);
  await popup.waitForURL(PROVIDER, { timeout: 20_000 });
  await popup.fill('#username', login);
  await popup.fill('#password', password);
  await popup.click('#kc-login');
  await expect(page.getByRole('link', { name: 'Sign out' })).toBeVisible({ timeout: 30_000 });

  // ── and at the forge, without a second account ────────────────────────────
  await page.goto('https://git.kosmos.local/user/login');
  await page.getByRole('link', { name: /sign in with kosmos/i }).click();
  await expect(page).toHaveURL(/^https:\/\/git\.kosmos\.local\/$/, { timeout: 30_000 });

  // ── the site follows from the realm: the seeder provisions it ─────────────
  // A build runs on first sight, so this is a wait, not a failure.
  await expect(async () => {
    const response = await page.goto(`https://${login}.kosmos.local/`);
    expect(response.status()).toBe(200);
    await expect(page.locator('body')).not.toBeEmpty();
  }).toPass({ timeout: 180_000, intervals: [5_000] });
});
