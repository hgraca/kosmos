// Persona: Platform admin — `kosmos-admin`, the `kosmos-admins` group.
//
// The only non-realm persona that reaches the administration surfaces: the
// storage console, the ingress dashboard and the forge's instance admin. It
// still cannot open the Keycloak console, which belongs to the master realm.
const { test, expect } = require('@playwright/test');
const {
  credentials,
  loginViaKeycloak,
  loginToCms,
  signInAtPortal,
  slugFor,
  localPart,
} = require('../helpers/auth');

test('the platform admin reaches the panels and owns the forge', async ({ page }) => {
  const admin = credentials('admin');

  // ── signed in at the portal ────────────────────────────────────────────────
  await signInAtPortal(page, admin);
  await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible();

  // ── the forge: instance administrator and org owner ───────────────────────
  await loginViaKeycloak(page, admin);
  await expect(page).toHaveURL(/git\.kosmos\.local\/$/);

  const instance = await page.goto('https://git.kosmos.local/admin');
  expect(instance.status()).toBe(200);
  await expect(page.locator('body')).toContainText(/site administration/i);

  // An action, not just the panel: the user table is the instance administrator's
  // view, and it lists the accounts the seed created.
  await page.goto('https://git.kosmos.local/admin/users');
  await expect(page.locator('body')).toContainText(/user1/i, { timeout: 20_000 });
  await expect(page.locator('body')).toContainText(/user2/i);

  await page.goto(`https://git.kosmos.local/org/${localPart(admin.username)}-org/dashboard`);
  await expect(page).not.toHaveURL(/user\/login/);

  // ── own site's CMS, and the platform's own site ────────────────────────────
  await loginToCms(page, admin, `${slugFor(admin.username)}.kosmos.local`);
  await loginToCms(page, admin, 'kosmos.local');

  // The platform page is one editable document: open it and expect its form, so
  // a collection the CMS cannot read fails here rather than on a first edit.
  await page.getByText(/home page/i).first().click();
  await expect(page.getByText(/key numbers/i).first()).toBeVisible({ timeout: 20_000 });

  // ── the storage console, through the group gate ────────────────────────────
  await page.goto('https://garage.kosmos.local/');
  await expect(page.getByText(/dashboard/i).first()).toBeVisible({ timeout: 30_000 });
  await expect(page.locator('body')).not.toContainText(/403|forbidden/i);

  // ── the ingress dashboard, through the same identity ───────────────────────
  await page.goto('https://traefik.kosmos.local/dashboard/');
  await expect(page.getByText(/routers/i).first()).toBeVisible({ timeout: 30_000 });

  // ── but not the Keycloak console: that is the master realm's ───────────────
  // The console authenticates against `master`, where this account does not
  // exist, so the login is refused rather than granted.
  await page.goto('https://auth.kosmos.local/admin/');
  await page.fill('#username', admin.username);
  await page.fill('#password', admin.password);
  await page.click('#kc-login');
  await expect(page.locator('body')).toContainText(/invalid|incorrect|error/i, { timeout: 20_000 });
});
