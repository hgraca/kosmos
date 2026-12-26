// A visitor signs up for the testing phase list from the landing page.
//
// The form posts to the portal, the address lands in the talos-cloud-core database
// with its creation date, and the Talos Cloud-styled confirmation reaches the inbox
// smtp4dev exposes. The spec reads the message a person would read.
const { test, expect } = require('@playwright/test');
const { messagesTo } = require('../helpers/smtp4dev');

const SMTP4DEV = 'https://smtp4dev.talos-cloud.local';
const LOCAL = (process.env.TALOS_CLOUD_ENV || 'local') === 'local';

test('a visitor joins the tester list and receives the Talos Cloud confirmation', async ({ page, request }) => {
  test.skip(!LOCAL, 'smtp4dev is deployed in local only');

  const email = `tester.${Date.now().toString(36)}@example.com`;
  const since = new Date();

  await page.goto('https://talos-cloud.local/');

  const section = page.locator('#tester');
  await expect(section).toBeVisible();
  await expect(page.getByRole('heading', { name: /sign up as a tester to use talos cloud for free while testing/i })).toBeVisible();

  await page.fill('#tester-email', email);
  await page.check('#tester-consent');
  await page.getByRole('button', { name: 'Sign up as a tester' }).click();

  await expect(page).toHaveURL(/\/\?tester=joined#tester$/);
  await expect(page.locator('[data-tester-success]')).toBeVisible();
  await expect(page.locator('[data-tester-success]')).toContainText(/we will notify you when the testing phase starts/i);

  // The portal mails before it answers, so the message is already waiting; poll
  // briefly anyway in case the dev inbox is still indexing it.
  await expect
    .poll(
      async () => {
        const messages = (await messagesTo(request, email)).filter(
          (message) => new Date(message.ReceivedDate || message.receivedDate).getTime() >= since.getTime(),
        );
        return messages.length;
      },
      { timeout: 30_000 },
    )
    .toBeGreaterThan(0);

  const [message] = await messagesTo(request, email);
  const id = message.Id || message.id;
  // smtp4dev's source endpoint returns the rendered body; the HTML part is the
  // one a person sees, and it carries the Talos Cloud palette inline.
  const source = await request.get(`${SMTP4DEV}/api/messages/${encodeURIComponent(id)}/source`);
  expect(source.ok()).toBeTruthy();
  const body = await source.text();

  expect(message.Subject || message.subject).toMatch(/tester list/i);
  expect(body).toContain('We will notify you when the testing phase starts.');
  expect(body).toContain('Talos Cloud');
  expect(body).toContain('background:#fbfcfd');
  expect(body).toContain('background:#215da5');
});
