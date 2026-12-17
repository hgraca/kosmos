// Persona: Member — a regular account (`user1`) downloads their data.
//
// The archive is built by the seeder CronJob, so the wait can span a run.
const fs = require('node:fs');
const { execFileSync } = require('node:child_process');
const { test, expect } = require('@playwright/test');
const { credentials, signInAtPortal, slugFor } = require('../helpers/auth');

test('a member downloads their data archive from the account page', async ({ page }) => {
  test.setTimeout(180_000);
  const member = credentials('user');
  const slug = slugFor(process.env.KEYCLOAK_USER_USERNAME || 'user1');
  await signInAtPortal(page, member);

  await page.goto('https://kosmos.local/account');
  const panel = page.locator('[data-account-panel]');
  await expect(panel).toBeVisible({ timeout: 15_000 });
  await expect(page.getByRole('button', { name: 'Download your data' })).toBeVisible();
  const exportSection = panel.locator('[data-export-section]');
  await expect(exportSection).toBeVisible();
  expect(
    await panel.evaluate((element) => element.lastElementChild?.hasAttribute('data-export-section')),
  ).toBe(true);

  await page.getByRole('button', { name: 'Download your data' }).click();
  const downloadLink = page.getByRole('link', { name: 'Download archive' });
  await expect(downloadLink).toBeVisible({ timeout: 150_000 });
  await expect(downloadLink).toHaveAttribute('href', /\/account\/export\/download\?token=/);

  const [download] = await Promise.all([
    page.waitForEvent('download'),
    downloadLink.click(),
  ]);
  expect(download.suggestedFilename()).toBe(`${slug}.zip`);
  const path = await download.path();
  const body = fs.readFileSync(path);
  expect(body.subarray(0, 2).toString()).toBe('PK');

  const entries = execFileSync('unzip', ['-Z1', path], { encoding: 'utf8' })
    .split('\n')
    .filter(Boolean);
  for (const entry of ['manifest.json', 'account.json', 'website.bundle', 'nextcloud/', 'mail/', 'storage/']) {
    expect(entries.some((name) => name === entry || name.startsWith(entry)), `archive must contain ${entry}`).toBe(true);
  }
  expect(entries.some((name) => name.includes('mail_account'))).toBe(false);
  const account = JSON.parse(execFileSync('unzip', ['-p', path, 'account.json'], { encoding: 'utf8' }));
  expect(Object.keys(account).sort()).toEqual([
    'createdTimestamp',
    'email',
    'enabled',
    'exportedAt',
    'firstName',
    'groups',
    'lastName',
    'requiredActions',
    'username',
  ]);
  expect(JSON.stringify(account).toLowerCase()).not.toMatch(/password|secret|totp/);
});
