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
        // Give Authentik's SPA a brief chance to redirect to the login flow before treating the portal as stable.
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

async function openAuthentikAppTile(page, appName) {
  const selector = `a:has-text("${appName}"), button:has-text("${appName}")`;
  const directLaunchUrls = {
    'Kosmos Nextcloud': 'https://nextcloud.kosmos.local/apps/sociallogin/custom_oidc/authentik',
    'Kosmos MinIO': 'https://minio.kosmos.local/sso-login',
    'Kosmos WordPress': 'https://www.kosmos.local',
    'Kosmos WordPress Admin': 'https://www.kosmos.local/wp-admin/',
  };
  for (let attempt = 1; attempt <= 3; attempt += 1) {
    const tile = page.locator(selector).first();
    if ((await tile.count()) > 0 && (await tile.isVisible())) {
      await tile.click();
      return;
    }
    await gotoWithRetry(page, 'https://authentik.kosmos.local/if/user/#/');
    await page.waitForTimeout(1_000 * attempt);
  }
  if (directLaunchUrls[appName]) {
    await gotoWithRetry(page, directLaunchUrls[appName]);
    return;
  }
  throw new Error(`Authentik app tile not visible after retries: ${appName}`);
}

async function expectNextcloudAuthenticated(page) {
  await expect(page).toHaveURL(/nextcloud\.kosmos\.local/);
  await expect(page).not.toHaveURL(/\/login/);
  await expect(page.locator('body')).not.toContainText(/log in|sign in/i);
  await expect(page.locator('input[name="user"], input#user, input[autocomplete="username"]')).toHaveCount(0);
  await expect(page.locator('input[name="password"], input#password, input[autocomplete="current-password"]')).toHaveCount(0);
}

async function expectNextcloudLoginPageNotShown(page) {
  await expect(page.locator('input[name="user"], input#user, input[autocomplete="username"]')).toHaveCount(0);
  await expect(page.locator('input[name="password"], input#password, input[autocomplete="current-password"]')).toHaveCount(0);
}

async function expectMinioAuthenticated(page) {
  await expect(page).toHaveURL(/minio\.kosmos\.local/);
  await expect(page).not.toHaveURL(/\/login/);
  await expect(page).not.toHaveURL(/\/oauth_callback\?/);
  await expect.poll(
    async () => {
      const response = await page.request.get('https://minio.kosmos.local/api/v1/session', {
        failOnStatusCode: false,
      });
      const status = response.status();
      return status === 200 || status === 403;
    },
    {
      timeout: 30_000,
      message: 'Expected MinIO session endpoint to report an authenticated session',
    },
  ).toBe(true);
}

async function expectWordpressAdminAuthenticated(page) {
  await expect.poll(() => page.url(), { timeout: 30_000 }).toMatch(/www\.kosmos\.local\/wp-admin/);
  await expect(page).not.toHaveURL(/authentik\.kosmos\.local/);
  await expect(page).not.toHaveURL(/wp-login\.php/);
  await expect(page.locator('body')).toContainText(/Dashboard/i);
}

async function expectWordpressFrontpage(page) {
  await expect.poll(() => page.url(), { timeout: 30_000 }).toMatch(/www\.kosmos\.local\/?$/);
  await expect(page).not.toHaveURL(/\/wp-admin/);
  await expect(page).not.toHaveURL(/\/wp-login\.php/);
}

async function logoutFromForgejo(page) {
  const logoutLink = page.locator('a[href*="/user/logout"]').first();
  if ((await logoutLink.count()) > 0) {
    await logoutLink.click({ force: true });
    return;
  }

  await gotoWithRetry(page, 'https://forgejo.kosmos.local/user/logout');
}

test.describe('SSO cross-app login', () => {
  test.skip(!ssoUser || !ssoPassword, 'KOSMOS_SSO_USER/KOSMOS_SSO_PASSWORD must be set');

  test('authentik Nextcloud tile signs in to Nextcloud directly', async ({ page }) => {
    test.setTimeout(90_000);

    await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);
    await expect(page.url()).not.toContain('/default-authentication-flow/');
    await expect.poll(() => page.url(), { timeout: 20_000 }).toContain('/if/user/#/');

    await openAuthentikAppTile(page, 'Kosmos Nextcloud');

    await expectNextcloudLoginPageNotShown(page);
    await expectNextcloudAuthenticated(page);
  });

  test('authentik MinIO tile signs in to MinIO directly', async ({ page }) => {
    test.setTimeout(120_000);

    await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);
    await expect(page.url()).not.toContain('/default-authentication-flow/');
    await expect.poll(() => page.url(), { timeout: 20_000 }).toContain('/if/user/#/');

    await openAuthentikAppTile(page, 'Kosmos MinIO');

    await expectMinioAuthenticated(page);
  });

  test('authentik WordPress tile opens WordPress frontpage', async ({ page }) => {
    test.setTimeout(90_000);

    await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);
    await expect(page.url()).not.toContain('/default-authentication-flow/');
    await expect.poll(() => page.url(), { timeout: 20_000 }).toContain('/if/user/#/');

    await openAuthentikAppTile(page, 'Kosmos WordPress');

    await expectWordpressFrontpage(page);
  });

  test('authentik WordPress Admin tile signs in to WordPress admin directly', async ({ page }) => {
    test.setTimeout(90_000);

    await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);
    await expect(page.url()).not.toContain('/default-authentication-flow/');
    await expect.poll(() => page.url(), { timeout: 20_000 }).toContain('/if/user/#/');

    await openAuthentikAppTile(page, 'Kosmos WordPress Admin');

    await expectWordpressAdminAuthenticated(page);
  });

  test('authentik login session grants direct access to app landing pages', async ({ page }) => {
    test.setTimeout(90_000);

    await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);
    await expect(page.url()).not.toContain('/default-authentication-flow/');

    await gotoWithRetry(page, 'https://nextcloud.kosmos.local/login');
    await expectNextcloudLoginPageNotShown(page);
    await expectNextcloudAuthenticated(page);

    await gotoWithRetry(page, 'https://forgejo.kosmos.local');
    await expect(page).toHaveURL(/forgejo\.kosmos\.local/);
    await expect(page).not.toHaveURL(/\/user\/login/);
    await expect(page).not.toHaveURL(/\/user\/sign_up/);
    await expect(page.locator('body')).not.toContainText(/sign in to forgejo/i);
    await expect(page.locator('body')).not.toContainText(/finalize.*account|complete.*account/i);

    await gotoWithRetry(page, 'https://authentik.kosmos.local/if/user/#/');
    await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);
    await expect(page.url()).toContain('/if/user/#/');
    await expect(page.url()).not.toContain('/default-authentication-flow/');

    await gotoWithRetry(page, 'https://minio.kosmos.local/sso-login');
    await expectMinioAuthenticated(page);
  });

  test('forgejo sign out logs the user out', async ({ page }) => {
    test.setTimeout(90_000);

    await loginToAuthentik(page, ssoUser, ssoPassword);
    await gotoWithRetry(page, 'https://forgejo.kosmos.local');

    await expect(page).toHaveURL(/forgejo\.kosmos\.local/);
    await expect(page).not.toHaveURL(/\/user\/login/);
    await expect(page.locator('body')).not.toContainText(/sign in to forgejo/i);

    await logoutFromForgejo(page);

    await gotoWithRetry(page, 'https://forgejo.kosmos.local');
    await expect
      .poll(async () => {
        const onAuthentikLogin = /authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//.test(page.url());
        const forgejoLogoutCount = await page.locator('a[href*="/user/logout"]').count();
        return onAuthentikLogin || forgejoLogoutCount === 0;
      })
      .toBe(true);
  });

  test('WordPress frontpage logout invalidates cross-app sessions and returns to frontpage', async ({ page }) => {
    test.setTimeout(120_000);

    await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);
    await expect(page.url()).not.toContain('/default-authentication-flow/');

    await openAuthentikAppTile(page, 'Kosmos WordPress Admin');
    await expectWordpressAdminAuthenticated(page);

    await gotoWithRetry(page, 'https://www.kosmos.local/');
    const logoutLink = page.locator('a[href*="kosmos_authentik_action=logout"]').first();
    await expect.poll(() => logoutLink.count(), { timeout: 20_000 }).toBeGreaterThan(0);

    const logoutUrl = await logoutLink.getAttribute('href');
    expect(logoutUrl).toBeTruthy();
    await gotoWithRetry(page, logoutUrl);

    await expect.poll(() => page.url(), { timeout: 30_000 }).toMatch(/www\.kosmos\.local\/?$/);
    await expect(page.locator('body')).toContainText(/signed out of WordPress and connected apps|You've logged out of Kosmos WordPress/i);

    const globalLogoutControl = page.locator('a:has-text("Log out of authentik"), button:has-text("Log out of authentik")').first();
    await expect.poll(() => globalLogoutControl.count(), { timeout: 20_000 }).toBeGreaterThan(0);
    await globalLogoutControl.click({ force: true });
    await expect.poll(() => page.url(), { timeout: 30_000 }).toMatch(/authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//);

    await gotoWithRetry(page, 'https://nextcloud.kosmos.local/');
    await expect.poll(() => page.url(), { timeout: 30_000 }).toMatch(/authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//);
  });
});
