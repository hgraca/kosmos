const fs = require('node:fs');
const path = require('node:path');
const { test, expect } = require('@playwright/test');

const composePath = path.resolve(__dirname, '../../../.infra/docker-compose.yml');
const openBaoDeploymentPath = path.resolve(__dirname, '../../../.k3s/apps/openbao/k8s/deployment.yaml');

function getComposeText() {
  return fs.readFileSync(composePath, 'utf8');
}

function getOpenBaoDeploymentText() {
  return fs.readFileSync(openBaoDeploymentPath, 'utf8');
}

test.describe('OpenBao-backed secret wiring', () => {
  test('compose retires OpenBao runtime service while keeping secret values externalized', async () => {
    const compose = getComposeText();

    expect(compose).not.toContain('\n  openbao:\n');

    const suspiciousInlineSecret = compose
      .split('\n')
      .filter((line) => /\b(PASSWORD|SECRET|TOKEN|API_KEY|ENCRYPTION_KEY)\b/i.test(line))
      .find((line) => !line.includes('${') && !line.trim().startsWith('#'));

    expect(suspiciousInlineSecret).toBeUndefined();
  });

  test('compose infrastructure services use variable interpolation for secrets', async () => {
    const compose = getComposeText();

    expect(compose).toMatch(/POSTGRES_PASSWORD:\s*\$\{KOSMOS_SECRET_POSTGRES_PASSWORD/);
  });

  test('k3s OpenBao deployment is pinned and does not hardcode secret env vars', async () => {
    const deployment = getOpenBaoDeploymentText();

    expect(deployment).toMatch(/image: .*openbao.*2\.5\.0/);

    const suspiciousInlineSecret = deployment
      .split('\n')
      .filter((line) => /\b(PASSWORD|SECRET|TOKEN|API_KEY|ENCRYPTION_KEY)\b/i.test(line))
      .find((line) => !line.trim().startsWith('#'));

    expect(suspiciousInlineSecret).toBeUndefined();
  });
});
