const { test, expect } = require('@playwright/test');

const marketingPaths = ['/', '/platform', '/pricing', '/security', '/contact'];

function luminance([r, g, b]) {
  const values = [r, g, b].map((value) => {
    const channel = value / 255;
    return channel <= 0.03928 ? channel / 12.92 : ((channel + 0.055) / 1.055) ** 2.4;
  });
  return (0.2126 * values[0]) + (0.7152 * values[1]) + (0.0722 * values[2]);
}

function contrastRatio(foreground, background) {
  const fg = luminance(foreground);
  const bg = luminance(background);
  const lighter = Math.max(fg, bg);
  const darker = Math.min(fg, bg);
  return (lighter + 0.05) / (darker + 0.05);
}

async function hasVisibleFocus(page, locator) {
  await locator.focus();
  await expect(locator).toBeFocused();
  const focusStyle = await locator.evaluate((el) => {
    const style = window.getComputedStyle(el);
    return {
      outlineWidth: style.outlineWidth,
      outlineStyle: style.outlineStyle,
      boxShadow: style.boxShadow,
    };
  });
  return (focusStyle.outlineStyle !== 'none' && focusStyle.outlineWidth !== '0px')
    || (focusStyle.boxShadow && focusStyle.boxShadow !== 'none');
}

test('E02-T11 mobile marketing layout has no horizontal overflow', async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 720 });

  for (const path of marketingPaths) {
    const response = await page.goto(`https://www.kosmos.local${path}`, { waitUntil: 'domcontentloaded' });
    expect(response).not.toBeNull();
    expect(response.status()).toBeLessThan(400);

    const dimensions = await page.evaluate(() => ({
      docWidth: document.documentElement.scrollWidth,
      viewportWidth: window.innerWidth,
      bodyWidth: document.body.scrollWidth,
    }));

    expect(dimensions.docWidth, `document overflow at ${path}`).toBeLessThanOrEqual(dimensions.viewportWidth + 1);
    expect(dimensions.bodyWidth, `body overflow at ${path}`).toBeLessThanOrEqual(dimensions.viewportWidth + 1);
  }
});

test('E02-T12 marketing baseline keeps readable contrast and visible focus', async ({ page }) => {
  const response = await page.goto('https://www.kosmos.local/', { waitUntil: 'domcontentloaded' });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);

  const contrastPairs = await page.evaluate(() => {
    const samples = Array.from(document.querySelectorAll('main p, p, li, h1, h2, h3, a'));
    if (samples.length === 0) {
      return 0;
    }

    const rgb = (value) => value.match(/\d+/g)?.slice(0, 3).map(Number) || [0, 0, 0];
    const isTransparent = (value) => value === 'transparent' || value === 'rgba(0, 0, 0, 0)';

    const resolveBackground = (element) => {
      let bgColor = 'transparent';
      let current = element;
      while (current && current !== document.documentElement) {
        const candidate = window.getComputedStyle(current).backgroundColor;
        if (!isTransparent(candidate)) {
          bgColor = candidate;
          break;
        }
        current = current.parentElement;
      }

      if (isTransparent(bgColor)) {
        const bodyBg = window.getComputedStyle(document.body).backgroundColor;
        const htmlBg = window.getComputedStyle(document.documentElement).backgroundColor;
        bgColor = !isTransparent(bodyBg) ? bodyBg : htmlBg;
      }

      return rgb(bgColor);
    };

    return samples
      .filter((element) => {
        const rect = element.getBoundingClientRect();
        return rect.width > 0 && rect.height > 0 && (element.textContent || '').trim().length > 2;
      })
      .slice(0, 20)
      .map((element) => {
        const style = window.getComputedStyle(element);
        return { fg: rgb(style.color), bg: resolveBackground(element) };
      });
  });

  expect(contrastPairs).not.toBe(0);
  const bestRatio = contrastPairs.reduce(
    (max, pair) => Math.max(max, contrastRatio(pair.fg, pair.bg)),
    0,
  );
  expect(bestRatio).toBeGreaterThanOrEqual(4.5);

  const focusTarget = page.locator('a, button').first();
  await focusTarget.focus();
  const focusStyle = await focusTarget.evaluate((el) => {
    const style = window.getComputedStyle(el);
    return {
      outlineWidth: style.outlineWidth,
      outlineStyle: style.outlineStyle,
      boxShadow: style.boxShadow,
    };
  });
  const hasVisibleOutline = focusStyle.outlineStyle !== 'none' && focusStyle.outlineWidth !== '0px';
  const hasVisibleShadow = focusStyle.boxShadow && focusStyle.boxShadow !== 'none';
  expect(hasVisibleOutline || hasVisibleShadow).toBeTruthy();
});

test('E02-T16 frontpage login widget keeps deterministic keyboard flow and focus visibility', async ({ page }) => {
  const response = await page.goto('https://www.kosmos.local/', { waitUntil: 'domcontentloaded' });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);

  const username = page.locator('#kosmos-menu-login-username');
  const password = page.locator('#kosmos-menu-login-password');
  const submit = page.locator('.kosmos-menu-login-form button[type="submit"]');
  const registration = page.locator('.kosmos-menu-login-register');

  await expect(username).toBeVisible();
  await expect(password).toBeVisible();
  await expect(submit).toBeVisible();
  await expect(registration).toBeVisible();

  expect(await hasVisibleFocus(page, username)).toBeTruthy();
  await page.keyboard.press('Tab');
  await expect(password).toBeFocused();
  expect(await hasVisibleFocus(page, password)).toBeTruthy();
  await page.keyboard.press('Tab');
  await expect(submit).toBeFocused();
  expect(await hasVisibleFocus(page, submit)).toBeTruthy();
  await page.keyboard.press('Tab');
  await expect(registration).toBeFocused();
  expect(await hasVisibleFocus(page, registration)).toBeTruthy();

  await username.fill('invalid-user@example.com');
  await password.fill('invalid-pass');
  await password.press('Enter');
  await expect
    .poll(() => page.url(), { timeout: 20_000 })
    .toMatch(/(www\.kosmos\.local\/wp-login\.php|authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\/)/);
});

test('E02-T17 frontpage login widget keeps mobile-safe rendering and non-JS fallback', async ({ browser }) => {
  const context = await browser.newContext({
    ignoreHTTPSErrors: true,
    javaScriptEnabled: false,
    viewport: { width: 375, height: 812 },
  });
  const page = await context.newPage();

  const response = await page.goto('https://www.kosmos.local/?kosmos_login_error=1&kosmos_login_user=invalid-user%40example.com', {
    waitUntil: 'domcontentloaded',
  });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);

  await expect(page.locator('.kosmos-menu-login-message')).toContainText('Login failed. Check your credentials and try again.');
  await expect(page.locator('#kosmos-menu-login-username')).toHaveValue('invalid-user@example.com');

  const widgetOverflow = await page.evaluate(() => {
    const controls = Array.from(document.querySelectorAll(
      '.kosmos-menu-login-form input, .kosmos-menu-login-form button, .kosmos-menu-login-register',
    ));
    const viewportWidth = window.innerWidth;
    return controls.map((control) => {
      const rect = control.getBoundingClientRect();
      return {
        left: rect.left,
        right: rect.right,
        viewportWidth,
      };
    });
  });

  expect(widgetOverflow.length).toBeGreaterThan(0);
  for (const control of widgetOverflow) {
    expect(control.left).toBeGreaterThanOrEqual(-1);
    expect(control.right).toBeLessThanOrEqual(control.viewportWidth + 1);
  }

  const registration = page.getByRole('link', { name: /^Registration$/i }).first();
  await expect(registration).toBeVisible();
  await registration.click();
  await expect
    .poll(() => page.url(), { timeout: 20_000 })
    .toMatch(/authentik\.kosmos\.local\/if\/flow\/default-authentication-flow\//);

  await context.close();
});
