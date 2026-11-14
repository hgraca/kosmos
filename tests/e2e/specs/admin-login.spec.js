// A member of Keycloak's kosmos-admins group signs in and lands as an
// administrator. The group claim is what grants it: Forgejo's OIDC source maps
// `kosmos-admins` to its admin flag.
const { test, expect } = require('@playwright/test');
const { credentials, loginViaKeycloak, expectSignedIn } = require('../helpers/auth');

test('admin signs in through keycloak and reaches site administration', async ({ page }) => {
  await loginViaKeycloak(page, credentials('admin'));

  // Landing page: the forge home, not the login page.
  await expect(page).toHaveURL(/forgejo\.kosmos\.local\/$/);
  await expect(page.locator('body')).not.toContainText('There was an error processing the authorization request');

  // Session is real: the login page bounces back to the landing page.
  await expectSignedIn(page);

  // Authority is real: site administration is reachable.
  const response = await page.goto('/admin');
  expect(response.status()).toBe(200);
  await expect(page.locator('body')).toContainText(/site administration/i);
});
