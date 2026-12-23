// A visitor signs up through an external identity provider.
//
// Local points every provider at the stub IdP, so the browser sees a real
// provider login page and Keycloak brokers the same provider later. The
// provider's verified address becomes the account's recovery address; the
// person still chooses their Talos Cloud address, name and password.
const { test, expect } = require('@playwright/test');
const {
  ensureSocialStubUser,
  federatedIdentities,
  scheduleRemoval,
} = require('../helpers/keycloak-admin');

const STUB_LOGIN = /auth\.talos-cloud\.local\/realms\/social-stub\/protocol\/openid-connect\/auth/;
const PROVIDER_LOGIN = /auth\.talos-cloud\.local\/realms\/talos-cloud\/protocol\/openid-connect\/auth/;

// After the provider button the popup lands on the stub IdP. When the browser
// still holds the provider session from sign-up, the IdP skips its form and the
// popup finishes and closes itself; otherwise it asks to sign in first.
async function finishProviderSignIn(popup, { email, password }) {
  await expect
    .poll(
      () => {
        if (popup.isClosed()) return 'closed';
        return STUB_LOGIN.test(popup.url()) ? 'login' : 'waiting';
      },
      { timeout: 20_000 },
    )
    .not.toBe('waiting');
  if (popup.isClosed()) return;
  await popup.fill('#username', email);
  await popup.fill('#password', password);
  await popup.click('#kc-login');
}

test('a visitor signs up with a provider and signs back in with it', async ({
  page,
  request,
}) => {
  // The suite's default cannot hold the wait for the seeder to create the account.
  test.setTimeout(900_000);

  const unique = Date.now().toString(36);
  const externalEmail = `social.${unique}@example.com`;
  const externalPassword = `ext-${unique}-secret`;
  const externalName = `Social ${unique}`;
  await ensureSocialStubUser(request, {
    email: externalEmail,
    name: externalName,
    password: externalPassword,
  });

  const local = `soc.${unique}`;
  const issued = `${local}@talos-cloud.local`;
  const password = `pw-${unique}-secret`;

  // ── the sign-up page offers the configured providers ──────────────────────
  await page.goto('https://talos-cloud.local/');
  await page.getByRole('link', { name: 'Sign Up' }).click();
  await expect(page).toHaveURL(/^https:\/\/talos-cloud\.local\/signup\/?$/);

  const google = page.locator('[data-providers]').getByRole('link', { name: 'Google' });
  await expect(google).toBeVisible();
  await expect(
    page.locator('[data-providers]').getByRole('link', { name: 'GitHub' }),
  ).toBeVisible();
  await google.click();

  // ── the provider's own login page ─────────────────────────────────────────
  await page.waitForURL(STUB_LOGIN, { waitUntil: 'domcontentloaded', timeout: 60_000 });
  await page.fill('#username', externalEmail);
  await page.fill('#password', externalPassword);
  await page.click('#kc-login');

  // ── the form comes back prefilled, the recovery address read-only ─────────
  await expect(page).toHaveURL(/^https:\/\/talos-cloud\.local\/signup\/?$/, { timeout: 20_000 });
  await expect(page.locator('#name')).toHaveValue(externalName);
  await expect(page.locator('#recovery')).toHaveValue(externalEmail);
  await expect(page.locator('#recovery')).toHaveAttribute('readonly', '');
  await expect(page.locator('[data-identity]')).toContainText('Verified by Google');

  // The person still confirms their Talos Cloud address and password.
  await page.fill('#local', local);
  await page.fill('#password', password);
  await page.getByRole('checkbox', { name: /I have read and agree/ }).check();
  let failure = null;
  try {
    await page.getByRole('button', { name: 'Create account' }).click();
    // ── the seeder creates the account the request asked for ──────────────────
    await expect(page.locator('[data-address]')).toHaveText(issued);
    await expect(page.getByRole('heading', { name: 'Your account is ready' })).toBeVisible({
      timeout: 300_000,
    });

    // ── the provider now signs that person in ─────────────────────────────────
    await page.goto('https://talos-cloud.local/');
    const [popup] = await Promise.all([
      page.waitForEvent('popup'),
      page.getByRole('button', { name: 'Sign In' }).click(),
    ]);
    await popup.waitForURL(PROVIDER_LOGIN, { waitUntil: 'domcontentloaded', timeout: 60_000 });
    await expect(popup.locator('#social-google')).toBeVisible();
    await popup.locator('#social-google').click();
    await finishProviderSignIn(popup, { email: externalEmail, password: externalPassword });
    await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible({
      timeout: 30_000,
    });

    // ── the account holds both addresses ──────────────────────────────────────
    await page.goto('https://talos-cloud.local/account');
    await expect(page.locator('[data-address]')).toHaveText(issued);
    await expect(page.locator('[data-recovery]')).toHaveText(externalEmail);
  } catch (error) {
    failure = error;
    throw error;
  } finally {
    await scheduleRemoval(request, issued).catch((cleanupError) => {
      if (!failure) throw cleanupError;
      console.error(`cleanup after the failure also failed: ${cleanupError.message}`);
    });
  }
});

test('an existing account links when the provider verifies its recovery address', async ({
  page,
  request,
}) => {
  test.setTimeout(180_000);

  // The declared member already holds this address as its recovery email.
  const recovery = process.env.KEYCLOAK_USER_EMAIL || 'user1@example.com';
  const login = process.env.KEYCLOAK_USER_USERNAME || 'user1@talos-cloud.local';
  const password = `link-${Date.now().toString(36)}-secret`;
  await ensureSocialStubUser(request, { email: recovery, name: 'Talos Cloud User', password });

  await page.goto('https://talos-cloud.local/');
  const signIn = page.getByRole('button', { name: 'Sign In' });
  await expect(signIn).toBeVisible({ timeout: 20_000 });
  const [popup] = await Promise.all([page.waitForEvent('popup'), signIn.click()]);
  await popup.waitForURL(PROVIDER_LOGIN, { waitUntil: 'domcontentloaded', timeout: 60_000 });
  await popup.locator('#social-google').click();
  await finishProviderSignIn(popup, { email: recovery, password });
  await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible({
    timeout: 30_000,
  });

  await page.goto('https://talos-cloud.local/account');
  await expect(page.locator('[data-address]')).toHaveText(login);
});

test('an existing account does not link when the provider leaves its email unverified', async ({
  page,
  request,
}) => {
  test.setTimeout(120_000);

  const recovery = process.env.KEYCLOAK_USER2_EMAIL || 'user2@example.com';
  const login = process.env.KEYCLOAK_USER2_USERNAME || 'user2@talos-cloud.local';
  const password = `unverified-${Date.now().toString(36)}-secret`;
  await ensureSocialStubUser(request, {
    email: recovery,
    name: 'Talos Cloud Second User',
    password,
    emailVerified: false,
  });

  await page.goto('https://talos-cloud.local/');
  const signIn = page.getByRole('button', { name: 'Sign In' });
  await expect(signIn).toBeVisible({ timeout: 20_000 });
  const [popup] = await Promise.all([page.waitForEvent('popup'), signIn.click()]);
  await popup.waitForURL(PROVIDER_LOGIN, { waitUntil: 'domcontentloaded', timeout: 60_000 });
  await popup.locator('#social-google').click();
  await finishProviderSignIn(popup, { email: recovery, password });

  // Keycloak refuses the auto-link: the browser stays signed out and no
  // federated identity is written to the existing account.
  await page.waitForTimeout(3000);
  await expect(page.getByRole('button', { name: 'Account and apps' })).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible();
  const links = await federatedIdentities(request, login);
  expect(links.filter((link) => link.identityProvider === 'google')).toEqual([]);
});
