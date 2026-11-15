// Sign in once at Keycloak, then reach each app — and prove the realms are
// separate: `admin` is the master-realm console user, not a platform identity.
// Forgejo instance administration belongs to the operator, not to a platform
// group.
const { test, expect } = require('@playwright/test');
const { credentials, loginToCms, loginToKeycloak } = require('../helpers/auth');

const FORGEJO_URL = 'https://git.kosmos.local';
const FORGEJO_ADMIN = 'https://git.kosmos.local/admin';
const MASTER_CONSOLE = 'https://auth.kosmos.local/admin/';
const ACCOUNT_CONSOLE = 'https://auth.kosmos.local/realms/kosmos/account/';

test('the platform admin signs in at keycloak, then reaches the cms and their own org', async ({ page }) => {
  const admin = credentials('admin');

  await loginToKeycloak(page, admin);
  await expect(page.getByRole('heading', { name: /personal info/i })).toBeVisible({ timeout: 20_000 });

  // No second password: the Keycloak session carries the CMS sign-in.
  await loginToCms(page, admin, 'admin.kosmos.local');

  // The user owns their organisation in the forge…
  const org = await page.goto(`${FORGEJO_URL}/org/${admin.username}-org/dashboard`);
  expect(org.status()).toBe(200);

  // …but running the forge is operator work, so the admin panel is closed.
  const denied = await page.goto(FORGEJO_ADMIN);
  expect(denied.status()).toBe(403);
  await expect(page.locator('body')).not.toContainText(/site administration/i);
});

test('user1 signs in at keycloak, then reaches their own cms but not forgejo admin', async ({ page }) => {
  const user = credentials('user');

  await loginToKeycloak(page, user);
  await expect(page.getByRole('heading', { name: /personal info/i })).toBeVisible({ timeout: 20_000 });

  await loginToCms(page, user, 'user1.kosmos.local');

  const response = await page.goto(FORGEJO_ADMIN);
  expect(response.status()).toBe(403);
  await expect(page.locator('body')).not.toContainText(/site administration/i);
});

test('admin signs in to the master console only, not to the kosmos realm', async ({ page }) => {
  const master = credentials('console');

  await page.goto(MASTER_CONSOLE);
  await page.fill('#username', master.username);
  await page.fill('#password', master.password);
  await page.click('#kc-login');

  await expect(page).toHaveURL(/admin\/master\/console/, { timeout: 30_000 });
  await expect(page.locator('body')).toContainText(/realm settings|master/i);

  // A master-realm session is not a platform identity: the kosmos realm still
  // asks for a login, and Forgejo does not know this user at all.
  await page.goto(ACCOUNT_CONSOLE);
  await expect(page.locator('#username')).toBeVisible({ timeout: 20_000 });
});
