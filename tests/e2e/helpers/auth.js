// Sign-in helpers for the Kosmos e2e suite.
//
// Every login goes through Keycloak: the applications either have no local
// accounts at all (Forgejo) or none that the suite may use. Credentials come
// from `.env`, which the Makefile exports before invoking Playwright, so no
// password is ever written into the repository.

const { expect } = require('@playwright/test');

function credentials(kind) {
  const map = {
    admin: {
      username: process.env.KEYCLOAK_REALM_ADMIN_USERNAME || process.env.KEYCLOAK_ADMIN_USERNAME,
      password: process.env.KEYCLOAK_ADMIN_PASSWORD,
    },
    user: {
      username: process.env.KEYCLOAK_USER_USERNAME,
      password: process.env.KEYCLOAK_USER_PASSWORD,
    },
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
 * Signs in to an application through the Keycloak form.
 *
 * @param {import('@playwright/test').Page} page
 * @param {{username: string, password: string}} user
 * @param {{loginPath?: string}} [options]
 */
async function loginViaKeycloak(page, user, options = {}) {
  const loginPath = options.loginPath ?? '/user/login';

  await page.goto(loginPath);
  await page.getByRole('link', { name: /sign in with keycloak/i }).click();

  // The browser is now on the identity provider: a different origin, so this
  // also proves the OIDC redirect and the locally-trusted TLS chain.
  await expect(page).toHaveURL(/keycloak\.kosmos\.local\/realms\/kosmos\//);

  await page.fill('#username', user.username);
  await page.fill('#password', user.password);
  await page.click('#kc-login');

  await expect(page).toHaveURL(/forgejo\.kosmos\.local/, { timeout: 30_000 });
}

/**
 * Asserts the browser holds an authenticated session the application honours:
 * the login page bounces a signed-in user back to the landing page.
 */
async function expectSignedIn(page) {
  await page.goto('/user/login');
  await expect(page).toHaveURL(/forgejo\.kosmos\.local\/$/);
}

module.exports = { credentials, loginViaKeycloak, expectSignedIn };
