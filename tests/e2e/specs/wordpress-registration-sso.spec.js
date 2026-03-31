// WordPress registration → SSO login → logout e2e tests
// Tests the full new-user journey: fill the /register/ form, log in via
// Authentik SSO with the freshly-registered credentials, then log out.
const { test, expect } = require('@playwright/test');
const { loginViaAuthentik } = require('../helpers/auth');

// Generate unique credentials once at module level so all tests share the
// same user (timestamp ensures no collision with seeded users across runs).
const TS = Date.now();
const REG_USERNAME  = `e2ereg${TS}`;
const REG_EMAIL     = `e2ereg${TS}@kosmos.local`;
const REG_PASSWORD  = `E2eTest${TS}!Reg`;
const REG_FIRSTNAME = 'E2E';
const REG_LASTNAME  = 'Test';

test.describe.serial('WordPress registration → SSO login → logout', () => {

  // -------------------------------------------------------------------------
  // Test 1: Registration form is displayed at /register/
  // -------------------------------------------------------------------------
  test('registration form is displayed at /register/', async ({ page }) => {
    const response = await page.goto('/register/');
    expect(response.status()).toBe(200);

    // All expected form fields must be present in the DOM
    await expect(page.locator('input[name="username"]')).toBeVisible({ timeout: 10000 });
    await expect(page.locator('input[name="email"]')).toBeVisible();
    await expect(page.locator('input[name="password"]')).toBeVisible();
    await expect(page.locator('input[name="password_confirm"]')).toBeVisible();
  });

  // -------------------------------------------------------------------------
  // Test 2: Register a new user and assert the success message
  // -------------------------------------------------------------------------
  test('registers a new user and shows success message', async ({ page }) => {
    await page.goto('/register/');

    // Fill every field exposed by [kosmos_registration_form]
    await page.locator('input[name="username"]').fill(REG_USERNAME);
    await page.locator('input[name="email"]').fill(REG_EMAIL);
    await page.locator('input[name="first_name"]').fill(REG_FIRSTNAME);
    await page.locator('input[name="last_name"]').fill(REG_LASTNAME);
    await page.locator('input[name="password"]').fill(REG_PASSWORD);
    await page.locator('input[name="password_confirm"]').fill(REG_PASSWORD);

    // Submit the form
    await page.locator('button[type="submit"]').click();

    // The shortcode renders the success message inline after a successful POST
    await expect(page.locator('text=Account created successfully')).toBeVisible({ timeout: 15000 });
  });

  // -------------------------------------------------------------------------
  // Test 3: Log in via Authentik SSO with the newly registered credentials
  // -------------------------------------------------------------------------
  test('newly registered user can log in via Authentik SSO', async ({ page }) => {
    // NOTE: SSO login depends on kosmos_sync_user_to_authentik() having run
    // successfully in Test 2. If this test fails at Authentik's password stage,
    // check the WordPress PHP error log for sync failures first.
    await loginViaAuthentik(page, REG_EMAIL, REG_PASSWORD);

    // Must NOT be on an OIDC error page
    expect(page.url()).not.toContain('login-error');

    // Must NOT be redirected back to the WordPress login page
    expect(page.url()).not.toContain('wp-login.php');

    // Must land on the WordPress front page (not Authentik)
    expect(page.url()).toMatch(/^https:\/\/(www\.)?kosmos\.local\/?$/);

    // Confirm user is actually logged in (DOM state, not just URL)
    await expect(page.locator('a:has-text("Logout")').first()).toBeAttached({ timeout: 10000 });
    await expect(page.locator('a:has-text("Login")').first()).not.toBeAttached({ timeout: 5000 });
  });

  // -------------------------------------------------------------------------
  // Test 4: Log out and verify the user is returned to the front page
  // -------------------------------------------------------------------------
  test('registered user can log out and return to WordPress front page', async ({ page }) => {
    // Each test gets a fresh page — log in first
    await loginViaAuthentik(page, REG_EMAIL, REG_PASSWORD);

    // Extract the Logout href from the DOM (CSS-hidden sub-menu — same pattern
    // as wordpress-sso.spec.js and wordpress-regular-user-sso.spec.js)
    const logoutHref = await page.evaluate(() => {
      const links = Array.from(document.querySelectorAll('a'));
      const logoutLink = links.find(a => a.textContent.trim() === 'Logout');
      return logoutLink ? logoutLink.href : null;
    });

    if (!logoutHref) {
      throw new Error('Logout link not found in WordPress navigation menu — user may not be logged in');
    }

    await page.goto(logoutHref);

    // Custom invalidation flow redirects directly to the WordPress front page
    // (not via an Authentik confirmation screen)
    await page.waitForURL(
      url => url.toString().includes('kosmos.local') && !url.toString().includes('authentik.kosmos.local'),
      { timeout: 30000 }
    );

    // Confirm landing on WordPress (not Authentik)
    expect(page.url()).toMatch(/kosmos\.local/);
    expect(page.url()).not.toContain('authentik.kosmos.local');

    // Login link must reappear (confirms the user is now logged out)
    const loginHref = await page.evaluate(() => {
      const links = Array.from(document.querySelectorAll('a'));
      const loginLink = links.find(a => a.textContent.trim() === 'Login');
      return loginLink ? loginLink.href : null;
    });
    if (!loginHref) {
      throw new Error('Login link not found after logout — user may still be logged in');
    }

    // Logout link must no longer be in the DOM
    await expect(page.locator('a:has-text("Logout")').first()).not.toBeAttached({ timeout: 5000 });
  });

});
