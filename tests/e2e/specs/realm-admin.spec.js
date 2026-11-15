// Persona: Realm admin — `admin`, the master-realm console administrator.
//
// Their authority is Keycloak itself and nothing else: the console opens, and
// every application refuses them because they are not a user of the `kosmos`
// realm. This test is the guard against that identity leaking into the platform.
const { test, expect } = require('@playwright/test');
const { credentials } = require('../helpers/auth');

test('the realm admin reaches the keycloak console and nothing else', async ({ page }) => {
  const realmAdmin = credentials('console');

  // ── the console ────────────────────────────────────────────────────────────
  await page.goto('https://auth.kosmos.local/admin/');
  await page.fill('#username', realmAdmin.username);
  await page.fill('#password', realmAdmin.password);
  await page.click('#kc-login');
  await expect(page).toHaveURL(/auth\.kosmos\.local\/admin\/master\/console/, { timeout: 30_000 });
  await expect(page.locator('body')).toContainText(/realm settings|master/i);

  // ── no application accepts them ────────────────────────────────────────────
  // The account console belongs to the `kosmos` realm, where this identity does
  // not exist: the login is refused rather than redirected.
  await page.goto('https://auth.kosmos.local/realms/kosmos/account/');
  await page.fill('#username', realmAdmin.username);
  await page.fill('#password', realmAdmin.password);
  await page.click('#kc-login');
  await expect(page.locator('body')).toContainText(/invalid|incorrect|error/i, { timeout: 20_000 });

  // The forge only trusts that realm, so its identity provider refuses too.
  await page.goto('https://git.kosmos.local/user/login');
  await page.getByRole('link', { name: /sign in with kosmos/i }).click();
  await expect(page).toHaveURL(/auth\.kosmos\.local\/realms\/kosmos\//);
  await page.fill('#username', realmAdmin.username);
  await page.fill('#password', realmAdmin.password);
  await page.click('#kc-login');
  await expect(page.locator('body')).toContainText(/invalid|incorrect|error/i, { timeout: 20_000 });

  // ── the panels and the CMS refuse them as well ─────────────────────────────
  // They hold no `kosmos` account, so every surface that trusts that realm ends
  // at a login they cannot pass.
  await page.goto('https://user1.kosmos.local/admin/');
  // The CMS sends a signed-out browser to the provider; under load the inline
  // script plus the redirect chain can take a while.
  await expect(page).toHaveURL(/auth\.kosmos\.local\/realms\/kosmos\//, { timeout: 45_000 });
  await expect(page.getByText(/^pages$/i)).toHaveCount(0);

  for (const panel of ['https://garage.kosmos.local/', 'https://traefik.kosmos.local/dashboard/']) {
    await page.goto(panel);
    await expect(page).toHaveURL(/auth\.kosmos\.local\/realms\/kosmos\//, { timeout: 20_000 });
  }

  // The break-glass dashboard still accepts their credential: it is basic auth,
  // not the identity provider, which is the point of keeping it.
  const basic = 'Basic ' + Buffer.from(`${realmAdmin.username}:${realmAdmin.password}`).toString('base64');
  const fallback = await page.request.get('https://traefik-fallback.kosmos.local/dashboard/', {
    headers: { Authorization: basic },
    failOnStatusCode: false,
  });
  expect(fallback.status()).toBe(200);
});
