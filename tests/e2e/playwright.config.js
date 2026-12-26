// Playwright config for Talos Cloud stack smoke coverage.
const { defineConfig } = require('@playwright/test');

module.exports = defineConfig({
  testDir: './specs',
  timeout: 180_000,
  expect: {
    timeout: 10_000,
  },
  retries: 1,
  workers: 1,
  reporter: 'list',
  outputDir: '/tmp/talos-cloud-playwright-test-results',
  use: {
    baseURL: 'https://git.talos-cloud.local',
    ignoreHTTPSErrors: true,
    trace: 'on-first-retry',
  },
  projects: [
    {
      name: 'chromium',
      // The full Chromium build, not the headless shell: the shell is a
      // separate ~100MB download and is not always present on a dev machine.
      use: {
        browserName: 'chromium',
        channel: 'chromium',
        launchOptions: {
          // Every *.talos-cloud.local name, including per-user ones, is the same
          // ingress IP. Mapping it here keeps the suite independent of how the
          // host resolves wildcard names.
          args: ['--host-resolver-rules=MAP *.talos-cloud.local 127.0.0.2'],
        },
      },
    },
  ],
});
