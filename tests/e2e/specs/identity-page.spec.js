// Persona: Member — the boundary at the identity page.
//
// Every persona spec signs in at `https://auth.talos-cloud.local` first, so the front
// door itself is covered there. What stays here is the distinction the page must
// keep: it is the *account* console, never the Keycloak administration console.
const { test, expect } = require('@playwright/test');
const { credentials } = require('../helpers/auth');

test('the identity page does not hand a member the keycloak console', async ({ page }) => {
  const member = credentials('user');

  // The console stays the master realm's, and a talos-cloud account is refused there.
  await page.goto('https://auth.talos-cloud.local/admin/');
  await page.fill('#username', member.username);
  await page.fill('#password', member.password);
  await page.click('#kc-login');
  await expect(page.locator('body')).toContainText(/invalid|incorrect|error/i, { timeout: 20_000 });
});
