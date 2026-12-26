// Nextcloud cluster helpers for the e2e suite.
//
// The office editor takes an app-level lock on a document when it opens and the
// document server releases it when it reports the session closed. A session torn
// down abruptly never sends that report, and the lock then stands until an
// administrator clears it — so the cleanup clears it rather than waiting.

const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { expect } = require('@playwright/test');

// The suite runs from tests/e2e; the cluster credentials live at the repo root.
const KUBECONFIG = path.resolve(__dirname, '../../../.kube/config');
const DAV = 'https://cloud.talos-cloud.local/remote.php/dav/files';
const PROVIDER = /auth\.talos-cloud\.local\/realms\/talos-cloud\/protocol\/openid-connect\/auth/;

/** Signs the page in to the drive through the platform identity. */
async function signInToCloud(page, user, { expectProvider = false } = {}) {
  await page.goto('https://cloud.talos-cloud.local/');
  await page.waitForLoadState('domcontentloaded');
  if (expectProvider) await expect(page).toHaveURL(PROVIDER, { timeout: 30_000 });
  if (PROVIDER.test(page.url())) {
    await page.fill('#username', user.username);
    await page.fill('#password', user.password);
    await page.click('#kc-login');
  }
  await page.waitForURL(/^https:\/\/cloud\.talos-cloud\.local\//, { timeout: 60_000 });
  await expect(page.locator('body')).toContainText(/Files|All files/i, { timeout: 30_000 });
}

function kubectl(args, options = {}) {
  return execFileSync('kubectl', ['--kubeconfig', KUBECONFIG, '-n', 'talos-cloud', ...args], {
    encoding: 'utf8',
    ...options,
  });
}

/** Reads a file's Nextcloud id through the signed-in page's own session. */
async function fileIdOf(page, login, name, requestToken) {
  const url = `${DAV}/${encodeURIComponent(login)}/${encodeURIComponent(name)}`;
  const response = await page.request.fetch(url, {
    method: 'PROPFIND',
    headers: {
      Depth: '0',
      'Content-Type': 'application/xml',
      requesttoken: requestToken,
    },
    data:
      '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns">' +
      '<d:prop><oc:fileid/></d:prop></d:propfind>',
  });
  if (!response.ok()) {
    return null;
  }
  const match = (await response.text()).match(/<oc:fileid>(\d+)<\/oc:fileid>/);
  return match ? match[1] : null;
}

/** Clears a document lock an editor session left standing. */
async function unlockFile(page, login, name, requestToken) {
  const fileId = await fileIdOf(page, login, name, requestToken);
  if (!fileId) {
    throw new Error(`could not read the Nextcloud file id of ${name}`);
  }
  kubectl([
    'exec',
    'deploy/nextcloud',
    '-c',
    'nextcloud',
    '--',
    'runuser',
    '-u',
    'www-data',
    '--',
    'php',
    '/var/www/html/occ',
    'files:lock',
    fileId,
    String(login),
    '--unlock',
  ]);
}

module.exports = { unlockFile, fileIdOf, signInToCloud };
