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

  const contrast = await page.evaluate(() => {
    const sample = document.querySelector('main p, p');
    if (!sample) {
      return 0;
    }
    const style = window.getComputedStyle(sample);
    const bgTarget = document.body;
    const bgStyle = window.getComputedStyle(bgTarget);
    const fg = style.color.match(/\d+/g)?.slice(0, 3).map(Number) || [232, 238, 248];
    const bg = bgStyle.backgroundColor.match(/\d+/g)?.slice(0, 3).map(Number) || [11, 18, 32];
    return { fg, bg };
  });
  expect(contrast).not.toBe(0);
  const ratio = contrastRatio(contrast.fg, contrast.bg);
  expect(ratio).toBeGreaterThanOrEqual(4.5);

  const focusTarget = page.locator('a, button').first();
  await focusTarget.focus();
  const outlineWidth = await focusTarget.evaluate((el) => window.getComputedStyle(el).outlineWidth);
  expect(outlineWidth).not.toBe('0px');
});
