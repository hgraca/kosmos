// A member of Keycloak's kosmos-admins group signs in to the forge as a normal
// user. Instance administration is operator work — done through the CLI — so the
// group grants nothing here; the user administers their own organisation.
const { test, expect } = require('@playwright/test');
const { credentials, loginViaKeycloak, expectSignedIn } = require('../helpers/auth');

test('admin signs in through keycloak and reaches their organisation', async ({ page }) => {
  const admin = credentials('admin');
  await loginViaKeycloak(page, admin);

  // Landing page: the forge home, not the login page.
  await expect(page).toHaveURL(/git\.kosmos\.local\/$/);
  await expect(page.locator('body')).not.toContainText('There was an error processing the authorization request');

  // Session is real: the login page bounces back to the landing page.
  await expectSignedIn(page);

  // The user owns their organisation and can open its dashboard.
  const org = await page.goto(`/org/${admin.username}-org/dashboard`);
  expect(org.status()).toBe(200);
  await expect(page.locator('body')).not.toContainText(/sign in/i);

  // Instance administration is not a platform function.
  const denied = await page.goto('/admin');
  expect(denied.status()).toBe(403);
});
