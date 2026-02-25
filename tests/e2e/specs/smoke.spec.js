const { test, expect } = require('@playwright/test');

test('Nextcloud login entrypoint redirects to Authentik', async ({ page, baseURL }) => {
  const response = await page.goto(`${baseURL}/login`, { waitUntil: 'domcontentloaded' });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);
  await expect(page).toHaveURL(/authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//);
  await expect(page.locator('body')).toContainText(/authentik|sign in/i);
});

test('Authentik landing page is reachable', async ({ page }) => {
  const response = await page.goto('https://authentik.kosmos.local', { waitUntil: 'domcontentloaded' });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);
  await expect(page.locator('body')).toContainText(/authentik|sign in/i);
});

test('Forgejo sign-in page is reachable', async ({ page }) => {
  const response = await page.goto('https://forgejo.kosmos.local/user/login', {
    waitUntil: 'domcontentloaded',
  });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);
  await expect(page.locator('body')).toContainText(/sign in|forgejo/i);
});

test('MinIO login API advertises redirect-based auth strategy', async ({ request }) => {
  const response = await request.get('https://minio.kosmos.local/api/v1/login', {
    failOnStatusCode: false,
  });
  expect(response.status()).toBe(200);
  const payload = await response.json();
  expect(['redirect', 'redirect-service-account']).toContain(payload.loginStrategy);
});
