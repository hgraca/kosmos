// Persona: Platform admin — `talos-cloud-admin`, the `talos-cloud-admins` group.
//
// The only non-realm persona that reaches the administration surfaces: the
// storage console, the ingress dashboard and the forge's instance admin. It
// still cannot open the Keycloak console, which belongs to the master realm.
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

test('the platform admin reaches the panels and owns the forge', async ({ page }) => {
  const admin = credentials('admin');

  // ── signed in at the portal ────────────────────────────────────────────────
  await signInAtPortal(page, admin);
  await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible();

  // ── the backoffice: only talos-cloud-admins see the tile and its data ───────────
  await openAccountMenu(page);
  const backofficeTile = page.getByRole('link', { name: 'Backoffice', exact: true });
  await expect(backofficeTile).toBeVisible();
  await backofficeTile.click();
  await expect(page).toHaveURL(/talos-cloud\.local\/backoffice$/);
  await expect(page.getByRole('heading', { name: 'Vouchers', exact: true })).toBeVisible();
  await expect(page.locator('[data-current-app]')).toHaveText('Backoffice');

  // Mint 31 codes so the 30-row page can be exercised end to end.
  await page.locator('#voucher-count').fill('31');
  await page.getByRole('button', { name: 'Create vouchers' }).click();
  await expect(page.locator('[data-create-note]')).toHaveText('Created 31 vouchers.');
  const createdCodes = await page.locator('[data-created-list] [data-code]').allTextContents();
  expect(createdCodes).toHaveLength(31);
  expect(new Set(createdCodes).size).toBe(31);
  for (const code of createdCodes) {
    expect(code).toMatch(
      /^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/,
    );
  }
  await expect(page.locator('[data-results-body] tr')).toHaveCount(30);
  await expect(page.locator('[data-page-label]')).toContainText('Page 1 of');
  await expect(page.locator('[data-prev]')).toBeDisabled();
  await expect(page.locator('[data-next]')).toBeEnabled();

  const sorted = [...createdCodes].sort((a, b) => (a < b ? 1 : -1));
  const oldest = sorted[sorted.length - 1];
  await page.locator('[data-next]').click();
  await expect(page.locator('[data-page-label]')).toContainText('Page 2 of');
  await expect(page.locator('[data-prev]')).toBeEnabled();
  await expect(page.locator('[data-results-body] tr').first()).toContainText(oldest);

  // Query by voucher id finds exactly that row.
  await page.locator('#voucher-id').fill(sorted[0]);
  await page.getByRole('button', { name: 'Search' }).click();
  await expect(page.locator('[data-results-body] tr')).toHaveCount(1);
  await expect(page.locator('[data-results-body]')).toContainText(sorted[0]);
  await expect(page.locator('[data-results-body]')).toContainText('Not used');

  // A user id with no voucher answers an empty result, not an error.
  await page.locator('#voucher-id').fill('');
  await page.locator('#voucher-user').fill('0193a5c4-7b1e-7c2a-8f00-abcdef123456');
  await page.getByRole('button', { name: 'Search' }).click();
  await expect(page.locator('[data-results-empty]')).toBeVisible();
  await expect(page.locator('[data-results-body] tr')).toHaveCount(0);

  // Clear filters resets every field.
  await page.getByRole('button', { name: 'Clear filters' }).click();
  await expect(page.locator('#voucher-id')).toHaveValue('');
  await expect(page.locator('#voucher-user')).toHaveValue('');
  await expect(page.locator('#voucher-state')).toHaveValue('all');

  // The state filter narrows the row just minted, not the shared table.
  await page.locator('#voucher-id').fill(sorted[0]);
  await page.locator('#voucher-state').selectOption('used');
  await page.getByRole('button', { name: 'Search' }).click();
  await expect(page.locator('[data-results-empty]')).toBeVisible();
  await expect(page.locator('[data-results-body] tr')).toHaveCount(0);
  await page.locator('#voucher-state').selectOption('unused');
  await page.getByRole('button', { name: 'Search' }).click();
  await expect(page.locator('[data-results-body] tr')).toHaveCount(1);
  await expect(page.locator('[data-results-body]')).toContainText(sorted[0]);

  // An invalid filter answers 400 with a sentence, not a bare field key.
  const badFilter = await page.request.get(
    'https://talos-cloud.local/backoffice/vouchers?id=not-a-uuid',
  );
  expect(badFilter.status()).toBe(400);
  expect((await badFilter.json()).error).toContain('voucher id');

  // ── the compliance profile: info callouts, round-trip and narrow reflow ────
  await page.getByRole('link', { name: 'Compliance', exact: true }).click();
  await expect(page).toHaveURL(/talos-cloud\.local\/backoffice\/compliance$/);
  await expect(page.getByRole('heading', { name: 'Compliance profile', exact: true })).toBeVisible();
  await expect(page.locator('[data-current-app]')).toHaveText('Backoffice');
  await expect(page.locator('[data-compliance-content]')).toBeVisible();

  const controllerField = page.locator('#compliance-controller_identity');
  await expect(controllerField).not.toHaveValue('');
  await expect(page.locator('#compliance-privacy_contact')).not.toHaveValue('');

  // Each input carries its own (i) control; clicking opens its explanation.
  const infoButton = page.getByRole('button', {
    name: 'More information about Controller identity',
  });
  const infoPanel = page.locator('#info-controller_identity');
  await expect(infoPanel).toBeHidden();
  await infoButton.click();
  await expect(infoButton).toHaveAttribute('aria-expanded', 'true');
  await expect(infoPanel).toBeVisible();
  await expect(infoPanel).toContainText('Legal name, registered address and contact email');
  await page.keyboard.press('Escape');
  await expect(infoPanel).toBeHidden();

  // At a narrow viewport the callout is clamped inside the page.
  await page.setViewportSize({ width: 390, height: 800 });
  const narrowButton = page.getByRole('button', {
    name: 'More information about EU establishment / representative',
  });
  const narrowPanel = page.locator('#info-eu_representative');
  await narrowButton.click();
  await expect(narrowPanel).toBeVisible();
  const narrowBox = await narrowPanel.boundingBox();
  expect(narrowBox).not.toBeNull();
  if (narrowBox) {
    expect(narrowBox.x).toBeGreaterThanOrEqual(0);
    expect(narrowBox.x + narrowBox.width).toBeLessThanOrEqual(390);
  }
  await narrowButton.click();
  await expect(narrowPanel).toBeHidden();
  await page.setViewportSize({ width: 1280, height: 720 });

  // Saving persists across a reload; the snapshot is restored and checked.
  const snapshot = await controllerField.inputValue();
  const edited = `Talos Cloud B.V. (e2e ${Date.now()})`;
  await controllerField.fill(edited);
  await page.getByRole('button', { name: 'Save profile' }).click();
  await expect(page.locator('[data-profile-note]')).toHaveText('Profile saved.');
  await page.reload();
  await expect(page.locator('#compliance-controller_identity')).toHaveValue(edited);
  await page.locator('#compliance-controller_identity').fill(snapshot);
  await page.getByRole('button', { name: 'Save profile' }).click();
  await expect(page.locator('[data-profile-note]')).toHaveText('Profile saved.');
  await page.reload();
  await expect(page.locator('#compliance-controller_identity')).toHaveValue(snapshot);
  await expect(page.locator('[data-profile-updated]')).toContainText(admin.username);

  // Back to the vouchers page for the sign-out wipe check.
  await page.getByRole('link', { name: 'Vouchers', exact: true }).click();
  await expect(page).toHaveURL(/talos-cloud\.local\/backoffice$/);
  await expect(page.getByRole('heading', { name: 'Vouchers', exact: true })).toBeVisible();
  await expect(page.locator('[data-vouchers-content]')).toBeVisible();

  // Signing out wipes the page: no voucher rows or minted codes stay in the DOM.
  await signOutAtPortal(page);
  await expect(page.locator('[data-forbidden]')).toBeVisible();
  await expect(page.locator('[data-vouchers-content]')).toBeHidden();
  await expect(page.locator('[data-results-body] tr')).toHaveCount(0);
  await expect(page.locator('[data-created-list] li')).toHaveCount(0);

  // ── the forge: instance administrator and org owner ───────────────────────
  await loginViaKeycloak(page, admin);
  await expect(page).toHaveURL(/git\.talos-cloud\.local\/$/);

  const instance = await page.goto('https://git.talos-cloud.local/admin');
  expect(instance.status()).toBe(200);
  await expect(page.locator('body')).toContainText(/site administration/i);

  // An action, not just the panel: the user table is the instance administrator's
  // view, and it lists the accounts the seed created.
  await page.goto('https://git.talos-cloud.local/admin/users');
  await expect(page.locator('body')).toContainText(/user1/i, { timeout: 20_000 });
  await expect(page.locator('body')).toContainText(/user2/i);

  await page.goto(`https://git.talos-cloud.local/org/${localPart(admin.username)}-org/dashboard`);
  await expect(page).not.toHaveURL(/user\/login/);

  // ── own site's CMS, and the platform's own site ────────────────────────────
  await loginToCms(page, admin, `${slugFor(admin.username)}.talos-cloud.local`);
  await loginToCms(page, admin, 'talos-cloud.local');

  // The platform page is one editable document: open it and expect its form, so
  // a collection the CMS cannot read fails here rather than on a first edit.
  await page.getByText(/home page/i).first().click();
  await expect(page.getByText(/key numbers/i).first()).toBeVisible({ timeout: 20_000 });

  // ── the storage console, through the group gate ────────────────────────────
  await page.goto('https://garage.talos-cloud.local/');
  await expect(page.getByText(/dashboard/i).first()).toBeVisible({ timeout: 30_000 });
  await expect(page.locator('body')).not.toContainText(/403|forbidden/i);

  // ── the ingress dashboard, through the same identity ───────────────────────
  await page.goto('https://traefik.talos-cloud.local/dashboard/');
  await expect(page.getByText(/routers/i).first()).toBeVisible({ timeout: 30_000 });

  // ── but not the Keycloak console: that is the master realm's ───────────────
  // The console authenticates against `master`, where this account does not
  // exist, so the login is refused rather than granted.
  await page.goto('https://auth.talos-cloud.local/admin/');
  await page.fill('#username', admin.username);
  await page.fill('#password', admin.password);
  await page.click('#kc-login');
  await expect(page.locator('body')).toContainText(/invalid|incorrect|error/i, { timeout: 20_000 });
});
