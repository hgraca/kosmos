const fs = require('node:fs');
const path = require('node:path');
const { test, expect } = require('@playwright/test');

const composePath = path.resolve(__dirname, '../../../.infra/docker-compose.yml');
const mailpitUser = process.env.MAILPIT_UI_USER;
const mailpitPassword = process.env.MAILPIT_UI_PASSWORD;

test('mailpit router names are namespaced to avoid Traefik collisions', async () => {
  const compose = fs.readFileSync(composePath, 'utf8');

  expect(compose).toContain('traefik.http.routers.kosmos-mailpit.entrypoints=websecure');
  expect(compose).toContain('traefik.http.routers.kosmos-mailpit.rule=Host(`mailpit.kosmos.local`)');
  expect(compose).toContain('traefik.http.routers.kosmos-mailpit.service=kosmos-mailpit');
  expect(compose).toContain('traefik.http.services.kosmos-mailpit.loadbalancer.server.port=8025');
  expect(compose).not.toContain('traefik.http.routers.mailpit.entrypoints=websecure');
});

test('mailpit API info endpoint is reachable through Traefik', async ({ request }) => {
  test.skip(!mailpitUser || !mailpitPassword, 'MAILPIT_UI_USER/MAILPIT_UI_PASSWORD must be set');

  const basicAuth = Buffer.from(`${mailpitUser}:${mailpitPassword}`).toString('base64');
  const response = await request.get('https://mailpit.kosmos.local/api/v1/info', {
    failOnStatusCode: false,
    headers: {
      Authorization: `Basic ${basicAuth}`,
    },
  });

  expect(response.status()).toBe(200);
});
