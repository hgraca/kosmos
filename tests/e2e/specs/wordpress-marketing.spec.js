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

test('E02-T16 frontpage no longer injects hardcoded login widget markup', async ({ page }) => {
  const response = await page.goto('https://www.kosmos.local/', { waitUntil: 'domcontentloaded' });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);

  await expect(page.locator('.menu-item-kosmos-login-widget')).toHaveCount(0);
  await expect(page.locator('.kosmos-menu-login-form')).toHaveCount(0);
  await expect(page.locator('#kosmos-menu-login-username')).toHaveCount(0);
  await expect(page.locator('#kosmos-menu-login-password')).toHaveCount(0);
});

test('E02-T17 legacy login query no longer acts as custom endpoint', async ({ page }) => {
  const response = await page.goto('https://www.kosmos.local/?kosmos_menu_login=1', { waitUntil: 'domcontentloaded' });
  expect(response).not.toBeNull();
  expect(response.status()).toBeLessThan(400);
  await expect(page.locator('.menu-item-kosmos-login-widget')).toHaveCount(0);
});
