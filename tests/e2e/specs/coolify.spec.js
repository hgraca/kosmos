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
  await gotoWithRetry(
    page,
    'https://authentik.kosmos.local/if/flow/default-authentication-flow/?next=%2Fif%2Fuser%2F%23%2F',
  );

  const usernameInput = page.locator(
    'input[name="uid_field"]:visible, input[name="username"]:visible, input[type="email"]:visible, input[autocomplete="username"]:visible',
  );
  const passwordInput = page.locator(
    'input[name="password"]:visible, input[type="password"]:visible, input[autocomplete="current-password"]:visible',
  );
  const submitButton = page.locator(
    'button[type="submit"]:visible, button:has-text("Continue"):visible, button:has-text("Sign in"):visible, button:has-text("Log in"):visible, button:has-text("Login"):visible, input[type="submit"]:visible',
  );

  for (let i = 0; i < 30; i += 1) {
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
        await gotoWithRetry(
          page,
          'https://authentik.kosmos.local/if/flow/default-authentication-flow/?next=%2Fif%2Fuser%2F%23%2F',
        );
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

  await expect.poll(() => page.url(), { timeout: 20_000 }).toContain('/if/user/#/');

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

async function openAuthentikAppTile(page, appName) {
  const appLaunchUrls = {
    'Kosmos Coolify': 'https://coolify.kosmos.local/',
  };

  for (let attempt = 1; attempt <= 3; attempt += 1) {
    await gotoWithRetry(page, 'https://authentik.kosmos.local/if/user/#/library');
    if (
      page.url().includes('/default-authentication-flow/')
      && ssoUser
      && ssoPassword
    ) {
      await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);
      await gotoWithRetry(page, 'https://authentik.kosmos.local/if/user/#/library');
    }

    const exactTile = appLaunchUrls[appName]
      ? page.locator(`a[href="${appLaunchUrls[appName]}"]`).first()
      : null;
    if (exactTile && (await exactTile.isVisible({ timeout: 5_000 }).catch(() => false))) {
      await exactTile.click();
      return;
    }

    const tile = page
      .locator('a[href*="coolify.kosmos.local"], a[href]:not([href*=".well-known"])')
      .filter({ hasText: appName })
      .first();
    if (await tile.isVisible({ timeout: 10_000 }).catch(() => false)) {
      await tile.click();
      return;
    }
    await page.waitForTimeout(1_000 * attempt);
  }

  if (appLaunchUrls[appName]) {
    await gotoWithRetry(page, appLaunchUrls[appName]);
    return;
  }

  throw new Error(`Authentik app tile not visible after retries: ${appName}`);
}

test.describe('Coolify SSO', () => {
  test.skip(!ssoUser || !ssoPassword, 'KOSMOS_SSO_USER/KOSMOS_SSO_PASSWORD must be set');

  test('unauthenticated user is redirected to Authentik when opening Coolify UI', async ({ page }) => {
    await gotoWithRetry(page, 'https://coolify.kosmos.local');
    await expect.poll(() => page.url(), { timeout: 30_000 }).toMatch(/authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//);
  });

  test('authenticated Authentik user reaches Coolify and stays signed in', async ({ page }) => {
    test.setTimeout(90_000);
    await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);

    await gotoWithRetry(page, 'https://coolify.kosmos.local');
    await expect.poll(() => page.url(), { timeout: 30_000 }).toMatch(/coolify\.kosmos\.local/);
    await expect(page).not.toHaveURL(/\/(login|register)/);
    await expect(page.locator('body')).not.toContainText(/sign in|register/i);
  });

  test('Authentik Coolify app tile opens Coolify for authenticated users', async ({ page }) => {
    test.setTimeout(90_000);
    await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);
    await expect.poll(() => page.url(), { timeout: 20_000 }).toContain('/if/user/#/');
    await openAuthentikAppTile(page, 'Kosmos Coolify');

    await expect(page).toHaveURL(/coolify\.kosmos\.local/);
    await expect(page).not.toHaveURL(/\/(login|register)/);
    await expect(page.locator('body')).not.toContainText(/sign in|register/i);
  });

  test('authentik Coolify tile signs user in to Coolify dashboard', async ({ page }) => {
    test.setTimeout(90_000);
    await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);

    await expect.poll(() => page.url(), { timeout: 20_000 }).toContain('/if/user/#/');
    await openAuthentikAppTile(page, 'Kosmos Coolify');

    await expect(page).toHaveURL(/coolify\.kosmos\.local/);
    await expect(page).not.toHaveURL(/authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//);
    await expect(page).not.toHaveURL(/\/(login|register)/);
    await expect(page.locator('body')).toContainText('Welcome to Coolify');
    await expect(page.locator('body')).not.toContainText(/sign in|log in|register/i);
  });

  test('logout from Coolify returns user to Authentik login', async ({ page }) => {
    test.setTimeout(120_000);
    await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);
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
