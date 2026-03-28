// WordPress SSO login flow e2e tests
// Tests the OIDC SSO login/logout cycle via Authentik for the Kosmos WordPress site.
const { test, expect } = require('@playwright/test');

// Credentials from environment (set by make apply / make e2e)
const AUTHENTIK_EMAIL = process.env.AUTHENTIK_BOOTSTRAP_EMAIL || 'admin@authentik.local';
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
  // Note: Playwright finds only 1 password input at this stage (the ghost username input
  // is name="username", not "password"). We wait for visibility to ensure the Lit component
  // has fully rendered before interacting.
  const passwordInput = page.locator('input[name="password"]');
  await passwordInput.waitFor({ state: 'visible', timeout: 15000 });
  await passwordInput.fill(AUTHENTIK_PASSWORD);
  await passwordInput.press('Enter');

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

  test('logs out user and returns to logged-out state', async ({ page }) => {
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

    // Wait for redirect back to WordPress (may go through Authentik end-session)
    // waitForURL callback receives a URL object, so we convert to string first
    await page.waitForURL(url => url.toString().includes('kosmos.local') && !url.toString().includes('authentik.kosmos.local'), { timeout: 30000 });

    // Login link should be in the DOM (user is logged out)
    await expect(page.locator('a:has-text("Login")').first()).toBeAttached({ timeout: 10000 });
    // Logout link should no longer be in the DOM
    await expect(page.locator('a:has-text("Logout")').first()).not.toBeAttached({ timeout: 5000 });
  });

});
