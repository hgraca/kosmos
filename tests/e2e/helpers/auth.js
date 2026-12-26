// Sign-in helpers for the Talos Cloud e2e suite.
//
// Every login goes through Keycloak: the applications either have no local
// accounts at all (Forgejo) or none that the suite may use. Credentials come
// from `.env`, which the Makefile exports before invoking Playwright, so no
// password is ever written into the repository.

const { expect } = require('@playwright/test');

// A developer's own cluster runs on guessable credentials: every password is its
// username. Anything shared takes the password from `.env`.
const isLocal = (process.env.TALOS_CLOUD_ENV || 'local') === 'local';

function passwordFor(username, envVar) {
  return isLocal ? username : process.env[envVar];
}

// The login is the address Talos Cloud issued; the forge username and the hostname are
// its local part, which keeps dots that a slug would replace with dashes.
function localPart(login) {
  return String(login || '').split('@')[0];
}

// A site answers on its owner's login, and the bucket is named after it.
function slugFor(login) {
  return String(login || '')
    .split('@')[0]
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-|-$/g, '');
}

function credentials(kind) {
  const realmAdmin = process.env.KEYCLOAK_REALM_ADMIN_USERNAME || 'talos-cloud-admin@talos-cloud.local';
  const consoleAdmin = process.env.KEYCLOAK_ADMIN_USERNAME || 'admin';
  const user = process.env.KEYCLOAK_USER_USERNAME || 'user1@talos-cloud.local';
  const user2 = process.env.KEYCLOAK_USER2_USERNAME || 'user2@talos-cloud.local';

  const map = {
    // The platform administrator: a user of the talos-cloud realm.
    admin: { username: realmAdmin, password: passwordFor(realmAdmin, 'KEYCLOAK_REALM_ADMIN_PASSWORD') },
    user: { username: user, password: passwordFor(user, 'KEYCLOAK_USER_PASSWORD') },
    // A second ordinary member, to prove one account cannot write on another's.
    user2: { username: user2, password: passwordFor(user2, 'KEYCLOAK_USER2_PASSWORD') },
    // The master-realm console user: a different identity, a different realm.
    console: { username: consoleAdmin, password: passwordFor(consoleAdmin, 'KEYCLOAK_ADMIN_PASSWORD') },
  };
  const chosen = map[kind];
  if (!chosen) {
    throw new Error(`unknown credential kind: ${kind}`);
  }
  if (!chosen.username || !chosen.password) {
    throw new Error(`missing ${kind} credentials — .env must define them`);
  }
  return chosen;
}

/**
 * Opens the provider's sign-in page in the popup the header's button creates and
 * returns it, so a caller can drive a step the helpers do not know — an OTP
 * challenge, an enrolment, a password reset.
 *
 * @param {import('@playwright/test').Page} page
 * @returns {Promise<import('@playwright/test').Page>}
 */
async function openSignIn(page, open = null) {
  // The suite signs a browser in many times a minute from one address, which
  // can trip the portal's sign-in start limit; its 429 answers /login/start
  // with a retry-after. Two attempts bound the wait under the test timeout.
  const deadline = Date.now() + 90_000;
  for (let attempt = 0; attempt < 2; attempt += 1) {
    const context = page.context();
    let onResponse = () => {};
    const limited = new Promise((resolve) => {
      onResponse = (response) => {
        if (!/\/login\/start/.test(response.url()) || response.status() !== 429) return;
        const retryAfter = Number(response.headers()['retry-after']);
        const waitMs = Number.isFinite(retryAfter) && retryAfter > 0 ? retryAfter * 1000 + 1_000 : 61_000;
        resolve({ outcome: 'limited', waitMs });
      };
      context.on('response', onResponse);
    });
    const [popup] = await Promise.all([
      page.waitForEvent('popup'),
      open ? open() : page.getByRole('button', { name: 'Sign In' }).click(),
    ]);
    // The popup starts blank and navigates to the provider, so wait for the form
    // rather than for its first load: the login form is server-rendered, and
    // waiting for every asset makes a slow load look like a failed sign-in.
    const remaining = Math.max(5_000, Math.min(60_000, deadline - Date.now()));
    const reached = popup
      .waitForURL(
        /auth\.talos-cloud\.local\/realms\/talos-cloud\//,
        { waitUntil: 'domcontentloaded', timeout: remaining },
      )
      .then(() => ({ outcome: 'ok' }), () => ({ outcome: 'timeout' }));
    // A 429 commits /login/start as the page; a real start redirects to the
    // provider without committing it. 61s covers the limiter's 60s window.
    const committed = popup
      .waitForURL(/\/login\/start/, { waitUntil: 'commit', timeout: 15_000 })
      .then(() => ({ outcome: 'limited', waitMs: 61_000 }))
      .catch(() => new Promise(() => {}));
    const result = await Promise.race([reached, limited, committed]);
    context.off('response', onResponse);
    if (result.outcome === 'ok') return popup;
    await popup.close().catch(() => {});
    if (result.outcome === 'timeout') {
      throw new Error('the sign-in popup did not reach the identity provider');
    }
    if (attempt === 1 || Date.now() + result.waitMs + 10_000 > deadline) break;
    await new Promise((resolve) => setTimeout(resolve, result.waitMs));
  }
  throw new Error('the sign-in popup never reached the identity provider');
}

/**
 * Signs in at the portal, the way a person does: the `Sign In` button on
 * `talos-cloud.local` opens the identity provider in a popup, and the popup hands the
 * result back to the page that opened it.
 *
 * Every persona starts here: the portal is the front door, and one sign-in is
 * what lets every other application recognise the browser.
 *
 * @param {import('@playwright/test').Page} page
 * @param {{username: string, password: string}} user
 */
async function signInAtPortal(page, user) {
  await page.goto('https://talos-cloud.local/');

  // The header asks the server whether a session exists; wait for that answer
  // to paint one of the two header states before deciding whether this browser
  // needs the provider at all, so a persona spec can sign in here and again
  // through `loginViaKeycloak` harmlessly. Network-idle never fires on the
  // homepage because the tester-signup check leaves its response body unread.
  const signIn = page.getByRole('button', { name: 'Sign In' });
  const signUp = page.getByRole('link', { name: 'Sign Up' });
  const account = page.getByRole('button', { name: 'Account and apps' });
  await signIn.or(account).first().waitFor({ timeout: 20_000 });
  if (await account.isVisible()) return;

  await expect(signIn).toBeVisible();
  await expect(signUp).toBeVisible();

  const popup = await openSignIn(page);
  await popup.fill('#username', user.username);
  await popup.fill('#password', user.password);
  await popup.click('#kc-login');

  // The header is the proof: it only swaps once the popup has reported back.
  await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible({
    timeout: 30_000,
  });
  await expect(signIn).toHaveCount(0);
  await expect(signUp).toHaveCount(0);
}

/**
 * Opens the member menu in the header — the single control a signed-in member
 * gets, holding the platform's apps and the way out.
 *
 * @param {import('@playwright/test').Page} page
 */
async function openAccountMenu(page) {
  const toggle = page.getByRole('button', { name: 'Account and apps' });
  if ((await toggle.getAttribute('aria-expanded')) !== 'true') await toggle.click();
  await expect(page.locator('[data-account-menu]')).toBeVisible();
}

/**
 * Signs out at the portal the way a member does: through the header's menu.
 *
 * @param {import('@playwright/test').Page} page
 */
async function signOutAtPortal(page) {
  await openAccountMenu(page);
  await page.getByRole('button', { name: 'Sign out' }).click();
  await expect(page.getByRole('button', { name: 'Sign In' })).toBeVisible({ timeout: 30_000 });
}

/**
 * Signs in at the portal, then opens the forge and asserts it signs the browser
 * in from that session — no form, no click left over.
 *
 * @param {import('@playwright/test').Page} page
 * @param {{username: string, password: string}} user
 */
async function loginViaKeycloak(page, user) {
  await signInAtPortal(page, user);

  // Forge sends anonymous visits to the provider;
  // the portal session answers silently if present.
  await page.goto('https://git.talos-cloud.local/');
  if (await page.locator('#username').count()) {
    await page.fill('#username', user.username);
    await page.fill('#password', user.password);
    await page.click('#kc-login');
  }

  await expect(page).toHaveURL(/^https:\/\/git\.talos-cloud\.local\/$/, { timeout: 30_000 });
  await expect(page.getByRole('link', { name: /^sign in$/i })).toHaveCount(0);
}

/**
 * Asserts the browser holds an authenticated session the application honours:
 * the forge lands a signed-in user on the dashboard.
 */
async function expectSignedIn(page) {
  await page.goto('https://git.talos-cloud.local/');
  await expect(page).toHaveURL(/^https:\/\/git\.talos-cloud\.local\/$/);
  await expect(page.getByRole('link', { name: /^sign in$/i })).toHaveCount(0);
}

/**
 * Opens a user's Decap CMS.
 *
 * The CMS signs in at the identity provider directly, so this is the platform's
 * own login — no forge page, and no consent to an application.
 *
 * @param {import('@playwright/test').Page} page
 * @param {{username: string, password: string}} user
 * @param {string} siteHost  e.g. "user1.talos-cloud.local"
 */
async function loginToCms(page, user, siteHost) {
  // The /admin/ page is a 200 shim whose script replaces the page with
  // /admin/auth/start; that start shares the sign-in limit and answers 429.
  for (let attempt = 0; attempt < 2; attempt += 1) {
    let waitMs = null;
    const onResponse = (response) => {
      if (!/\/admin\/auth\/start/.test(response.url()) || response.status() !== 429) return;
      const retryAfter = Number(response.headers()['retry-after']);
      waitMs = Number.isFinite(retryAfter) && retryAfter > 0 ? retryAfter * 1000 + 1_000 : 61_000;
    };
    page.on('response', onResponse);
    await page.goto(`https://${siteHost}/admin/`);
    const reached = await Promise.race([
      page
        .waitForURL(/\/protocol\/openid-connect\/auth/, { waitUntil: 'domcontentloaded', timeout: 15_000 })
        .then(() => 'provider', () => 'timeout'),
      page
        .waitForURL(/\/admin\/auth\/start/, { waitUntil: 'commit', timeout: 15_000 })
        .then(() => 'limited', () => 'timeout'),
      expect(page.getByText(/pages/i).first())
        .toBeVisible({ timeout: 15_000 })
        .then(() => 'signed-in', () => 'timeout'),
    ]);
    page.off('response', onResponse);
    if (reached === 'signed-in') break;
    if (reached === 'limited') {
      if (attempt === 1) throw new Error('the CMS sign-in is rate limited');
      await new Promise((resolve) => setTimeout(resolve, waitMs ?? 61_000));
      continue;
    }
    if (reached !== 'provider') throw new Error('the CMS sign-in did not reach the provider');
    await page.waitForLoadState('domcontentloaded').catch(() => {});
    await page.fill('#username', user.username);
    await page.fill('#password', user.password);
    await page.click('#kc-login');
    break;
  }

  // The collection list means the repository was opened.
  await expect(page.getByText(/pages/i).first()).toBeVisible({ timeout: 30_000 });
}

module.exports = {
  credentials,
  openSignIn,
  signInAtPortal,
  openAccountMenu,
  signOutAtPortal,
  loginViaKeycloak,
  loginToCms,
  expectSignedIn,
  slugFor,
  localPart,
};

