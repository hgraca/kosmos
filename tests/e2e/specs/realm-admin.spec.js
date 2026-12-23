// Persona: Realm admin — `admin`, the master-realm console administrator.
//
// Their authority is Keycloak itself and nothing else: the console opens, and
// every application refuses them because they are not a user of the `talos-cloud`
// realm. This test is the guard against that identity leaking into the platform.
const { test, expect } = require('@playwright/test');
const { credentials } = require('../helpers/auth');

test('the realm admin reaches the keycloak console and nothing else', async ({ page }) => {
  const realmAdmin = credentials('console');

  // ── the console ────────────────────────────────────────────────────────────
  await page.goto('https://auth.talos-cloud.local/admin/');
  await page.fill('#username', realmAdmin.username);
  await page.fill('#password', realmAdmin.password);
  await page.click('#kc-login');
  await expect(page).toHaveURL(/auth\.talos-cloud\.local\/admin\/master\/console/, { timeout: 30_000 });
  await expect(page.locator('body')).toContainText(/realm settings|master/i);

  // ── no application accepts them ────────────────────────────────────────────
  // The account console is closed for everyone, so this identity does not even
  // reach a form the `talos-cloud` realm could refuse: the portal answers it.
  const closed = await page.goto('https://auth.talos-cloud.local/realms/talos-cloud/account/');
  expect(closed.status()).toBe(404);

  // The forge only trusts that realm, so its sign-in route reaches that
  // provider and the provider refuses an identity it does not hold.
  await page.goto('https://git.talos-cloud.local/user/login');
  await expect(page).toHaveURL(/auth\.talos-cloud\.local\/realms\/talos-cloud\//, { timeout: 20_000 });
  await page.fill('#username', realmAdmin.username);
  await page.fill('#password', realmAdmin.password);
  await page.click('#kc-login');
  await expect(page.locator('body')).toContainText(/invalid|incorrect|error/i, { timeout: 20_000 });

  // ── the panels and the CMS refuse them as well ─────────────────────────────
  // They hold no `talos-cloud` account, so every surface that trusts that realm ends
  // at a login they cannot pass.
  await page.goto('https://user1.talos-cloud.local/admin/');
  // The CMS sends a signed-out browser to the provider; under load the inline
  // script plus the redirect chain can take a while.
  await expect(page).toHaveURL(/auth\.talos-cloud\.local\/realms\/talos-cloud\//, { timeout: 45_000 });
  await expect(page.getByText(/^pages$/i)).toHaveCount(0);

  for (const panel of ['https://garage.talos-cloud.local/', 'https://traefik.talos-cloud.local/dashboard/']) {
    await page.goto(panel);
    await expect(page).toHaveURL(/auth\.talos-cloud\.local\/realms\/talos-cloud\//, { timeout: 20_000 });
  }

  // The break-glass dashboard still accepts their credential: it is basic auth,
  // not the identity provider, which is the point of keeping it.
  const basic = 'Basic ' + Buffer.from(`${realmAdmin.username}:${realmAdmin.password}`).toString('base64');
  const fallback = await page.request.get('https://traefik-fallback.talos-cloud.local/dashboard/', {
    headers: { Authorization: basic },
    failOnStatusCode: false,
  });
  expect(fallback.status()).toBe(200);
});
