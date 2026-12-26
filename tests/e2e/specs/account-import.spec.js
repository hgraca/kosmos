// Persona: Member — the account page offers the cloud import card.
//
// Import providers are configured per instance from the same OAuth clients the
// social sign-up uses. On an instance without them the card still explains the
// feature and says none is configured; the status route answers the signed-in
// member and refuses an anonymous caller.
const { test, expect } = require('@playwright/test');
const { credentials, signInAtPortal } = require('../helpers/auth');

test('the account page shows the cloud import card and its status route is member-scoped', async ({
  page,
  request,
}) => {
  const anonymous = await request.get('https://talos-cloud.local/account/import', {
    headers: { accept: 'application/json' },
  });
  expect(anonymous.status()).toBe(401);

  const member = credentials('user');
  await signInAtPortal(page, member);
  await page.goto('https://talos-cloud.local/account');

  const card = page.locator('[data-import-card]');
  await expect(card).toBeVisible();
  await expect(card).toContainText('Bring your data from Google or Microsoft');
  await expect(card).toContainText('Google Drive/');
  await expect(card).toContainText('OneDrive/');

  const status = await page.request.get('https://talos-cloud.local/account/import', {
    headers: { accept: 'application/json' },
  });
  expect(status.status()).toBe(200);
  const body = await status.json();
  expect(Array.isArray(body.providers)).toBe(true);
  if (body.providers.length === 0) {
    await expect(card.locator('[data-import-note]')).toContainText(
      'No import provider is configured',
    );
  } else {
    for (const provider of body.providers) {
      await expect(card.locator(`[data-import-start="${provider.alias}"]`)).toBeVisible();
    }
  }
});
