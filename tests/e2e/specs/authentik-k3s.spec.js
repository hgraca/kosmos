const { test, expect } = require('@playwright/test');

const ssoUser = process.env.KOSMOS_SSO_USER;
const ssoPassword = process.env.KOSMOS_SSO_PASSWORD;

async function gotoWithRetry(page, url) {
  let lastError;
  for (let attempt = 1; attempt <= 5; attempt += 1) {
    try {
      await page.goto(url, { waitUntil: 'domcontentloaded' });
      return;
    } catch (error) {
      lastError = error;
      if (!/ERR_ABORTED|ERR_NETWORK_CHANGED/i.test(String(error)) || attempt === 5) {
        throw error;
      }
      await page.waitForTimeout(500 * attempt);
    }
  }
  throw lastError;
}

async function loginToAuthentik(page, username, password) {
  await gotoWithRetry(page, 'https://authentik.kosmos.local/if/user/#/');

  const usernameInput = page.locator(
    'input[name="uid_field"]:visible, input[name="username"]:visible, input[type="email"]:visible, input[autocomplete="username"]:visible',
  );
  const passwordInput = page.locator(
    'input[name="password"]:visible, input[type="password"]:visible, input[autocomplete="current-password"]:visible',
  );
  const submitButton = page.locator(
    'button[type="submit"]:visible, button:has-text("Continue"):visible, button:has-text("Sign in"):visible, button:has-text("Log in"):visible, button:has-text("Login"):visible, input[type="submit"]:visible',
  );

  for (let i = 0; i < 20; i += 1) {
    await page.waitForLoadState('domcontentloaded');
    await page.waitForTimeout(400);

    try {
      const onAuthFlow = page.url().includes('/default-authentication-flow/');
      const onPortal = page.url().includes('/if/user/#/');

      if (onPortal && !(await usernameInput.first().isVisible()) && !(await passwordInput.first().isVisible())) {
        await page.waitForTimeout(500);
        if (page.url().includes('/if/user/#/')) {
          return;
        }
        continue;
      }

      if (!onAuthFlow && !onPortal) {
        return;
      }

      if (await usernameInput.first().isVisible()) {
        try {
          await usernameInput.first().fill(username, { timeout: 5_000 });
        } catch (error) {
          if (/detached|navigation|Execution context was destroyed|timeout/i.test(String(error))) {
            continue;
          }
          throw error;
        }
      }

      if (await passwordInput.first().isVisible()) {
        try {
          await passwordInput.first().fill(password, { timeout: 5_000 });
        } catch (error) {
          if (/detached|navigation|Execution context was destroyed|timeout/i.test(String(error))) {
            continue;
          }
          throw error;
        }
      }

      if ((await passwordInput.count()) > 0 && (await submitButton.count()) === 0) {
        await passwordInput.first().press('Enter');
        continue;
      }

      if (await submitButton.first().isVisible()) {
        try {
          await submitButton.first().click({ force: true, timeout: 5_000 });
        } catch (error) {
          if (!/detached|navigation|Execution context was destroyed|timeout/i.test(String(error)) && !page.url().includes('/if/user/#/')) {
            throw error;
          }
        }
      }
    } catch (error) {
      if (String(error).includes('Execution context was destroyed')) {
        continue;
      }
      throw error;
    }
  }

  if (page.url().includes('/default-authentication-flow/')) {
    throw new Error(`Authentik login did not complete; still on login flow: ${page.url()}`);
  }
}

async function loginToAuthentikWithRetries(page, username, password) {
  let lastError;
  for (let attempt = 1; attempt <= 3; attempt += 1) {
    try {
      await loginToAuthentik(page, username, password);
      return;
    } catch (error) {
      lastError = error;
      if (page.isClosed()) {
        throw lastError;
      }
      try {
        await page.waitForTimeout(1_000 * attempt);
      } catch {
        throw lastError;
      }
    }
  }
  throw lastError;
}

test.describe('Authentik k3s migration gate', () => {
  test.skip(!ssoUser || !ssoPassword, 'KOSMOS_SSO_USER/KOSMOS_SSO_PASSWORD must be set');

  test('authentik user library is reachable and required app tiles exist', async ({ page }) => {
    await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);
    await expect(page.url()).not.toContain('/default-authentication-flow/');
    await expect.poll(() => page.url(), { timeout: 20_000 }).toContain('/if/user/#/');

    await expect(page.locator('a:has-text("Kosmos Nextcloud"), button:has-text("Kosmos Nextcloud")').first()).toBeVisible();
    await expect(page.locator('a:has-text("Kosmos MinIO"), button:has-text("Kosmos MinIO")').first()).toBeVisible();
    await expect(page.locator('a:has-text("Kosmos OpenBao"), button:has-text("Kosmos OpenBao")').first()).toBeVisible();
    await expect(page.locator('a:has-text("Kosmos WordPress Admin"), button:has-text("Kosmos WordPress Admin")').first()).toBeVisible();
  });

  test('authentik OpenBao OIDC discovery endpoint is reachable', async ({ request }) => {
    const response = await request.get('https://authentik.kosmos.local/application/o/kosmos-openbao/.well-known/openid-configuration', {
      failOnStatusCode: false,
    });
    expect(response.status()).toBe(200);
    const payload = await response.json();
    expect(payload.authorization_endpoint).toContain('authentik.kosmos.local/application/o/authorize/');
  });
});
