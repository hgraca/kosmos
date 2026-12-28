// Persona: Member — a regular account (`user1`).
//
// Reaches their own work in every application and is refused every
// administration surface. Each refusal is a specific status, not a generic
// "not found", so a broken gate cannot pass for a hidden one.
const { test, expect } = require('@playwright/test');
const {
  credentials,
  loginViaKeycloak,
  loginToCms,
  openAccountMenu,
  signInAtPortal,
  signOutAtPortal,
  slugFor,
  localPart,
} = require('../helpers/auth');
const { listBucket, s3Credentials } = require('../helpers/s3');

test('a member reaches their own surfaces and is refused the admin ones', async ({ page }) => {
  const member = credentials('user');
  const slug = slugFor(process.env.KEYCLOAK_USER_USERNAME || 'user1');
  const local = (process.env.TALOS_CLOUD_ENV || 'local') === 'local';

  // ── signed in at the portal ────────────────────────────────────────────────
  await signInAtPortal(page, member);
  await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible();
  // The home page is not one of the menu's apps, so no current app is named.
  await expect(page.locator('[data-current-app]')).toHaveCount(0);

  // ── the header leads to the account, and it says what the account owns ─────
  // All of this is rendered by the browser from the server's session, so nothing
  // below the header is covered by a contract test.
  await openAccountMenu(page);
  await expect(page.getByRole('link', { name: 'Account', exact: true })).toBeVisible();
  await expect(page.getByRole('link', { name: 'Git', exact: true })).toBeVisible();
  await expect(page.getByRole('link', { name: 'Cloud', exact: true })).toBeVisible();
  await expect(page.getByRole('link', { name: 'Storage', exact: true })).toBeVisible();
  await expect(page.getByRole('link', { name: 'Feedback', exact: true })).toBeVisible();
  // The admin backoffice is not offered to a member.
  await expect(page.locator('[data-app="backoffice"]')).toHaveCount(1);
  await expect(page.locator('[data-app="backoffice"]')).toBeHidden();
  // Local only: the session reveals the dev inbox.
  if (local) {
    await expect(page.getByRole('link', { name: 'Dev inbox', exact: true })).toBeVisible();
    await expect(page.getByRole('link', { name: 'Dev inbox', exact: true })).toHaveAttribute(
      'href',
      'https://smtp4dev.talos-cloud.local/',
    );
    await expect(page.getByRole('link', { name: 'Dev inbox', exact: true })).toHaveAttribute(
      'target',
      '_blank',
    );
  }
  // The site tile opens the member's own editor on their own host.
  await expect(page.getByRole('link', { name: 'Site', exact: true })).toHaveAttribute(
    'href',
    `https://${slug}.talos-cloud.local/admin/`,
  );
  await expect(page.getByRole('link', { name: 'Site', exact: true })).toHaveAttribute(
    'target',
    '_blank',
  );
  // One size, three columns: dev inbox on the top
  // row; Site, Cloud and Git below.
  const tileBox = async (name) => {
    const box = await page.getByRole('link', { name, exact: true }).boundingBox();
    expect(box, name).not.toBeNull();
    return box;
  };
  const [accountBox, storageBox, siteBox, cloudBox, gitBox, feedbackBox] = await Promise.all([
    tileBox('Account'),
    tileBox('Storage'),
    tileBox('Site'),
    tileBox('Cloud'),
    tileBox('Git'),
    tileBox('Feedback'),
  ]);
  const inboxBox = local ? await tileBox('Dev inbox') : null;
  for (const box of [storageBox, inboxBox, siteBox, cloudBox, gitBox, feedbackBox].filter(Boolean)) {
    expect(Math.round(box.width)).toBe(Math.round(accountBox.width));
    expect(Math.round(box.height)).toBe(Math.round(accountBox.height));
  }
  // Feedback sits on its own row below the app rows, in the first column.
  expect(Math.round(feedbackBox.x)).toBe(Math.round(accountBox.x));
  expect(Math.round(feedbackBox.y)).toBeGreaterThan(Math.round(siteBox.y));
  expect(Math.round(storageBox.y)).toBe(Math.round(accountBox.y));
  if (inboxBox) {
    expect(Math.round(inboxBox.y)).toBe(Math.round(accountBox.y));
    expect(Math.round(inboxBox.x)).toBeGreaterThan(Math.round(storageBox.x));
  }
  for (const box of [siteBox, cloudBox, gitBox]) {
    expect(Math.round(box.y)).toBe(Math.round(siteBox.y));
    expect(Math.round(box.y)).toBeGreaterThan(Math.round(accountBox.y));
  }
  // Columns stay aligned: Site under Account, Cloud under Storage, Git third.
  expect(Math.round(siteBox.x)).toBe(Math.round(accountBox.x));
  expect(Math.round(cloudBox.x)).toBe(Math.round(storageBox.x));
  expect(Math.round(gitBox.x)).toBeGreaterThan(Math.round(cloudBox.x));
  if (inboxBox) expect(Math.round(gitBox.x)).toBe(Math.round(inboxBox.x));
  await page.getByRole('link', { name: 'Account', exact: true }).click();
  await expect(page).toHaveURL(/talos-cloud\.local\/account$/);
  // The header names the app the person is on inside the menu trigger button.
  const currentApp = page.locator('[data-current-app]');
  await expect(currentApp).toBeVisible();
  await expect(currentApp).toHaveAttribute('data-current-app', 'account');
  await expect(currentApp).toHaveAttribute('aria-current', 'page');
  await expect(currentApp).toHaveText('Account');
  await expect(
    page.getByRole('button', { name: 'Account and apps' }).locator('[data-current-app]'),
  ).toHaveText('Account');
  // The menu marks the page a person is on, and the external apps open in a tab.
  await openAccountMenu(page);
  await expect(page.getByRole('link', { name: 'Account', exact: true })).toHaveAttribute('aria-current', 'page');
  await expect(page.getByRole('link', { name: 'Storage', exact: true })).not.toHaveAttribute('aria-current', 'page');
  await expect(page.getByRole('link', { name: 'Git', exact: true })).toHaveAttribute('target', '_blank');
  await expect(page.getByRole('link', { name: 'Cloud', exact: true })).toHaveAttribute('target', '_blank');
  const menu = page.locator('[data-account-menu]');
  const toggle = page.getByRole('button', { name: 'Account and apps' });
  // The popup hangs from the trigger, not from the label beside it.
  const [menuBox, toggleBox] = await Promise.all([menu.boundingBox(), toggle.boundingBox()]);
  expect(Math.round(menuBox.x + menuBox.width)).toBe(Math.round(toggleBox.x + toggleBox.width));
  await page.keyboard.press('Escape');
  await expect(menu).toBeHidden();
  await expect(toggle).toHaveAttribute('aria-expanded', 'false');
  // A click outside closes it too.
  await openAccountMenu(page);
  await page.getByRole('heading', { name: 'Your account', exact: true }).click();
  await expect(menu).toBeHidden();
  // Following an in-portal link closes it, so going back does not raise it again.
  await openAccountMenu(page);
  await page.getByRole('link', { name: 'Storage', exact: true }).click();
  await expect(page).toHaveURL(/talos-cloud\.local\/storage$/);
  await expect(page.locator('[data-current-app]')).toHaveAttribute('data-current-app', 'storage');
  await expect(page.locator('[data-current-app]')).toHaveText('Storage');
  await page.goBack();
  await expect(page).toHaveURL(/talos-cloud\.local\/account$/);
  await expect(menu).toBeHidden();
  // The label is part of the trigger: clicking it opens the menu too.
  await currentApp.click();
  await expect(menu).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(menu).toBeHidden();
  // The feedback tile opens the member's feedback board, named in the trigger.
  await openAccountMenu(page);
  await page.getByRole('link', { name: 'Feedback', exact: true }).click();
  await expect(page).toHaveURL(/talos-cloud\.local\/feedback$/);
  await expect(page.locator('[data-current-app]')).toHaveAttribute('data-current-app', 'feedback');
  await expect(page.locator('[data-current-app]')).toHaveText('Feedback');
  await expect(page.locator('[data-feedback-content]')).toBeVisible();
  // Back to the account page for the rest of the member checks.
  await page.goto('https://talos-cloud.local/account');
  await expect(page.locator('[data-address]')).toBeVisible();
  // Two addresses, two attributes: the username is the address Talos Cloud issued,
  // and `email` is the person's own, where a reset mail goes.
  await expect(page.locator('[data-address]')).toHaveText(member.username);
  // The configured address, not merely something non-empty: a page that showed
  // the login here would pass a weaker assertion while being wrong.
  await expect(page.locator('[data-recovery]')).toHaveText(process.env.KEYCLOAK_USER_EMAIL);
  // The header menu carries the app links now, so the page no longer repeats
  // the site, git, editor or storage rows.
  const panel = page.locator('[data-account-panel]');
  for (const row of ['Your site', 'Your git', 'Your editor', 'Your storage']) {
    await expect(panel).not.toContainText(row);
  }
  await expect(panel).toContainText('Change your recovery address');
  // The section heading already names the field, so the input carries no second
  // label; the password form asks for the current one and the new one twice,
  // with the same strength bar the sign-up form uses on the new field.
  await expect(panel).not.toContainText('New recovery address');
  await expect(panel.locator('label[for="recovery-new"]')).toHaveClass(/sr-only/);
  await expect(panel).toContainText('Change your password');
  await expect(panel.locator('[data-strength="password-new"]')).toBeVisible();
  const passwordForm = panel.locator('[data-password-form]');
  const passwordNote = panel.locator('[data-password-note]');
  await passwordForm.locator('#password-current').fill('not-the-password');
  await passwordForm.locator('#password-new').fill('a-long-enough-password');
  await passwordForm.locator('#password-confirm').fill('a-different-password');
  await passwordForm.getByRole('button', { name: 'Change password' }).click();
  await expect(passwordNote).toHaveText('The two new passwords do not match.');
  await passwordForm.locator('#password-confirm').fill('a-long-enough-password');
  await passwordForm.getByRole('button', { name: 'Change password' }).click();
  await expect(passwordNote).toHaveText('The current password is not correct.');

  // ── the forge: own repository and own organisation, no instance admin ──────
  await loginViaKeycloak(page, member);
  await expect(page).toHaveURL(/git\.talos-cloud\.local\/$/);

  const org = await page.goto(`https://git.talos-cloud.local/org/${localPart(member.username)}-org/dashboard`);
  expect(org.status()).toBe(200);
  await expect(page).not.toHaveURL(/user\/login/);

  const admin = await page.goto('https://git.talos-cloud.local/admin');
  expect(admin.status()).toBe(403);
  await expect(page.locator('body')).not.toContainText(/site administration/i);

  // ── own site's CMS ─────────────────────────────────────────────────────────
  await loginToCms(page, member, `${slug}.talos-cloud.local`);

  // Editing is what the CMS is for. The browser holds no forge credential: the
  // site server performs the write with its own, refusing anything outside this
  // site — so both halves are asserted here.
  const session = await page.request.get(`https://${slug}.talos-cloud.local/admin/auth/session`);
  expect(session.status()).toBe(200);
  const api = `https://${slug}.talos-cloud.local/admin/api/repos/${localPart(member.username)}/site/contents`;
  // A write must prove it came from this site.
  const write = { origin: `https://${slug}.talos-cloud.local` };

  // Without that proof the proxy refuses it, before the repository is touched.
  const refused = await page.request.post(`${api}/talos-cloud-probe.md`, {
    data: { content: Buffer.from('# probe\n').toString('base64'), message: 'test: no origin' },
    failOnStatusCode: false,
  });
  expect(refused.status()).toBe(403);
  // A refused write leaves nothing behind.
  const absent = await page.request.get(`${api}/talos-cloud-probe.md`);
  expect(absent.status()).toBe(404);

  const created = await page.request.post(`${api}/talos-cloud-write-probe.md`, {
    data: { content: Buffer.from('# probe\n').toString('base64'), message: 'test: write probe' },
    headers: write,
    failOnStatusCode: false,
  });
  expect([200, 201]).toContain(created.status());

  const removed = await page.request.delete(`${api}/talos-cloud-write-probe.md`, {
    data: { message: 'test: drop the probe', sha: (await created.json()).content.sha },
    headers: write,
    failOnStatusCode: false,
  });
  expect(removed.status()).toBe(200);

  // The proxy refuses a repository this session does not own.
  const foreign = await page.request.put(
    `https://${slug}.talos-cloud.local/admin/api/repos/talos-cloud-admin/site/contents/probe.md`,
    {
      data: { content: Buffer.from('x').toString('base64'), message: 'test: nope' },
      headers: write,
      failOnStatusCode: false,
    },
  );
  expect(foreign.status()).toBe(403);

  // ── admin panels: signed in, still refused ─────────────────────────────────
  for (const url of ['https://garage.talos-cloud.local/', 'https://traefik.talos-cloud.local/dashboard/']) {
    await page.goto(url);
    await expect(page).toHaveURL(/oauth2\/callback|garage\.talos-cloud\.local\/$|traefik\.talos-cloud\.local/, {
      timeout: 20_000,
    });
    await expect(page.locator('body')).toContainText(/403|forbidden/i);
  }

  // ── object storage: own bucket only ────────────────────────────────────────
  // The slug comes from the email, so it does not always match the login.
  const creds = s3Credentials(slug);
  const own = await listBucket(page.request, creds.bucket, creds);
  expect(own.status()).toBe(200);

  // The administrator's bucket is seeded from their configured login too, so a
  // deployment that renames it is not asked for a bucket that does not exist.
  const adminCreds = s3Credentials(slugFor(credentials('admin').username));
  const other = await listBucket(page.request, adminCreds.bucket, creds);
  expect(other.status()).toBe(403);

  // ── the backoffice: signed in, still refused ───────────────────────────────
  const vouchers = await page.request.get('https://talos-cloud.local/backoffice/vouchers');
  expect(vouchers.status()).toBe(403);
  await page.goto('https://talos-cloud.local/backoffice');
  await expect(page.locator('[data-forbidden]')).toBeVisible({ timeout: 20_000 });
  await expect(page.locator('[data-forbidden]')).toContainText(/talos-cloud-admins/i);
  await expect(page.locator('[data-vouchers-content]')).toBeHidden();
});

// Without a session the backoffice answers 401, not the 403 a member sees.
test('the backoffice refuses an unauthenticated request', async ({ request }) => {
  const response = await request.get('https://talos-cloud.local/backoffice/vouchers', {
    failOnStatusCode: false,
  });
  expect(response.status()).toBe(401);
});

// A member whose login reduces to no usable DNS label gets no site tile: the
// header only builds a host from the slug the session reports.
test('the site tile hides when the session reports no usable slug', async ({ page }) => {
  const member = credentials('user');
  await signInAtPortal(page, member);
  await page.route('**/login/session', (route) =>
    route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({ signedIn: true, user: member.username, email: '', slug: '' }),
    }),
  );
  await page.goto('https://talos-cloud.local/account');
  await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible({
    timeout: 20_000,
  });
  // The current app follows the page's path, not the session's site slug.
  await expect(page.locator('[data-current-app]')).toHaveText('Account');
  await openAccountMenu(page);
  await expect(page.getByRole('link', { name: 'Account', exact: true })).toBeVisible();
  await expect(page.locator('[data-app="site"]')).toHaveCount(1);
  await expect(page.locator('[data-app="site"]')).toBeHidden();
});

// Dev-only apps: the tile is in the static build,
// the session answer decides whether it shows.
test('the dev inbox tile follows the session dev flag', async ({ page }) => {
  const member = credentials('user');
  const slug = slugFor(process.env.KEYCLOAK_USER_USERNAME || 'user1');
  await signInAtPortal(page, member);
  const answer = (dev) =>
    page.route('**/login/session', (route) =>
      route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify({ signedIn: true, user: member.username, email: '', slug, dev }),
      }),
    );
  await answer(false);
  await page.goto('https://talos-cloud.local/account');
  await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible({
    timeout: 20_000,
  });
  await openAccountMenu(page);
  await expect(page.locator('[data-app="inbox"]')).toHaveCount(1);
  await expect(page.locator('[data-app="inbox"]')).toBeHidden();
  await page.unroute('**/login/session');
  await answer(true);
  await page.reload();
  await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible({
    timeout: 20_000,
  });
  await openAccountMenu(page);
  await expect(page.locator('[data-app="inbox"]')).toBeVisible();
});

// The storage the storage page hands out: a bucket the member names, a credential
// scoped to it, and an S3 client that reaches it by the short name. The key is
// minted by the storage service, never by the portal, and its secret is the one
// thing the page shows that no other surface can produce.
test('a member creates a bucket and a credential, and the key works', async ({ page }) => {
  const member = credentials('user');
  const slug = slugFor(process.env.KEYCLOAK_USER_USERNAME || 'user1');
  const label = 'photos';

  await signInAtPortal(page, member);
  await openAccountMenu(page);
  await page.getByRole('link', { name: 'Storage', exact: true }).click();
  await expect(page).toHaveURL(/talos-cloud\.local\/storage$/);
  await openAccountMenu(page);
  await expect(page.getByRole('link', { name: 'Storage', exact: true })).toHaveAttribute('aria-current', 'page');
  await expect(page.getByRole('link', { name: 'Account', exact: true })).not.toHaveAttribute('aria-current', 'page');
  await page.keyboard.press('Escape');
  await expect(page.locator('[data-account-menu]')).toBeHidden();
  await expect(page.getByRole('button', { name: 'Account and apps' })).toHaveAttribute(
    'aria-expanded',
    'false',
  );
  const card = page.locator('[data-storage-card]');
  await expect(card).toBeVisible();
  await expect(page.getByRole('link', { name: 'Open your drive in Nextcloud' })).toHaveAttribute(
    'href',
    'https://cloud.talos-cloud.local/apps/files/',
  );

  // This fixture assumes the member owns nothing but their default bucket, so a
  // bucket called `photos` here is a dead run's, not a person's. A name is never
  // adopted, so converging means removing it first. The delete carries an Origin
  // because anything but a read must prove it came from the platform's own page.
  const fromPage = { origin: 'https://talos-cloud.local' };
  const dropBucket = () =>
    page.request.delete(`https://talos-cloud.local/account/storage/buckets/${label}`, {
      headers: fromPage,
      failOnStatusCode: false,
    });
  await dropBucket();
  // A key outlives the bucket it was granted on, and a run that failed between
  // minting and removing would leave one behind: the list is swept, not assumed.
  const before = await page.request.get('https://talos-cloud.local/account/storage/buckets', {
    headers: fromPage,
  });
  const listed = before.ok() ? await before.json() : { buckets: [] };
  for (const bucket of listed.buckets || []) {
    for (const stale of bucket.credentials || []) {
      if (bucket.label !== label && stale.label !== 'default') continue;
      await page.request.delete(`https://talos-cloud.local/account/storage/credentials/${stale.accessKeyId}`, {
        headers: fromPage,
        failOnStatusCode: false,
      });
    }
  }
  await dropBucket();

  await page.locator('#bucket-label').fill(label);
  await page.locator('[data-bucket-form] button[type=submit]').click();
  await expect(card.locator('[data-bucket-name]', { hasText: label })).toBeVisible({ timeout: 20_000 });

  // ── one credential on that one bucket ──────────────────────────────────────
  const row = card.locator('li', { has: page.locator('[data-bucket-name]', { hasText: label }) });
  await row.getByRole('button', { name: 'Add a credential' }).click();
  await page.locator('#credential-name').fill('laptop');
  await page.locator('[data-credential-form] button[type=submit]').click();

  const snippet = page.locator('[data-secret-snippet]');
  await expect(snippet).toBeVisible({ timeout: 20_000 });
  const shown = await snippet.textContent();
  const accessKey = /access\s+(\S+)/.exec(shown || '')?.[1] || '';
  const secretKey = /secret\s+(\S+)/.exec(shown || '')?.[1] || '';
  expect(accessKey).not.toBe('');
  expect(secretKey).not.toBe('');
  // The bucket the client addresses is the short label, not the global name.
  expect(shown).toContain(`bucket    ${label}`);

  // ── the key reaches that bucket by its short name, and nothing else ────────
  const creds = { accessKey, secretKey };
  const own = await listBucket(page.request, label, creds);
  expect(own.status()).toBe(200);

  const other = await listBucket(page.request, s3Credentials(slugFor(credentials('admin').username)).bucket, creds);
  expect(other.status()).toBe(403);

  // The key the seed made for this account reaches its default bucket and no
  // other: a member-created bucket is opened only by the credential made for it.
  const seededKey = s3Credentials(slug);
  const seededOwn = await listBucket(page.request, seededKey.bucket, seededKey);
  expect(seededOwn.status()).toBe(200);
  const namespace = seededKey.bucket.replace(/-default$/, '');
  const seededOther = await listBucket(page.request, `${namespace}-${label}`, seededKey);
  expect(seededOther.status()).toBe(403);

  // ── the default bucket is addressable too, by its own label ──────────────────
  // Its bucket is `<uuid>-default`, and the credential's local alias is the
  // label the page prints so the member can build a working client.
  const defaultRow = card.locator('li', {
    has: page.locator('[data-bucket-name]', { hasText: 'Your default bucket' }),
  });
  await defaultRow.getByRole('button', { name: 'Add a credential' }).click();
  await page.locator('#credential-name').fill('default');
  await page.locator('[data-credential-form] button[type=submit]').click();
  await expect(snippet).toContainText('bucket    default', { timeout: 20_000 });
  const defaultShown = await snippet.textContent();
  expect(defaultShown).toContain('bucket    default');
  const defaultKey = {
    accessKey: /access\s+(\S+)/.exec(defaultShown || '')?.[1] || '',
    secretKey: /secret\s+(\S+)/.exec(defaultShown || '')?.[1] || '',
  };
  expect(defaultKey.accessKey).not.toBe('');
  const defaultOwn = await listBucket(page.request, 'default', defaultKey);
  expect(defaultOwn.status()).toBe(200);
  page.once('dialog', (dialog) => dialog.accept());
  await defaultRow
    .locator('li', { hasText: 'default' })
    .getByRole('button', { name: 'Remove' })
    .click();
  await expect(defaultRow.locator('li', { hasText: 'default' })).toHaveCount(0, { timeout: 20_000 });

  // ── removing the credential ends the key ───────────────────────────────────
  // Cleanup runs in a `finally` so a failure below cannot leave a key behind: the
  // next run's sweep would find it, but the cluster would carry it until then.
  try {
    const credential = row.locator('li', { hasText: 'laptop' });
    await expect(credential).toBeVisible();
    page.once('dialog', (dialog) => dialog.accept());
    await credential.getByRole('button', { name: 'Remove' }).click();
    await expect(row.locator('li', { hasText: 'laptop' })).toHaveCount(0, { timeout: 20_000 });

    const revoked = await listBucket(page.request, label, creds);
    expect(revoked.status()).toBe(403);

    // ── and the bucket itself can be dropped, because it is empty ──────────────
    page.once('dialog', (dialog) => dialog.accept());
    await row.getByRole('button', { name: 'Delete bucket' }).click();
    await expect(card.locator('[data-bucket-name]', { hasText: label })).toHaveCount(0, { timeout: 20_000 });

    // The default bucket the seed made stays: it is the one that exists before any
    // is created, and the storage page cannot delete it.
    await expect(card.locator('[data-bucket-name]', { hasText: 'Your default bucket' })).toBeVisible();
    expect(slug).not.toBe('');

    // ── signing out removes the rows, it does not hide them ────────────────────
    // The next person to use this browser must not find the previous member's
    // buckets — or a revealed secret — in the document.
    await signOutAtPortal(page);
    await expect(card).toBeHidden({ timeout: 20_000 });
    expect(await page.locator('[data-buckets] li').count()).toBe(0);
    await expect(page.locator('[data-secret-panel]')).toBeHidden();
  } finally {
    await dropBucket().catch(() => {});
  }
});
