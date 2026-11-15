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
  loginToKeycloak,
  slugFor,
} = require('../helpers/auth');
const { listBucket, s3Credentials } = require('../helpers/s3');

test('a member reaches their own surfaces and is refused the admin ones', async ({ page }) => {
  const member = credentials('user');
  const slug = slugFor(process.env.KEYCLOAK_USER_EMAIL || 'user1@kosmos.local');

  // ── own account ────────────────────────────────────────────────────────────
  await loginToKeycloak(page, member);
  await expect(page.getByRole('heading', { name: /personal info/i })).toBeVisible();

  // ── the forge: own repository and own organisation, no instance admin ──────
  await loginViaKeycloak(page, member);
  await expect(page).toHaveURL(/git\.kosmos\.local\/$/);

  const org = await page.goto(`https://git.kosmos.local/org/${member.username}-org/dashboard`);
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
  const api = `https://${slug}.kosmos.local/admin/api/repos/${member.username}/site/contents`;

  const created = await page.request.post(`${api}/kosmos-write-probe.md`, {
    data: { content: Buffer.from('# probe\n').toString('base64'), message: 'test: write probe' },
    failOnStatusCode: false,
  });
  expect([200, 201]).toContain(created.status());

  const removed = await page.request.delete(`${api}/kosmos-write-probe.md`, {
    data: { message: 'test: drop the probe', sha: (await created.json()).content.sha },
    failOnStatusCode: false,
  });
  expect(removed.status()).toBe(200);

  // The proxy refuses a repository this session does not own.
  const foreign = await page.request.put(
    `https://${slug}.kosmos.local/admin/api/repos/kosmos-admin/site/contents/probe.md`,
    { data: { content: Buffer.from('x').toString('base64'), message: 'test: nope' }, failOnStatusCode: false },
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

  const other = await listBucket(page.request, 'user-admin', creds);
  expect(other.status()).toBe(403);
});
