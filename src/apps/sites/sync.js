// Watches each owner's repository, fetches it, and starts a build Job.
//
// It never runs user code, so it may hold the read-only forge token and the
// right to create Jobs; the build it starts holds neither.
const { execFile } = require('node:child_process');
const { promisify } = require('node:util');
const crypto = require('node:crypto');
const fs = require('node:fs');
const fsp = require('node:fs/promises');
const https = require('node:https');
const path = require('node:path');

const run = promisify(execFile);

const { platformRef } = require('./hosts');

const DATA_DIR = process.env.DATA_DIR || '/data';
const { DEFAULT_DOMAIN } = require('./hosts');
const FORGEJO = process.env.FORGEJO_URL || `https://git.${DEFAULT_DOMAIN}`;
const TOKEN = process.env.SYNC_TOKEN || '';
const TOKEN_USER = process.env.SYNC_USER || 'seed-bootstrap';
const PLATFORM_ORG = process.env.PLATFORM_ORG || '';
// A branch instance watches its own ref of the platform's repository; the shared
// instance follows the default branch.
const PLATFORM_REF = platformRef(process.env.PLATFORM_REF);
const INTERVAL_MS = Number(process.env.SYNC_INTERVAL_SECONDS || 60) * 1000;
const NAMESPACE = process.env.NAMESPACE || process.env.PLATFORM_NAME || 'talos-cloud';
const IMAGE = process.env.BUILDER_IMAGE || 'talos-cloud-sites:local';
const DEADLINE_SECONDS = Number(process.env.BUILD_DEADLINE_SECONDS || 900);
const TTL_SECONDS = Number(process.env.JOB_TTL_SECONDS || 300);
const RETRY_MS = Number(process.env.BUILD_RETRY_SECONDS || 900) * 1000;

// "<user>=<slug>" pairs: the slug is the hostname, the user is the directory.
const SITES = new Map(
  (process.env.USERS || '')
    .split(' ')
    .filter(Boolean)
    .map((pair) => {
      const [user, slug] = pair.split('=');
      return [slug || user, user];
    }),
);
// "<slug>=<org>" pairs: an organisation's site, built from <org>/website.
const ORGS = new Map(
  (process.env.ORGS || '')
    .split(' ')
    .filter(Boolean)
    .map((pair) => {
      const [org, slug] = pair.split('=');
      return [slug || org, org];
    }),
);

const SCM_DIR = path.join(DATA_DIR, '.scm');
const SA_DIR = '/var/run/secrets/kubernetes.io/serviceaccount';
const API = `https://${process.env.KUBERNETES_SERVICE_HOST}:${process.env.KUBERNETES_SERVICE_PORT}`;

function owners() {
  return [
    ...[...SITES.values()].map((name) => ({ kind: 'user', name, repo: 'site' })),
    ...[...ORGS.values()].map((name) => ({ kind: 'org', name, repo: 'website' })),
    ...(PLATFORM_ORG ? [{ kind: 'org', name: PLATFORM_ORG, repo: 'website' }] : []),
  ].filter((owner, index, all) => all.findIndex((o) => o.name === owner.name) === index);
}

function ownerKey(owner) {
  return owner.kind === 'user' ? owner.name : `org-${owner.name}`;
}

// The platform's own site is the one a branch instance re-points; every other
// owner keeps following the default branch.
function isPlatform(owner) {
  return Boolean(PLATFORM_ORG) && owner.name === PLATFORM_ORG && owner.repo === 'website';
}

function refspecFor(owner) {
  return isPlatform(owner) && PLATFORM_REF !== 'HEAD' ? `refs/heads/${PLATFORM_REF}` : 'HEAD';
}

function forgeURL(owner) {
  return `${FORGEJO}/${owner.name}/${owner.repo}.git`;
}

function cloneURL(owner) {
  const url = new URL(forgeURL(owner));
  url.username = TOKEN_USER;
  url.password = TOKEN;
  return url.toString();
}

// The clone URL carries the token; never let it reach the logs.
function redact(text) {
  return String(text).replace(/\/\/[^/@\s]+:[^@\s]*@/g, '//***@').split('\n')[0];
}

function slug(value) {
  return value
    .toLowerCase()
    .replace(/[^a-z0-9-]+/g, '-')
    .replace(/^-|-$/g, '')
    .slice(0, 35);
}

function jobName(owner, head) {
  // The slug is lossy (dots become dashes), so a short hash keeps two owners apart.
  const tag = crypto.createHash('sha256').update(ownerKey(owner)).digest('hex').slice(0, 6);
  return `sites-build-${slug(ownerKey(owner))}-${head.slice(0, 8)}-${tag}`;
}

// A Job is settled when its controller has written a terminal condition; the
// outcome is read from that, never inferred from a missing field.
const ended = (job) =>
  ((job.status && job.status.conditions) || []).some(
    (condition) =>
      (condition.type === 'Complete' || condition.type === 'Failed') &&
      condition.status === 'True',
  );

const failed = (job) =>
  ((job.status && job.status.conditions) || []).some(
    (condition) => condition.type === 'Failed' && condition.status === 'True',
  );

function stampFor(owner) {
  const file = path.join(DATA_DIR, ownerKey(owner), 'built');
  return fs.existsSync(file) ? fs.readFileSync(file, 'utf8').trim() : '';
}

// The stamp carries the contact configuration as well as the commit, so a
// changed privacy/controller address rebuilds every published site.
const CONTACT_TAG = crypto
  .createHash('sha256')
  .update(
    JSON.stringify({
      controller: process.env.PUBLIC_CONTROLLER_CONTACT || '',
      privacy: process.env.PUBLIC_PRIVACY_CONTACT || '',
    }),
  )
  .digest('hex')
  .slice(0, 12);

function wantedStamp(head) {
  return `${head}#${CONTACT_TAG}`;
}

async function remoteHead(owner) {
  const out = (
    await run('git', ['ls-remote', cloneURL(owner), refspecFor(owner)], { timeout: 60_000 })
  ).stdout
    .trim();
  return out.split('\t')[0] || '';
}

// The controller keeps the clone where no build can reach it and exports the
// tree in, so a build has no .git to put a hook in and no credential to read.
// An install built by the old in-process loop has a stamp but no published tree:
// promote what it already built, rather than serve nothing until the next change.
async function ensurePublished(owner) {
  const key = ownerKey(owner);
  const target = path.join(DATA_DIR, key, 'published');
  if (fs.existsSync(target)) return;
  const built = path.join(DATA_DIR, key, 'repo', 'dist');
  if (!fs.existsSync(built)) return;
  await promote(owner);
  console.log(`[sites-sync] published ${key} from the tree it already had`);
}

// Only a controller-written tree is ever served; a half-built dist never is.
async function promote(owner) {
  const key = ownerKey(owner);
  const built = path.join(DATA_DIR, key, 'repo', 'dist');
  const target = path.join(DATA_DIR, key, 'published');
  const staged = path.join(DATA_DIR, key, '.published');

  const kind = async (target2) => {
    try {
      return (await fsp.lstat(target2)).isDirectory();
    } catch {
      return null;
    }
  };
  if ((await kind(built)) !== true) {
    console.log(`[sites-sync] ${key} built no dist; keeping what is served`);
    return;
  }
  await fsp.rm(staged, { recursive: true, force: true });
  await fsp.cp(built, staged, { recursive: true });
  await fsp.rm(target, { recursive: true, force: true });
  await fsp.rename(staged, target);
  console.log(`[sites-sync] published ${key}`);
}

async function fetchTree(owner) {
  const key = ownerKey(owner);
  const scm = path.join(SCM_DIR, key);
  const repo = path.join(DATA_DIR, key, 'repo');
  await fsp.mkdir(SCM_DIR, { recursive: true });
  await fsp.mkdir(path.dirname(repo), { recursive: true });

  let head;
  const ref = refspecFor(owner);
  if (!fs.existsSync(path.join(scm, 'HEAD'))) {
    await run('git', ['clone', '--quiet', '--bare', cloneURL(owner), scm], {
      timeout: 300_000,
    });
    if (ref === 'HEAD') {
      head = (await run('git', ['-C', scm, 'rev-parse', 'HEAD'])).stdout.trim();
    } else {
      await run('git', ['-C', scm, 'fetch', '--quiet', '--depth', '1', 'origin', ref], {
        timeout: 300_000,
      });
      head = (await run('git', ['-C', scm, 'rev-parse', 'FETCH_HEAD'])).stdout.trim();
    }
  } else {
    // The token rotates, and a rewritten branch is not a fast-forward.
    await run('git', ['-C', scm, 'remote', 'set-url', 'origin', cloneURL(owner)]);
    await run('git', ['-C', scm, 'fetch', '--quiet', '--depth', '1', 'origin', ref], {
      timeout: 300_000,
    });
    head = (await run('git', ['-C', scm, 'rev-parse', 'FETCH_HEAD'])).stdout.trim();
  }
  await run('git', ['-C', scm, 'remote', 'set-url', 'origin', forgeURL(owner)]);

  const tar = path.join(SCM_DIR, `${key}.tar`);
  await run('git', ['-C', scm, 'archive', '--format=tar', '-o', tar, head], {
    timeout: 300_000,
  });

  // The archive is unpacked beside the tree and moved in: a tracked `dist` in the
  // repository must not overwrite the last published one.
  const staging = path.join(DATA_DIR, key, '.export');
  const kind = async (target) => {
    try {
      return (await fsp.lstat(target)).isDirectory();
    } catch {
      return null;
    }
  };
  if ((await kind(repo)) === false) await fsp.rm(repo, { force: true });
  if ((await kind(path.join(repo, 'dist'))) === false) {
    await fsp.rm(path.join(repo, 'dist'), { force: true });
  }

  // Everything but dist is replaced: the published tree stays until a build
  // succeeds, so a failed one leaves the site it was serving.
  await fsp.rm(staging, { recursive: true, force: true });
  await fsp.mkdir(staging, { recursive: true });
  await run('tar', ['-xf', tar, '-C', staging]);
  await fsp.rm(tar, { force: true });

  // The whole tree is the source's: what is served lives in `published`, so this
  // one can be replaced outright.
  await fsp.rm(repo, { recursive: true, force: true });
  await fsp.mkdir(repo, { recursive: true });
  for (const entry of await fsp.readdir(staging)) {
    await fsp.rename(path.join(staging, entry), path.join(repo, entry));
  }
  await fsp.rm(staging, { recursive: true, force: true });

  return head;
}

function api(method, pathname, body) {
  const token = fs.readFileSync(path.join(SA_DIR, 'token'), 'utf8').trim();
  const ca = fs.readFileSync(path.join(SA_DIR, 'ca.crt'));
  return new Promise((resolve, reject) => {
    const request = https.request(
      `${API}${pathname}`,
      {
        method,
        timeout: 10_000,
        ca,
        headers: {
          authorization: `Bearer ${token}`,
          accept: 'application/json',
          ...(body ? { 'content-type': 'application/json' } : {}),
        },
      },
      (response) => {
        const chunks = [];
        response.on('data', (chunk) => chunks.push(chunk));
        response.on('end', () =>
          resolve({ status: response.statusCode, body: Buffer.concat(chunks).toString('utf8') }),
        );
      },
    );
    request.on('timeout', () => request.destroy(new Error('the api did not answer')));
    request.on('error', reject);
    if (body) request.write(JSON.stringify(body));
    request.end();
  });
}

// Mounted only where the controller itself is given the mkcert trust; the
// demo's platform certificate is public.
const caMounted = Boolean(process.env.NODE_EXTRA_CA_CERTS);

function jobFor(owner, head) {
  const key = ownerKey(owner);
  const labels = { 'app.kubernetes.io/name': 'sites-builder', [`${DEFAULT_DOMAIN}/owner`]: key };
  return {
    apiVersion: 'batch/v1',
    kind: 'Job',
    metadata: {
      name: jobName(owner, head),
      namespace: NAMESPACE,
      labels,
      annotations: { [`${DEFAULT_DOMAIN}/commit`]: head, [`${DEFAULT_DOMAIN}/contact`]: CONTACT_TAG },
    },
    spec: {
      backoffLimit: 1,
      activeDeadlineSeconds: DEADLINE_SECONDS,
      ttlSecondsAfterFinished: TTL_SECONDS,
      template: {
        metadata: { labels },
        spec: {
          restartPolicy: 'Never',
          automountServiceAccountToken: false,
          // The builder runs user code, so it is the pod that most needs the
          // profile: a container it starts inherits this one.
          securityContext: {
            runAsUser: 1000,
            runAsGroup: 1000,
            fsGroup: 1000,
            seccompProfile: { type: 'RuntimeDefault' },
          },
          containers: [
            {
              name: 'builder',
              image: IMAGE,
              imagePullPolicy: 'Never',
              command: ['node', 'builder.js'],
              env: [
                { name: 'DATA_DIR', value: DATA_DIR },
                { name: 'OWNER', value: owner.name },
                { name: 'OWNER_KIND', value: owner.kind },
                { name: 'BUILD_COMMIT', value: head },
                { name: 'PLATFORM_DOMAIN', value: DEFAULT_DOMAIN },
                { name: 'PUBLIC_CONTROLLER_CONTACT', value: process.env.PUBLIC_CONTROLLER_CONTACT || '' },
                { name: 'PUBLIC_PRIVACY_CONTACT', value: process.env.PUBLIC_PRIVACY_CONTACT || '' },
              ],
              resources: {
                requests: { cpu: '100m', memory: '256Mi' },
                limits: { cpu: '1000m', memory: '1Gi' },
              },
              securityContext: {
                allowPrivilegeEscalation: false,
                capabilities: { drop: ['ALL'] },
              },
              volumeMounts: [
                // Only this owner's directory: a build sees no other site.
                { name: 'data', mountPath: `/data/${key}/repo`, subPath: `${key}/repo` },
                ...(caMounted
                  ? [
                      {
                        name: 'mkcert-ca',
                        mountPath: '/etc/ssl/certs/mkcert-rootCA.pem',
                        subPath: 'rootCA.pem',
                        readOnly: true,
                      },
                    ]
                  : []),
              ],
            },
          ],
          volumes: [
            { name: 'data', persistentVolumeClaim: { claimName: 'sites-data-pvc' } },
            ...(caMounted ? [{ name: 'mkcert-ca', configMap: { name: 'mkcert-ca' } }] : []),
          ],
        },
      },
    },
  };
}

async function jobs(owner) {
  const selector = encodeURIComponent(`${DEFAULT_DOMAIN}/owner=${ownerKey(owner)}`);
  const answer = await api('GET', `/apis/batch/v1/namespaces/${NAMESPACE}/jobs?labelSelector=${selector}`);
  if (answer.status !== 200) {
    throw new Error(`listing jobs answered ${answer.status}`);
  }
  return JSON.parse(answer.body).items;
}

// A broken repository must not be retried every interval for ever.
const cooldown = new Map();

async function build(owner, head) {
  const name = jobName(owner, head);
  if ((cooldown.get(name) || 0) > Date.now()) return false;

  // Settle what has finished first: a clean build becomes the served tree and its
  // stamp, a failed one is forgotten. The build cannot write either.
  const settled = new Set();
  for (const job of await jobs(owner)) {
    if (!ended(job)) continue;
    const commit = (job.metadata.annotations || {})[`${DEFAULT_DOMAIN}/commit`] || '';
    if (!failed(job) && commit) {
      const contact = (job.metadata.annotations || {})[`${DEFAULT_DOMAIN}/contact`] || '';
      await promote(owner);
      await fsp.writeFile(
        path.join(DATA_DIR, ownerKey(owner), 'built'),
        `${commit}#${contact}\n`,
      );
      console.log(`[sites-sync] published ${ownerKey(owner)} at ${commit.slice(0, 8)}`);
    } else {
      // A broken commit is not retried every interval: the name is remembered
      // until the window passes.
      if (commit) cooldown.set(jobName(owner, commit), Date.now() + RETRY_MS);
      console.log(`[sites-sync] ${ownerKey(owner)} failed at ${commit.slice(0, 8)}`);
    }
    const gone = await api('DELETE', `/apis/batch/v1/namespaces/${NAMESPACE}/jobs/${job.metadata.name}`);
    if (gone.status >= 300 && gone.status !== 404) {
      throw new Error(`deleting a finished job answered ${gone.status}`);
    }
    settled.add(job.metadata.name);
  }

  if (wantedStamp(head) === stampFor(owner)) {
    await ensurePublished(owner);
    return false;
  }

  const existing = (await jobs(owner)).filter((job) => !settled.has(job.metadata.name));
  if (existing.length) return false; // one build at a time per owner

  const fetched = await fetchTree(owner);
  if (fetched !== head) {
    console.log(`[sites-sync] ${ownerKey(owner)} moved again during the fetch; next tick builds it`);
    return false;
  }
  const answer = await api('POST', `/apis/batch/v1/namespaces/${NAMESPACE}/jobs`, jobFor(owner, head));
  if (answer.status === 409) return false;
  if (answer.status >= 300) {
    throw new Error(`creating the job answered ${answer.status}: ${answer.body.slice(0, 200)}`);
  }
  return true;
}

// A ref that does not exist is a configuration answer, not a quiet tick: it
// would otherwise watch an owner forever and serve nothing.
const missing = new Set();

async function tick() {
  for (const owner of owners()) {
    try {
      const head = await remoteHead(owner);
      if (!head) {
        const refspec = refspecFor(owner);
        if (!missing.has(refspec)) {
          missing.add(refspec);
          console.error(`[sites-sync] ${owner.name}: nothing at ${refspec}`);
        }
        continue;
      }
      missing.delete(refspecFor(owner));
      if (wantedStamp(head) === stampFor(owner)) {
        await ensurePublished(owner);
        continue;
      }
      if (await build(owner, head)) {
        console.log(`[sites-sync] started ${jobName(owner, head)}`);
      }
    } catch (error) {
      console.error(`[sites-sync] ${owner.name}: ${redact(error.message)}`);
    }
  }
}

async function main() {
  console.log(`[sites-sync] watching ${owners().length} owner(s) every ${INTERVAL_MS / 1000}s`);
  for (;;) {
    await tick();
    await new Promise((resolve) => setTimeout(resolve, INTERVAL_MS));
  }
}

if (require.main === module) {
  main().catch((error) => {
    console.error(`[sites-sync] ${redact(error.message)}`);
    process.exit(1);
  });
}

module.exports = { redact, jobName, forgeURL };
