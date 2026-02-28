const fs = require('node:fs');
const path = require('node:path');
const { test, expect } = require('@playwright/test');

const composePath = path.resolve(__dirname, '../../../.infra/docker-compose.yml');

function getComposeText() {
  return fs.readFileSync(composePath, 'utf8');
}

test.describe('OpenBao-backed secret wiring', () => {
  test('compose includes OpenBao service and keeps secret values externalized', async () => {
    const compose = getComposeText();

    expect(compose).toContain('\n  openbao:\n');

    const suspiciousInlineSecret = compose
      .split('\n')
      .filter((line) => /\b(PASSWORD|SECRET|TOKEN|API_KEY|ENCRYPTION_KEY)\b/i.test(line))
      .find((line) => !line.includes('${') && !line.trim().startsWith('#'));

    expect(suspiciousInlineSecret).toBeUndefined();
  });

  test('secret-bearing service environments use variable interpolation', async () => {
    const compose = getComposeText();

    expect(compose).toMatch(/AUTHENTIK_POSTGRESQL__PASSWORD:\s*\$\{KOSMOS_SECRET_AUTHENTIK_DB_PASSWORD/);
    expect(compose).toMatch(/AUTHENTIK_SECRET_KEY:\s*\$\{KOSMOS_SECRET_AUTHENTIK_SECRET_KEY/);
    expect(compose).toMatch(/BAO_PG_CONNECTION_URL:\s*postgresql:\/\/.+KOSMOS_SECRET_OPENBAO_DB_PASSWORD/);
    expect(compose).toMatch(/FORGEJO__security__SECRET_KEY:\s*\$\{KOSMOS_SECRET_FORGEJO_SECRET_KEY/);
  });
});
