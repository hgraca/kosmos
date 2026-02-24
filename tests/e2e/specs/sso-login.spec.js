const { test, expect } = require('@playwright/test');

const ssoUser = process.env.KOSMOS_SSO_USER;
const ssoPassword = process.env.KOSMOS_SSO_PASSWORD;

async function gotoWithRetry(page, url) {
  let lastError;
  for (let attempt = 1; attempt <= 3; attempt += 1) {
    try {
      await page.goto(url, { waitUntil: 'domcontentloaded' });
      return;
    } catch (error) {
      lastError = error;
      if (!String(error).includes('ERR_ABORTED') || attempt === 3) {
        throw error;
      }
      await page.waitForTimeout(750);
    }
  }
  throw lastError;
}

async function loginToAuthentik(page, username, password) {
  await gotoWithRetry(page, 'https://authentik.kosmos.local/if/user/#/');

  for (let i = 0; i < 6; i += 1) {
    if (!page.url().includes('/default-authentication-flow/')) {
      return;
    }

    const usernameInput = page.locator(
      'input[name="uid_field"], input[name="username"], input[type="email"], input[autocomplete="username"]',
    );
    if (await usernameInput.first().isVisible()) {
      await usernameInput.first().fill(username);
    }

    const passwordInput = page.locator(
      'input[name="password"], input[type="password"], input[autocomplete="current-password"]',
    );
    if (await passwordInput.first().isVisible()) {
      await passwordInput.first().fill(password);
    }

    await page
      .locator(
        'button[type="submit"], button:has-text("Continue"), button:has-text("Sign in"), input[type="submit"]',
      )
      .first()
      .click();

    await page.waitForLoadState('domcontentloaded');
  }
}

test.describe('SSO cross-app login', () => {
  test.skip(!ssoUser || !ssoPassword, 'KOSMOS_SSO_USER/KOSMOS_SSO_PASSWORD must be set');

  test('authentik login works and session grants access to app landing pages', async ({ page }) => {
    test.setTimeout(90_000);

    await loginToAuthentik(page, ssoUser, ssoPassword);
    await expect(page.url()).not.toContain('/default-authentication-flow/');

    await gotoWithRetry(page, 'https://kosmos.local/login');
    await page
      .locator('a[href*="/apps/sociallogin/custom_oidc/authentik"], a:has-text("Kosmos SSO"), a:has-text("authentik")')
      .first()
      .click();
    await expect(page).toHaveURL(/kosmos\.local/);
    await expect(page).not.toHaveURL(/\/login/);
    await expect(page.locator('body')).toContainText(/dashboard|files|nextcloud/i);

    await gotoWithRetry(page, 'https://forgejo.kosmos.local/user/login');
    await page
      .locator('a[href*="/user/oauth2/authentik"], a:has-text("authentik"), a:has-text("Sign in with")')
      .first()
      .click();
    await expect(page).toHaveURL(/forgejo\.kosmos\.local/);
    await expect(page).not.toHaveURL(/\/user\/login/);
    await expect(page).not.toHaveURL(/\/user\/sign_up/);
    await expect(page.locator('body')).not.toContainText(/sign in to forgejo/i);
    await expect(page.locator('body')).not.toContainText(/finalize.*account|complete.*account/i);

    await gotoWithRetry(page, 'https://authentik.kosmos.local/if/user/#/');
    await loginToAuthentik(page, ssoUser, ssoPassword);
    await expect(page.url()).toContain('/if/user/#/');
    await expect(page.url()).not.toContain('/default-authentication-flow/');

    await gotoWithRetry(page, 'https://minio.kosmos.local');
    await expect(page).toHaveURL(/minio\.kosmos\.local/);
    await expect(page.locator('body')).not.toContainText(/sign in to minio/i);
  });
});
