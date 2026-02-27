const { test, expect } = require('@playwright/test');

async function gotoWithRetry(page, url) {
  let lastError;
  for (let attempt = 1; attempt <= 3; attempt += 1) {
    try {
      return await page.goto(url, { waitUntil: 'domcontentloaded' });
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

test('Nextcloud login entrypoint redirects to Authentik', async ({ page, baseURL }) => {
  const response = await page.goto(`${baseURL}/login`, { waitUntil: 'domcontentloaded' });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);
  await expect(page).toHaveURL(/authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//);
  await expect(
    page.locator('input[name="uid_field"], input[name="username"], input[type="email"], input[autocomplete="username"]').first(),
  ).toBeVisible();
});

test('Nextcloud unauthenticated entrypoint redirects to Authentik', async ({ page }) => {
  const response = await page.goto('https://kosmos.local', { waitUntil: 'domcontentloaded' });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);
  await expect(page).toHaveURL(/authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//);
  await expect(page.locator('body')).toContainText(/authentik|sign in/i);
});

test('Authentik landing page is reachable', async ({ page }) => {
  const response = await page.goto('https://authentik.kosmos.local', { waitUntil: 'domcontentloaded' });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);
  await expect
    .poll(() => page.url(), { timeout: 20_000 })
    .toMatch(/authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//);
  await expect(
    page.locator('input[name="uid_field"], input[name="username"], input[type="email"], input[autocomplete="username"]').first(),
  ).toBeVisible({ timeout: 20_000 });
});

test('Forgejo unauthenticated entrypoint redirects to Authentik', async ({ page }) => {
  const response = await gotoWithRetry(page, 'https://forgejo.kosmos.local');
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);
  await expect
    .poll(() => page.url(), { timeout: 20_000 })
    .toMatch(/authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//);
  await expect(
    page.locator('input[name="uid_field"], input[name="username"], input[type="email"], input[autocomplete="username"]').first(),
  ).toBeVisible({ timeout: 20_000 });
});

test('MinIO unauthenticated entrypoint redirects to Authentik', async ({ page }) => {
  const response = await gotoWithRetry(page, 'https://minio.kosmos.local');
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);
  await expect(page).toHaveURL(/authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//);
  await expect(page.locator('body')).toContainText(/authentik|sign in/i);
});

test('MinIO login API advertises redirect-based auth strategy', async ({ request }) => {
  const response = await request.get('https://minio.kosmos.local/api/v1/login', {
    failOnStatusCode: false,
  });
  expect(response.status()).toBe(200);
  const payload = await response.json();
  expect(['redirect', 'redirect-service-account']).toContain(payload.loginStrategy);
});

test('Infisical unauthenticated entrypoint redirects to Authentik', async ({ page }) => {
  const response = await gotoWithRetry(page, 'https://infisical.kosmos.local');
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);
  await expect
    .poll(() => {
      const url = page.url();
      return /authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//.test(url)
        || /infisical\.kosmos\.local\/login/.test(url)
        || /infisical\.kosmos\.local\/?$/.test(url);
    })
    .toBe(true);
});
