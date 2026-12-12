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
  signInAtPortal,
  slugFor,
  localPart,
} = require('../helpers/auth');
const { listBucket, s3Credentials } = require('../helpers/s3');

test('a member reaches their own surfaces and is refused the admin ones', async ({ page }) => {
  const member = credentials('user');
  const slug = slugFor(process.env.KEYCLOAK_USER_USERNAME || 'user1');

  // ── signed in at the portal ────────────────────────────────────────────────
  await signInAtPortal(page, member);
  await expect(page.getByRole('button', { name: 'Sign out' })).toBeVisible();

  // ── the header leads to the account, and it says what the account owns ─────
  // All of this is rendered by the browser from the server's session, so nothing
  // below the header is covered by a contract test.
  await page.getByRole('link', { name: 'Account' }).click();
  await expect(page).toHaveURL(/kosmos\.local\/account$/);
  // Two addresses, two attributes: the username is the address Kosmos issued,
  // and `email` is the person's own, where a reset mail goes.
  await expect(page.locator('[data-address]')).toHaveText(member.username);
  // The configured address, not merely something non-empty: a page that showed
  // the login here would pass a weaker assertion while being wrong.
  await expect(page.locator('[data-recovery]')).toHaveText(process.env.KEYCLOAK_USER_EMAIL);
  await expect(page.locator('[data-site]')).toHaveText(`${slug}.kosmos.local`);
  await expect(page.locator('[data-site]')).toHaveAttribute(
    'href',
    `https://${slug}.kosmos.local/`,
  );
  await expect(page.locator('[data-git]')).toHaveText(`git.kosmos.local/${localPart(member.username)}/site`);
  await expect(page.locator('[data-admin]')).toHaveAttribute(
    'href',
    `https://${slug}.kosmos.local/admin/`,
  );

  // ── the forge: own repository and own organisation, no instance admin ──────
  await loginViaKeycloak(page, member);
  await expect(page).toHaveURL(/git\.kosmos\.local\/$/);

  const org = await page.goto(`https://git.kosmos.local/org/${localPart(member.username)}-org/dashboard`);
  expect(org.status()).toBe(200);
  await expect(page).not.toHaveURL(/user\/login/);

  const admin = await page.goto('https://git.kosmos.local/admin');
  expect(admin.status()).toBe(403);
  await expect(page.locator('body')).not.toContainText(/site administration/i);

  // ── own site's CMS ─────────────────────────────────────────────────────────
  await loginToCms(page, member, `${slug}.kosmos.local`);

  // Editing is what the CMS is for. The browser holds no forge credential: the
  // site server performs the write with its own, refusing anything outside this
  // site — so both halves are asserted here.
  const session = await page.request.get(`https://${slug}.kosmos.local/admin/auth/session`);
  expect(session.status()).toBe(200);
  const api = `https://${slug}.kosmos.local/admin/api/repos/${localPart(member.username)}/site/contents`;
  // A write must prove it came from this site.
  const write = { origin: `https://${slug}.kosmos.local` };

  // Without that proof the proxy refuses it, before the repository is touched.
  const refused = await page.request.post(`${api}/kosmos-probe.md`, {
    data: { content: Buffer.from('# probe\n').toString('base64'), message: 'test: no origin' },
    failOnStatusCode: false,
  });
  expect(refused.status()).toBe(403);
  // A refused write leaves nothing behind.
  const absent = await page.request.get(`${api}/kosmos-probe.md`);
  expect(absent.status()).toBe(404);

  const created = await page.request.post(`${api}/kosmos-write-probe.md`, {
    data: { content: Buffer.from('# probe\n').toString('base64'), message: 'test: write probe' },
    headers: write,
    failOnStatusCode: false,
  });
  expect([200, 201]).toContain(created.status());

  const removed = await page.request.delete(`${api}/kosmos-write-probe.md`, {
    data: { message: 'test: drop the probe', sha: (await created.json()).content.sha },
    headers: write,
    failOnStatusCode: false,
  });
  expect(removed.status()).toBe(200);

  // The proxy refuses a repository this session does not own.
  const foreign = await page.request.put(
    `https://${slug}.kosmos.local/admin/api/repos/kosmos-admin/site/contents/probe.md`,
    {
      data: { content: Buffer.from('x').toString('base64'), message: 'test: nope' },
      headers: write,
      failOnStatusCode: false,
    },
  );
  expect(foreign.status()).toBe(403);

  // ── admin panels: signed in, still refused ─────────────────────────────────
  for (const url of ['https://garage.kosmos.local/', 'https://traefik.kosmos.local/dashboard/']) {
    await page.goto(url);
    await expect(page).toHaveURL(/oauth2\/callback|garage\.kosmos\.local\/$|traefik\.kosmos\.local/, {
      timeout: 20_000,
    });
    await expect(page.locator('body')).toContainText(/403|forbidden/i);
  }

  // ── object storage: own bucket only ────────────────────────────────────────
  // The slug comes from the email, so it does not always match the login.
  const creds = s3Credentials(slug);
  const own = await listBucket(page.request, `user-${slug}`, creds);
  expect(own.status()).toBe(200);

  // The administrator's bucket is seeded from their configured login too, so a
  // deployment that renames it is not asked for a bucket that does not exist.
  const other = await listBucket(page.request, `user-${slugFor(credentials('admin').username)}`, creds);
  expect(other.status()).toBe(403);
});
