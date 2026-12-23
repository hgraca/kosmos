// A visitor signs themselves up.
//
// The form asks for a name; the portal answers with the address that name may
// take, and the address is the login. The site appears only after the in-cluster
// seeder has reconciled the realm, so the end of this spec waits for it rather
// than asserting it immediately.
//
// Every run creates one account and removes it again through the seeder's own
// removal path, so the realm does not accumulate accounts it reconciles forever.
//
// Run `make sites-publish` first: the platform site is served from
// `talos-cloud/website`, so a new page reaches the cluster only through that step.
const { test, expect } = require('@playwright/test');
const { scheduleRemoval } = require('../helpers/keycloak-admin');

const PROVIDER = /auth\.talos-cloud\.local\/realms\/talos-cloud\/protocol\/openid-connect\/auth/;

test('a visitor creates an account and gets a site of their own', async ({ page, request }) => {
  // The suite's 60s default cannot hold a wait for the seeder plus a first build.
  test.setTimeout(720_000);

  // One name per run, so the address it makes is free: the realm keeps them.
  const unique = Date.now().toString(36);
  const name = `E2e ${unique}`;
  const email = `e2e.${unique}@talos-cloud.local`;
  const host = `e2e-${unique}`;
  const password = `pw-${unique}-secret`;
  // The person's own address, where a password reset is sent.
  const recovery = `e2e.${unique}@example.com`;

  // ── the button leads to the form ──────────────────────────────────────────
  await page.goto('https://talos-cloud.local/');
  await page.getByRole('link', { name: 'Sign Up' }).click();
  await expect(page).toHaveURL(/^https:\/\/talos-cloud\.local\/signup\/?$/);

  // ── the name is all it asks for; the address comes from the portal ─────────
  await page.fill('#name', name);
  await expect(page.locator('#local')).toHaveValue(`e2e.${unique}`, { timeout: 20_000 });
  await expect(page.locator('[data-address]')).toHaveText(`${host}.talos-cloud.local`);
  // The person's own address travels with the request: the realm keeps it in
  // `email`, and a reset is sent there.
  await page.fill('#recovery', recovery);
  await page.fill('#password', password);

  // ── the terms are a link away, and agreement is required ──────────────────
  const termsCheckbox = page.getByRole('checkbox', {
    name: /I have read and agree to the Terms of Service/,
  });
  await expect(termsCheckbox).not.toBeChecked();
  // Without the tick the browser keeps the form on this page.
  await page.getByRole('button', { name: 'Create account' }).click();
  await expect(page).toHaveURL(/^https:\/\/talos-cloud\.local\/signup\/?$/);

  const termsLink = page.getByRole('link', { name: 'Terms of Service' });
  await termsLink.click();
  const termsDialog = page.getByRole('dialog', { name: 'Terms of Service' });
  await expect(termsDialog).toBeVisible();
  await expect(termsDialog).toContainText('Your account');
  await page.keyboard.press('Escape');
  await expect(termsDialog).toBeHidden();
  // Reading the terms does not tick the box for the person.
  await expect(termsCheckbox).not.toBeChecked();
  // A click on the backdrop dismisses it too.
  await termsLink.click();
  await expect(termsDialog).toBeVisible();
  await page.mouse.click(10, 10);
  await expect(termsDialog).toBeHidden();
  await termsLink.click();
  await expect(termsDialog).toBeVisible();
  await termsDialog.getByRole('button', { name: 'Close' }).click();
  await expect(termsDialog).toBeHidden();
  await expect(termsCheckbox).not.toBeChecked();

  await termsCheckbox.check();
  let failure = null;
  try {
    await page.getByRole('button', { name: 'Create account' }).click();
    // ── the waiting page names the address, then reports the outcome ───────────
    await expect(page.locator('[data-address]')).toHaveText(email);
    await expect(page.locator('[data-site]')).toHaveText(`${host}.talos-cloud.local`);
    // The seeder runs once a minute but skips a run that is still going, and each
    // run reconciles every account the realm has accumulated — this spec adds one
    // per run. On a loaded cluster a pass takes minutes, not the minute the page
    // promises, so the wait is long on purpose.
    await expect(page.getByRole('heading', { name: 'Your account is ready' })).toBeVisible({
      timeout: 300_000,
    });

    // ── the account signs in at the front door, with its address ──────────────
    await page.goto('https://talos-cloud.local/');
    const [popup] = await Promise.all([
      page.waitForEvent('popup'),
      page.getByRole('button', { name: 'Sign In' }).click(),
    ]);
    await popup.waitForURL(PROVIDER, { waitUntil: 'domcontentloaded', timeout: 60_000 });
    await popup.fill('#username', email);
    await popup.fill('#password', password);
    await popup.click('#kc-login');
    await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible({
      timeout: 30_000,
    });

    // ── and at the forge, under the local part, without a second account ──────
    await page.goto('https://git.talos-cloud.local/');
    await expect(page).toHaveURL(/^https:\/\/git\.talos-cloud\.local\/$/, { timeout: 30_000 });
    await expect(page.getByRole('link', { name: /^sign in$/i })).toHaveCount(0);

    // ── the site follows from the realm: the seeder provisions it ─────────────
    // A build runs on first sight, so this is a wait, not a failure.
    await expect(async () => {
      const response = await page.goto(`https://${host}.talos-cloud.local/`);
      expect(response.status()).toBe(200);
      await expect(page.locator('body')).not.toBeEmpty();
      // The build starts only once the seeder has written the repository and the
      // sync loop has noticed it, so this leg waits behind the one above.
    }).toPass({ timeout: 300_000, intervals: [5_000] });

    // ── the drive is already theirs, with the platform's note in it ───────────
    // First sight of the drive initialises the files from the skeleton the image
    // carries, so a person who has never opened it finds a page that names where
    // they are rather than an empty folder. Nextcloud lands them on the dashboard,
    // so the files view is asked for by name.
    await page.goto('https://cloud.talos-cloud.local/');
    // Asserted by where it lands, not by the origin: the files view below fails if
    // the provider still holds the request, and a pattern that matches the bare
    // origin asserts nothing.
    await expect(page.locator('#header, .app-navigation')).toBeVisible({ timeout: 60_000 });
    await page.goto('https://cloud.talos-cloud.local/apps/files/');
    await expect(page.locator('[data-cy-files-list]')).toBeVisible({ timeout: 30_000 });
    await expect(
      page.locator('[data-cy-files-list]').getByText('Welcome.md', { exact: true }),
    ).toBeVisible({ timeout: 30_000 });

    // ── and no onboarding splash: the wizard is disabled for every member ────
    await expect(page.locator('#firstrunwizard')).toHaveCount(0);
  } catch (error) {
    failure = error;
    throw error;
  } finally {
    await scheduleRemoval(request, email).catch((cleanupError) => {
      if (!failure) throw cleanupError;
      console.error(`cleanup after the failure also failed: ${cleanupError.message}`);
    });
  }
});
