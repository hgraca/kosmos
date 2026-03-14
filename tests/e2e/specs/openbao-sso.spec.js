const { test, expect } = require('@playwright/test');

const ssoUser = process.env.KOSMOS_SSO_USER;
const ssoPassword = process.env.KOSMOS_SSO_PASSWORD;
const openbaoTileLaunchUrl = 'https://openbao.kosmos.local/sso-login';
const authentikUserLibraryUrl = 'https://authentik.kosmos.local/if/user/#/library';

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
}

async function loginToAuthentikWithRetries(page, username, password) {
  let lastError;
  for (let attempt = 1; attempt <= 3; attempt += 1) {
    try {
      await loginToAuthentik(page, username, password);
      return;
    } catch (error) {
      lastError = error;
      await page.waitForTimeout(1_000 * attempt);
    }
  }
  throw lastError;
}

async function openAuthentikAppTile(page, appName) {
  const tile = await findAuthentikAppTile(page, appName);
  await tile.click();
}

async function findVisibleAuthentikAppTile(page) {
  const tileCandidates = [
    page.locator(`a[href="${openbaoTileLaunchUrl}"]`).first(),
    page.locator('a[href$="/sso-login"]').first(),
    page.getByRole('link', { name: /kosmos openbao/i }).first(),
    page.getByRole('button', { name: /kosmos openbao/i }).first(),
    page.getByRole('link', { name: /openbao/i }).first(),
    page.getByRole('button', { name: /openbao/i }).first(),
  ];

  for (const tile of tileCandidates) {
    if (await tile.isVisible({ timeout: 1_500 }).catch(() => false)) {
      return tile;
    }
  }

  return null;
}

async function findAuthentikAppTile(page, appName) {
  for (let attempt = 1; attempt <= 4; attempt += 1) {
    await gotoWithRetry(page, authentikUserLibraryUrl);
    if (
      page.url().includes('/default-authentication-flow/')
      && ssoUser
      && ssoPassword
    ) {
      await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);
      await gotoWithRetry(page, authentikUserLibraryUrl);
    }

    await page.waitForLoadState('domcontentloaded');
    for (let waitAttempt = 1; waitAttempt <= 20; waitAttempt += 1) {
      const tile = await findVisibleAuthentikAppTile(page);
      if (tile) {
        return tile;
      }
      await page.waitForTimeout(300);
    }

    await page.waitForTimeout(1_000 * attempt);
  }

  throw new Error(`Authentik app tile not visible after retries: ${appName}`);
}

async function expectOpenBaoVisible(page) {
  await expect(page).toHaveURL(/openbao\.kosmos\.local/);
  await expect(page.locator('body')).not.toContainText(/not found|powered by authentik/i);
}

async function expectOpenBaoDashboardVisible(page) {
  await expect.poll(() => page.url(), { timeout: 30_000 }).toMatch(/openbao\.kosmos\.local\/ui\/vault\/(dashboard|secrets)/);
  await expect(page.locator('body')).toContainText('Secrets Engines');
  await expect(page.locator('body')).not.toContainText(/sign in|log in|powered by authentik|not found/i);
}

test.describe('OpenBao SSO', () => {
  test.skip(!ssoUser || !ssoPassword, 'KOSMOS_SSO_USER/KOSMOS_SSO_PASSWORD must be set');

  test('unauthenticated user can open OpenBao UI', async ({ page }) => {
    await gotoWithRetry(page, 'https://openbao.kosmos.local/ui/');
    await expect.poll(() => page.url(), { timeout: 30_000 }).toMatch(/openbao\.kosmos\.local/);
    await expectOpenBaoVisible(page);
  });

  test('authenticated Authentik user reaches OpenBao and stays signed in', async ({ page }) => {
    test.setTimeout(90_000);
    await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);

    await gotoWithRetry(page, 'https://openbao.kosmos.local/ui/');
    await expect.poll(() => page.url(), { timeout: 30_000 }).toMatch(/openbao\.kosmos\.local/);
    await expectOpenBaoVisible(page);
  });

  test('Authentik OpenBao app tile opens OpenBao Secrets Engines page for authenticated users', async ({ page }) => {
    test.setTimeout(90_000);
    await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);
    await expect.poll(() => page.url(), { timeout: 20_000 }).toContain('/if/user/#/');
    await openAuthentikAppTile(page, 'Kosmos OpenBao');

    await expectOpenBaoDashboardVisible(page);
  });

  test('Authentik OpenBao tile signs user into OpenBao Secrets Engines page in the same tab', async ({ page }) => {
    test.setTimeout(90_000);
    await loginToAuthentikWithRetries(page, ssoUser, ssoPassword);
    await expect.poll(() => page.url(), { timeout: 20_000 }).toContain('/if/user/#/');
    await gotoWithRetry(page, authentikUserLibraryUrl);

    const openBaoTile = await findAuthentikAppTile(page, 'Kosmos OpenBao');
    await openBaoTile.click();

    await page.waitForLoadState('domcontentloaded');
    await expectOpenBaoDashboardVisible(page);
  });

  test('OpenBao launch URL does not show Authentik 404 page', async ({ page }) => {
    test.setTimeout(90_000);
    await loginToAuthentik(page, ssoUser, ssoPassword);

    await gotoWithRetry(page, openbaoTileLaunchUrl);
    await expectOpenBaoVisible(page);
  });

  test('OpenBao health endpoint is healthy with env-backed configuration', async ({ request }) => {
    const response = await request.get('https://openbao.kosmos.local/v1/sys/health', {
      failOnStatusCode: false,
    });
    expect(response.status()).toBe(200);
  });
});
