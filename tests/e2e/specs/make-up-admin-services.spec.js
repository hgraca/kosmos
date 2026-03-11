const fs = require('node:fs');
const path = require('node:path');
const { test, expect } = require('@playwright/test');

const makefilePath = path.resolve(__dirname, '../../../Makefile');

function readMakefile() {
  return fs.readFileSync(makefilePath, 'utf8');
}

test('build opens required admin and marketing URLs', async () => {
  const makefile = readMakefile();
  const buildTargetMatch = makefile.match(/(^build:\n(?:\t.*\n)+)/m);

  expect(buildTargetMatch).not.toBeNull();

  const buildTarget = buildTargetMatch[1];
  const openCommands = buildTarget
    .split('\n')
    .map((line) => line.trim())
    .filter((line) => line.startsWith('xdg-open'));

  const openedUrls = openCommands
    .map((line) => line.match(/xdg-open\s+"([^"]+)"/))
    .filter(Boolean)
    .map((match) => match[1]);

  expect(openedUrls).toEqual([
    'https://kosmos.local',
    'http://authentik.kosmos.local',
    'http://traefik.kosmos.local',
    'https://$${MAILPIT_UI_USER}:$${MAILPIT_UI_PASSWORD}@mailpit.kosmos.local',
    'https://mailpit.kosmos.local',
  ]);
  expect(buildTarget).toContain('mailpit.kosmos.local');
  expect(buildTarget).not.toContain('http://openbao.kosmos.local');
  expect(buildTarget).not.toContain('http://minio.kosmos.local');
  expect(buildTarget).not.toContain('http://minio-api.kosmos.local');
  expect(buildTarget).not.toContain('http://forgejo.kosmos.local');
  expect(buildTarget).not.toContain('http://coolify.kosmos.local');
  expect(buildTarget).not.toContain('http://registry.kosmos.local/v2/');
});
