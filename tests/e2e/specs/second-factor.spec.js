// The second factor is a six-digit code from an authenticator app.
//
// Setting it up arms the provider's own CONFIGURE_TOTP required action for the
// signed-in portal subject and opens its enrolment page in a popup: the active
// SSO session shows it immediately, with the QR code and the manual key. This
// spec reads that secret and answers the challenge the way an app would, and
// asserts the code is *demanded* — the password alone stops here.
//
// The provider refuses a code it has already seen: a used code is spent for
// `period × (2 × lookAheadWindow + 1)` seconds unless the policy makes codes
// reusable. So the challenge takes a code from a later window than the one that
// enrolled, and only submits with enough of that window left to finish.
const { test, expect } = require('@playwright/test');
const { credentials, openSignIn, signInAtPortal, signOutAtPortal } = require('../helpers/auth');
const { ensureAccount, requiredActions } = require('../helpers/keycloak-admin');
const { totp } = require('../helpers/totp');

const PERIOD = 30_000;

const personas = [
  { kind: 'user', who: 'a member' },
  { kind: 'admin', who: 'the platform admin' },
];

// Waits for a window whose code the provider has not seen, and that leaves room
// to submit inside it: a code is single-use, and a submit that crosses the
// boundary belongs to no window the provider accepts.
async function unusedCode(secret, spent) {
  const deadline = Date.now() + 4 * PERIOD;
  for (;;) {
    const intoWindow = Date.now() % PERIOD;
    if (intoWindow < PERIOD - 5_000) {
      const code = totp(secret);
      if (!spent.includes(code)) return code;
    }
    if (Date.now() > deadline) throw new Error('no unused code window became available');
    await new Promise((resolve) => setTimeout(resolve, PERIOD - intoWindow + 500));
  }
}

for (const persona of personas) {
  test(`${persona.who} enrols a TOTP second factor and must present a code`, async ({
    page,
    context,
    request,
  }) => {
    // Two sign-ins plus a possible wait for a fresh code window.
    test.setTimeout(300_000);

    const account = credentials(persona.kind);
    const flows = [];

    // A previous run may have died before its own cleanup.
    await ensureAccount(request, account);

    const captureFlow = async (response) => {
      if (!response.url().includes('/account/second-factor/start')) return;
      const body = await response.json().catch(() => null);
      if (body && body.flow) flows.push(body.flow);
    };
    try {
      page.on('response', captureFlow);
      await signInAtPortal(page, account);
      await page.goto('https://talos-cloud.local/account');

      // ── cancelling the popup leaves the page usable ────────────────────────
      let starts = 0;
      const countStart = (req) => {
        if (req.url().includes('/login/start')) starts += 1;
      };
      context.on('request', countStart);
      let opens = 0;
      const cancelling = await openSignIn(page, () => {
        opens += 1;
        return page.locator('[data-second-factor]').dblclick();
      });
      await expect(cancelling.locator('#kc-totp-settings-form')).toBeVisible({ timeout: 30_000 });
      expect(starts).toBe(opens);
      context.off('request', countStart);
      await cancelling.close();
      await page.bringToFront();
      await expect(page.locator('[data-second-factor-note]')).toContainText(/nothing was changed/i, {
        timeout: 30_000,
      });
      await expect(page.locator('[data-second-factor]')).toBeEnabled();
      await expect
        .poll(async () => (await requiredActions(request, account)).includes('CONFIGURE_TOTP'))
        .toBe(false);

      // ── the account page opens the provider's own enrolment page ───────────
      const enrolment = await openSignIn(page, () => page.locator('[data-second-factor]').click());
      await expect(enrolment.locator('#kc-totp-settings-form')).toBeVisible({ timeout: 30_000 });

      // The default mode shows the QR code; manual mode reveals the key.
      await expect(enrolment.locator('#kc-totp-secret-qr-code')).toBeVisible();
      await enrolment.locator('#mode-manual').click();
      const secret = (await enrolment.locator('#kc-totp-secret-key').textContent()).trim();
      expect(secret).toMatch(/^[A-Z2-7 ]+$/i);

      const enrolling = await unusedCode(secret, []);
      await enrolment.fill('#totp', enrolling);
      await enrolment.fill('#userLabel', 'e2e authenticator');
      await enrolment.click('#saveTOTPBtn');
      await expect(page.locator('[data-second-factor-note]')).toContainText(/set up/i, {
        timeout: 30_000,
      });
      await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible();

      // ── the factor is now demanded: the password alone stops here ──────────
      await signOutAtPortal(page);
      const challenged = await openSignIn(page);
      await challenged.fill('#username', account.username);
      await challenged.fill('#password', account.password);
      await challenged.click('#kc-login');
      await expect(challenged.locator('#kc-otp-login-form')).toBeVisible({ timeout: 30_000 });
      await expect(page.getByRole('button', { name: 'Account and apps' })).toHaveCount(0);

      // ── and a code from the app completes the sign-in ──────────────────────
      await challenged.fill('#otp', await unusedCode(secret, [enrolling]));
      await challenged.click('#kc-login');
      await expect(page.getByRole('button', { name: 'Account and apps' })).toBeVisible({
        timeout: 30_000,
      });
    } finally {
      page.off('response', captureFlow);
      for (const flow of flows) {
        await request
          .post('https://talos-cloud.local/account/second-factor/cancel', {
            headers: { origin: 'https://talos-cloud.local' },
            form: { flow },
          })
          .catch(() => {});
      }
      // Undo everything this test armed — an OTP credential, a password, any
      // required action — on an account the rest of the suite shares.
      await ensureAccount(request, account);
    }
  });
}

test('the action is bound to the portal subject and each flow has its own state', async ({
  page,
  request,
}) => {
  const account = credentials('user');
  const flows = [];
  await ensureAccount(request, account);
  try {
    await signInAtPortal(page, account);
    const portalCookies = (await page.context().cookies('https://talos-cloud.local'))
      .map((cookie) => `${cookie.name}=${cookie.value}`)
      .join('; ');
    // /login/start shares the 20/min sign-in start limiter; wait a 429 out once.
    const getStart = async (url, options) => {
      let response = await request.get(url, options);
      if (response.status() === 429) {
        const retryAfter = Number(response.headers()['retry-after'] || 60);
        await new Promise((resolve) => setTimeout(resolve, retryAfter * 1000 + 1_000));
        response = await request.get(url, options);
      }
      return response;
    };
    const start = async (query = '') => {
      const prepared = await request.post('https://talos-cloud.local/account/second-factor/start', {
        headers: { cookie: portalCookies, origin: 'https://talos-cloud.local' },
        maxRedirects: 0,
      });
      expect(prepared.status()).toBe(200);
      const flow = (await prepared.json()).flow;
      flows.push(flow);
      const response = await getStart(
        `https://talos-cloud.local/login/start?kc_action=CONFIGURE_TOTP&flow=${encodeURIComponent(flow)}${query}`,
        { headers: { cookie: portalCookies }, maxRedirects: 0 },
      );
      expect(response.status()).toBe(302);
      const location = new URL(response.headers().location);
      return {
        location,
        state: location.searchParams.get('state'),
        cookie: response.headers()['set-cookie'].split(';')[0],
        flow,
      };
    };

    // An action flow needs a portal session to bind to.
    const anonymous = await getStart('https://talos-cloud.local/login/start?kc_action=CONFIGURE_TOTP', {
      maxRedirects: 0,
    });
    expect(anonymous.status()).toBe(400);
    const anonymousStart = await request.post(
      'https://talos-cloud.local/account/second-factor/start',
      { headers: { origin: 'https://talos-cloud.local' }, maxRedirects: 0 },
    );
    expect(anonymousStart.status()).toBe(401);

    const first = await start();
    expect(first.location.searchParams.get('kc_action')).toBeNull();
    expect(first.cookie).toContain(`talos_cloud_login_state_${first.state}=CONFIGURE_TOTP.`);
    expect(await requiredActions(request, account)).toContain('CONFIGURE_TOTP');

    // A second concurrent flow gets its own state and cookie.
    const second = await start();
    expect(second.state).not.toBe(first.state);
    expect(second.cookie).toContain(`talos_cloud_login_state_${second.state}=CONFIGURE_TOTP.`);
    expect(await requiredActions(request, account)).toContain('CONFIGURE_TOTP');

    // A state that belongs to no flow is refused before anything changes.
    const stale = await request.get('https://talos-cloud.local/login/callback?state=wrong', {
      headers: { cookie: `${portalCookies}; ${first.cookie}; ${second.cookie}` },
      maxRedirects: 0,
    });
    expect(stale.status()).toBe(400);
    expect(await requiredActions(request, account)).toContain('CONFIGURE_TOTP');

    // A cancellation naming another action is refused; the other flow keeps its hold.
    const wrongAction = await request.get(
      `https://talos-cloud.local/login/callback?state=${second.state}&kc_action=UPDATE_PASSWORD&kc_action_status=cancelled`,
      { headers: { cookie: `${portalCookies}; ${second.cookie}` }, maxRedirects: 0 },
    );
    expect(wrongAction.status()).toBe(502);
    expect(await requiredActions(request, account)).toContain('CONFIGURE_TOTP');

    // Cancelling the remaining flow releases the last hold on the action.
    const cancelFirst = await request.get(
      `https://talos-cloud.local/login/callback?state=${first.state}&kc_action=CONFIGURE_TOTP&kc_action_status=cancelled`,
      { headers: { cookie: `${portalCookies}; ${first.cookie}` }, maxRedirects: 0 },
    );
    expect(cancelFirst.status()).toBe(200);
    await expect
      .poll(async () => (await requiredActions(request, account)).includes('CONFIGURE_TOTP'))
      .toBe(false);
    const replay = await getStart(
      `https://talos-cloud.local/login/start?kc_action=CONFIGURE_TOTP&flow=${encodeURIComponent(first.flow)}`,
      { headers: { cookie: portalCookies }, maxRedirects: 0 },
    );
    expect(replay.status()).toBe(400);

    // A provider error clears the armed action and reports failure.
    const errorFlow = await start();
    const errored = await request.get(
      `https://talos-cloud.local/login/callback?state=${errorFlow.state}&kc_action=CONFIGURE_TOTP&kc_action_status=error`,
      { headers: { cookie: `${portalCookies}; ${errorFlow.cookie}` }, maxRedirects: 0 },
    );
    expect(errored.status()).toBe(502);
    await expect
      .poll(async () => (await requiredActions(request, account)).includes('CONFIGURE_TOTP'))
      .toBe(false);

    // A provider cancellation reports cancellation and clears the action.
    const cancelFlow = await start();
    const cancelled = await request.get(
      `https://talos-cloud.local/login/callback?state=${cancelFlow.state}&kc_action=CONFIGURE_TOTP&kc_action_status=cancelled`,
      { headers: { cookie: `${portalCookies}; ${cancelFlow.cookie}` }, maxRedirects: 0 },
    );
    expect(cancelled.status()).toBe(200);
    expect(await cancelled.text()).toContain('Cancelled. Nothing was changed.');
    await expect
      .poll(async () => (await requiredActions(request, account)).includes('CONFIGURE_TOTP'))
      .toBe(false);

    // A full-page fallback returns to the account page with the failed outcome.
    const fallback = await start('&return=account');
    expect(fallback.cookie).toContain('.account');
    const returned = await request.get(
      `https://talos-cloud.local/login/callback?state=${fallback.state}`,
      { headers: { cookie: `${portalCookies}; ${fallback.cookie}` }, maxRedirects: 0 },
    );
    expect(returned.status()).toBe(303);
    expect(returned.headers().location).toBe('/account?second-factor=failed');
  } finally {
    for (const flow of flows) {
      await request
        .post('https://talos-cloud.local/account/second-factor/cancel', {
          headers: { origin: 'https://talos-cloud.local' },
          form: { flow },
        })
        .catch(() => {});
    }
    await ensureAccount(request, account);
  }
});

test('the blocked-popup outcome is shown on the account page and cleaned from the URL', async ({
  page,
  request,
}) => {
  const account = credentials('user');
  await ensureAccount(request, account);
  await signInAtPortal(page, account);
  await page.goto('https://talos-cloud.local/account?second-factor=failed');
  await expect(page.locator('[data-second-factor-note]')).toContainText(/could not be set up/i, {
    timeout: 30_000,
  });
  expect(new URL(page.url()).pathname).toBe('/account');
  await expect(page.locator('[data-second-factor]')).toBeEnabled();
});
