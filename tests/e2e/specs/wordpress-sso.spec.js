// WordPress SSO login flow e2e tests
// Tests the OIDC SSO login/logout cycle via Authentik for the Kosmos WordPress site.
const { test, expect } = require('@playwright/test');

// Credentials from environment (set by make apply / make e2e)
const AUTHENTIK_EMAIL = process.env.AUTHENTIK_BOOTSTRAP_EMAIL || 'admin@kosmos.local';
const AUTHENTIK_PASSWORD = process.env.AUTHENTIK_BOOTSTRAP_PASSWORD;

// Helper: extract the Login href from the Account sub-menu and navigate to it.
// The Login link lives in a CSS-dropdown sub-menu that is CSS-hidden by default.
// We extract the href via JS and navigate to it directly to avoid CSS visibility issues.
async function navigateToLoginPage(page) {
  await page.goto('/');

  // Extract the href attribute of the Login link from the DOM (even if hidden)
  const loginHref = await page.evaluate(() => {
    const links = Array.from(document.querySelectorAll('a'));
    const loginLink = links.find(a => a.textContent.trim() === 'Login');
    return loginLink ? loginLink.href : null;
  });

  if (!loginHref) {
    throw new Error('Login link not found in WordPress navigation menu');
  }

  await page.goto(loginHref);
}

// Helper: perform OIDC login through Authentik.
//
// Authentik renders a JavaScript SPA using Lit Web Components. The visible login
// form lives inside the shadow DOM of <ak-stage-identification>. The light DOM
// contains ghost off-screen inputs (input[name="username"] etc.) used for form
// submission, but Playwright's locator() can find the shadow DOM input[name="uidField"]
// via waitFor({ state: 'visible' }).
//
// The flow is two-step:
//   1. Identification stage: fill input[name="uidField"] and press Enter
//   2. Password stage: fill input[name="password"] (in ak-stage-password shadow DOM) and press Enter
async function loginViaAuthentik(page) {
  await navigateToLoginPage(page);

  // Wait for Authentik login page
  await page.waitForURL(/authentik\.kosmos\.local/, { timeout: 30000 });

  // Step 1: Identification stage
  // input[name="uidField"] is the visible shadow DOM input inside ak-stage-identification.
  // waitFor({ state: 'visible' }) pierces the shadow DOM and waits for the SPA to render.
  await page.locator('input[name="uidField"]').waitFor({ state: 'visible', timeout: 15000 });
  await page.locator('input[name="uidField"]').fill(AUTHENTIK_EMAIL);
  await page.locator('input[name="uidField"]').press('Enter');

  // Step 2: Password stage
  // After identification, ak-stage-password renders with input[name="password"] in its
  // shadow DOM. Wait for it to be visible (in viewport), then fill and submit.
  //
  // IMPORTANT: Playwright's fill() and pressSequentially() set the DOM .value property
  // but do NOT trigger Lit Web Component's reactive property binding (@property()).
  // The Lit component's internal state stays empty, causing the browser's required
  // field validation to block form submission, and the API to receive an empty password.
  //
  // The correct approach:
  //   1. Click the input to focus it (focus triggers Lit's own focus handler)
  //   2. Use page.keyboard.type() which fires per-character keydown/keypress/input/keyup
  //      events — these are the native events that Lit's event listener reacts to
  //   3. Press Enter to submit
  const passwordInput = page.locator('input[name="password"]');
  await passwordInput.waitFor({ state: 'visible', timeout: 15000 });
  await passwordInput.click();
  await page.keyboard.type(AUTHENTIK_PASSWORD);
  await page.keyboard.press('Enter');

  // Wait for redirect back to WordPress — match www.kosmos.local or kosmos.local but NOT authentik.kosmos.local
  // waitForURL callback receives a URL object, so we convert to string first
  await page.waitForURL(url => url.toString().includes('kosmos.local') && !url.toString().includes('authentik.kosmos.local'), { timeout: 30000 });
}

test.describe.serial('WordPress SSO login flow', () => {

  test.beforeAll(() => {
    if (!AUTHENTIK_PASSWORD) {
      throw new Error(
        'AUTHENTIK_BOOTSTRAP_PASSWORD environment variable is not set. ' +
        'Run `make creds` to retrieve the Authentik admin password and export it before running e2e tests.'
      );
    }
  });

  test('navigates to kosmos.local and loads the homepage', async ({ page }) => {
    const response = await page.goto('/');
    expect(response.status()).toBe(200);
    expect(page.url()).toMatch(/kosmos\.local/);
  });

  test('redirects unauthenticated user to Authentik login page', async ({ page }) => {
    await navigateToLoginPage(page);

    // Should redirect to Authentik
    await page.waitForURL(/authentik\.kosmos\.local/, { timeout: 30000 });
    expect(page.url()).toContain('authentik.kosmos.local');

    // Authentik identification stage renders input[name="uidField"] in shadow DOM
    await expect(page.locator('input[name="uidField"]')).toBeVisible({ timeout: 15000 });
  });

  test('logs in user via Authentik SSO and lands on WordPress', async ({ page }) => {
    await loginViaAuthentik(page);

    // Should be on WordPress (not Authentik)
    expect(page.url()).toContain('kosmos.local');
    expect(page.url()).not.toContain('authentik.kosmos.local');

    // Logout link should be in the Account dropdown (user is logged in)
    // Check DOM presence — the link is in a CSS sub-menu and may not be CSS-visible
    await expect(page.locator('a:has-text("Logout")').first()).toBeAttached({ timeout: 10000 });
    // Login link should no longer be in the DOM (confirms toggle, not just DOM presence of both)
    await expect(page.locator('a:has-text("Login")').first()).not.toBeAttached({ timeout: 5000 });
  });

  test('redirects to WordPress front page after SSO login (not error page)', async ({ page }) => {
    await loginViaAuthentik(page);

    // The URL must NOT contain 'login-error' — this catches any OIDC error
    // (e.g., jwks-invalid-format, token-validation-failed, etc.)
    expect(page.url()).not.toContain('login-error');

    // The URL must NOT contain 'wp-login.php' — the user should be on the
    // front page, not the WordPress login page
    expect(page.url()).not.toContain('wp-login.php');

    // The user should be on the WordPress front page (site root)
    // Match either https://kosmos.local/ or https://www.kosmos.local/
    // with optional trailing path but NOT authentik.kosmos.local
    expect(page.url()).toMatch(/^https:\/\/(www\.)?kosmos\.local\/?$/);
  });

  test('Dashboard link is not visible before login', async ({ page }) => {
    await page.goto('/');

    // The Dashboard link must NOT exist in the DOM when the user is not logged in.
    // The mu-plugin filter removes #kosmos-dashboard# items when is_user_logged_in() is false.
    const dashboardLink = await page.evaluate(() => {
      const links = Array.from(document.querySelectorAll('a'));
      return links.find(a => a.textContent.trim() === 'Dashboard') || null;
    });

    if (dashboardLink !== null) {
      throw new Error('Dashboard link must not be present in the DOM before login — mu-plugin should remove it when user is logged out');
    }
  });

  test('Dashboard link is visible after login and points to Authentik user dashboard', async ({ page }) => {
    await loginViaAuthentik(page);

    // Dashboard text appears in both admin bar (/wp-admin/) and our custom menu (/if/user/)
    // We validate the specific href below to find our custom Authentik dashboard link
    await expect(page.locator('a:has-text("Dashboard")').first()).toBeAttached({ timeout: 10000 });

    // The href must point to the Authentik user dashboard (/if/user/)
    const dashboardHref = await page.evaluate(() => {
      const links = Array.from(document.querySelectorAll('a'));
      const link = links.find(a =>
        a.textContent.trim() === 'Dashboard' &&
        a.href.includes('/if/user/')
      );
      return link ? link.href : null;
    });

    if (!dashboardHref) {
      throw new Error('Dashboard link not found in WordPress navigation menu after login');
    }

    if (!dashboardHref.includes('authentik.kosmos.local/if/user/')) {
      throw new Error(`Dashboard link href must contain 'authentik.kosmos.local/if/user/' but got: ${dashboardHref}`);
    }
  });

  test('logs out user and returns to WordPress front page', async ({ page }) => {
    // First log in
    await loginViaAuthentik(page);

    // Extract the Logout href from the DOM (CSS-hidden sub-menu) and navigate to it directly
    const logoutHref = await page.evaluate(() => {
      const links = Array.from(document.querySelectorAll('a'));
      const logoutLink = links.find(a => a.textContent.trim() === 'Logout');
      return logoutLink ? logoutLink.href : null;
    });

    if (!logoutHref) {
      throw new Error('Logout link not found in WordPress navigation menu — user may not be logged in');
    }

    await page.goto(logoutHref);

    // Custom invalidation flow behaviour (wordpress-provider-invalidation-flow):
    // The Authentik Expression Policy calls logout() then the Redirect stage sends
    // the user directly to https://www.kosmos.local/ — no confirmation page shown.
    // This replaces the old two-step flow (Authentik confirmation → click "Log out").
    await page.waitForURL(url => url.toString().includes('kosmos.local') && !url.toString().includes('authentik.kosmos.local'), { timeout: 30000 });

    // User should be on the WordPress front page, logged out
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
