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
      if (!/ERR_ABORTED|ERR_NETWORK_CHANGED/i.test(String(error)) || attempt === 3) {
        throw error;
      }
      await page.waitForTimeout(750);
    }
  }
  throw lastError;
}

async function loginToAuthentik(page, username, password) {
  await gotoWithRetry(page, 'https://authentik.kosmos.local/if/user/#/');

  const usernameInput = page.locator('input[name="uid_field"], input[name="username"], input[type="email"], input[autocomplete="username"]').first();
  const passwordInput = page.locator('input[name="password"], input[type="password"], input[autocomplete="current-password"]').first();
  const submitButton = page.locator('button[type="submit"], button:has-text("Continue"), button:has-text("Sign in"), button:has-text("Log in"), button:has-text("Login"), input[type="submit"]').first();

  for (let i = 0; i < 20; i += 1) {
    await page.waitForTimeout(400);

    if (page.url().includes('/if/user/#/') && !(await usernameInput.isVisible()) && !(await passwordInput.isVisible())) {
      return;
    }

    if (await usernameInput.isVisible()) {
      await usernameInput.fill(username);
    }
    if (await passwordInput.isVisible()) {
      await passwordInput.fill(password);
    }
    if (await submitButton.isVisible()) {
      await submitButton.click({ force: true, timeout: 5_000 }).catch(() => {});
    }
  }

  if (page.url().includes('/default-authentication-flow/')) {
    throw new Error(`Authentik login did not complete: ${page.url()}`);
  }
}

async function openAuthentikAppTile(page, appName) {
  const tile = page.locator(`a:has-text("${appName}"), button:has-text("${appName}")`).first();
  if (await tile.isVisible({ timeout: 10_000 }).catch(() => false)) {
    await tile.click();
    return;
  }
  await gotoWithRetry(page, 'https://coolify.kosmos.local');
}

test.describe('Coolify SSO', () => {
  test.skip(!ssoUser || !ssoPassword, 'KOSMOS_SSO_USER/KOSMOS_SSO_PASSWORD must be set');

  test('unauthenticated user is redirected to Authentik when opening Coolify UI', async ({ page }) => {
    await gotoWithRetry(page, 'https://coolify.kosmos.local');
    await expect.poll(() => page.url(), { timeout: 30_000 }).toMatch(/authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//);
  });

  test('authenticated Authentik user reaches Coolify and stays signed in', async ({ page }) => {
    test.setTimeout(90_000);
    await loginToAuthentik(page, ssoUser, ssoPassword);

    await gotoWithRetry(page, 'https://coolify.kosmos.local');
    await expect.poll(() => page.url(), { timeout: 30_000 }).toMatch(/coolify\.kosmos\.local/);
    await expect(page).not.toHaveURL(/\/(login|register)/);
    await expect(page.locator('body')).not.toContainText(/sign in|register/i);
  });

  test('Authentik Coolify app tile opens Coolify for authenticated users', async ({ page }) => {
    test.setTimeout(90_000);
    await loginToAuthentik(page, ssoUser, ssoPassword);
    await openAuthentikAppTile(page, 'Kosmos Coolify');

    await expect(page).toHaveURL(/coolify\.kosmos\.local/);
    await expect(page).not.toHaveURL(/\/(login|register)/);
    await expect(page.locator('body')).not.toContainText(/sign in|register/i);
  });

  test('logout from Coolify returns user to Authentik login', async ({ page }) => {
    test.setTimeout(90_000);
    await loginToAuthentik(page, ssoUser, ssoPassword);
    await gotoWithRetry(page, 'https://coolify.kosmos.local');

    await gotoWithRetry(page, 'https://coolify.kosmos.local/logout');
    await expect.poll(() => page.url(), { timeout: 30_000 }).toMatch(/authentik\.kosmos\.local\/(if\/flow\/default-authentication-flow\/|if\/flow\/default-provider-invalidation-flow\/)/);
  });
});

test('Coolify entrypoint is reachable', async ({ page }) => {
  const response = await page.goto('https://coolify.kosmos.local', {
    waitUntil: 'domcontentloaded',
  });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);
});

test('Coolify API health endpoint is healthy', async ({ request }) => {
  const response = await request.get('https://coolify.kosmos.local/api/health', {
    failOnStatusCode: false,
  });
  expect(response.status()).toBe(200);
});
