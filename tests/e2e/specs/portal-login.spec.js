// The portal's own sign-in.
//
// One button opens the identity provider in a popup, and the popup reports back
// instead of navigating the page away. The same button ends the provider session,
// which is what makes signing out reach the applications behind it.
const { test, expect } = require('@playwright/test');
const { credentials, signInAtPortal } = require('../helpers/auth');

const PROVIDER = /auth\.kosmos\.local\/realms\/kosmos\/protocol\/openid-connect\/auth/;

test('the portal signs a member in through a popup, and out again', async ({ page }) => {
  const member = credentials('user');

  // ── signed out: both buttons offered, nothing to sign out of ──────────────
  await page.goto('https://kosmos.local/');
  await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible();
  await expect(page.getByRole('link', { name: 'Sign Up' })).toBeVisible();
  await expect(page.getByRole('link', { name: 'Sign out' })).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Sign Up' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Sign out' })).toHaveCount(0);

  // ── signing in opens the provider in a popup, not in the page ─────────────
  const [popup] = await Promise.all([
    page.waitForEvent('popup'),
    page.getByRole('button', { name: 'Sign In' }).click(),
  ]);
  await popup.waitForURL(PROVIDER, { timeout: 20_000 });
  expect(page.url()).toBe('https://kosmos.local/');

  await popup.fill('#username', member.username);
  await popup.fill('#password', member.password);
  await popup.click('#kc-login');

  // ── the page the popup came from swaps its buttons ────────────────────────
  await expect(page.getByRole('button', { name: 'Sign out' })).toBeVisible({ timeout: 30_000 });
  await expect(page.getByRole('button', { name: 'Sign In' })).toHaveCount(0);
  await expect(page.getByRole('link', { name: 'Sign Up' })).toHaveCount(0);

  // ── the browser is already known to an application: no form is offered ────
  await page.goto('https://git.kosmos.local/user/login');
  await page.getByRole('link', { name: /sign in with kosmos/i }).click();
  await page.waitForLoadState('domcontentloaded');
  await expect(page).toHaveURL(/^https:\/\/git\.kosmos\.local\/$/, { timeout: 30_000 });
  await expect(page.getByRole('link', { name: /^sign in$/i })).toHaveCount(0);

  // ── signing out at the portal ends the provider session ───────────────────
  await page.goto('https://kosmos.local/');
  await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
  const scrolled = await page.evaluate(() => window.scrollY);
  expect(scrolled).toBeGreaterThan(0);

  const [signOut] = await Promise.all([
    page.waitForEvent('popup'),
    page.getByRole('button', { name: 'Sign out' }).click(),
  ]);
  await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible({ timeout: 30_000 });
  await expect.poll(() => signOut.isClosed(), { timeout: 30_000 }).toBe(true);
  // The page never moved, through the whole round trip.
  expect(page.url()).toBe('https://kosmos.local/');
  expect(await page.evaluate(() => window.scrollY)).toBe(scrolled);
  // The whole header came back, not only the button that was asserted.
  await expect(page.getByRole('button', { name: 'Sign Up' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Sign out' })).toHaveCount(0);

  // ── the provider session is gone: a participating app asks for it again ───
  await page.goto('https://garage.kosmos.local/');
  await expect(page).toHaveURL(PROVIDER, { timeout: 30_000 });

  // Forgejo keeps its own session: no front- or back-channel endpoint exists
  // upstream yet, so the portal cannot end it.
  await page.goto('https://git.kosmos.local/');
  await expect(page.getByRole('link', { name: /^sign in$/i })).toHaveCount(0);
});

// `kosmos.local` and `www.kosmos.local` are one site with one session: a person
// who signs in on either is signed in on both, and either one's sign-out ends it.
test('one sign-in serves both portal hostnames', async ({ page }) => {
  const member = credentials('user');

  await page.goto('https://www.kosmos.local/');
  await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible();

  const [popup] = await Promise.all([
    page.waitForEvent('popup'),
    page.getByRole('button', { name: 'Sign In' }).click(),
  ]);
  await popup.waitForURL(PROVIDER, { timeout: 20_000 });
  await popup.fill('#username', member.username);
  await popup.fill('#password', member.password);
  await popup.click('#kc-login');
  await expect(page.getByRole('button', { name: 'Sign out' })).toBeVisible({ timeout: 30_000 });

  // The scope is the fix, so assert it: a host-only cookie reports
  // "www.kosmos.local", and the apex would never see it.
  const jar = await page.context().cookies();
  expect(jar.find((cookie) => cookie.name === 'kosmos_cms')?.domain).toBe('.kosmos.local');

  // ── the other hostname already knows the session ──────────────────────────
  await page.goto('https://kosmos.local/');
  await expect(page.getByRole('button', { name: 'Sign out' })).toBeVisible({ timeout: 20_000 });
  await expect(page.getByRole('button', { name: 'Sign In' })).toHaveCount(0);

  // ── a sign-out on www ends it for both ────────────────────────────────────
  await page.goto('https://www.kosmos.local/');
  await expect(page.getByRole('button', { name: 'Sign out' })).toBeVisible({ timeout: 20_000 });

  const [signOut] = await Promise.all([
    page.waitForEvent('popup'),
    page.getByRole('button', { name: 'Sign out' }).click(),
  ]);
  await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible({ timeout: 30_000 });
  await expect.poll(() => signOut.isClosed(), { timeout: 30_000 }).toBe(true);
  // The popup is same-origin with the page that opened it, on either host.
  expect(page.url()).toBe('https://www.kosmos.local/');
  await expect(page.getByRole('button', { name: 'Sign Up' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Sign out' })).toHaveCount(0);

  await page.goto('https://www.kosmos.local/');
  await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible({ timeout: 20_000 });

  // ── and the reverse: a sign-in at the apex serves www ─────────────────────
  await page.goto('https://kosmos.local/');
  await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible({ timeout: 20_000 });

  const [again] = await Promise.all([
    page.waitForEvent('popup'),
    page.getByRole('button', { name: 'Sign In' }).click(),
  ]);
  await again.waitForURL(PROVIDER, { timeout: 20_000 });
  await again.fill('#username', member.username);
  await again.fill('#password', member.password);
  await again.click('#kc-login');
  await expect(page.getByRole('button', { name: 'Sign out' })).toBeVisible({ timeout: 30_000 });

  await page.goto('https://www.kosmos.local/');
  await expect(page.getByRole('button', { name: 'Sign out' })).toBeVisible({ timeout: 20_000 });
});

// A blocked popup must not strand the person: sign-out becomes the full-page
// trip it used to be, and the header follows the session that trip ends.
test('a blocked sign-out popup falls back to the full page', async ({ page }) => {
  const member = credentials('user');

  await signInAtPortal(page, member);
  await page.evaluate(() => {
    window.open = () => null;
  });
  await page.getByRole('button', { name: 'Sign out' }).click();

  await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible({ timeout: 30_000 });
  await expect(page).toHaveURL(/^https:\/\/kosmos\.local\/$/);
});
