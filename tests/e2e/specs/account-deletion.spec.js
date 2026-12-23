// Persona: Member — removing the account from the account page.
//
// The dialog gates confirmation on the exact phrase; the server refuses any
// other value, and after confirming the page reports the 24-hour schedule. The
// success path is intercepted so the fixture account is not actually deleted;
// the seeder's handling is covered by the deletion contract test.
const { test, expect } = require('@playwright/test');
const { credentials, signInAtPortal } = require('../helpers/auth');

test('the account page gates removal on the typed phrase and reports the 24-hour schedule', async ({
  page,
}) => {
  const member = credentials('user');
  await signInAtPortal(page, member);
  await page.goto('https://talos-cloud.local/account');

  const card = page.locator('[data-removal-card]');
  await expect(card).toBeVisible();
  await card.locator('[data-remove-account]').click();

  const dialog = page.locator('#remove-account-dialog');
  await expect(dialog).toBeVisible();
  await expect(dialog).toContainText('delete my account');

  const phrase = dialog.locator('[data-confirm-phrase]');
  const confirm = dialog.getByRole('button', { name: 'Remove my account' });
  await expect(confirm).toBeDisabled();
  await phrase.fill('delete my account');
  await expect(confirm).toBeEnabled();
  await phrase.fill('Delete my account');
  await expect(confirm).toBeDisabled();

  await dialog.getByRole('button', { name: 'Cancel' }).click();
  await expect(dialog).toBeHidden();

  // The portal refuses a wrong phrase and reports no pending removal yet.
  const refused = await page.request.post('https://talos-cloud.local/account/deletion', {
    headers: { origin: 'https://talos-cloud.local' },
    form: { confirm: 'delete it' },
  });
  expect(refused.status()).toBe(400);
  const status = await page.request.get('https://talos-cloud.local/account/deletion', {
    headers: { accept: 'application/json' },
  });
  expect(status.status()).toBe(200);
  expect((await status.json()).dueAt).toBeNull();

  const dueAt = Math.floor(Date.now() / 1000) + 24 * 60 * 60;
  await page.route('**/account/deletion', async (route) => {
    if (route.request().method() !== 'POST') {
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify({ dueAt, removable: true, reason: '' }),
      });
      return;
    }
    await route.fulfill({
      status: 202,
      contentType: 'application/json',
      body: JSON.stringify({ dueAt, created: true }),
    });
  });

  await card.locator('[data-remove-account]').click();
  await expect(dialog).toBeVisible();
  await phrase.fill('delete my account');
  await confirm.click();
  await expect(dialog).toBeHidden();
  await expect(page.locator('[data-removal-note]')).toContainText('after 24 hours');
  await expect(card.locator('[data-remove-account]')).toBeDisabled();

  // Reloading an already pending removal describes the remaining time rather
  // than claiming a fresh 24 hours.
  await page.reload();
  await expect(card).toBeVisible();
  await expect(page.locator('[data-removal-note]')).toContainText('will be removed on');
  await expect(page.locator('[data-removal-note]')).not.toContainText('after 24 hours');
  await expect(card.locator('[data-remove-account]')).toBeDisabled();
});

test('the platform administrator cannot schedule their own removal', async ({ page }) => {
  const admin = credentials('admin');
  await signInAtPortal(page, admin);
  await page.goto('https://talos-cloud.local/account');

  const card = page.locator('[data-removal-card]');
  await expect(card).toBeVisible();
  await expect(card.locator('[data-remove-account]')).toBeDisabled();
  await expect(card.locator('[data-removal-note]')).toContainText(
    'platform administrator account cannot be removed',
  );
});
