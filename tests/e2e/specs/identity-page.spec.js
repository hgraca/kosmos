// Persona: Member — the identity page.
//
// `https://auth.kosmos.local` is where a person signs in to the platform, so it
// has to be *their* account console: showing the master-realm admin login leaves
// a signed-in user apparently signed out, and refuses their password.
const { test, expect } = require('@playwright/test');
const { credentials, loginToKeycloak } = require('../helpers/auth');

const IDENTITY = 'https://auth.kosmos.local/';
const ACCOUNT = /\/realms\/kosmos\/account/;

test('the identity page shows a signed-in member their own account', async ({ page }) => {
  const member = credentials('user');

  // Establish the session the way the platform does: through an application.
  await loginToKeycloak(page, member);

  await page.goto(IDENTITY);
  await expect(page).toHaveURL(ACCOUNT, { timeout: 20_000 });

  // The session carries over: no form, and the account is theirs.
  await expect(page.locator('#username')).toHaveCount(0);
  await expect(page.getByRole('heading', { name: /personal info/i })).toBeVisible({ timeout: 20_000 });
  await expect(page.locator('body')).toContainText(member.username);
});

test('a member can sign in at the identity page with their password', async ({ page }) => {
  const member = credentials('user');

  // A fresh browser has no session, so the console sends it to the realm's form.
  await page.goto(IDENTITY);
  await expect(page.locator('#username')).toBeVisible({ timeout: 20_000 });
  await expect(page).toHaveURL(/\/realms\/kosmos\/protocol\/openid-connect\/auth/);

  await page.fill('#username', member.username);
  await page.fill('#password', member.password);
  await page.click('#kc-login');

  await expect(page).toHaveURL(ACCOUNT, { timeout: 20_000 });
  await expect(page.getByRole('heading', { name: /personal info/i })).toBeVisible({ timeout: 20_000 });
});

test('the identity page does not hand a member the keycloak console', async ({ page }) => {
  const member = credentials('user');

  // The console stays the master realm's, and a kosmos account is refused there.
  await page.goto('https://auth.kosmos.local/admin/');
  await page.fill('#username', member.username);
  await page.fill('#password', member.password);
  await page.click('#kc-login');
  await expect(page.locator('body')).toContainText(/invalid|incorrect|error/i, { timeout: 20_000 });
});
