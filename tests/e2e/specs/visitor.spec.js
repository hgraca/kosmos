// Persona: Visitor — no account at all.
//
// Everything that is meant to be public is readable, and every privileged
// surface answers with a login challenge instead of content. This is the row
// that catches a panel accidentally left open.
const { test, expect } = require('@playwright/test');
const { S3_HOST } = require('../helpers/s3');

const BASIC = 'Basic ' + Buffer.from('admin:admin').toString('base64');

test('a visitor reads the public surfaces and is challenged everywhere else', async ({ page }) => {
  // ── public reading ──────────────────────────────────────────────────────────
  await page.goto('https://kosmos.local/');
  await expect(page.locator('body')).toContainText(/kosmos/i);

  await page.goto('https://www.kosmos.local/');
  await expect(page.locator('body')).toContainText(/kosmos/i);

  await page.goto('https://user1.kosmos.local/');
  await expect(page.locator('body')).toContainText(/kosmos/i);
  // A person's site carries their content, never the platform's landing page.
  await expect(page.locator('body')).not.toContainText(/more than a cloud/i);

  // The platform site is one document served on both platform hosts.
  for (const host of ['https://kosmos.local/', 'https://www.kosmos.local/']) {
    await page.goto(host);
    await expect(page.locator('h1')).toContainText(/more than a cloud/i);
    await expect(page.locator('body')).toContainText(/personal/i);
    await expect(page.locator('body')).toContainText(/organisation/i);
    for (const service of [/single sign-on/i, /git hosting/i, /nextcloud/i, /coolify/i]) {
      await expect(page.locator('body')).toContainText(service);
    }
    await expect(page.locator('body')).toContainText(/at launch/i);
    await expect(page.locator('body')).toContainText(/later/i);
  }

  // The platform's own site has a CMS too, and it challenges like the rest.
  await page.goto('https://kosmos.local/admin/');
  await expect(page).toHaveURL(/git\.kosmos\.local\/user\/login|auth\.kosmos\.local\/realms\//, {
    timeout: 20_000,
  });

  await page.goto('https://mailpit.kosmos.local/');
  await expect(page).toHaveURL(/mailpit\.kosmos\.local/);

  // The forge is readable, but offers a sign-in and shows no private repository.
  await page.goto('https://git.kosmos.local/');
  await expect(page.getByRole('link', { name: /sign in/i }).first()).toBeVisible();
  await expect(page.locator('body')).not.toContainText(/user1\/site/);

  // ── every privileged surface challenges ────────────────────────────────────
  // The CMS sends an anonymous visitor to the forge to sign in — the site server
  // never hands out a token without one — and opens no repository.
  await page.goto('https://user1.kosmos.local/admin/');
  await expect(page).toHaveURL(/git\.kosmos\.local\/user\/login|auth\.kosmos\.local\/realms\//, {
    timeout: 20_000,
  });
  await expect(page.getByText(/^pages$/i)).toHaveCount(0);

  // Panels behind the identity provider send the browser there.
  for (const host of ['https://garage.kosmos.local/', 'https://traefik.kosmos.local/dashboard/']) {
    await page.goto(host);
    await expect(page).toHaveURL(/auth\.kosmos\.local\/realms\/kosmos\//, { timeout: 20_000 });
  }

  // The account console is not reachable without an account either.
  await page.goto('https://auth.kosmos.local/realms/kosmos/account/');
  await expect(page.locator('#username')).toBeVisible();

  // Object storage refuses anonymous access in its own protocol.
  const anonymous = await page.request.get(`https://${S3_HOST}/`, { failOnStatusCode: false });
  expect(anonymous.status()).toBe(403);

  // The break-glass host is basic auth: refused without it, served with it.
  const denied = await page.request.get('https://traefik-fallback.kosmos.local/dashboard/', {
    failOnStatusCode: false,
  });
  expect(denied.status()).toBe(401);

  const allowed = await page.request.get('https://traefik-fallback.kosmos.local/dashboard/', {
    headers: { Authorization: BASIC },
    failOnStatusCode: false,
  });
  expect(allowed.status()).toBe(200);
});
