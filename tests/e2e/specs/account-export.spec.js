// Persona: Member — a regular account (`user1`) downloads their data.
//
// The archive is built by the seeder CronJob, so the wait can span a run. The
// spec seeds one object in the member's bucket and (in local) one message in
// their mailbox, then proves each slice carries the member's real data — not
// just the right folder names.
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { test, expect } = require('@playwright/test');
const { credentials, signInAtPortal, slugFor } = require('../helpers/auth');
const { signInToCloud } = require('../helpers/nextcloud');
const { deleteObject, putObject, s3Credentials } = require('../helpers/s3');
const { runSeedPass } = require('../helpers/seeder');
const { messagesTo, sendMail } = require('../helpers/smtp4dev');

const isLocal = (process.env.TALOS_CLOUD_ENV || 'local') === 'local';
const EXPORT_WAIT_MS = 150_000;

function filesUnder(dir) {
  if (!fs.existsSync(dir)) return [];
  const result = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) result.push(...filesUnder(full));
    else result.push(full);
  }
  return result;
}

// A previous attempt or run may have left a ready archive behind. Consume it so
// this attempt queues a fresh export carrying its own probe data.
async function discardReadyExport(page) {
  const deadline = Date.now() + EXPORT_WAIT_MS;
  while (Date.now() < deadline) {
    const state = await page.evaluate(async () => {
      const response = await fetch('/account/export', { headers: { accept: 'application/json' } });
      return response.ok ? await response.json() : { status: 'none' };
    });
    if (state.status === 'ready' && state.token) {
      await page.evaluate(async (token) => {
        const response = await fetch(
          `/account/export/download?token=${encodeURIComponent(token)}`,
        );
        await response.arrayBuffer();
      }, state.token);
      return;
    }
    if (state.status !== 'preparing') return;
    await page.waitForTimeout(2_000);
  }
}

test('a member downloads their data archive from the account page', async ({ page, request }) => {
  // Two waits: the queued request, and a seed pass that may wait its turn
  // behind a pass in flight.
  test.setTimeout(900_000);
  const member = credentials('user');
  const slug = slugFor(process.env.KEYCLOAK_USER_USERNAME || 'user1');
  const bucket = `user-${slug}`;
  const nonce = crypto.randomBytes(6).toString('hex');
  const objectKey = `talos-cloud-export-e2e-${nonce}.txt`;
  const objectBody = `talos-cloud export e2e object ${nonce}`;
  const marker = `talos-cloud-export-e2e-${nonce}`;
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'talos-cloud-export-e2e-'));
  const extracted = path.join(work, 'archive');
  const creds = s3Credentials(slug);

  try {
    const put = await putObject(request, bucket, objectKey, objectBody, creds);
    expect([200, 204]).toContain(put.status());

    if (isLocal) {
      sendMail({ to: member.username, subject: marker, body: `unique marker ${marker}` });
      const deadline = Date.now() + 30_000;
      let delivered = false;
      while (!delivered && Date.now() < deadline) {
        const messages = await messagesTo(request, member.username);
        delivered = messages.some((message) =>
          String(message.Subject || message.subject || '').includes(marker),
        );
        if (!delivered) await new Promise((resolve) => setTimeout(resolve, 500));
      }
      expect(delivered, `smtp4dev must receive the message for ${member.username}`).toBe(true);
    }

    await signInAtPortal(page, member);
    // A fresh member's first Nextcloud login initialises their drive skeleton,
    // including the calendar the export below asserts on.
    await signInToCloud(page, member);
    await page.goto('https://talos-cloud.local/account');
    const panel = page.locator('[data-account-panel]');
    await expect(panel).toBeVisible({ timeout: 15_000 });
    // Record an acceptance so the archive carries real terms proof, and in
    // local put the member on the tester list so testerSignups carries a row.
    const accepted = await page.evaluate(async () => {
      const response = await fetch('/account/terms', {
        method: 'POST',
        headers: { 'content-type': 'application/x-www-form-urlencoded' },
        body: new URLSearchParams({ terms: 'on' }).toString(),
      });
      return response.ok ? await response.json() : null;
    });
    expect(accepted && accepted.terms && accepted.terms.accepted).toBe(true);
    if (isLocal) {
      const signup = await request.post('https://talos-cloud.local/tester-signups', {
        headers: { origin: 'https://talos-cloud.local' },
        form: { email: String(member.username).toLowerCase(), consent: 'on' },
        maxRedirects: 0,
      });
      expect([200, 303]).toContain(signup.status());
    }
    await discardReadyExport(page);
    await page.reload();
    await expect(panel).toBeVisible({ timeout: 15_000 });
    await expect(page.getByRole('button', { name: 'Download your data' })).toBeVisible();
    const exportSection = panel.locator('[data-export-section]');
    await expect(exportSection).toBeVisible();
    expect(
      await panel.evaluate((element) => element.lastElementChild?.hasAttribute('data-export-section')),
    ).toBe(true);

    await page.getByRole('button', { name: 'Download your data' }).click();
    // The archive is built by a seed pass: wait for the request to be queued,
    // then run one now rather than waiting for the CronJob's next minute.
    await expect
      .poll(
        () =>
          page.evaluate(async () => {
            const response = await fetch('/account/export', {
              headers: { accept: 'application/json' },
            });
            return (await response.json()).status;
          }),
        { timeout: 15_000 },
      )
      .toBe('preparing');
    await runSeedPass();
    const downloadLink = page.getByRole('link', { name: 'Download archive' });
    await expect(downloadLink).toBeVisible({ timeout: EXPORT_WAIT_MS });
    await expect(downloadLink).toHaveAttribute('href', /\/account\/export\/download\?token=/);

    const [download] = await Promise.all([page.waitForEvent('download'), downloadLink.click()]);
    expect(download.suggestedFilename()).toBe(`${slug}.zip`);
    const archivePath = await download.path();
    const body = fs.readFileSync(archivePath);
    expect(body.subarray(0, 2).toString()).toBe('PK');

    const entries = execFileSync('unzip', ['-Z1', archivePath], { encoding: 'utf8' })
      .split('\n')
      .filter(Boolean);
    for (const entry of [
      'manifest.json',
      'account.json',
      'website.bundle',
      'nextcloud/',
      'mail/',
      'storage/',
    ]) {
      expect(
        entries.some((name) => name === entry || name.startsWith(entry)),
        `archive must contain ${entry}`,
      ).toBe(true);
    }
    expect(entries.some((name) => name.includes('mail_account'))).toBe(false);

    fs.mkdirSync(extracted, { recursive: true });
    execFileSync('unzip', ['-q', archivePath, '-d', extracted]);

    const manifest = JSON.parse(fs.readFileSync(path.join(extracted, 'manifest.json'), 'utf8'));
    expect(manifest.format).toBe(1);
    expect(manifest.account).toBe(member.username);
    expect(manifest.slug).toBe(slug);
    expect(manifest.createdAt).toBeGreaterThan(0);
    expect(manifest.contents).toEqual([
      'account.json',
      'website.bundle',
      'nextcloud',
      'mail',
      'storage',
    ]);

    const account = JSON.parse(fs.readFileSync(path.join(extracted, 'account.json'), 'utf8'));
    expect(Object.keys(account).sort()).toEqual([
      'createdTimestamp',
      'email',
      'enabled',
      'exportedAt',
      'firstName',
      'groups',
      'lastName',
      'requiredActions',
      'termsAcceptedAt',
      'termsVersion',
      'testerSignups',
      'username',
    ]);
    expect(account.username).toBe(member.username);
    expect(account.email).toBe(process.env.KEYCLOAK_USER_EMAIL || 'user1@example.com');
    expect(account.enabled).toBe(true);
    expect(account.groups).toContain('talos-cloud-users');
    expect(typeof account.termsVersion).toBe('string');
    expect(account.termsVersion.length).toBeGreaterThan(0);
    expect(account.termsAcceptedAt).toMatch(/^\d{4}-\d{2}-\d{2}T/);
    expect(Array.isArray(account.testerSignups)).toBe(true);
    if (isLocal) {
      const testerRow = account.testerSignups.find(
        (row) => row.email === String(member.username).toLowerCase(),
      );
      expect(testerRow, 'the export must carry the tester sign-up row').toBeTruthy();
      expect(testerRow.consent_version).toBeTruthy();
      expect(testerRow.consent_at).toBeTruthy();
    }
    expect(JSON.stringify(account).toLowerCase()).not.toMatch(/password|secret|totp/);

    const bundle = path.join(extracted, 'website.bundle');
    const site = path.join(work, 'site');
    execFileSync('git', ['clone', '--quiet', bundle, site]);
    const sitePackage = JSON.parse(fs.readFileSync(path.join(site, 'package.json'), 'utf8'));
    expect(sitePackage.name).toBe('talos-cloud-website');
    expect(fs.existsSync(path.join(site, 'src/content/pages/welcome.md'))).toBe(true);
    expect(fs.readFileSync(path.join(site, 'public/admin/config.yml'), 'utf8')).toContain(
      `repo: ${slug}/site`,
    );

    const nextcloudUser = JSON.parse(
      fs.readFileSync(path.join(extracted, 'nextcloud/user.json'), 'utf8'),
    );
    expect(nextcloudUser.uid).toBe(member.username);
    const nextcloudAccount = JSON.parse(
      fs.readFileSync(path.join(extracted, 'nextcloud/settings/account.json'), 'utf8'),
    );
    expect(nextcloudAccount.email.value).toBe(
      process.env.KEYCLOAK_USER_EMAIL || 'user1@example.com',
    );
    const calendars = JSON.parse(
      fs.readFileSync(path.join(extracted, 'nextcloud/dav/calendars/calendars.json'), 'utf8'),
    );
    expect(calendars.some((calendar) => calendar.uri === 'personal')).toBe(true);

    const mailIndex = JSON.parse(fs.readFileSync(path.join(extracted, 'mail/index.json'), 'utf8'));
    expect(mailIndex.accounts.some((account) => account.email === member.username)).toBe(true);
    if (isLocal) {
      const messages = filesUnder(path.join(extracted, 'mail', member.username));
      expect(
        messages.some((file) => fs.readFileSync(file, 'utf8').includes(marker)),
        `the mailbox export must include the message sent to ${member.username}`,
      ).toBe(true);
    }

    const stored = path.join(extracted, 'storage', bucket, objectKey);
    expect(fs.existsSync(stored), `the archive must contain ${bucket}/${objectKey}`).toBe(true);
    expect(fs.readFileSync(stored, 'utf8')).toBe(objectBody);
  } finally {
    await deleteObject(request, bucket, objectKey, creds).catch(() => {});
    fs.rmSync(work, { recursive: true, force: true });
  }
});
