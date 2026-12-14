// Nextcloud is one product with the rest of the platform.
//
// Signed out, the drive offers no password form: the identity provider is the
// only door. Signed in, it is drawn from the Kosmos tokens — the palette the
// platform's cookie carries — and a brand-new account lands on a usable drive
// rather than an empty one.
const { test, expect } = require('@playwright/test');
const { credentials, slugFor } = require('../helpers/auth');
const { listBucket, s3Credentials, putObject, deleteObject } = require('../helpers/s3');

const PROVIDER = /auth\.kosmos\.local\/realms\/kosmos\/protocol\/openid-connect\/auth/;

test('the drive signs a member in through the platform identity', async ({ page, context }) => {
  const member = credentials('user');

  // ── signed out: the front door is the provider, not a form ─────────────────
  await page.goto('https://cloud.kosmos.local/');
  await page.waitForLoadState('domcontentloaded');
  await expect(page).toHaveURL(PROVIDER, { timeout: 30_000 });

  await page.fill('#username', member.username);
  await page.fill('#password', member.password);
  await page.click('#kc-login');

  // ── the drive itself, on the platform's hostname ───────────────────────────
  await page.waitForURL(/^https:\/\/cloud\.kosmos\.local\//, { timeout: 60_000 });
  await expect(page.locator('body')).toContainText(/Files|All files/i, { timeout: 30_000 });

  // ── drawn from the tokens: the surface is the token sheet's, not theirs ────
  const resolved = await page.evaluate(() => {
    const root = document.documentElement;
    const style = getComputedStyle(root);
    return {
      variant: root.getAttribute('data-kosmos'),
      mode: root.getAttribute('data-mode'),
      surface: style.getPropertyValue('--color-main-background').trim(),
      tokenBackground: style.getPropertyValue('--background').trim(),
      font: style.getPropertyValue('--font-sans').trim(),
    };
  });
  expect(resolved.variant, 'the cookie reader must name a variant').toBeTruthy();
  expect(resolved.mode).toMatch(/^(light|dark)$/);
  expect(resolved.tokenBackground, 'the token sheet must be loaded').not.toBe('');
  expect(resolved.surface, 'Nextcloud must paint from the tokens').toBe(resolved.tokenBackground);
  expect(resolved.font, 'the platform type family must be applied').toContain('Inter');

  // ── a new account is ready to use: the drive carries its own folder set ───
  await page.goto('https://cloud.kosmos.local/apps/files/');
  await expect(page.locator('[data-cy-files-list]')).toBeVisible({ timeout: 30_000 });

  await context.clearCookies();
});

// The office suite is one product with the drive: a member who is already
// signed in creates a document and edits it without a second identity. What is
// asserted is the chain, not the editor's own UI — the editor frame has to come
// from the platform's office host, which is only reachable if the shared JWT and
// both addresses agree.
test('a document opens in the platform office', async ({ page, context }) => {
  // The waits below sum to under four minutes on a cold editor cache.
  test.setTimeout(420_000);
  const member = credentials('user');
  let createdDocument = null;
  let requestToken = null;

  // ── the run leaves nothing behind, whatever happened above ────────────────
  // The connector names a duplicate rather than overwriting, so a leftover would
  // become `e2e-office (n).docx` on every later run.
  const removeCreatedDocument = async () => {
    if (!createdDocument || !requestToken) {
      return;
    }
    // The open editor holds a lock on the document; leaving the page ends the
    // session, and the lock is released a moment later.
    await page.goto('https://cloud.kosmos.local/apps/files/').catch(() => {});
    const url = `https://cloud.kosmos.local/remote.php/dav/files/${encodeURIComponent(member.username)}/${encodeURIComponent(createdDocument)}`;
    let removal = null;
    for (let attempt = 0; attempt < 10; attempt += 1) {
      removal = await page.request.delete(url, { headers: { requesttoken: requestToken } });
      if (removal.ok()) {
        break;
      }
      await page.waitForTimeout(1000);
    }
    expect(
      removal && removal.ok(),
      `the test must remove the document it created (${createdDocument}, ${removal && removal.status()})`,
    ).toBe(true);
  };

  try {
    // ── the editors answer on their own host, with nothing sent ──────────────
    const health = await page.request.get('https://office.kosmos.local/healthcheck');
    expect(health.ok(), 'the document server must answer its health endpoint').toBe(true);
    expect((await health.text()).trim(), 'healthcheck answers true when the editors are up').toBe('true');

    // ── signed in, a new document is created and opened ─────────────────────
    await page.goto('https://cloud.kosmos.local/');
    await page.waitForLoadState('domcontentloaded');
    await expect(page).toHaveURL(PROVIDER, { timeout: 30_000 });
    await page.fill('#username', member.username);
    await page.fill('#password', member.password);
    await page.click('#kc-login');
    await page.waitForURL(/^https:\/\/cloud\.kosmos\.local\//, { timeout: 60_000 });

    // The connector's own create-and-open route, which is what the file list's
    // "New document" entry calls: it writes an empty document into the drive and
    // redirects to the editor page for it.
    await page.goto('https://cloud.kosmos.local/apps/eurooffice/new?name=e2e-office.docx&dir=/');
    await page.waitForURL(/\/apps\/eurooffice\/\d+/, { timeout: 120_000 });
    expect(new URL(page.url()).host, 'the editor page belongs to the drive').toBe('cloud.kosmos.local');
    // The document exists from here on, so its name and the token that deletes it
    // are recorded before any assertion can fail.
    createdDocument = (await page.title()).replace(/ - Kosmos$/, '');
    requestToken = await page.evaluate(() => document.head.dataset.requesttoken);

    // ── the editor itself is the office host's, and it bootstrapped ─────────
    const editor = page.locator('iframe[src*="office.kosmos.local"]');
    await expect(editor).toBeVisible({ timeout: 90_000 });
    const editorSrc = await editor.getAttribute('src');
    expect(editorSrc, 'the editor is loaded from the platform office').toContain('office.kosmos.local');

    // The iframe being on the page proves nothing on its own: the editor is a
    // separate application, and it reports its own failure inside the frame.
    // `#viewport` and the toolbar are what a bootstrapped document editor draws.
    const editorFrame = page.frameLocator('iframe[src*="office.kosmos.local"]');
    await expect(editorFrame.locator('#viewport')).toBeVisible({ timeout: 60_000 });
    const loaded = page.frames().find((f) => f.url().includes('/web-apps/apps/documenteditor/'));
    expect(loaded, 'the frame is the document editor for the file opened').toBeTruthy();
    expect(await loaded.title(), 'the editor application reported itself').toBe('Euro Office Document Editor');
  } finally {
    await removeCreatedDocument();
    await context.clearCookies();
  }
});

// The drive is backed by the member's own Garage bucket through external
// storage: a file written through the drive is an object there, and an object
// written straight into the bucket appears in the drive.
test("the drive stores a member's files in their own Garage bucket", async ({ page, context }) => {
  test.setTimeout(180_000);
  const member = credentials('user');
  const slug = slugFor(member.username);
  const bucket = `user-${slug}`;
  const creds = s3Credentials(slug);
  // Unique per run: the bucket is the member's real drive, so the probe must
  // never overwrite or delete a file the member already has.
  const runId = `${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;
  const fromDrive = `e2e-drive-probe-${runId}.txt`;
  const fromS3 = `e2e-s3-probe-${runId}.txt`;
  const davBase = `https://cloud.kosmos.local/remote.php/dav/files/${encodeURIComponent(member.username)}`;
  let requestToken = null;

  try {
    await page.goto('https://cloud.kosmos.local/');
    await page.waitForLoadState('domcontentloaded');
    await expect(page).toHaveURL(PROVIDER, { timeout: 30_000 });
    await page.fill('#username', member.username);
    await page.fill('#password', member.password);
    await page.click('#kc-login');
    await page.waitForURL(/^https:\/\/cloud\.kosmos\.local\//, { timeout: 60_000 });
    await page.goto('https://cloud.kosmos.local/apps/files/');
    await expect(page.locator('[data-cy-files-list]')).toBeVisible({ timeout: 30_000 });
    requestToken = await page.evaluate(() => document.head.dataset.requesttoken);
    expect(requestToken, 'the files page carries a request token').toBeTruthy();

    // ── the drive writes into the member's bucket ─────────────────────────────
    const uploaded = await page.request.put(`${davBase}/${fromDrive}`, {
      headers: { requesttoken: requestToken },
      data: 'written through the drive\n',
      failOnStatusCode: false,
    });
    expect([201, 204]).toContain(uploaded.status());
    await expect(async () => {
      const listed = await listBucket(page.request, bucket, creds);
      expect(listed.status()).toBe(200);
      expect(await listed.text()).toContain(`<Key>${fromDrive}</Key>`);
    }).toPass({ timeout: 30_000, intervals: [1_000] });

    // ── and reads what an S3 client wrote into that bucket ────────────────────
    const object = await putObject(page.request, bucket, fromS3, 'written over S3\n', creds);
    expect([200, 204]).toContain(object.status());
    await expect(async () => {
      const listing = await page.request.fetch(`${davBase}/`, {
        method: 'PROPFIND',
        headers: { requesttoken: requestToken, Depth: '1' },
        failOnStatusCode: false,
      });
      expect(listing.status()).toBe(207);
      expect(await listing.text()).toContain(fromS3);
    }).toPass({ timeout: 30_000, intervals: [1_000] });
  } finally {
    if (requestToken) {
      for (const name of [fromDrive, fromS3]) {
        await page.request
          .delete(`${davBase}/${name}`, {
            headers: { requesttoken: requestToken },
            failOnStatusCode: false,
          })
          .catch(() => {});
      }
    }
    await deleteObject(page.request, bucket, fromS3, creds).catch(() => {});
    await deleteObject(page.request, bucket, fromDrive, creds).catch(() => {});
    await context.clearCookies();
  }
});
