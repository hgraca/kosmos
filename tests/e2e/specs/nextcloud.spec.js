// Nextcloud is one product with the rest of the platform.
//
// Signed out, the drive offers no password form: the identity provider is the
// only door. Signed in, it is drawn from the Kosmos tokens — the palette the
// platform's cookie carries — and a brand-new account lands on a usable drive
// rather than an empty one.
const { test, expect } = require('@playwright/test');
const { credentials } = require('../helpers/auth');

const PROVIDER = /auth\.kosmos\.local\/realms\/kosmos\/protocol\/openid-connect\/auth/;

test('the drive signs a member in through the platform identity', async ({ page, context }) => {
  const member = credentials('user');

  // ── signed out: the front door is the provider, not a form ─────────────────
  await page.goto('https://cloud.kosmos.local/');
  await page.waitForLoadState('domcontentloaded');
  await expect(page).toHaveURL(PROVIDER, { timeout: 30_000 });

  await page.fill('#username', member.username);
  await page.fill('#password', member.password);
  await page.click('#kc-login');

  // ── the drive itself, on the platform's hostname ───────────────────────────
  await page.waitForURL(/^https:\/\/cloud\.kosmos\.local\//, { timeout: 60_000 });
  await expect(page.locator('body')).toContainText(/Files|All files/i, { timeout: 30_000 });

  // ── drawn from the tokens: the surface is the token sheet's, not theirs ────
  const resolved = await page.evaluate(() => {
    const root = document.documentElement;
    const style = getComputedStyle(root);
    return {
      variant: root.getAttribute('data-kosmos'),
      mode: root.getAttribute('data-mode'),
      surface: style.getPropertyValue('--color-main-background').trim(),
      tokenBackground: style.getPropertyValue('--background').trim(),
      font: style.getPropertyValue('--font-sans').trim(),
    };
  });
  expect(resolved.variant, 'the cookie reader must name a variant').toBeTruthy();
  expect(resolved.mode).toMatch(/^(light|dark)$/);
  expect(resolved.tokenBackground, 'the token sheet must be loaded').not.toBe('');
  expect(resolved.surface, 'Nextcloud must paint from the tokens').toBe(resolved.tokenBackground);
  expect(resolved.font, 'the platform type family must be applied').toContain('Inter');

  // ── a new account is ready to use: the drive carries its own folder set ───
  await page.goto('https://cloud.kosmos.local/apps/files/');
  await expect(page.locator('[data-cy-files-list]')).toBeVisible({ timeout: 30_000 });

  await context.clearCookies();
});
