const fs = require('node:fs');
const path = require('node:path');
const { test, expect } = require('@playwright/test');

const makefilePath = path.resolve(__dirname, '../../../Makefile');

function readMakefile() {
  return fs.readFileSync(makefilePath, 'utf8');
}

test('make up opens only admin service URLs', async () => {
  const makefile = readMakefile();
  const upTargetMatch = makefile.match(/(^up:\n(?:\t.*\n)+)/m);

  expect(upTargetMatch).not.toBeNull();

  const upTarget = upTargetMatch[1];
  const openCommands = upTarget
    .split('\n')
    .map((line) => line.trim())
    .filter((line) => line.startsWith('xdg-open'));

  const openedUrls = openCommands
    .map((line) => line.match(/xdg-open\s+"([^"]+)"/))
    .filter(Boolean)
    .map((match) => match[1]);

  expect(openedUrls).toEqual([
    'http://traefik.kosmos.local',
    'http://authentik.kosmos.local',
    'https://$${MAILPIT_UI_USER}:$${MAILPIT_UI_PASSWORD}@mailpit.kosmos.local',
    'https://mailpit.kosmos.local',
  ]);
  expect(upTarget).toContain('mailpit.kosmos.local');
  expect(upTarget).not.toContain('http://kosmos.local');
  expect(upTarget).not.toContain('http://infisical.kosmos.local');
  expect(upTarget).not.toContain('http://minio.kosmos.local');
  expect(upTarget).not.toContain('http://minio-api.kosmos.local');
  expect(upTarget).not.toContain('http://forgejo.kosmos.local');
  expect(upTarget).not.toContain('http://coolify.kosmos.local');
  expect(upTarget).not.toContain('http://registry.kosmos.local/v2/');
});
