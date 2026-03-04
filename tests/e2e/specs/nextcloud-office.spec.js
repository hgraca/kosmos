const { test, expect } = require('@playwright/test');

const adminUser = process.env.NEXTCLOUD_ADMIN_USER;
const adminPassword = process.env.NEXTCLOUD_ADMIN_PASSWORD;

function nextcloudAuthHeaders() {
  const token = Buffer.from(`${adminUser}:${adminPassword}`).toString('base64');
  return {
    Authorization: `Basic ${token}`,
    'OCS-APIRequest': 'true',
  };
}

test.describe('Nextcloud built-in office suite', () => {
  test.skip(!adminUser || !adminPassword, 'NEXTCLOUD_ADMIN_USER/NEXTCLOUD_ADMIN_PASSWORD must be set');

  test('required apps are enabled', async ({ request }) => {
    const response = await request.get('https://nextcloud.kosmos.local/ocs/v2.php/cloud/apps?format=json', {
      headers: nextcloudAuthHeaders(),
      failOnStatusCode: false,
    });

    expect(response.status()).toBe(200);
    const payload = await response.json();
    const apps = payload?.ocs?.data?.apps || [];

    expect(apps).toContain('richdocuments');
    expect(apps).toContain('richdocumentscode');
    expect(apps).toContain('files_pdfviewer');
  });

  test('built-in CODE discovery advertises OpenDocument and Microsoft Office formats', async ({ request }) => {
    const response = await request.get('https://nextcloud.kosmos.local/apps/richdocumentscode/proxy.php?req=/hosting/discovery', {
      headers: nextcloudAuthHeaders(),
      failOnStatusCode: false,
    });

    expect(response.status()).toBe(200);

    const discovery = await response.text();
    expect(discovery).toContain('ext="odt"');
    expect(discovery).toContain('ext="docx"');
  });

  test('richdocuments app metadata endpoint is available for authenticated admins', async ({ request }) => {
    const response = await request.get('https://nextcloud.kosmos.local/ocs/v2.php/cloud/apps/richdocuments?format=json', {
      headers: nextcloudAuthHeaders(),
      failOnStatusCode: false,
    });

    expect(response.status()).toBe(200);
  });
});
