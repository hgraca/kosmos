// Persona: Platform admin — the page-view usage report.
//
// The portal records its own served pages; the collector rolls up the ingress
// log for the other apps. Only talos-cloud-admins may read the report.
const { test, expect } = require('@playwright/test');
const { credentials, signInAtPortal, signOutAtPortal } = require('../helpers/auth');

test('the usage report counts views and stays admin-only', async ({ page, browser }) => {
  const admin = credentials('admin');
  const member = credentials('user');

  // A signed-out visitor reads the portal home page and is refused the report.
  const visitor = await browser.newContext({ ignoreHTTPSErrors: true });
  const visitorPage = await visitor.newPage();
  await visitorPage.goto('https://talos-cloud.local/');
  await expect(visitorPage.getByRole('link', { name: 'Sign Up' })).toBeVisible();
  const anonymous = await visitorPage.request.get('https://talos-cloud.local/backoffice/usage/report');
  expect(anonymous.status()).toBe(401);
  await visitor.close();

  // The admin signs in, reads a member page, then opens the report.
  await signInAtPortal(page, admin);
  await page.goto('https://talos-cloud.local/account');
  await expect(page.getByRole('heading', { name: 'Your account', exact: true })).toBeVisible();

  // The view is recorded in the background: poll until it lands.
  await expect(async () => {
    const answer = await page.request.get('https://talos-cloud.local/backoffice/usage/report?days=30');
    expect(answer.status()).toBe(200);
    const body = await answer.json();
    const views = body.days.reduce((sum, day) => sum + day.views, 0);
    expect(views).toBeGreaterThan(0);
    expect(body.members.some((entry) => entry.login === admin.username)).toBe(true);
  }).toPass({ timeout: 15_000 });

  await page.goto('https://talos-cloud.local/backoffice/usage');
  await expect(page.getByRole('heading', { name: 'Usage', exact: true })).toBeVisible();
  await expect(page.locator('[data-current-app]')).toHaveText('Backoffice');
  await expect(page.locator('[data-usage-content]')).toBeVisible();
  await expect(page.locator('[data-usage-chart] [data-bar]')).toHaveCount(30);
  // The same series is a table, so the chart values are available to assistive tech.
  await expect(page.locator('[data-usage-series] tr')).toHaveCount(30);
  await expect(page.locator('[data-total-views]')).not.toHaveText('0');
  await expect(page.locator('[data-usage-members]')).toContainText(admin.username);

  // The host selector offers the hosts the rollups know and filters the report.
  await page.locator('#usage-host').selectOption('talos-cloud.local');
  await expect(page.locator('[data-usage-hosts]')).toContainText('talos-cloud.local');
  await expect(page.locator('[data-usage-paths] tr').first()).toBeVisible();
  // Operator surfaces are never part of the report.
  await expect(page.locator('[data-usage-paths]')).not.toContainText('backoffice');
  await expect(page.locator('[data-usage-paths]')).not.toContainText('/admin');

  // A shorter range redraws the chart with one bar per day.
  await page.locator('#usage-days').selectOption('7');
  await expect(page.locator('[data-usage-chart] [data-bar]')).toHaveCount(7);
  await expect(page.locator('[data-usage-series] tr')).toHaveCount(7);

  // A bad range is refused with a sentence, not a bare key.
  const bad = await page.request.get('https://talos-cloud.local/backoffice/usage/report?days=many');
  expect(bad.status()).toBe(400);
  expect((await bad.json()).error).toContain('whole number of days');

  // Signing out wipes the page: no report data stays in the DOM.
  await signOutAtPortal(page);
  await expect(page.locator('[data-forbidden]')).toBeVisible();
  await expect(page.locator('[data-usage-content]')).toBeHidden();
  await expect(page.locator('[data-usage-paths] tr')).toHaveCount(0);

  // A member signed in at the portal is refused the report.
  const memberContext = await browser.newContext({ ignoreHTTPSErrors: true });
  const memberPage = await memberContext.newPage();
  await signInAtPortal(memberPage, member);
  const refused = await memberPage.request.get('https://talos-cloud.local/backoffice/usage/report');
  expect(refused.status()).toBe(403);
  await memberPage.goto('https://talos-cloud.local/backoffice/usage');
  await expect(memberPage.locator('[data-forbidden]')).toBeVisible();
  await expect(memberPage.locator('[data-usage-content]')).toBeHidden();
  await memberContext.close();

  // An auth failure on a report reload clears the rendered report, not just
  // paints an error over stale rows.
  const expiredContext = await browser.newContext({ ignoreHTTPSErrors: true });
  const expiredPage = await expiredContext.newPage();
  await signInAtPortal(expiredPage, admin);
  await expiredPage.goto('https://talos-cloud.local/backoffice/usage');
  await expect(expiredPage.locator('[data-usage-content]')).toBeVisible();
  await expect(expiredPage.locator('[data-usage-paths] tr').first()).toBeVisible();
  await expiredContext.clearCookies();
  await expiredPage.locator('#usage-days').selectOption('7');
  await expect(expiredPage.locator('[data-forbidden]')).toBeVisible();
  await expect(expiredPage.locator('[data-usage-content]')).toBeHidden();
  await expect(expiredPage.locator('[data-usage-paths] tr')).toHaveCount(0);
  await expiredContext.close();
});
