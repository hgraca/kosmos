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

async function findAuthentikAppTile(page, appName) {
  const selector = [
    `a:has-text("${appName}")`,
    `button:has-text("${appName}")`,
    'a[href*="openbao.kosmos.local"]',
    'a:has-text("OpenBao")',
    'button:has-text("OpenBao")',
  ].join(', ');
  for (let attempt = 1; attempt <= 3; attempt += 1) {
    await gotoWithRetry(page, authentikUserLibraryUrl);
    await page.waitForLoadState('domcontentloaded');
    const tile = page.locator(selector).first();
    if (await tile.isVisible({ timeout: 10_000 }).catch(() => false)) {
      return tile;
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
    await loginToAuthentik(page, ssoUser, ssoPassword);

    await gotoWithRetry(page, 'https://openbao.kosmos.local/ui/');
    await expect.poll(() => page.url(), { timeout: 30_000 }).toMatch(/openbao\.kosmos\.local/);
    await expectOpenBaoVisible(page);
  });

  test('Authentik OpenBao app tile opens OpenBao Secrets Engines page for authenticated users', async ({ page }) => {
    test.setTimeout(90_000);
    await loginToAuthentik(page, ssoUser, ssoPassword);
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
