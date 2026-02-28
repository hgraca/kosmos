const fs = require('node:fs');
const path = require('node:path');
const { test, expect } = require('@playwright/test');

const composePath = path.resolve(__dirname, '../../../.infra/docker-compose.yml');
const deploymentPath = path.resolve(__dirname, '../../../.infra/k8s/apps/demo/deployment.yaml');

test('registry is not exposed through Traefik hostname routing', async () => {
  const compose = fs.readFileSync(composePath, 'utf8');

  expect(compose).toContain('\n  registry:\n');
  expect(compose).not.toContain('Host(`registry.kosmos.local`)');
  expect(compose).not.toContain('traefik.http.routers.registry');
});

test('k3s demo deployment uses internal registry address', async () => {
  const deployment = fs.readFileSync(deploymentPath, 'utf8');
  expect(deployment).toContain('image: registry:5000/kosmos/demo-nginx:1.29.2-alpine');
});

test('registry hostname is not externally routable', async ({ request }) => {
  const response = await request.get('https://registry.kosmos.local/v2/', {
    failOnStatusCode: false,
  });

  expect(response.status()).not.toBe(200);
});
