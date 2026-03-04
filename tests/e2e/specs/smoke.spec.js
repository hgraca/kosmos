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
  const response = await page.goto('https://nextcloud.kosmos.local', { waitUntil: 'domcontentloaded' });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);
  await expect(page).toHaveURL(/authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//);
  await expect(page.locator('body')).toContainText(/authentik|sign in/i);
});

test('WordPress public entrypoint is reachable without Authentik redirect', async ({ page }) => {
  const response = await page.goto('https://www.kosmos.local', { waitUntil: 'domcontentloaded' });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);
  await expect(page).toHaveURL(/www\.kosmos\.local/);
  await expect(page).not.toHaveURL(/authentik\.kosmos\.local/);
});

test('kosmos.local resolves to WordPress frontpage without Authentik redirect', async ({ page }) => {
  const response = await page.goto('https://kosmos.local', { waitUntil: 'domcontentloaded' });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);
  await expect(page).toHaveURL(/(www\.)?kosmos\.local/);
  await expect(page).not.toHaveURL(/authentik\.kosmos\.local/);
});

test('WordPress admin entrypoint redirects to Authentik', async ({ page }) => {
  const response = await page.goto('https://www.kosmos.local/wp-admin/', { waitUntil: 'domcontentloaded' });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(500);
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

test('OpenBao unauthenticated entrypoint is reachable', async ({ page }) => {
  const response = await gotoWithRetry(page, 'https://openbao.kosmos.local/ui/');
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);
  await expect
    .poll(() => {
      const url = page.url();
      return /openbao\.kosmos\.local/.test(url)
        || /authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//.test(url);
    })
    .toBe(true);
});
