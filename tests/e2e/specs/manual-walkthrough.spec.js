// The manual walkthrough, as a test: the same checkpoints you would tick off by
// hand after a rebuild, with the identities the platform actually accepts.
//
//   admin  -> Keycloak `kosmos-admin` (email admin@kosmos.local, site admin.kosmos.local)
//   user   -> `user1`
const { test, expect } = require('@playwright/test');
const { credentials, loginToCms, loginToKeycloak } = require('../helpers/auth');

const FORGEJO_ADMIN = 'https://git.kosmos.local/admin';

test('the admin signs in to keycloak itself', async ({ page }) => {
  const admin = credentials('admin');
  await loginToKeycloak(page, admin);

  // The console renders for the realm user — the identity every application
  // signs in as, not the master-realm console user. Assert the content, not just
  // the URL: an unreachable account API renders an error page at the same URL.
  await expect(page.getByText(/personal info/i)).toBeVisible({ timeout: 20_000 });
  await expect(page.locator('body')).not.toContainText(/something went wrong/i);
  await expect(page.locator('body')).toContainText(admin.username);
});

test('the admin signs in to the cms and reaches forgejo administration', async ({ page }) => {
  await loginToCms(page, credentials('admin'), 'admin.kosmos.local');

  const response = await page.goto(FORGEJO_ADMIN);
  expect(response.status()).toBe(200);
  await expect(page.locator('body')).toContainText(/site administration/i);
});

test('the regular user signs in to their own cms and is denied forgejo administration', async ({ page }) => {
  await loginToCms(page, credentials('user'), 'user1.kosmos.local');

  const response = await page.goto(FORGEJO_ADMIN);
  expect(response.status()).toBe(403);
  await expect(page.locator('body')).not.toContainText(/site administration/i);
});
