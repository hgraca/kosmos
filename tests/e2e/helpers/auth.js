// Sign-in helpers for the Kosmos e2e suite.
//
// Every login goes through Keycloak: the applications either have no local
// accounts at all (Forgejo) or none that the suite may use. Credentials come
// from `.env`, which the Makefile exports before invoking Playwright, so no
// password is ever written into the repository.

const { expect } = require('@playwright/test');

// Development runs on guessable credentials: every password is its username.
const isDev = (process.env.KOSMOS_ENV || 'dev') === 'dev';

function passwordFor(username, envVar) {
  return isDev ? username : process.env[envVar];
}

// The hostname and the bucket follow the email's local part, not the login.
function slugFor(email) {
  return String(email || '')
    .split('@')[0]
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-|-$/g, '');
}

function credentials(kind) {
  const realmAdmin = process.env.KEYCLOAK_REALM_ADMIN_USERNAME || 'kosmos-admin';
  const consoleAdmin = process.env.KEYCLOAK_ADMIN_USERNAME || 'admin';
  const user = process.env.KEYCLOAK_USER_USERNAME || 'user1';

  const map = {
    // The platform administrator: a user of the kosmos realm.
    admin: { username: realmAdmin, password: passwordFor(realmAdmin, 'KEYCLOAK_REALM_ADMIN_PASSWORD') },
    user: { username: user, password: passwordFor(user, 'KEYCLOAK_USER_PASSWORD') },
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
 * Signs in at the platform's identity page.
 *
 * Every persona starts here: `https://auth.kosmos.local` is the front door, and
 * a test that deep-links into an application or an account URL never exercises
 * it. The page lands on the `kosmos` account console, asking for credentials
 * only when there is no session yet.
 *
 * @param {import('@playwright/test').Page} page
 * @param {{username: string, password: string}} user
 */
async function signInAtIdentity(page, user) {
  await page.goto('https://auth.kosmos.local/');

  // The bare host redirects to the account console, which redirects again to the
  // realm's form when there is no session. Letting the chain settle means the URL
  // tells the truth, instead of racing a locator against a navigation.
  await page.waitForLoadState('networkidle').catch(() => {});

  if (/\/realms\/kosmos\/protocol\/openid-connect\/auth/.test(page.url())) {
    await page.fill('#username', user.username);
    await page.fill('#password', user.password);
    await page.click('#kc-login');
  }

  await expect(page.getByRole('heading', { name: /personal info/i })).toBeVisible({ timeout: 20_000 });
  await expect(page).toHaveURL(/\/realms\/kosmos\/account/);
}

/**
 * Signs in to an application through the Keycloak form, after signing in at the
 * identity page — the same journey a person makes.
 *
 * @param {import('@playwright/test').Page} page
 * @param {{username: string, password: string}} user
 * @param {{loginPath?: string}} [options]
 */
async function loginViaKeycloak(page, user, options = {}) {
  const loginPath = options.loginPath ?? '/user/login';

  await signInAtIdentity(page, user);

  await page.goto(`https://git.kosmos.local${loginPath}`);
  await page.getByRole('link', { name: /sign in with kosmos/i }).click();
  await page.waitForLoadState('domcontentloaded');

  // An existing session returns to the application without a form; a fresh one
  // shows it.
  if (await page.locator('#username').count()) {
    await page.fill('#username', user.username);
    await page.fill('#password', user.password);
    await page.click('#kc-login');
  }

  await expect(page).toHaveURL(/git\.kosmos\.local/, { timeout: 30_000 });
}

/**
 * Asserts the browser holds an authenticated session the application honours:
 * the login page bounces a signed-in user back to the landing page.
 */
async function expectSignedIn(page) {
  await page.goto('/user/login');
  await expect(page).toHaveURL(/git\.kosmos\.local\/$/);
}

/**
 * Opens a user's Decap CMS.
 *
 * The site server performs the OAuth exchange and hands Decap a token, so the
 * forge is asked for a login at most — never for consent to the application.
 *
 * @param {import('@playwright/test').Page} page
 * @param {{username: string, password: string}} user
 * @param {string} siteHost  e.g. "user1.kosmos.local"
 */
async function loginToCms(page, user, siteHost) {
  await page.goto(`https://${siteHost}/admin/`);

  // The shim redirects to the forge; without a forge session that is its login
  // page, which offers the identity provider.
  const entry = page.getByRole('link', { name: /sign in with kosmos/i });
  if (await entry.count()) {
    await entry.click();
    await page.waitForLoadState('domcontentloaded');
  }

  if (await page.locator('#username').count()) {
    await page.fill('#username', user.username);
    await page.fill('#password', user.password);
    await page.click('#kc-login');
  }

  // Consent is the symptom this replaced: fail loudly if it ever comes back.
  await expect(page.getByRole('heading', { name: /authorize/i })).toHaveCount(0, { timeout: 5_000 });

  // The collection list means the repository was opened.
  await expect(page.getByText(/pages/i).first()).toBeVisible({ timeout: 30_000 });
}

/**
 * Signs in to Keycloak's own account console — the identity page.
 */
async function loginToKeycloak(page, user) {
  await signInAtIdentity(page, user);
}

module.exports = {
  credentials,
  signInAtIdentity,
  loginViaKeycloak,
  loginToCms,
  loginToKeycloak,
  expectSignedIn,
  slugFor,
};

