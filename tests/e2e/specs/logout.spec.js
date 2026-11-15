// Signing out once signs out everywhere the platform can reach.
//
// The CMS ends its session and hands the provider its ID token, so the provider
// ends the session silently. From there the provider does the rest: it iframes
// the one front-channel URL registered for the admin proxies, which in turn
// clears each proxy's cookie, and it posts a back-channel token that ends the
// CMS session even if no browser were involved.
//
// Forgejo is the exception: its logout is a CSRF-protected POST, so nothing can
// drive it but a person. That is asserted below rather than left to hope.
const { test, expect } = require('@playwright/test');
const {
  credentials,
  signInAtIdentity,
  loginViaKeycloak,
  loginToCms,
  slugFor,
} = require('../helpers/auth');

const GARAGE = 'https://garage.kosmos.local/';
const DASHBOARD = 'https://traefik.kosmos.local/dashboard/';

test('signing out of the CMS ends the other sessions too', async ({ page }) => {
  const member = credentials('user');
  const slug = slugFor(process.env.KEYCLOAK_USER_EMAIL || 'user1@kosmos.local');

  // ── sign in once, then establish a session in each app ────────────────────
  await signInAtIdentity(page, member);

  // Forgejo keeps its own session, so it has to have one before the logout can
  // be shown failing to end it.
  await loginViaKeycloak(page, member);

  // The console authorises the member and then refuses the group, but the
  // session cookie is what matters here.
  await page.goto(GARAGE);
  await expect(page.locator('body')).toContainText(/403|forbidden/i, { timeout: 20_000 });

  await page.goto(DASHBOARD);
  await expect(page.locator('body')).toContainText(/403|forbidden/i, { timeout: 20_000 });

  await loginToCms(page, member, `${slug}.kosmos.local`);
  expect((await page.request.get(`https://${slug}.kosmos.local/admin/auth/session`)).status()).toBe(200);

  // ── sign out the way the CMS does ─────────────────────────────────────────
  // Decap clears its own storage; the page then ends the platform session.
  await page.evaluate(() => localStorage.removeItem('decap-cms-user'));
  await page.reload();
  await expect(page).toHaveURL(new RegExp(`^https://${slug}\\.kosmos\\.local/`), { timeout: 30_000 });

  // ── the CMS session is gone ───────────────────────────────────────────────
  const session = await page.request.get(`https://${slug}.kosmos.local/admin/auth/session`, {
    failOnStatusCode: false,
  });
  expect(session.status()).toBe(401);

  // ── so are both proxy sessions: no cookie means the provider again ────────
  for (const url of [GARAGE, DASHBOARD]) {
    await page.goto(url);
    await expect(page).toHaveURL(/auth\.kosmos\.local\/realms\/kosmos\/protocol\/openid-connect\/auth/, {
      timeout: 30_000,
    });
  }

  // ── Forgejo keeps its own session: no front- or back-channel exists ───────
  await page.goto('https://git.kosmos.local/');
  await expect(page.getByRole('link', { name: /sign in/i })).toHaveCount(0);
});
