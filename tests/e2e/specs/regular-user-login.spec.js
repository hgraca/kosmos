// A member of Keycloak's kosmos-users group signs in and lands as a regular
// user: authenticated, but with no access to any administration surface.
const { test, expect } = require('@playwright/test');
const { credentials, loginViaKeycloak, expectSignedIn } = require('../helpers/auth');

test('regular user signs in through keycloak and is denied administration', async ({ page }) => {
  await loginViaKeycloak(page, credentials('user'));

  await expect(page).toHaveURL(/forgejo\.kosmos\.local\/$/);
  await expect(page.locator('body')).not.toContainText('There was an error processing the authorization request');

  await expectSignedIn(page);

  const response = await page.goto('/admin');
  expect(response.status()).toBe(403);
  await expect(page.locator('body')).not.toContainText(/site administration/i);
});
