// Shared authentication helpers for e2e tests.
// These helpers interact with the Authentik login flow using Lit Web Components.

/**
 * Extract the Login href from the Account sub-menu and navigate to it.
 * The Login link lives in a CSS-dropdown sub-menu that is CSS-hidden by default.
 * We extract the href via JS and navigate to it directly.
 */
async function navigateToLoginPage(page) {
  await page.goto('/');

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

/**
 * Perform OIDC login through Authentik.
 *
 * Authentik renders a JavaScript SPA using Lit Web Components.
 * The flow is two-step:
 *   1. Identification stage: fill input[name="uidField"] and press Enter
 *   2. Password stage: use keyboard.type() for Lit reactivity, then press Enter
 *
 * @param {import('@playwright/test').Page} page - Playwright page instance
 * @param {string} email - User email for login
 * @param {string} password - User password for login
 */
async function loginViaAuthentik(page, email, password) {
  await navigateToLoginPage(page);

  // Wait for Authentik login page
  await page.waitForURL(/authentik\.kosmos\.local/, { timeout: 30000 });

  // Step 1: Identification stage
  await page.locator('input[name="uidField"]').waitFor({ state: 'visible', timeout: 15000 });
  await page.locator('input[name="uidField"]').fill(email);
  await page.locator('input[name="uidField"]').press('Enter');

  // Step 2: Password stage
  // IMPORTANT: Use page.keyboard.type() for Lit Web Component reactivity
  const passwordInput = page.locator('input[name="password"]');
  await passwordInput.waitFor({ state: 'visible', timeout: 15000 });
  await passwordInput.click();
  await page.keyboard.type(password);
  await page.keyboard.press('Enter');

  // Wait for redirect back to WordPress
  await page.waitForURL(url => url.toString().includes('kosmos.local') && !url.toString().includes('authentik.kosmos.local'), { timeout: 30000 });
}

module.exports = { navigateToLoginPage, loginViaAuthentik };
