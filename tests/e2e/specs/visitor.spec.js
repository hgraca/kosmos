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
  // A person's site is the template, never the platform's landing page.
  await expect(page.locator('#suite')).toHaveCount(0);

  // The platform site is one document on both platform hosts. Assert the shell
  // the build hardcodes, not the copy an editor owns through the CMS.
  for (const host of ['https://kosmos.local/', 'https://www.kosmos.local/']) {
    await page.goto(host);
    await expect(page.locator('h1')).not.toBeEmpty();
    await expect(page.getByRole('navigation', { name: /primary/i })).toBeVisible();
    for (const section of ['#suite', '#audience', '#migration', '#compare', '#commitments', '#faq']) {
      await expect(page.locator(section)).toBeVisible();
    }
    await expect(page.locator('body')).toContainText(/at launch/i);
    await expect(page.locator('body')).toContainText(/later/i);
  }

  // The platform's own site has a CMS too, and it challenges like the rest.
  await page.goto('https://kosmos.local/admin/');
  await expect(page).toHaveURL(/git\.kosmos\.local\/user\/login|auth\.kosmos\.local\/realms\//, {
    timeout: 20_000,
  });

  await page.goto('https://smtp4dev.kosmos.local/');
  await expect(page).toHaveURL(/smtp4dev\.kosmos\.local/);
  const smtp4devTheme = await page.evaluate(() => {
    const root = document.documentElement;
    const style = getComputedStyle(root);
    return {
      variant: root.getAttribute('data-kosmos'),
      elPrimary: style.getPropertyValue('--el-color-primary').trim(),
      tokenPrimary: style.getPropertyValue('--primary').trim(),
    };
  });
  expect(smtp4devTheme.variant, 'the dev inbox carries the Kosmos theme').toBeTruthy();
  expect(smtp4devTheme.elPrimary, 'smtp4dev paints from the Kosmos tokens').toBe(smtp4devTheme.tokenPrimary);

  // The forge sends a visitor to the platform's sign-in instead of offering a
  // page of its own, and shows no private repository behind it.
  await page.goto('https://git.kosmos.local/');
  await expect(page).toHaveURL(/auth\.kosmos\.local\/realms\/kosmos\//, { timeout: 20_000 });
  await expect(page.locator('#username')).toBeVisible();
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

  // The account console is closed for everyone: the portal answers it, so there
  // is not even a form to challenge a visitor with.
  const closed = await page.goto('https://auth.kosmos.local/realms/kosmos/account/');
  expect(closed.status()).toBe(404);
  await expect(page.locator('body')).toContainText(/not found|not part of kosmos/i);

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
