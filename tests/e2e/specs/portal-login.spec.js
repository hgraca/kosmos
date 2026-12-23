// The portal's own sign-in.
//
// One button opens the identity provider in a popup, and the popup reports back
// instead of navigating the page away. The same button ends the provider session,
// which is what makes signing out reach the applications behind it.
const { test, expect } = require('@playwright/test');
const { credentials, signInAtPortal, signOutAtPortal } = require('../helpers/auth');

const PROVIDER = /auth\.talos-cloud\.local\/realms\/talos-cloud\/protocol\/openid-connect\/auth/;

test('the portal signs a member in through a popup, and out again', async ({ page }) => {
  const member = credentials('user');

  // ── signed out: both buttons offered, no member menu ──────────────────────
  await page.goto('https://talos-cloud.local/');
  await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible();
  await expect(page.getByRole('link', { name: 'Sign Up' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Account and apps' })).toHaveCount(0);
  // The current-app pill belongs to the member menu: an anonymous visitor on
  // `/account` sees it in the markup hidden with the trigger, never shown.
  await page.goto('https://talos-cloud.local/account');
  await expect(page.locator('[data-current-app]')).toHaveCount(1);
  await expect(page.locator('[data-current-app]')).toBeHidden();
  await expect(page.getByRole('button', { name: 'Account and apps' })).toHaveCount(0);
  await page.goto('https://talos-cloud.local/');
  await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible();

  // ── signing in opens the provider in a popup, not in the page ─────────────
  const [popup] = await Promise.all([
    page.waitForEvent('popup'),
    page.getByRole('button', { name: 'Sign In' }).click(),
  ]);
  await popup.waitForURL(PROVIDER, { waitUntil: 'domcontentloaded', timeout: 60_000 });
  expect(page.url()).toBe('https://talos-cloud.local/');

  await popup.fill('#username', member.username);
  await popup.fill('#password', member.password);
  await popup.click('#kc-login');

  // ── the page the popup came from swaps its buttons ────────────────────────
  await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible({
    timeout: 30_000,
  });
  await expect(page.getByRole('button', { name: 'Sign In' })).toHaveCount(0);
  await expect(page.getByRole('link', { name: 'Sign Up' })).toHaveCount(0);

  // ── the browser is already known to an application: no form, no click ─────
  await page.goto('https://git.talos-cloud.local/');
  await expect(page).toHaveURL(/^https:\/\/git\.talos-cloud\.local\/$/, { timeout: 30_000 });
  await expect(page.getByRole('link', { name: 'Dashboard' })).toBeVisible();
  await expect(page.getByRole('link', { name: /^sign in$/i })).toHaveCount(0);
  // The sign-in redirect carries redirect_to through the provider.
  await page.goto('https://git.talos-cloud.local/user/login?redirect_to=%2Fexplore%2Frepos');
  await expect(page).toHaveURL(/^https:\/\/git\.talos-cloud\.local\/explore\/repos$/, { timeout: 30_000 });

  // ── signing out at the portal ends the provider session ───────────────────
  await page.goto('https://talos-cloud.local/');
  // The document scrolls smoothly, so a scrollTo returns before the position has
  // changed; an instant jump is what the assertions below need.
  await page.evaluate(() =>
    window.scrollTo({ top: document.body.scrollHeight, behavior: 'instant' }),
  );
  const scrolled = await page.evaluate(() => window.scrollY);
  expect(scrolled).toBeGreaterThan(0);

  let opened = 0;
  page.on('popup', () => {
    opened += 1;
  });
  await signOutAtPortal(page);
  // Signing out happens in place: no window, and the page never moved.
  expect(opened).toBe(0);
  expect(page.url()).toBe('https://talos-cloud.local/');
  expect(await page.evaluate(() => window.scrollY)).toBe(scrolled);
  // The whole header came back, not only the button that was asserted.
  await expect(page.getByRole('link', { name: 'Sign Up' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Account and apps' })).toHaveCount(0);

  // ── the provider session is gone: a participating app asks for it again ───
  await page.goto('https://garage.talos-cloud.local/');
  await expect(page).toHaveURL(PROVIDER, { timeout: 30_000 });

  // Forgejo keeps its own session: no front- or back-channel endpoint exists
  // upstream yet, so the portal cannot end it.
  await page.goto('https://git.talos-cloud.local/');
  await expect(page.getByRole('link', { name: /^sign in$/i })).toHaveCount(0);
});

// `talos-cloud.local` and `www.talos-cloud.local` are one site with one session: a person
// who signs in on either is signed in on both, and either one's sign-out ends it.
test('one sign-in serves both portal hostnames', async ({ page }) => {
  const member = credentials('user');

  await page.goto('https://www.talos-cloud.local/');
  await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible();

  const [popup] = await Promise.all([
    page.waitForEvent('popup'),
    page.getByRole('button', { name: 'Sign In' }).click(),
  ]);
  await popup.waitForURL(PROVIDER, { waitUntil: 'domcontentloaded', timeout: 60_000 });
  await popup.fill('#username', member.username);
  await popup.fill('#password', member.password);
  await popup.click('#kc-login');
  await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible({
    timeout: 30_000,
  });

  // The scope is the fix, so assert it: a host-only cookie reports
  // "www.talos-cloud.local", and the apex would never see it.
  const jar = await page.context().cookies();
  expect(jar.find((cookie) => cookie.name === 'talos_cloud_cms')?.domain).toBe('.talos-cloud.local');

  // ── the other hostname already knows the session ──────────────────────────
  await page.goto('https://talos-cloud.local/');
  await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible({
    timeout: 20_000,
  });
  await expect(page.getByRole('button', { name: 'Sign In' })).toHaveCount(0);

  // ── a sign-out on www ends it for both ────────────────────────────────────
  await page.goto('https://www.talos-cloud.local/');
  await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible({
    timeout: 20_000,
  });

  await signOutAtPortal(page);
  // Signed out in place, on the hostname it was asked from.
  expect(page.url()).toBe('https://www.talos-cloud.local/');
  await expect(page.getByRole('link', { name: 'Sign Up' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Account and apps' })).toHaveCount(0);

  await page.goto('https://www.talos-cloud.local/');
  await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible({ timeout: 20_000 });

  // ── and the reverse: a sign-in at the apex serves www ─────────────────────
  await page.goto('https://talos-cloud.local/');
  await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible({ timeout: 20_000 });

  const [again] = await Promise.all([
    page.waitForEvent('popup'),
    page.getByRole('button', { name: 'Sign In' }).click(),
  ]);
  await again.waitForURL(PROVIDER, { waitUntil: 'domcontentloaded', timeout: 60_000 });
  await again.fill('#username', member.username);
  await again.fill('#password', member.password);
  await again.click('#kc-login');
  await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible({
    timeout: 30_000,
  });

  await page.goto('https://www.talos-cloud.local/');
  await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible({
    timeout: 20_000,
  });
});

// Signing out needs no window at all: with window.open stubbed out — the way a
// popup blocker would answer — the session still ends in place.
test('signing out needs no window', async ({ page }) => {
  const member = credentials('user');

  await signInAtPortal(page, member);
  await page.evaluate(() => {
    window.open = () => null;
  });
  await signOutAtPortal(page);
  await expect(page).toHaveURL(/^https:\/\/talos-cloud\.local\/$/);
});
