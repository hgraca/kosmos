const fs = require('node:fs');
const path = require('node:path');
const { test, expect } = require('@playwright/test');

const makefilePath = path.resolve(__dirname, '../../../Makefile');

function readMakefile() {
  return fs.readFileSync(makefilePath, 'utf8');
}

test('up/open targets expose required admin and marketing URLs', async () => {
  const makefile = readMakefile();
  const upTargetMatch = makefile.match(/(^up:\n(?:\t.*\n)+)/m);
  const openTargetMatch = makefile.match(/(^open:\n(?:\t.*\n)+)/m);

  expect(upTargetMatch).not.toBeNull();
  expect(openTargetMatch).not.toBeNull();

  const upTarget = upTargetMatch[1];
  const openTarget = openTargetMatch[1];
  const openCommands = openTarget
    .split('\n')
    .map((line) => line.trim())
    .filter((line) => line.startsWith('xdg-open'));

  const openedUrls = openCommands
    .map((line) => line.match(/xdg-open\s+"([^"]+)"/))
    .filter(Boolean)
    .map((match) => match[1]);

  expect(openedUrls).toEqual([
    'https://kosmos.local',
    'https://kosmos.local/wp-admin',
    'http://authentik.kosmos.local',
    'http://traefik.kosmos.local',
    'https://$${MAILPIT_UI_USER}:$${MAILPIT_UI_PASSWORD}@mailpit.kosmos.local',
    'https://mailpit.kosmos.local',
  ]);
  expect(upTarget).toContain('$(MAKE) open');
  expect(openTarget).toContain('mailpit.kosmos.local');
  expect(openTarget).not.toContain('http://openbao.kosmos.local');
  expect(openTarget).not.toContain('http://minio.kosmos.local');
  expect(openTarget).not.toContain('http://minio-api.kosmos.local');
  expect(openTarget).not.toContain('http://forgejo.kosmos.local');
  expect(openTarget).not.toContain('http://coolify.kosmos.local');
  expect(openTarget).not.toContain('http://registry.kosmos.local/v2/');
});
