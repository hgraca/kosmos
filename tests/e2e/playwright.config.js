// Playwright config for Kosmos stack smoke coverage.
const { defineConfig } = require('@playwright/test');

module.exports = defineConfig({
  testDir: './specs',
  timeout: 30_000,
  expect: {
    timeout: 10_000,
  },
  retries: 1,
  workers: 1,
  reporter: 'list',
  outputDir: '/tmp/kosmos-playwright-test-results',
  use: {
    baseURL: 'https://nextcloud.kosmos.local',
    ignoreHTTPSErrors: true,
    trace: 'on-first-retry',
  },
  projects: [
    {
      name: 'chromium',
      use: { browserName: 'chromium' },
    },
  ],
});
