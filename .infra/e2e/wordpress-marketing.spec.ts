import { expect, test } from '@playwright/test';

const marketingPages = ['/', '/platform', '/pricing', '/security', '/contact'];

type RGB = [number, number, number];

function toLinear(channel: number): number {
  const value = channel / 255;
  return value <= 0.03928 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4;
}

function luminance([r, g, b]: RGB): number {
  return (0.2126 * toLinear(r)) + (0.7152 * toLinear(g)) + (0.0722 * toLinear(b));
}

function contrastRatio(foreground: RGB, background: RGB): number {
  const fg = luminance(foreground);
  const bg = luminance(background);
  const lighter = Math.max(fg, bg);
  const darker = Math.min(fg, bg);
  return (lighter + 0.05) / (darker + 0.05);
}

test('E02-T11 keeps mobile layout stable and CTA visible', async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 568 });

  const homeResponse = await page.goto('https://www.kosmos.local/', { waitUntil: 'domcontentloaded' });
  expect(homeResponse).not.toBeNull();
  expect(homeResponse?.status()).toBeLessThan(400);

  const heroHeadline = page.getByRole('heading', {
    level: 1,
    name: /self-hosted workspace platform/i,
  });
  await expect(heroHeadline).toBeVisible();

  const primaryCTA = page.getByRole('link', { name: /talk to us/i }).first();
  await expect(primaryCTA).toBeVisible();
  expect(await primaryCTA.evaluate((el) => {
    const rect = el.getBoundingClientRect();
    return rect.top < window.innerHeight && rect.bottom > 0;
  })).toBe(true);

  for (const route of marketingPages) {
    const response = await page.goto(`https://www.kosmos.local${route}`, { waitUntil: 'domcontentloaded' });
    expect(response).not.toBeNull();
    expect(response?.status()).toBeLessThan(400);

    const overflow = await page.evaluate(() => ({
      viewportWidth: window.innerWidth,
      docWidth: document.documentElement.scrollWidth,
      bodyWidth: document.body.scrollWidth,
    }));

    expect(overflow.docWidth, `document overflow on ${route}`).toBeLessThanOrEqual(overflow.viewportWidth + 1);
    expect(overflow.bodyWidth, `body overflow on ${route}`).toBeLessThanOrEqual(overflow.viewportWidth + 1);
  }
});

test('E02-T12 validates keyboard focus and contrast baseline', async ({ page }) => {
  await page.setViewportSize({ width: 1366, height: 768 });
  const response = await page.goto('https://www.kosmos.local/', { waitUntil: 'domcontentloaded' });
  expect(response).not.toBeNull();
  expect(response?.status()).toBeLessThan(400);

  for (const linkName of ['Home', 'Platform', 'Pricing', 'Security', 'Contact']) {
    const navLink = page.getByRole('link', { name: new RegExp(`^${linkName}$`, 'i') }).first();
    await navLink.focus();
    await expect(navLink).toBeFocused();
    const focusVisible = await navLink.evaluate((el) => {
      const style = window.getComputedStyle(el);
      return style.outlineStyle !== 'none' && style.outlineWidth !== '0px';
    });
    expect(focusVisible).toBe(true);
  }

  const homePrimaryCTA = page.getByRole('link', { name: /talk to us/i }).first();
  await homePrimaryCTA.focus();
  const ctaFocusVisible = await homePrimaryCTA.evaluate((el) => {
    const style = window.getComputedStyle(el);
    return style.outlineStyle !== 'none' && style.outlineWidth !== '0px';
  });
  expect(ctaFocusVisible).toBe(true);

  for (const route of marketingPages) {
    const pageResponse = await page.goto(`https://www.kosmos.local${route}`, { waitUntil: 'domcontentloaded' });
    expect(pageResponse).not.toBeNull();
    expect(pageResponse?.status()).toBeLessThan(400);

    const colors = await page.evaluate(() => {
      const sample = document.querySelector('main p, p');
      if (!sample) {
        return null;
      }

      const parseRGB = (value: string): RGB | null => {
        const match = value.match(/\d+/g);
        if (!match || match.length < 3) {
          return null;
        }
        return [Number(match[0]), Number(match[1]), Number(match[2])];
      };

      const fg = parseRGB(window.getComputedStyle(sample).color);
      let bgNode: Element | null = sample;
      let bg: RGB | null = null;
      while (bgNode && !bg) {
        const parsed = parseRGB(window.getComputedStyle(bgNode).backgroundColor);
        if (parsed && !(parsed[0] === 0 && parsed[1] === 0 && parsed[2] === 0)) {
          bg = parsed;
        }
        bgNode = bgNode.parentElement;
      }
      if (!bg) {
        bg = [11, 18, 32];
      }

      return fg && bg ? { fg, bg } : null;
    });

    expect(colors, `missing contrast sample on ${route}`).not.toBeNull();
    const ratio = contrastRatio(colors!.fg as RGB, colors!.bg as RGB);
    expect(ratio, `contrast too low on ${route}`).toBeGreaterThanOrEqual(4.5);
  }
});
