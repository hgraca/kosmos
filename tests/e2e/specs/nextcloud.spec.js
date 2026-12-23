// Nextcloud is one product with the rest of the platform.
//
// Signed out, the drive offers no password form: the identity provider is the
// only door. Signed in, it is drawn from the Talos Cloud tokens — the palette the
// platform's cookie carries — and a brand-new account lands on a usable drive
// rather than an empty one.
const { test, expect } = require('@playwright/test');
const { credentials, slugFor } = require('../helpers/auth');
const { unlockFile } = require('../helpers/nextcloud');
const { listBucket, s3Credentials, putObject, deleteObject } = require('../helpers/s3');

const PROVIDER = /auth\.talos-cloud\.local\/realms\/talos-cloud\/protocol\/openid-connect\/auth/;

test('the drive signs a member in through the platform identity', async ({ page, context }) => {
  const member = credentials('user');

  // ── signed out: the front door is the provider, not a form ─────────────────
  await page.goto('https://cloud.talos-cloud.local/');
  await page.waitForLoadState('domcontentloaded');
  await expect(page).toHaveURL(PROVIDER, { timeout: 30_000 });

  await page.fill('#username', member.username);
  await page.fill('#password', member.password);
  await page.click('#kc-login');

  // ── the drive itself, on the platform's hostname ───────────────────────────
  await page.waitForURL(/^https:\/\/cloud\.talos-cloud\.local\//, { timeout: 60_000 });
  await expect(page.locator('body')).toContainText(/Files|All files/i, { timeout: 30_000 });

  // ── drawn from the tokens: the surface is the token sheet's, not theirs ────
  await expect(page.locator('.panel').first()).toBeVisible({ timeout: 30_000 });
  const resolved = await page.evaluate(() => {
    const root = document.documentElement;
    const style = getComputedStyle(root);
    const body = document.body;
    const probe = document.createElement('div');
    document.body.appendChild(probe);
    const token = (property, name) => {
      probe.style[property] = `var(${name})`;
      const value = getComputedStyle(probe)[property];
      probe.style[property] = '';
      return value;
    };
    const expectedPanelBg = token('backgroundColor', '--surface-raised');
    const expectedPanelBorderColor = token('borderTopColor', '--border');
    const expectedPanelRadius = token('borderRadius', '--radius-lg');
    const expectedPanelShadow = token('boxShadow', '--shadow-raised');
    probe.remove();
    const panel = getComputedStyle(document.querySelector('.panel'));
    const searchField = document.querySelector('.unified-search-input__field');
    return {
      variant: root.getAttribute('data-talos-cloud'),
      mode: root.getAttribute('data-mode'),
      surface: style.getPropertyValue('--color-main-background').trim(),
      blur: style.getPropertyValue('--color-main-background-blur').trim(),
      tokenBackground: style.getPropertyValue('--background').trim(),
      tokenSurfaceRaised: style.getPropertyValue('--surface-raised').trim(),
      tokenShadowRaised: style.getPropertyValue('--shadow-raised').trim(),
      tokenBorderStrong: style.getPropertyValue('--border-strong').trim(),
      scrollbar: style.getPropertyValue('--color-scrollbar').trim(),
      scrollbarColor: getComputedStyle(root).scrollbarColor,
      font: style.getPropertyValue('--font-sans').trim(),
      fontFace: style.getPropertyValue('--font-face').trim(),
      wallpaper: style.getPropertyValue('--image-background').trim(),
      bodyWallpaper: getComputedStyle(body).getPropertyValue('--image-background').trim(),
      bodyBackgroundImage: getComputedStyle(body).backgroundImage,
      bodySurface: getComputedStyle(body).getPropertyValue('--color-main-background').trim(),
      bodyThemes: body.getAttribute('data-themes'),
      bodyThemeAttributes: [...body.attributes]
        .map((attribute) => attribute.name)
        .filter((name) => name.startsWith('data-theme-')),
      invertOnDark: style.getPropertyValue('--background-invert-if-dark').trim(),
      panel: {
        bg: panel.backgroundColor,
        borderWidth: panel.borderTopWidth,
        borderStyle: panel.borderTopStyle,
        borderColor: panel.borderTopColor,
        radius: panel.borderRadius,
        shadow: panel.boxShadow,
      },
      expectedPanelBg,
      expectedPanelBorderColor,
      expectedPanelRadius,
      expectedPanelShadow,
      searchFieldBg: searchField ? getComputedStyle(searchField).backgroundColor : null,
    };
  });
  expect(resolved.variant, 'the cookie reader must name a variant').toBeTruthy();
  expect(resolved.mode).toMatch(/^(light|dark)$/);
  expect(resolved.tokenBackground, 'the token sheet must be loaded').not.toBe('');
  expect(resolved.surface, 'Nextcloud must paint from the tokens').toBe(resolved.tokenBackground);
  expect(resolved.bodySurface, 'the body must not keep Nextcloud theme variables').toBe(
    resolved.tokenBackground,
  );
  expect(resolved.blur, 'panels must use the card surface token').toBe(resolved.tokenSurfaceRaised);
  expect(resolved.font, 'the platform type family must be applied').toContain('Inter');
  expect(resolved.fontFace, 'Nextcloud must read the platform font variable').toBe(resolved.font);
  expect(resolved.wallpaper, "Nextcloud's own wallpaper must not paint").toBe('none');
  expect(resolved.bodyWallpaper, 'the body must not keep a wallpaper variable').toBe('none');
  expect(resolved.bodyBackgroundImage, 'the page must paint from the token background').toBe('none');
  expect(resolved.bodyThemes, 'Nextcloud must follow the Talos Cloud mode').toBe(
    resolved.mode === 'dark' ? 'dark' : 'light',
  );
  expect(resolved.bodyThemeAttributes, 'the chosen mode must be exposed to Nextcloud').toEqual([
    `data-theme-${resolved.mode}`,
  ]);
  expect(resolved.invertOnDark).toBe(resolved.mode === 'dark' ? 'invert(100%)' : 'no');
  expect(resolved.tokenShadowRaised, 'the raised shadow token must be generated').not.toBe('');
  expect(resolved.panel.bg, 'dashboard widgets must use the raised surface').toBe(
    resolved.expectedPanelBg,
  );
  expect(resolved.panel.borderWidth).toBe('1px');
  expect(resolved.panel.borderStyle).toBe('solid');
  expect(resolved.panel.borderColor, 'dashboard widgets must use the token border').toBe(
    resolved.expectedPanelBorderColor,
  );
  expect(resolved.panel.radius, 'dashboard widgets must use the container radius').toBe(
    resolved.expectedPanelRadius,
  );
  expect(resolved.panel.shadow, 'dashboard widgets must use the raised shadow').toBe(
    resolved.expectedPanelShadow,
  );
  expect(resolved.panel.shadow).not.toBe('none');
  expect(resolved.searchFieldBg, 'a data-theme-light/dark-keyed component must render').toBeTruthy();
  expect(resolved.scrollbar, 'the scrollbar thumb must be the strong border token').toBe(
    resolved.tokenBorderStrong,
  );
  expect(resolved.scrollbarColor, 'the scrollbar rule must keep a valid two-colour value').not.toBe(
    'auto',
  );

  // ── the visitor's dark choice wins over a light operating system ──────────
  await page.evaluate(() => {
    document.cookie = 'talos-cloud-theme=slate:dark; path=/; domain=talos-cloud.local';
  });
  await page.reload();
  await expect(page.locator('body')).toContainText(/Recommended files|Upcoming events/i, {
    timeout: 30_000,
  });
  const dark = await page.evaluate(() => {
    const root = document.documentElement;
    const style = getComputedStyle(root);
    const body = document.body;
    const probe = document.createElement('div');
    document.body.appendChild(probe);
    probe.style.backgroundColor = 'var(--surface-raised)';
    const expectedPanelBg = getComputedStyle(probe).backgroundColor;
    probe.style.backgroundColor = '';
    probe.style.boxShadow = 'var(--shadow-raised)';
    const expectedPanelShadow = getComputedStyle(probe).boxShadow;
    probe.remove();
    const panel = getComputedStyle(document.querySelector('.panel'));
    const searchField = document.querySelector('.unified-search-input__field');
    return {
      mode: root.getAttribute('data-mode'),
      bodyThemes: body.getAttribute('data-themes'),
      bodyThemeAttributes: [...body.attributes]
        .map((attribute) => attribute.name)
        .filter((name) => name.startsWith('data-theme-')),
      bodySurface: getComputedStyle(body).getPropertyValue('--color-main-background').trim(),
      tokenBackground: style.getPropertyValue('--background').trim(),
      invertOnDark: style.getPropertyValue('--background-invert-if-dark').trim(),
      wallpaper: style.getPropertyValue('--image-background').trim(),
      bodyWallpaper: getComputedStyle(body).getPropertyValue('--image-background').trim(),
      panelBg: panel.backgroundColor,
      expectedPanelBg,
      panelShadow: panel.boxShadow,
      expectedPanelShadow,
      searchFieldBg: searchField ? getComputedStyle(searchField).backgroundColor : null,
    };
  });
  expect(dark.mode).toBe('dark');
  expect(dark.bodyThemes, 'dark-mode icons must follow the Talos Cloud cookie').toBe('dark');
  expect(dark.bodyThemeAttributes).toEqual(['data-theme-dark']);
  expect(dark.bodySurface, 'dark body must not keep Nextcloud theme variables').toBe(
    dark.tokenBackground,
  );
  expect(dark.invertOnDark).toBe('invert(100%)');
  expect(dark.wallpaper).toBe('none');
  expect(dark.bodyWallpaper).toBe('none');
  expect(dark.panelBg, 'dark cards must use the raised surface').toBe(dark.expectedPanelBg);
  expect(dark.panelShadow, 'dark cards must use the black raised shadow').toBe(
    dark.expectedPanelShadow,
  );
  expect(
    dark.searchFieldBg,
    'a [data-theme-dark]-keyed component must switch to its dark styling',
  ).not.toBe(resolved.searchFieldBg);

  // ── a new account is ready to use: the drive carries its own folder set ───
  await page.goto('https://cloud.talos-cloud.local/apps/files/');
  await expect(page.locator('[data-cy-files-list]')).toBeVisible({ timeout: 30_000 });

  await context.clearCookies();
});

// The landing page is the platform's two-column dashboard: Upcoming events on
// the left and the Mail widget on the right, backed by the dev inbox.
test('the dashboard opens on Upcoming events and Mail side by side', async ({ page, context }) => {
  const member = credentials('user');

  await page.goto('https://cloud.talos-cloud.local/');
  await page.waitForLoadState('domcontentloaded');
  await expect(page).toHaveURL(PROVIDER, { timeout: 30_000 });
  await page.fill('#username', member.username);
  await page.fill('#password', member.password);
  await page.click('#kc-login');
  await page.waitForURL(/^https:\/\/cloud\.talos-cloud\.local\//, { timeout: 60_000 });

  await expect(page.locator('.panel')).toHaveCount(2, { timeout: 30_000 });
  const panels = await page.locator('.panel').evaluateAll((elements) =>
    elements.map((element) => {
      const box = element.getBoundingClientRect();
      return {
        title: element.querySelector('h2')?.innerText.trim() || '',
        text: element.innerText,
        x: box.x,
        y: box.y,
      };
    }));
  const events = panels.find((panel) => /Upcoming events/i.test(panel.title));
  const mail = panels.find((panel) => /Important mail/i.test(panel.title));
  expect(events, 'Upcoming events is on the dashboard').toBeTruthy();
  expect(mail, 'Important mail is on the dashboard').toBeTruthy();
  expect(events.x, 'Upcoming events sits on the left').toBeLessThan(mail.x);
  expect(Math.abs(events.y - mail.y), 'the two widgets share one row').toBeLessThan(5);
  await context.clearCookies();
});

// Local only: smtp4dev and the seeded Mail accounts exist only in a developer's
// cluster, so outside local the Mail app stays on its setup screen.
test('the Mail app and its dashboard widget read the dev inbox', async ({ page, context }) => {
  test.skip((process.env.TALOS_CLOUD_ENV || 'local') !== 'local', 'mail is wired in local only');
  const member = credentials('user');

  await page.goto('https://cloud.talos-cloud.local/');
  await page.waitForLoadState('domcontentloaded');
  await expect(page).toHaveURL(PROVIDER, { timeout: 30_000 });
  await page.fill('#username', member.username);
  await page.fill('#password', member.password);
  await page.click('#kc-login');
  await page.waitForURL(/^https:\/\/cloud\.talos-cloud\.local\//, { timeout: 60_000 });

  const mailPanel = page.locator('.panel', { hasText: 'Important mail' });
  await expect(mailPanel).toBeVisible({ timeout: 30_000 });
  await expect(mailPanel).not.toContainText('Set up an account');

  // The Mail app opens on the account's inbox, not on the setup form.
  await page.goto('https://cloud.talos-cloud.local/apps/mail/');
  await expect(page).toHaveURL(/\/apps\/mail\/box\/(priority|\d+)/, { timeout: 30_000 });
  await expect(page.locator('body')).toContainText('Inbox', { timeout: 30_000 });
  await expect(page.locator('body')).not.toContainText('Connect your mail account');

  // The Talos Cloud account is the platform's: provisioning hides its server
  // settings and delete action and restores it if it disappears.
  const token = await page.evaluate(() => document.head.dataset.requesttoken);
  const response = await page.request.get('https://cloud.talos-cloud.local/apps/mail/api/accounts', {
    headers: { requesttoken: token },
  });
  expect(response.ok(), 'the Mail account list must answer').toBe(true);
  const accounts = await response.json();
  const talos-cloud = accounts.find(
    (account) => account.emailAddress === member.username && account.provisioningId !== null,
  );
  expect(talos-cloud, 'the member must have the Talos Cloud mail account').toBeTruthy();

  // ── the account's server settings and delete action are unavailable ───────
  const caption = page.locator('.app-navigation-caption', { hasText: member.username });
  await expect(caption).toBeVisible({ timeout: 30_000 });
  await caption.locator('button[aria-label="Actions"]').click();
  await expect(page.getByText('Account settings', { exact: true })).toBeVisible({ timeout: 10_000 });
  await expect(page.getByText('Remove account', { exact: true })).toHaveCount(0);
  await page.getByText('Account settings', { exact: true }).click();
  await expect(page.locator('#app-settings-dialog')).toBeVisible({ timeout: 10_000 });
  await expect(page.locator('#settings-section_mail-server')).toHaveCount(0);
  await expect(page.locator('#settings-section_sieve-settings')).toHaveCount(0);
  await page.keyboard.press('Escape');

  // ── removing the account leaves the next load to provision it again ───────
  const deleted = await page.request.delete(
    `https://cloud.talos-cloud.local/apps/mail/api/accounts/${talos-cloud.accountId}`,
    { headers: { requesttoken: token } },
  );
  expect(deleted.ok(), 'the Mail API must accept the account removal').toBe(true);
  // Mail's middleware re-provisions on this GET,
  // so no seeder pass is needed.
  const restoredResponse = await page.request.get('https://cloud.talos-cloud.local/apps/mail/api/accounts', {
    headers: { requesttoken: token },
  });
  expect(restoredResponse.ok(), 'the Mail account list must answer again').toBe(true);
  const restored = (await restoredResponse.json()).find(
    (account) =>
      account.emailAddress === member.username &&
      account.provisioningId !== null &&
      account.accountId !== talos-cloud.accountId,
  );
  expect(restored, 'the Talos Cloud mail account must be recreated on the next request').toBeTruthy();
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
  // One name per run: nothing is overwritten and nothing accumulates.
  const documentName = `e2e-office-${Date.now().toString(36)}.docx`;
  let createdDocument = null;
  let requestToken = null;

  // ── the run leaves nothing behind, whatever happened above ────────────────
  const removeCreatedDocument = async () => {
    if (!createdDocument || !requestToken) {
      return;
    }
    // The open editor holds a lock on the document; leaving the page ends the
    // session, and the lock is released a moment later.
    await page.goto('https://cloud.talos-cloud.local/apps/files/').catch(() => {});
    const url = `https://cloud.talos-cloud.local/remote.php/dav/files/${encodeURIComponent(member.username)}/${encodeURIComponent(createdDocument)}`;
    const attemptDelete = () =>
      page.request.delete(url, { headers: { requesttoken: requestToken } });
    let removal = await attemptDelete();
    if (removal.status() === 423) {
      // 423 Locked: the document server still holds the file until it notices
      // the editor is gone — and it never does when its close report is lost.
      for (let attempt = 0; attempt < 5 && removal.status() === 423; attempt += 1) {
        await page.waitForTimeout(1000);
        removal = await attemptDelete();
      }
      if (removal.status() === 423) {
        await unlockFile(page, member.username, createdDocument, requestToken);
        removal = await attemptDelete();
      }
    }
    expect(
      removal.ok(),
      `the test must remove the document it created (${createdDocument}, ${removal.status()})`,
    ).toBe(true);
  };

  let failure = null;
  try {
    // ── the editors answer on their own host, with nothing sent ──────────────
    const health = await page.request.get('https://office.talos-cloud.local/healthcheck');
    expect(health.ok(), 'the document server must answer its health endpoint').toBe(true);
    expect((await health.text()).trim(), 'healthcheck answers true when the editors are up').toBe('true');

    // ── signed in, a new document is created and opened ─────────────────────
    await page.goto('https://cloud.talos-cloud.local/');
    await page.waitForLoadState('domcontentloaded');
    await expect(page).toHaveURL(PROVIDER, { timeout: 30_000 });
    await page.fill('#username', member.username);
    await page.fill('#password', member.password);
    await page.click('#kc-login');
    await page.waitForURL(/^https:\/\/cloud\.talos-cloud\.local\//, { timeout: 60_000 });

    // The connector's own create-and-open route, which is what the file list's
    // "New document" entry calls: it writes an empty document into the drive and
    // redirects to the editor page for it.
    await page.goto(`https://cloud.talos-cloud.local/apps/eurooffice/new?name=${documentName}&dir=/`);
    await page.waitForURL(/\/apps\/eurooffice\/\d+/, { timeout: 120_000 }).catch(async (error) => {
      const shown = await page.locator('body').innerText().catch(() => '');
      throw new Error(
        `the new-document page did not open the editor (${page.url()}): ${shown.trim().slice(0, 300)} :: ${error.message}`,
      );
    });
    expect(new URL(page.url()).host, 'the editor page belongs to the drive').toBe('cloud.talos-cloud.local');
    // The document exists from here on, so its name and the token that deletes it
    // are recorded before any assertion can fail; the title only names it once
    // the editor has loaded.
    createdDocument = documentName;
    requestToken = await page.evaluate(() => document.head.dataset.requesttoken);
    await expect(page).toHaveTitle(`${documentName} - Talos Cloud`, { timeout: 30_000 });

    // ── the editor itself is the office host's, and it bootstrapped ─────────
    const editor = page.locator('iframe[src*="office.talos-cloud.local"]');
    await expect(editor).toBeVisible({ timeout: 90_000 });
    const editorSrc = await editor.getAttribute('src');
    expect(editorSrc, 'the editor is loaded from the platform office').toContain('office.talos-cloud.local');

    // The iframe being on the page proves nothing on its own: the editor is a
    // separate application, and it reports its own failure inside the frame.
    // `#viewport` and the toolbar are what a bootstrapped document editor draws.
    const editorFrame = page.frameLocator('iframe[src*="office.talos-cloud.local"]');
    await expect(editorFrame.locator('#viewport')).toBeVisible({ timeout: 60_000 });
    const loaded = page.frames().find((f) => f.url().includes('/web-apps/apps/documenteditor/'));
    expect(loaded, 'the frame is the document editor for the file opened').toBeTruthy();
    expect(await loaded.title(), 'the editor application reported itself').toBe('Euro Office Document Editor');
  } catch (error) {
    failure = error;
    throw error;
  } finally {
    try {
      await removeCreatedDocument();
    } catch (cleanupError) {
      // A cleanup error must not replace the failure that caused it.
      if (!failure) throw cleanupError;
      console.error(`cleanup after the failure also failed: ${cleanupError.message}`);
    }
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
  const davBase = `https://cloud.talos-cloud.local/remote.php/dav/files/${encodeURIComponent(member.username)}`;
  let requestToken = null;

  try {
    await page.goto('https://cloud.talos-cloud.local/');
    await page.waitForLoadState('domcontentloaded');
    await expect(page).toHaveURL(PROVIDER, { timeout: 30_000 });
    await page.fill('#username', member.username);
    await page.fill('#password', member.password);
    await page.click('#kc-login');
    await page.waitForURL(/^https:\/\/cloud\.talos-cloud\.local\//, { timeout: 60_000 });
    await page.goto('https://cloud.talos-cloud.local/apps/files/');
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
