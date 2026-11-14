// Each user signs in to the CMS through their own Forgejo account, and gets the
// authority that account has: the admin reaches Forgejo's admin UI, a regular
// user does not.
const { test, expect } = require('@playwright/test');
const { credentials } = require('../helpers/auth');

// Every user's site answers on their own hostname: the email local part,
// sluggified. The config's baseURL is Forgejo, so these are absolute.
const FORGEJO_ADMIN = 'https://git.kosmos.local/admin';

// Decap opens its OAuth flow in a popup: Keycloak's form, then Forgejo's consent.
async function loginToCms(page, user, siteHost) {
  await page.goto(`https://${siteHost}/admin/`);

  // The forgejo backend may open a popup or redirect in place; accept either.
  const popupPromise = page.waitForEvent('popup', { timeout: 8_000 }).catch(() => null);
  await page.getByRole('button', { name: /login with forgejo/i }).click();
  const popup = await popupPromise;
  const oauth = popup ?? page;
  await oauth.waitForLoadState('domcontentloaded').catch(() => {});

  // Decap sends the browser to Forgejo's authorize endpoint; without a Forgejo
  // session that lands on its login page, which offers the Keycloak button.
  const keycloak = oauth.getByRole('link', { name: /sign in with keycloak/i });
  if (await keycloak.count()) {
    await keycloak.click();
    await oauth.waitForLoadState('domcontentloaded').catch(() => {});
  }

  if (await oauth.locator('#username').count()) {
    await oauth.fill('#username', user.username);
    await oauth.fill('#password', user.password);
    await oauth.click('#kc-login');
  }

  // Consent is asked once per application per user.
  const authorize = oauth.getByRole('button', { name: /authorize|allow|grant/i });
  if (await authorize.count()) {
    await authorize.first().click();
  }

  // Back in the CMS: the collection list means the repository was opened.
  await expect(page.getByText(/pages/i).first()).toBeVisible({ timeout: 30_000 });
}

test('admin signs in to the cms and reaches forgejo administration', async ({ page }) => {
  await loginToCms(page, credentials('admin'), 'admin.kosmos.local');

  const response = await page.goto(FORGEJO_ADMIN);
  expect(response.status()).toBe(200);
});

test('regular user signs in to their own cms and is denied forgejo administration', async ({ page }) => {
  await loginToCms(page, credentials('user'), 'user1.kosmos.local');

  const response = await page.goto(FORGEJO_ADMIN);
  expect(response.status()).toBe(403);
});
