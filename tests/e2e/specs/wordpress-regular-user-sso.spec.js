// WordPress regular user SSO login flow e2e tests
// Tests that a regular user (kosmos-users group member) can log in via OIDC SSO
// but cannot access WordPress admin dashboard (subscriber role).
const { test, expect } = require('@playwright/test');
const { loginViaAuthentik } = require('../helpers/auth');

// Regular user credentials from environment
const USER1_EMAIL = process.env.AUTHENTIK_USER1_EMAIL || 'user1@kosmos.local';
const USER1_PASSWORD = process.env.AUTHENTIK_USER1_PASSWORD;

test.describe.serial('WordPress regular user SSO login flow', () => {

  test.beforeAll(() => {
    if (!USER1_PASSWORD) {
      throw new Error(
        'AUTHENTIK_USER1_PASSWORD environment variable is not set. ' +
        'Run `make creds` to retrieve the regular user password and export it before running e2e tests.'
      );
    }
  });

  test('regular user logs in via SSO and lands on WordPress front page', async ({ page }) => {
    await loginViaAuthentik(page, USER1_EMAIL, USER1_PASSWORD);

    // URL must NOT contain login-error (catches any OIDC error)
    expect(page.url()).not.toContain('login-error');

    // URL must NOT contain wp-login.php (user should be on front page)
    expect(page.url()).not.toContain('wp-login.php');

    // User should be on WordPress front page
    expect(page.url()).toMatch(/^https:\/\/(www\.)?kosmos\.local\/?$/);
  });

  test('regular user cannot access WordPress admin dashboard', async ({ page }) => {
    await loginViaAuthentik(page, USER1_EMAIL, USER1_PASSWORD);

    // Navigate to wp-admin
    await page.goto('https://www.kosmos.local/wp-admin/');

    // WordPress redirects subscribers from /wp-admin/ to /wp-admin/profile.php
    await page.waitForURL(/profile\.php/, { timeout: 15000 });
    expect(page.url()).toContain('profile.php');

    // Subscriber cannot see the Dashboard heading
    const dashboardHeading = await page.evaluate(() => {
      const headings = Array.from(document.querySelectorAll('h1'));
      return headings.find(h => h.textContent.trim() === 'Dashboard') || null;
    });
    expect(dashboardHeading).toBeNull();
  });

  test('regular user logs out and returns to WordPress front page', async ({ page }) => {
    await loginViaAuthentik(page, USER1_EMAIL, USER1_PASSWORD);

    // Extract Logout href from DOM
    const logoutHref = await page.evaluate(() => {
      const links = Array.from(document.querySelectorAll('a'));
      const logoutLink = links.find(a => a.textContent.trim() === 'Logout');
      return logoutLink ? logoutLink.href : null;
    });

    if (!logoutHref) {
      throw new Error('Logout link not found in WordPress navigation menu — user may not be logged in');
    }

    await page.goto(logoutHref);

    // Custom invalidation flow redirects directly to WordPress front page
    await page.waitForURL(url => url.toString().includes('kosmos.local') && !url.toString().includes('authentik.kosmos.local'), { timeout: 30000 });

    // User should be on WordPress front page, logged out
    expect(page.url()).toMatch(/kosmos\.local/);
    expect(page.url()).not.toContain('authentik.kosmos.local');

    // Login link should be present (confirms user is logged out)
    const loginHref = await page.evaluate(() => {
      const links = Array.from(document.querySelectorAll('a'));
      const loginLink = links.find(a => a.textContent.trim() === 'Login');
      return loginLink ? loginLink.href : null;
    });
    if (!loginHref) {
      throw new Error('Login link not found after logout — user may still be logged in');
    }

    // Logout link should no longer be in the DOM
    await expect(page.locator('a:has-text("Logout")').first()).not.toBeAttached({ timeout: 5000 });
  });

});
