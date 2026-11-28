// Builds one owner's site from the tree the controller checked out.
//
// It gets no remote and no token, so a build script cannot read another site.
const { execFile } = require('node:child_process');
const { promisify } = require('node:util');
const fs = require('node:fs');
const fsp = require('node:fs/promises');
const path = require('node:path');

const run = promisify(execFile);

const DATA_DIR = process.env.DATA_DIR || '/data';
const NAME = process.env.OWNER || '';
const KIND = process.env.OWNER_KIND || 'user';
const COMMIT = process.env.BUILD_COMMIT || '';

const key = KIND === 'user' ? NAME : `org-${NAME}`;

// Anything the tool prints may quote a URL; drop the credentials before logging.
function redact(text) {
  return String(text).replace(/\/\/[^@\s]*@/, '//***@').trim().slice(0, 400);
}

async function main() {
  if (!NAME) throw new Error('OWNER is required');
  if (!COMMIT) throw new Error('BUILD_COMMIT is required');

  const repo = path.join(DATA_DIR, key, 'repo');
  if (!fs.existsSync(repo)) throw new Error(`${key} has no checkout to build`);

  // The controller keeps the last published tree, outside this one: nothing a
  // build does here can take the site down with it.
  try {
    // An interrupted install leaves node_modules that `npm ci` refuses to replace
    // (ENOTEMPTY), and a stale tree outlives a dependency change.
    await fsp.rm(path.join(repo, 'node_modules'), { recursive: true, force: true });
    await run('npm', ['ci', '--no-audit', '--no-fund'], { cwd: repo });
    await run('npm', ['run', 'build'], { cwd: repo });
  } catch (error) {
    console.error('[builder] the build failed; the controller restores the last good tree');
    throw error;
  }

  // The stamp and the served tree are the controller's: it writes both when this
  // job ends cleanly, so a build cannot vouch for itself.
  console.log(`[builder] built ${key} at ${COMMIT.slice(0, 8)}`);
}

if (require.main === module) {
  main().catch((error) => {
    const detail = [error.message, error.stderr].filter(Boolean).map(redact).join(' | ');
    console.error(`[builder] ${key || '<unknown>'}: ${detail}`);
    process.exit(1);
  });
}

module.exports = { redact };
