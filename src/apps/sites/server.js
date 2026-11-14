// Serves one static site per Forgejo user at /<user>/.
//
// Each user's repository is cloned, built with Astro and cached on a volume. The
// loop re-syncs on an interval so a CMS publish becomes visible without a deploy.
const { execFile } = require('node:child_process');
const { promisify } = require('node:util');
const fs = require('node:fs');
const fsp = require('node:fs/promises');
const http = require('node:http');
const path = require('node:path');

const run = promisify(execFile);

const PORT = Number(process.env.PORT || 8080);
const DATA_DIR = process.env.DATA_DIR || '/data';
const FORGEJO = process.env.FORGEJO_URL || 'https://forgejo.kosmos.local';
const TOKEN = process.env.SYNC_TOKEN || '';
const TOKEN_USER = process.env.SYNC_USER || 'seed-bootstrap';
const USERS = (process.env.USERS || '').split(' ').filter(Boolean);
const INTERVAL_MS = Number(process.env.SYNC_INTERVAL_SECONDS || 60) * 1000;

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.json': 'application/json',
  '.yml': 'text/yaml',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.webp': 'image/webp',
  '.ico': 'image/x-icon',
  '.txt': 'text/plain; charset=utf-8',
};

async function cloneURL(user) {
  const url = new URL(`${FORGEJO}/${user}/site.git`);
  url.username = TOKEN_USER;
  url.password = TOKEN;
  return url.toString();
}

async function syncUser(user) {
  const dir = path.join(DATA_DIR, user);
  const repo = path.join(dir, 'repo');
  await fsp.mkdir(dir, { recursive: true });

  if (!fs.existsSync(path.join(repo, '.git'))) {
    await run('git', ['clone', '--quiet', '--depth', '1', await cloneURL(user), repo]);
  } else {
    await run('git', ['-C', repo, 'pull', '--quiet', '--ff-only']);
  }

  const head = (await run('git', ['-C', repo, 'rev-parse', 'HEAD'])).stdout.trim();
  const stamp = path.join(dir, 'built');
  if (fs.existsSync(stamp) && fs.readFileSync(stamp, 'utf8').trim() === head) {
    return;
  }

  await run('npm', ['ci', '--no-audit', '--no-fund'], { cwd: repo });
  await run('npm', ['run', 'build'], { cwd: repo });
  await fsp.writeFile(stamp, `${head}\n`);
  console.log(`[sites] built ${user} at ${head.slice(0, 8)}`);
}

async function syncAll() {
  for (const user of USERS) {
    try {
      await syncUser(user);
    } catch (error) {
      // The clone URL carries the token; never let it reach the logs.
      const reason = error.message.split('\n')[0].replace(/\/\/[^@\s]*@/, '//***@');
      console.error(`[sites] ${user}: ${reason}`);
    }
  }
}

function resolveFile(root, requestPath) {
  const decoded = decodeURIComponent(requestPath);
  const target = path.normalize(path.join(root, decoded));
  if (!target.startsWith(root)) {
    return null;
  }
  if (fs.existsSync(target) && fs.statSync(target).isFile()) {
    return target;
  }
  const index = path.join(target, 'index.html');
  return fs.existsSync(index) ? index : null;
}

const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://localhost');
  const [, user, ...rest] = url.pathname.split('/');

  if (url.pathname === '/healthz') {
    res.writeHead(200, { 'content-type': 'text/plain' });
    res.end('ok');
    return;
  }

  if (!USERS.includes(user)) {
    res.writeHead(404, { 'content-type': 'text/plain' });
    res.end('no such site');
    return;
  }

  const root = path.resolve(DATA_DIR, user, 'repo', 'dist');
  const relative = rest.length === 0 || rest.join('/') === '' ? 'index.html' : rest.join('/');
  const file = resolveFile(root, relative.startsWith('/') ? relative.slice(1) : relative);

  if (!file) {
    res.writeHead(404, { 'content-type': 'text/plain' });
    res.end('not found');
    return;
  }

  res.writeHead(200, { 'content-type': MIME[path.extname(file)] || 'application/octet-stream' });
  fs.createReadStream(file).pipe(res);
});

server.listen(PORT, () => {
  console.log(`[sites] listening on ${PORT} for: ${USERS.join(', ') || '<nobody yet>'}`);
  syncAll();
  setInterval(syncAll, INTERVAL_MS).unref();
});
