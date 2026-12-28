// The importer service: drains cloud-import requests from the shared volume,
// copies files into the member's drive, converts office formats, writes mail
// over IMAP and merges calendar and contacts into Nextcloud's default
// collections. The provider token is discarded the moment the job ends.
const http = require('node:http');
const crypto = require('node:crypto');

const core = require('./import');
const createGoogle = require('./import-google');
const createMicrosoft = require('./import-microsoft');
const { convertFile, convertViaService, conversionFor, targetName } = require('./import-convert');
const { uidOf } = require('./import-formats');
const { connectImap } = require('./import-imap');
const { createS3Client } = require('./s3');
const nextcloud = require('./import-nextcloud');
const { createMailer } = require('./mail');

const DEFAULT_QUOTA_BYTES = 10 * 1024 ** 3;
// One file is read into memory to convert and upload it, so a single huge file
// is skipped and reported rather than allowed to exhaust the pod.
const DEFAULT_MAX_FILE_BYTES = 100 * 1024 * 1024;

function configFromEnv(env = process.env) {
  return {
    dir: env.IMPORT_DIR || '',
    key: env.IMPORT_KEY || '',
    port: Number(env.PORT || 8093),
    pollMs: Number(env.IMPORT_POLL_MS || 5000),
    clients: core.loadClients(env.IMPORT_CLIENTS || ''),
    garageS3Url: env.GARAGE_S3_URL || 'http://garage:3900',
    storageUrl: env.STORAGE_URL || '',
    storageToken: env.STORAGE_TOKEN || '',
    namespace: env.TALOS_CLOUD_NAMESPACE || 'talos-cloud',
    nextcloudUrl: env.NEXTCLOUD_URL || 'http://nextcloud:8080',
    quotaDefault: Number(env.IMPORT_QUOTA_BYTES || DEFAULT_QUOTA_BYTES),
    maxFileBytes: Number(env.IMPORT_MAX_FILE_BYTES || DEFAULT_MAX_FILE_BYTES),
    heartbeatMs: Number(env.IMPORT_HEARTBEAT_MS || 60000),
    // When set, office conversion runs in the unprivileged sidecar container
    // instead of this credentialed process.
    converterUrl: env.IMPORT_CONVERTER_URL || '',
    convertDir: env.CONVERT_SHARED_DIR || '',
    imap: {
      host: env.IMPORT_IMAP_HOST || '',
      port: Number(env.IMPORT_IMAP_PORT || 1143),
      secure: env.IMPORT_IMAP_SECURE === 'true',
      user: env.IMPORT_IMAP_USER || '',
      password: env.IMPORT_IMAP_PASSWORD || '',
      // A shared/one-inbox destination is the local dev inbox only; a real
      // deployment must authenticate each member's mailbox.
      shared: env.IMPORT_IMAP_SHARED === 'true',
    },
    mail: {
      host: env.MAIL_HOST || '',
      port: Number(env.MAIL_PORT || 1025),
      secure: env.MAIL_SECURE === 'true',
      user: env.MAIL_USER || '',
      password: env.MAIL_PASSWORD || '',
      from: env.MAIL_FROM || 'Talos Cloud <no-reply@talos-cloud.local>',
    },
  };
}

function messageOf(error) {
  return String((error && error.message) || error || 'the import failed').slice(0, 200);
}

function defaultDeps(config, request = null) {
  const mailer = createMailer({
    host: config.mail.host,
    port: config.mail.port,
    secure: config.mail.secure,
    user: config.mail.user,
    password: config.mail.password,
    from: config.mail.from,
  });
  return {
    now: () => Date.now(),
    fetchImpl: fetch,
    run: nextcloud.defaultRun,
    providerFactory: (alias, options) =>
      alias === 'google' ? createGoogle(options) : createMicrosoft(options),
    convert: config.converterUrl
      ? (bytes, name, options) =>
          convertViaService(bytes, name, {
            ...options,
            url: config.converterUrl,
            sharedDir: config.convertDir || undefined,
          })
      : convertFile,
    imapConnect: connectImap,
    nextcloudFor: (uid, token) =>
      nextcloud.createNextcloud({ base: config.nextcloudUrl, uid, token, fetchImpl: fetch }),
    mintAppPassword: (args) => nextcloud.mintAppPassword({ ...args, run: nextcloud.defaultRun }),
    revokeAppPassword: (args) => nextcloud.revokeAppPassword({ ...args, run: nextcloud.defaultRun }),
    revokeJobTokens: (args) => nextcloud.revokeJobTokens({ ...args, run: nextcloud.defaultRun }),
    s3For: (creds) =>
      createS3Client({
        endpoint: config.garageS3Url,
        bucket: creds.bucket,
        accessKeyId: creds.accessKeyId,
        secretAccessKey: creds.secretAccessKey,
      }),
    bucketCredentials: async () =>
      mintBucketCredentials({ namespace: request && request.subject, request, config, fetchImpl: fetch }),
    releaseCredentials: async (slug, accessKeyId, credentialRequest = request) =>
      releaseBucketCredentials({
        namespace: request && request.subject,
        request: credentialRequest,
        accessKeyId,
        config,
        fetchImpl: fetch,
      }),
    bucketUsage: async () =>
      readBucketUsage({ namespace: request && request.subject, request, config, fetchImpl: fetch }),
    objectExists: async (slug, key, requestOverride) =>
      objectExistsViaStorage({
        namespace: request && request.subject,
        key,
        request: requestOverride || request,
        config,
        fetchImpl: fetch,
      }),
    revokeCapability: async (slug, requestId, capability) =>
      revokeCapabilityViaStorage({
        namespace: request && request.subject,
        requestId,
        capability,
        config,
        fetchImpl: fetch,
      }),
    notify: async (to, message) => {
      try {
        return await mailer(to, message);
      } catch (error) {
        console.error('[import] notification mail failed:', messageOf(error));
        return false;
      }
    },
  };
}

// The importer never reads a Secret: it asks the storage service for a
// short-lived write key on the member's default bucket, writes with it, and
// deletes it when the job ends. The admin token stays in the storage service.
async function mintBucketCredentials({ namespace, request = null, config, fetchImpl = fetch } = {}) {
  if (!core.validNamespace(namespace)) throw new Error('invalid namespace');
  if (!config.storageUrl || !config.storageToken) {
    throw new Error('the storage service is not configured');
  }
  const name = `import-${String((request && request.requestId) || '')}-${crypto.randomBytes(4).toString('hex')}`;
  const answer = await fetchImpl(
    `${config.storageUrl}/accounts/${encodeURIComponent(namespace)}/import-credential`,
    {
      method: 'POST',
      headers: {
        authorization: `Bearer ${config.storageToken}`,
        'content-type': 'application/json',
      },
      // The request's capability binds the key to this member's namespace and
      // job; the importer carries it but cannot mint one.
      body: JSON.stringify({
        name,
        requestId: (request && request.requestId) || '',
        capability: (request && request.capability) || '',
      }),
    },
  );
  if (!answer.ok) throw new Error(`storage service answered ${answer.status}`);
  const body = await answer.json();
  if (!body || !body.accessKeyId || !body.secretAccessKey) {
    throw new Error('the storage service returned no credential');
  }
  return {
    accessKeyId: body.accessKeyId,
    secretAccessKey: body.secretAccessKey,
    bucket: body.bucket || `${namespace}-default`,
  };
}

async function releaseBucketCredentials({ namespace, request = null, accessKeyId, config, fetchImpl = fetch } = {}) {
  if (!config.storageUrl || !config.storageToken || !accessKeyId) return false;
  try {
    const answer = await fetchImpl(
      `${config.storageUrl}/accounts/${encodeURIComponent(namespace)}/credentials/${encodeURIComponent(accessKeyId)}`,
      {
        method: 'DELETE',
        headers: {
          authorization: `Bearer ${config.storageToken}`,
          'x-import-request': (request && request.requestId) || '',
          'x-import-capability': (request && request.capability) || '',
        },
      },
    );
    return Boolean(answer.ok);
  } catch {
    return false;
  }
}

async function readBucketUsage({ namespace, request = null, config, fetchImpl = fetch }) {
  if (!config.storageUrl || !config.storageToken) {
    return { used: 0, quota: config.quotaDefault };
  }
  const answer = await fetchImpl(`${config.storageUrl}/accounts/${encodeURIComponent(namespace)}/buckets`, {
    headers: {
      authorization: `Bearer ${config.storageToken}`,
      'x-import-request': (request && request.requestId) || '',
      'x-import-capability': (request && request.capability) || '',
    },
  });
  if (!answer.ok) throw new Error(`storage service answered ${answer.status}`);
  const body = await answer.json();
  const buckets = Array.isArray(body.buckets) ? body.buckets : [];
  const bucket =
    buckets.find((entry) => entry.name === `${namespace}-default`) ||
    buckets.find((entry) => entry.label === 'default');
  if (!bucket) return { used: 0, quota: config.quotaDefault };
  // The service reports Garage's quota as {maxSize, maxObjects}; a plain
  // number or an absent quota falls back to the policy's default.
  const raw = bucket.quota;
  const advertised =
    raw && typeof raw === 'object' ? Number(raw.maxSize) : Number(raw || 0);
  return {
    used: Number(bucket.bytes || 0),
    quota: Number.isFinite(advertised) && advertised > 0 ? advertised : config.quotaDefault,
  };
}

async function objectExistsViaStorage({ namespace, key, request = null, config, fetchImpl = fetch }) {
  if (!config.storageUrl || !config.storageToken) throw new Error('the storage service is not configured');
  const answer = await fetchImpl(`${config.storageUrl}/accounts/${encodeURIComponent(namespace)}/import-exists`, {
    method: 'POST',
    headers: {
      authorization: `Bearer ${config.storageToken}`,
      'content-type': 'application/json',
    },
    body: JSON.stringify({
      key,
      requestId: (request && request.requestId) || '',
      capability: (request && request.capability) || '',
    }),
  });
  if (!answer.ok) throw new Error(`storage service answered ${answer.status}`);
  const body = await answer.json();
  return { exists: Boolean(body && body.exists), etag: String((body && body.etag) || '') };
}

async function revokeCapabilityViaStorage({ namespace, requestId, capability, config, fetchImpl = fetch }) {
  if (!config.storageUrl || !config.storageToken) return false;
  try {
    const answer = await fetchImpl(
      `${config.storageUrl}/accounts/${encodeURIComponent(namespace)}/import-capability/revoke`,
      {
        method: 'POST',
        headers: {
          authorization: `Bearer ${config.storageToken}`,
          'content-type': 'application/json',
        },
        body: JSON.stringify({ requestId, capability }),
      },
    );
    return Boolean(answer.ok);
  } catch {
    return false;
  }
}

// Provider names are data: a segment carrying a separator or a parent
// reference must never become an object key.
function safeDestinationPath(value) {
  const segments = String(value || '').split('/');
  if (!segments.length) return null;
  if (segments.some((segment) => !segment || segment === '.' || segment === '..' || /[\\\0]/.test(segment))) {
    return null;
  }
  return segments.join('/');
}

// Deterministic collision-free destination: a duplicate path gets a stable
// source-id suffix (and a counter if even that is taken), so a conversion that
// maps `Plan.docx` onto an existing `Plan.odt` never overwrites it.
function uniqueDestination(destination, id, used) {
  if (!used.has(destination)) {
    used.add(destination);
    return destination;
  }
  const slash = destination.lastIndexOf('/');
  const dir = slash >= 0 ? destination.slice(0, slash + 1) : '';
  const name = destination.slice(slash + 1);
  const dot = name.lastIndexOf('.');
  const base = dot > 0 ? name.slice(0, dot) : name;
  const ext = dot > 0 ? name.slice(dot) : '';
  const suffix = String(id || '').slice(0, 8);
  let counter = 1;
  let candidate = `${dir}${base} (${suffix})${ext}`;
  while (used.has(candidate)) candidate = `${dir}${base} (${suffix}-${counter++})${ext}`;
  used.add(candidate);
  return candidate;
}

function reportOf(request, progress) {
  return {
    provider: request.provider,
    files: { ...progress.files },
    mail: { ...progress.mail },
    calendar: { ...progress.calendar },
    contacts: { ...progress.contacts },
    conversionFailures: progress.conversionFailures,
    skipped: progress.skipped,
    quota: progress.quota,
  };
}

function notificationText(request, progress) {
  const lines = [
    `Your import from ${request.provider === 'google' ? 'Google' : 'Microsoft'} has finished.`,
    '',
    `Files copied: ${progress.files.copied} (${progress.files.bytes} bytes)`,
    `Files converted to OpenDocument: ${progress.files.converted}`,
    `Files skipped as unchanged: ${progress.files.skipped}`,
  ];
  if (progress.mail.messages) lines.push(`Mail messages imported: ${progress.mail.messages}`);
  if (progress.calendar.events) lines.push(`Calendar events imported: ${progress.calendar.events}`);
  if (progress.contacts.count) lines.push(`Contacts imported: ${progress.contacts.count}`);
  if (progress.conversionFailures.length) {
    lines.push('', 'These files could not be converted and were not copied:');
    for (const failure of progress.conversionFailures) lines.push(`- ${failure.path}: ${failure.reason}`);
  }
  if (progress.skipped.length) {
    lines.push('', 'These were skipped:');
    for (const skip of progress.skipped) lines.push(`- ${skip.path}: ${skip.reason}`);
  }
  return lines.join('\n');
}

/**
 * Runs one claimed request to completion. Every dependency that talks to the
 * network or the cluster is injectable, so the tests drive the whole job
 * without a single live service.
 */
async function processJob({ config, request, deps = {} }) {
  const now = deps.now || (() => Date.now());
  const defaults = defaultDeps(config, request);
  const d = { ...defaults, ...deps };
  const owner = deps.owner || `${process.pid}-${crypto.randomBytes(4).toString('hex')}`;
  const claimed = core.claim(config.dir, request, owner, now());
  if (!claimed) return { skipped: true };

  const progress = {
    files: { total: 0, copied: 0, skipped: 0, converted: 0, failed: 0, bytes: 0 },
    mail: { folders: 0, messages: 0 },
    calendar: { events: 0 },
    contacts: { count: 0 },
    conversionFailures: [],
    skipped: [],
    quota: {},
  };
  const FENCED = new Error('this worker lost its lease');
  const update = (patch) => {
    const written = core.updateStatus(config.dir, request.requestId, patch, now(), owner);
    if (!written) throw FENCED;
    return written;
  };
  // Every beat refreshes the status and the claim lock: a long job keeps its
  // lease and account removal's drain sees it as active.
  const beat = () => update({ progress: { ...progress } });
  let notified = false;
  let finished = false;
  let storageCredential = null;
  let jobMap = null;
  // A timer keeps the lease fresh even while one long provider or conversion
  // call is awaited, so removal never mistakes a busy worker for a dead one.
  let heartbeatActive = true;
  const stopHeartbeat = () => {
    heartbeatActive = false;
    clearInterval(heartbeat);
  };
  const heartbeat = setInterval(() => {
    if (!heartbeatActive) return;
    try {
      core.updateStatus(config.dir, request.requestId, { progress: { ...progress } }, now(), owner);
    } catch {
      // A beating worker that lost its lease stops at its next update.
    }
  }, Number(config.heartbeatMs || 60000));
  if (typeof heartbeat.unref === 'function') heartbeat.unref();

  const finish = async (status, answer) => {
    if (finished) return;
    finished = true;
    // A worker that lost its lease must not release keys, notify or write.
    if (owner && !core.owns(config.dir, request.requestId, owner)) {
      stopHeartbeat();
      console.error('[import] fenced: another worker now owns this job');
      return;
    }
    // The lease stays alive until cleanup and the terminal status are written.

    let cleanupPending = false;
    if (storageCredential && d.releaseCredentials) {
      let released = false;
      try {
        released = await d.releaseCredentials(request.slug, storageCredential.accessKeyId);
      } catch (error) {
        console.error('[import] the temporary storage key could not be deleted:', messageOf(error));
      }
      if (released === false) {
        // The key expires after a day anyway, but the next job retries its
        // deletion so no credential is simply left active — and the capability
        // stays valid until that retry succeeds.
        cleanupPending = true;
        progress.skipped.push({ path: 'storage:temp-key', reason: 'temporary key could not be deleted' });
        const map = jobMap || core.mapFor(config.dir, request.slug);
        map[`cleanup:storage:${storageCredential.accessKeyId}`] = {
          accessKeyId: storageCredential.accessKeyId,
          requestId: request.requestId,
          capability: request.capability || '',
        };
        core.saveMap(config.dir, request.slug, map);
      }
    }
    if (d.revokeCapability && request.capability && !cleanupPending) {
      // The lease can be taken over during the awaited release above; a stale
      // attempt must not revoke the capability the replacement still needs.
      if (owner && !core.owns(config.dir, request.requestId, owner)) {
        stopHeartbeat();
        console.error('[import] fenced: skipping capability revoke');
        return;
      }
      let revoked = false;
      try {
        revoked = (await d.revokeCapability(request.slug, request.requestId, request.capability)) !== false;
      } catch (error) {
        console.error('[import] the capability could not be revoked:', messageOf(error));
      }
      if (!revoked) {
        // Storage could not persist the revocation: keep the capability value
        // in the map so the next job retries it instead of losing it.
        progress.skipped.push({ path: 'storage:capability', reason: 'capability revoke pending' });
        const map = jobMap || core.mapFor(config.dir, request.slug);
        map[`cleanup:capability:${request.requestId}`] = {
          requestId: request.requestId,
          capability: request.capability,
        };
        core.saveMap(config.dir, request.slug, map);
      }
    }
    // The report lands before the terminal status, and the sealed token after:
    // a crash leaves a finished job the next sweep cleans, never a resumable
    // job whose token was already erased — and nothing is written once the
    // terminal status is visible to account removal.
    const recorded = core.finish(
      config.dir,
      request.requestId,
      {
        ...(status === 'failed'
          ? { status, error: answer, report: reportOf(request, progress) }
          : { status, report: reportOf(request, progress) }),
        // The request-file cleanup runs inside finish, before the terminal
        // status and lock release that account removal treats as "stopped".
        prepare: () => core.discardTokens(config.dir, request.slug, request.requestId),
      },
      now(),
      owner,
    );
    if (!recorded) {
      stopHeartbeat();
      console.error('[import] fenced: another worker now owns this job');
      return;
    }
    stopHeartbeat();
    if (d.notify && request.login) {
      const subject = status === 'completed' ? 'Your import has finished - Talos Cloud' : 'Your import failed - Talos Cloud';
      const text = status === 'completed' ? notificationText(request, progress) : `${notificationText(request, progress)}\n\n${answer}`;
      try {
        await d.notify(request.login, { subject, text });
        notified = true;
      } catch {
        // Best effort; the report is on the page either way.
      }
    }
  };

  const cancelled = () => core.isCancelled(config.dir, request.slug);
  const stopIfCancelled = async () => {
    if (owner && !core.owns(config.dir, request.requestId, owner)) throw FENCED;
    if (!cancelled()) return false;
    await finish('failed', 'the import was cancelled by account removal');
    return true;
  };

  try {
    if (await stopIfCancelled()) return { status: 'failed', cancelled: true };
    const tokens = core.openTokens(config.key, request.sealedTokens);
    if (!tokens) {
      await finish('failed', 'the import credentials could not be read');
      return { status: 'failed' };
    }
    // The sealed token stays on the request until the job is terminal, so a
    // worker crash leaves a stale job one that can still be resumed.
    const client = config.clients[request.provider];
    if (!client) {
      await finish('failed', 'this provider is not configured');
      return { status: 'failed' };
    }

    let auth = { ...tokens };
    const provider = () => d.providerFactory(request.provider, { accessToken: auth.accessToken, fetchImpl: d.fetchImpl });
    const refresh = async () => {
      if (!auth.refreshToken || auth.expiresAt - now() > 60_000) return;
      const refreshed = await core.refreshAccessToken(request.provider, {
        clientId: client.clientId,
        clientSecret: client.clientSecret,
        refreshToken: auth.refreshToken,
        fetchImpl: d.fetchImpl,
        now: now(),
      });
      if (refreshed.error) throw new Error('the provider session expired; connect again');
      auth = { ...auth, ...refreshed };
    };

    // Quota: the destination cap is the member's bucket quota, and only the
    // files are measurable before starting. Files already imported unchanged
    // are not copied again, so they count for nothing against the check.
    storageCredential = await d.bucketCredentials(request.slug);
    const usage = await d.bucketUsage(request.slug);
    const quota = Number(usage.quota || config.quotaDefault);
    const remaining = Math.max(0, quota - Number(usage.used || 0));
    progress.quota = { limit: quota, used: Number(usage.used || 0), remaining };

    update({ phase: 'files', progress: { ...progress } });
    await refresh();
    let api = provider();
    beat();
    const rawDrive = await api.driveItems();
    beat();
    const items = api.driveTree(rawDrive);
    progress.files.total = items.length;
    const map = core.mapFor(config.dir, request.slug);
    jobMap = map;
    const maxFileBytes = Number(config.maxFileBytes || DEFAULT_MAX_FILE_BYTES);
    // Retry any temporary storage key an earlier job could not delete.
    if (d.releaseCredentials) {
      for (const [entryKey, entry] of Object.entries(map)) {
        if (!entryKey.startsWith('cleanup:storage:') || !entry || !entry.accessKeyId) continue;
        let cleared = false;
        try {
          cleared = await d.releaseCredentials(request.slug, entry.accessKeyId, {
            requestId: entry.requestId,
            capability: entry.capability,
          });
        } catch {
          cleared = false;
        }
        if (cleared === false) continue;
        // The saved capability exists to authorise this very deletion: revoke
        // it now, or keep it for a revocation retry before dropping the entry.
        let revoked = true;
        if (d.revokeCapability && entry.capability) {
          try {
            revoked = (await d.revokeCapability(request.slug, entry.requestId, entry.capability)) !== false;
          } catch {
            revoked = false;
          }
        }
        if (revoked) {
          delete map[entryKey];
        } else {
          delete map[entryKey];
          map[`cleanup:capability:${entry.requestId}`] = {
            requestId: entry.requestId,
            capability: entry.capability,
          };
        }
      }
      core.saveMap(config.dir, request.slug, map);
    }
    // Retry capability revocations an earlier job could not deliver.
    if (d.revokeCapability) {
      let clearedCaps = false;
      for (const [entryKey, entry] of Object.entries(map)) {
        if (!entryKey.startsWith('cleanup:capability:') || !entry || !entry.capability) continue;
        try {
          const revoked = await d.revokeCapability(request.slug, entry.requestId, entry.capability);
          if (revoked !== false) {
            delete map[entryKey];
            clearedCaps = true;
          }
        } catch {
          // Kept for the next retry.
        }
      }
      if (clearedCaps) core.saveMap(config.dir, request.slug, map);
    }
    const knownOf = (item) => map[item.id] || null;
    // Where an item would land: its own path, or the converted name when the
    // office conversion will rename it.
    const expectedDestination = (item) => {
      const prefix = item.path.slice(0, item.path.lastIndexOf('/') + 1);
      const target = conversionFor(item.name, item.mimeType || '');
      return target ? `${prefix}${targetName(item.name, target)}` : item.path;
    };
    // Planned, deterministic, collision-free destinations, computed before the
    // unchanged decision: sort by source id so the same file always keeps the
    // plain name, and give any duplicate (including one created by an office
    // conversion) a stable suffix.
    const usedDestinations = new Set();
    const planned = new Map();
    const plannedItems = [...items].sort((a, b) =>
      String(a.id) < String(b.id) ? -1 : String(a.id) > String(b.id) ? 1 : 0,
    );
    for (const item of plannedItems) {
      const dest = safeDestinationPath(expectedDestination(item));
      if (dest) planned.set(item.id, uniqueDestination(dest, item.id, usedDestinations));
    }
    const destinationOf = (item) => planned.get(item.id) || expectedDestination(item);
    const unchangedOf = (item) => {
      const known = knownOf(item);
      return Boolean(
        known &&
          known.path === destinationOf(item) &&
          known.sourcePath === item.path &&
          Number(known.sourceSize) === Number(item.size || 0) &&
          String(known.modifiedTime || '') === String(item.modifiedTime || ''),
      );
    };
    const oversized = (item) => Number(item.size || 0) > maxFileBytes;
    // Only an object replaced at the same destination frees its previous size;
    // a rename leaves the old key behind, so it earns no credit. The delta is
    // signed: a shrinking replacement offsets other files' growth.
    const creditOf = (item, destination = destinationOf(item)) => {
      const known = knownOf(item);
      if (!known || !Number(known.size)) return 0;
      return known.path === destination ? Number(known.size) : 0;
    };
    const toCopy = items.filter((item) => !unchangedOf(item) && !oversized(item));
    const measurable = toCopy.reduce(
      (sum, item) => sum + Number(item.size || 0) - creditOf(item),
      0,
    );
    if (measurable > remaining) {
      progress.quota.reached = true;
      await finish('failed', 'the import does not fit the free space in your drive');
      return { status: 'failed' };
    }

    const s3 = d.s3For(storageCredential);
    // Retry old objects a previous run could not delete, before anything new.
    if (typeof s3.delete === 'function') {
      let clearedOld = false;
      for (const [entryKey, entry] of Object.entries(map)) {
        if (!entryKey.startsWith('cleanup:old:') || !entry || !entry.path) continue;
        let allowed = true;
        if (d.objectExists) {
          try {
            const probe = await d.objectExists(request.slug, entry.path, request);
            const exists = typeof probe === 'boolean' ? probe : Boolean(probe && probe.exists);
            const probeEtag = typeof probe === 'object' && probe ? String(probe.etag || '') : '';
            if (!exists) {
              allowed = false;
              delete map[entryKey];
              clearedOld = true;
            } else if (!entry.etag || probeEtag !== entry.etag) {
              // A member edited it since: leave it alone and stop tracking it.
              allowed = false;
              delete map[entryKey];
              clearedOld = true;
            }
          } catch {
            allowed = false;
          }
        }
        if (!allowed) continue;
        if (owner && !core.owns(config.dir, request.requestId, owner)) throw FENCED;
        try {
          const deleted = await s3.delete(entry.path);
          if (deleted && deleted.answer && deleted.answer.ok !== false) {
            delete map[entryKey];
            clearedOld = true;
          }
        } catch {
          // Kept for the next retry.
        }
      }
      if (clearedOld) core.saveMap(config.dir, request.slug, map);
    }
    for (const item of items) {
      if (await stopIfCancelled()) return { status: 'failed', cancelled: true };
      if (unchangedOf(item)) {
        progress.files.skipped += 1;
        continue;
      }
      if (oversized(item)) {
        progress.skipped.push({ path: item.path, reason: 'file too large' });
        continue;
      }
      // A long file phase outlives an access token; refresh when needed and
      // rebuild the provider client for the next download.
      await refresh();
      api = provider();
      let downloaded;
      try {
        // The adapter caps the read while streaming, so an oversized download
        // (including a Google export whose size is unknown up front) is aborted
        // before it is buffered.
        downloaded = await api.download(item, { maxBytes: maxFileBytes });
      } catch (error) {
        const reason = /file too large/i.test(messageOf(error)) ? 'file too large' : messageOf(error);
        progress.skipped.push({ path: item.path, reason });
        continue;
      }
      if (downloaded.bytes.length > maxFileBytes) {
        progress.skipped.push({ path: item.path, reason: 'file too large' });
        continue;
      }
      let bytes = downloaded.bytes;
      let mimeType = downloaded.mimeType || item.mimeType;
      let destination = planned.get(item.id) || safeDestinationPath(item.path);
      if (!destination) {
        progress.skipped.push({ path: item.path, reason: 'unsafe path' });
        continue;
      }
      const converted = await d.convert(bytes, item.name, {
        mimeType,
        maxBytes: maxFileBytes,
        ...(d.tmpdir ? { tmpdir: d.tmpdir } : {}),
        ...(d.spawnImpl ? { spawnImpl: d.spawnImpl } : {}),
      });
      if (!converted.ok) {
        progress.files.failed += 1;
        progress.conversionFailures.push({ path: item.path, reason: converted.error || 'conversion failed' });
        continue;
      }
      if (converted.converted) {
        bytes = converted.bytes;
        mimeType = converted.mimeType || mimeType;
        if (converted.name !== expectedDestination(item).slice(expectedDestination(item).lastIndexOf('/') + 1)) {
          // The provider reported a different type than the tree knew: plan a
          // unique destination for the converted name now.
          const prefix = (planned.get(item.id) || item.path).slice(0, (planned.get(item.id) || item.path).lastIndexOf('/') + 1);
          const candidate = safeDestinationPath(`${prefix}${converted.name}`);
          destination = candidate ? uniqueDestination(candidate, item.id, usedDestinations) : null;
        }
        if (!destination) {
          progress.skipped.push({ path: item.path, reason: 'unsafe path' });
          continue;
        }
        progress.files.converted += 1;
      }
      // The temporary storage key is write-only: ask the storage service
      // whether this path already holds an object before an unconditional PUT.
      // Only the exact object this map recorded (same path and ETag) may be
      // replaced; anything else — a member's edit, or a file that is not ours —
      // keeps its path and the import lands on a suffixed name.
      const knownBefore = knownOf(item);
      if (d.objectExists) {
        let candidate = destination;
        let blocked = false;
        let confirmed = false;
        for (let attempt = 0; attempt < 20; attempt += 1) {
          let probe;
          try {
            probe = await d.objectExists(request.slug, candidate, request);
          } catch (error) {
            progress.skipped.push({
              path: candidate,
              reason: `destination check failed: ${messageOf(error)}`,
            });
            blocked = true;
            break;
          }
          const taken = typeof probe === 'boolean' ? probe : Boolean(probe && probe.exists);
          const etag = typeof probe === 'object' && probe ? String(probe.etag || '') : '';
          const ours =
            knownBefore &&
            knownBefore.path === candidate &&
            Boolean(knownBefore.etag) &&
            knownBefore.etag === etag;
          if (!taken || ours) {
            confirmed = true;
            break;
          }
          candidate = uniqueDestination(
            candidate,
            attempt === 0 ? item.id : `${item.id}-${attempt}`,
            usedDestinations,
          );
        }
        if (blocked) continue;
        if (!confirmed) {
          // Every candidate was taken: never upload to an unprobed path.
          progress.skipped.push({ path: destination, reason: 'no free destination' });
          continue;
        }
        destination = candidate;
      }
      const credit = creditOf(item, destination);
      const used = Number(progress.quota.written || 0);
      if (used + bytes.length - credit > remaining) {
        progress.quota.reached = true;
        progress.skipped.push({ path: destination, reason: 'quota' });
        break;
      }
      // Fence right before the external write: a lease lost during the awaited
      // download or conversion must not land this object any more.
      if (owner && !core.owns(config.dir, request.requestId, owner)) throw FENCED;
      const put = await s3.put(destination, bytes, mimeType);
      if (put && put.answer && put.answer.ok === false) {
        progress.skipped.push({ path: destination, reason: `storage answered ${put.answer.status}` });
        continue;
      }
      // A moved or renamed file leaves its old object behind; remove it so the
      // mirror stays a mirror and the freed space is real. A delete that fails
      // (or an S3 client that reports it) keeps the previous map entry, so the
      // next run uploads again and retries the cleanup rather than forgetting it.
      const previous = knownOf(item);
      const claimedByAnother = (candidate) =>
        [...planned.entries()].some(([otherId, dest]) => otherId !== item.id && dest === candidate);
      if (previous && previous.path && previous.path !== destination) {
        let removed = false;
        if (owner && !core.owns(config.dir, request.requestId, owner)) throw FENCED;
        if (claimedByAnother(previous.path)) {
          // Another item is landing on that path now: never delete it.
          removed = true;
        } else if (typeof s3.delete === 'function') {
          // Delete only the exact object this map wrote: a member's edit of
          // the old path must survive.
          let allowed = true;
          if (d.objectExists) {
            try {
              const probe = await d.objectExists(request.slug, previous.path, request);
              const exists = typeof probe === 'boolean' ? probe : Boolean(probe && probe.exists);
              const probeEtag = typeof probe === 'object' && probe ? String(probe.etag || '') : '';
              if (!exists) {
                allowed = false;
                removed = true;
              } else if (!previous.etag || probeEtag !== previous.etag) {
                allowed = false;
                removed = true;
              }
            } catch {
              allowed = false;
            }
          }
          if (allowed) {
            if (owner && !core.owns(config.dir, request.requestId, owner)) throw FENCED;
            try {
              const deleted = await s3.delete(previous.path);
              const okDelete = Boolean(deleted && deleted.answer && deleted.answer.ok !== false);
              removed = okDelete;
              if (!okDelete) {
                progress.skipped.push({ path: previous.path, reason: 'old copy could not be deleted; will retry' });
                map[`cleanup:old:${previous.path}`] = { path: previous.path, etag: previous.etag || '' };
              }
            } catch {
              removed = false;
              progress.skipped.push({ path: previous.path, reason: 'old copy could not be deleted; will retry' });
              map[`cleanup:old:${previous.path}`] = { path: previous.path, etag: previous.etag || '' };
            }
          }
        }
        if (!removed && !map[`cleanup:old:${previous.path}`]) {
          progress.skipped.push({ path: previous.path, reason: 'old copy left in place (changed or untracked)' });
        }
      }
      const etagOf =
        put && put.answer && put.answer.headers && typeof put.answer.headers.get === 'function'
          ? put.answer.headers.get('etag') || ''
          : '';
      map[item.id] = {
        path: destination,
        sourcePath: item.path,
        sourceSize: Number(item.size || 0),
        size: bytes.length,
        modifiedTime: item.modifiedTime || '',
        ...(etagOf ? { etag: etagOf } : {}),
      };
      progress.files.copied += 1;
      progress.files.bytes += bytes.length;
      progress.quota.written = used + bytes.length - credit;
      core.saveMap(config.dir, request.slug, map);
      update({ phase: 'files', progress: { ...progress } });
    }
    core.saveMap(config.dir, request.slug, map);

    // Mail: IMAP CREATE + APPEND, under the same running quota cap. Every
    // appended message id is recorded so a re-run does not duplicate it.
    if (!progress.quota.reached) {
      update({ phase: 'mail', progress: { ...progress } });
      if (!config.imap.host) {
        progress.skipped.push({ path: 'mail', reason: 'imap is not configured' });
      } else if (config.imap.shared && config.imap.host !== 'smtp4dev') {
        // The shared-login mode belongs to the dev inbox; never on a real host.
        progress.skipped.push({ path: 'mail', reason: 'shared mailbox login is only allowed for the dev inbox' });
      } else if (!config.imap.shared && config.imap.user) {
        // A shared login on a real deployment would mix members' mail, so it
        // is refused; without a shared login the member's own address is the
        // mailbox login (the per-member path).
        progress.skipped.push({ path: 'mail', reason: 'per-member mailbox credentials are required' });
      } else if (!config.imap.secure && !(config.imap.host === 'smtp4dev' && config.imap.shared)) {
        // Plaintext IMAP needs both the dev-inbox host and its flag: a hostname
        // alone could resolve to anything.
        progress.skipped.push({ path: 'mail', reason: 'TLS is required for a real IMAP server' });
      } else {
        await refresh();
        api = provider();
        let imap;
        try {
          imap = await d.imapConnect({
            host: config.imap.host,
            port: config.imap.port,
            secure: config.imap.secure,
            // The member's own address is the mailbox login on a real server;
            // an explicit service login overrides it.
            user: config.imap.user || request.login || '',
            password: config.imap.password,
          });
          beat();
          const folders = await api.mailFolders();
          let mailboxMapChanged = false;
          for (const folder of folders) {
            if (await stopIfCancelled()) {
              if (imap && imap.logout) { try { await imap.logout(); } catch { /* closed */ } }
              return { status: 'failed', cancelled: true };
            }
            await imap.create(folder.path);
            progress.mail.folders += 1;
            let pageToken = '';
            do {
              if (await stopIfCancelled()) {
                if (imap && imap.logout) { try { await imap.logout(); } catch { /* closed */ } }
                return { status: 'failed', cancelled: true };
              }
              // A long mail phase can outlive the access token: refresh and
              // rebuild the provider before every page.
              await refresh();
              api = provider();
              beat();
              const page = await api.mailMessages(folder.id, pageToken ? { pageToken } : {});
              const messages = Array.isArray(page) ? page : (page && page.messages) || [];
              pageToken = Array.isArray(page) ? '' : (page && page.nextPageToken) || '';
              for (const message of messages) {
                if (await stopIfCancelled()) {
                  if (imap && imap.logout) { try { await imap.logout(); } catch { /* closed */ } }
                  return { status: 'failed', cancelled: true };
                }
                if (message.oversized) {
                  progress.skipped.push({
                    path: `mail:${folder.path}/${message.id}`,
                    reason: 'message too large',
                  });
                  continue;
                }
                if (message.failed) {
                  progress.skipped.push({
                    path: `mail:${folder.path}/${message.id}`,
                    reason: message.reason || 'message could not be fetched',
                  });
                  continue;
                }
                // The folder is part of the key: a Gmail message under several
                // labels belongs in each label's folder once.
                const marker = `mail:${folder.id}:${message.id}`;
                if (map[marker]) continue;
                if (Number(progress.quota.written || 0) + message.raw.length > remaining) {
                  progress.quota.reached = true;
                  progress.skipped.push({ path: `mail:${folder.path}`, reason: 'quota' });
                  break;
                }
                try {
                  if (owner && !core.owns(config.dir, request.requestId, owner)) throw FENCED;
                  await imap.append(
                    folder.path,
                    message.raw,
                    message.date ? { date: new Date(message.date) } : {},
                  );
                  progress.mail.messages += 1;
                  progress.quota.written = Number(progress.quota.written || 0) + message.raw.length;
                  map[marker] = { folder: folder.path };
                  mailboxMapChanged = true;
                  core.saveMap(config.dir, request.slug, map);
                } catch (error) {
                  progress.skipped.push({ path: `mail:${folder.path}/${message.id}`, reason: messageOf(error) });
                }
              }
              update({ phase: 'mail', progress: { ...progress } });
              if (progress.quota.reached) break;
            } while (pageToken);
            if (progress.quota.reached) break;
          }
          if (mailboxMapChanged) core.saveMap(config.dir, request.slug, map);
        } catch (error) {
          progress.skipped.push({ path: 'mail', reason: messageOf(error) });
        } finally {
          if (imap && imap.logout) { try { await imap.logout(); } catch { /* closed */ } }
        }
      }
    }

    // Calendar and contacts: into the member's default collections.
    if (!progress.quota.reached) {
      if (await stopIfCancelled()) return { status: 'failed', cancelled: true };
      update({ phase: 'groupware', progress: { ...progress } });
      await refresh();
      api = provider();
      if (!request.login) {
        progress.skipped.push({ path: 'calendar/contacts', reason: 'no account login' });
      } else {
        // A crashed job can leave an earlier talos-import-* token behind: clear
        // those for this member before minting this attempt's own password. A
        // worker that lost its lease must not sweep the replacement's token.
        if (!(owner && !core.owns(config.dir, request.requestId, owner))) {
          try {
            await d.revokeJobTokens?.({
              uid: request.login,
              shouldContinue: () => !owner || core.owns(config.dir, request.requestId, owner),
            });
          } catch (error) {
            console.error('[import] stale app password sweep failed:', messageOf(error));
          }
        }
        // One name per attempt: a member's own password and a replacement
        // worker's attempt are never revoked by a stale worker's cleanup.
        const appPasswordName = `talos-import-${request.requestId}-${crypto.randomBytes(4).toString('hex')}`;
        const minted = d.mintAppPassword
          ? await d.mintAppPassword({ uid: request.login, name: appPasswordName })
          : { error: 'not configured' };
        if (!minted || minted.error) {
          progress.skipped.push({ path: 'calendar/contacts', reason: (minted && minted.error) || 'no app password' });
        } else {
          try {
            const dav = d.nextcloudFor(request.login, minted.token);
            beat();
            const calendar = await dav.defaultCalendar();
            if (!calendar) {
              progress.skipped.push({ path: 'calendar', reason: 'no default calendar' });
            } else {
              beat();
              const calendars = await api.calendars();
              for (const entry of calendars) {
                for (let index = 0; index < entry.events.length; index += 1) {
                  if (await stopIfCancelled()) return { status: 'failed', cancelled: true };
                  // The source event's own UID names the destination resource:
                  // a reordered listing never overwrites another record.
                  const sourceId = uidOf(entry.events[index]) || `${entry.id}-${index}`;
                  const eventId = `${request.slug}-${sourceId}`;
                  try {
                    if (owner && !core.owns(config.dir, request.requestId, owner)) throw FENCED;
                    await dav.putEvent(calendar.href, eventId, entry.events[index]);
                    progress.calendar.events += 1;
                  } catch (error) {
                    progress.skipped.push({ path: `calendar:${entry.name}#${index}`, reason: messageOf(error) });
                  }
                  beat();
                }
              }
            }
            beat();
            const book = await dav.defaultAddressBook();
            if (!book) {
              progress.skipped.push({ path: 'contacts', reason: 'no default address book' });
            } else {
              beat();
              const contacts = await api.contacts();
              for (let index = 0; index < contacts.length; index += 1) {
                if (await stopIfCancelled()) return { status: 'failed', cancelled: true };
                const sourceId = uidOf(contacts[index]) || `contact-${index}`;
                try {
                  if (owner && !core.owns(config.dir, request.requestId, owner)) throw FENCED;
                  await dav.putContact(book.href, `${request.slug}-${sourceId}`, contacts[index]);
                  progress.contacts.count += 1;
                } catch (error) {
                  progress.skipped.push({ path: `contact:${index}`, reason: messageOf(error) });
                }
                beat();
              }
            }
            update({ phase: 'groupware', progress: { ...progress } });
          } catch (error) {
            progress.skipped.push({ path: 'calendar/contacts', reason: messageOf(error) });
          } finally {
            if (d.revokeAppPassword && owner && !core.owns(config.dir, request.requestId, owner)) {
              console.error('[import] fenced: skipping app password revoke');
            } else if (d.revokeAppPassword) {
              try {
                const revoked = await d.revokeAppPassword({ uid: request.login, name: appPasswordName });
                if (revoked && revoked.revoked === false) {
                  console.error('[import] the Nextcloud app password could not be revoked');
                  progress.skipped.push({ path: 'nextcloud:app-password', reason: 'revoke failed' });
                }
              } catch (error) {
                console.error('[import] app password revoke failed:', messageOf(error));
                progress.skipped.push({ path: 'nextcloud:app-password', reason: messageOf(error) });
              }
            }
          }
        }
      }
    }

    if (await stopIfCancelled()) return { status: 'failed', cancelled: true };
    await finish('completed');
    core.prune(config.dir, now());
    return { status: 'completed', notified };
  } catch (error) {
    console.error('[import] job failed:', messageOf(error));
    await finish('failed', messageOf(error));
    return { status: 'failed', error: messageOf(error) };
  }
}

async function pollOnce({ config, deps = {} } = {}) {
  if (!config.dir) return { processed: 0 };
  core.discardTerminalTokens(config.dir);
  const pending = core.pendingRequests(config.dir);
  if (!pending.length) return { processed: 0 };
  const request = pending[0];
  const result = await processJob({ config, request, deps });
  return { processed: result.skipped ? 0 : 1, requestId: request.requestId, result };
}

function start({ config, deps = {} } = {}) {
  const server = http.createServer((req, res) => {
    if (req.url === '/healthz') {
      res.writeHead(200, { 'content-type': 'text/plain' });
      res.end('ok');
      return;
    }
    res.writeHead(404, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ error: 'not found' }));
  });
  server.listen(config.port);
  let busy = false;
  const tick = async () => {
    if (busy) return;
    busy = true;
    try {
      do {
        const result = await pollOnce({ config, deps });
        if (!result.processed) break;
      } while (true);
    } catch (error) {
      console.error('[import] poll failed:', messageOf(error));
    } finally {
      busy = false;
    }
  };
  const timer = setInterval(tick, config.pollMs);
  tick();
  return { server, timer, tick };
}

if (require.main === module) {
  const config = configFromEnv(process.env);
  if (!config.dir || !config.key) {
    console.error('[import] IMPORT_DIR and IMPORT_KEY must be set');
    process.exit(1);
  }
  start({ config });
  console.log(`[import] importer listening on ${config.port}, draining ${config.dir}`);
}

module.exports = {
  configFromEnv,
  processJob,
  pollOnce,
  start,
  reportOf,
  notificationText,
  mintBucketCredentials,
  releaseBucketCredentials,
  objectExistsViaStorage,
  revokeCapabilityViaStorage,
  readBucketUsage,
  safeDestinationPath,
  DEFAULT_QUOTA_BYTES,
};
