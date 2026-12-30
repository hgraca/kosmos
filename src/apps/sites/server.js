// Serves each site host from its owner's repository, built once per commit.
//
// The build runs elsewhere: `sync.js` watches the repositories and starts a Job
// that runs `builder.js`, so this process never executes a user's code and holds
// the session secrets a build must not see.
const crypto = require('node:crypto');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const zlib = require('node:zlib');

const {
  clientAddress,
  SIGNUP_LIMIT,
  TESTER_LIMIT,
  START_LIMIT,
  VOUCHER_LIMIT,
  PROFILE_LIMIT,
  FEEDBACK_LIMIT,
  CONTACT_LIMIT,
} = require('./ratelimit');
const { held: heldSignups, slug: slugifyAddress, isEmail } = require('./signup');
const {
  validateTesterEmail,
  validateTesterConsent,
  removeTesterSignup,
  ensureSchema,
  recordTesterSignup,
} = require('./tester');
const {
  validateCount: validVoucherCount,
  createVouchers,
  listVouchers,
  ensureSchema: ensureVouchersSchema,
} = require('./vouchers');
const {
  FIELDS: COMPLIANCE_FIELDS,
  MAX_LENGTH: COMPLIANCE_MAX_LENGTH,
  FORM_BODY_LIMIT: COMPLIANCE_FORM_BODY_LIMIT,
  validateProfile: validateComplianceProfile,
  getProfile: readComplianceProfile,
  saveProfile: writeComplianceProfile,
  ensureSchema: ensureComplianceSchema,
} = require('./compliance');
const {
  IMAGE_EXTENSIONS: FEEDBACK_IMAGE_EXTENSIONS,
  MAX_TITLE: FEEDBACK_MAX_TITLE,
  MAX_DESCRIPTION: FEEDBACK_MAX_DESCRIPTION,
  MAX_COMMENT: FEEDBACK_MAX_COMMENT,
  MAX_SCREENSHOTS: FEEDBACK_MAX_SCREENSHOTS,
  MAX_SCREENSHOT_BYTES: FEEDBACK_MAX_SCREENSHOT_BYTES,
  MULTIPART_BODY_LIMIT: FEEDBACK_BODY_LIMIT,
  validateFeedback,
  validateComment,
  validateStatus,
  imageType,
  cleanFilename,
  localPart: feedbackLocalPart,
  ensureSchema: ensureFeedbackSchema,
  createFeedback,
  listFeedback,
  readFeedback,
  addComment: addFeedbackComment,
  setStatus: setFeedbackStatus,
  readAttachment,
} = require('./feedback');
const { feedbackAdminEmail, feedbackAuthorEmail } = require('./feedback-mail');
const { uuidv7 } = require('./uuidv7');
const {
  siteView,
  createViewBuffer,
  forgetMember,
  queryUsage,
  recordUsage,
  finaliseUsage,
  dayOf,
  ensureSchema: ensureUsageSchema,
} = require('./usage');
const {
  classifyLogBody,
  decodeOtlpLogs,
  sitesHostsFrom,
  createAggregator,
} = require('./usage-collector');
const { record: auditRecord } = require('./audit');
const { record: recordAcceptance, read: readAcceptance } = require('./acceptance');
const { record: recordEmailChange, read: readEmailHistory } = require('./emails');
// The image copies platform/src/legal to ./legal; a source checkout keeps it
// under platform/src/legal.
function loadLegal(name) {
  try {
    return require(`./legal/${name}`);
  } catch (error) {
    if (error.code !== 'MODULE_NOT_FOUND') throw error;
    return require(`./platform/src/legal/${name}`);
  }
}
const { TERMS_VERSION } = loadLegal('terms.mjs');
const { PRIVACY_VERSION } = loadLegal('privacy.mjs');
const { CONTROLLER_CONTACT } = loadLegal('contact.mjs');
const { createMailer } = require('./mail');
const { DEFAULT_DOMAIN, slugFor } = require('./hosts');
const {
  validLogin: validExportLogin,
  validSlug: validExportSlug,
  queue: queueExport,
  status: exportStatus,
  claimArchive: claimExport,
} = require('./export');
const {
  validSlug: validImportSlug,
  availableProviders: importProviders,
  authorizeUrl: importAuthorizeUrl,
  exchangeCode: importExchangeCode,
  queue: queueImport,
  status: importStatus,
  loadClients: loadImportClients,
} = require('./import');

const PORT = Number(process.env.PORT || 8080);
const DATA_DIR = process.env.DATA_DIR || '/data';
const AUDIT_DIR = process.env.AUDIT_DIR || path.join(DATA_DIR, 'audit');
const ACCEPTANCE_DIR = process.env.ACCEPTANCE_DIR || path.join(DATA_DIR, 'acceptances');
const EMAIL_HISTORY_DIR = process.env.EMAIL_HISTORY_DIR || path.join(DATA_DIR, 'emails');
// The CMS publishes through this server, so it keeps a write token of its own;
// the build Job holds none.
const FORGEJO = process.env.FORGEJO_URL || `https://git.${DEFAULT_DOMAIN}`;
const TOKEN = process.env.FORGE_TOKEN || '';
// The service that can end a provider session without a browser.
const SESSIONS_URL = process.env.SESSIONS_URL || '';
const SESSIONS_TOKEN = process.env.SESSIONS_TOKEN || '';
// The service that creates a member's bucket and mints their key. It holds the
// credential that administers the object store; this process never does.
const STORAGE_URL = process.env.STORAGE_URL || '';
const STORAGE_TOKEN = process.env.STORAGE_TOKEN || '';
const STORAGE_MAX_BODY = 8 * 1024;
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
// `talos-cloud.local` and `www.talos-cloud.local` are the platform's own site: the same
// machinery, addressed without a slug. A branch instance answers on its own
// hosts, so the list is configuration.
const { platformHosts, platformScope, platformRef, cookieName } = require('./hosts');

const PLATFORM_ORG = process.env.PLATFORM_ORG || '';
const PLATFORM_HOSTS = platformHosts(process.env.PLATFORM_HOSTS);
const PLATFORM_SCOPE = platformScope(PLATFORM_HOSTS);
// What the portal's 404 on the identity host is built from — Astro's assets and
// the favicon. Nothing else of the platform's build is reachable there.
const IDENTITY_ASSET = /^\/(?:_astro\/|favicon\.svg$)/;
// A branch instance serves its own ref of the platform's site, read-only.
const PLATFORM_REF = platformRef(process.env.PLATFORM_REF);
const PREVIEW = PLATFORM_REF !== 'HEAD';
const CMS_COOKIE = cookieName(PLATFORM_REF);
const CMS_STATE_COOKIE = `${CMS_COOKIE}_state`;

// The CMS signs in through the forge, but Forgejo shows a consent page on every
// login for a public client. Doing the exchange here, with a confidential
// client, makes the first authorisation the last one: the browser never holds
// the secret, and the token it needs is handed over on each visit.
// The realm's public issuer, supplied by the manifest. Not defaulted: a wrong
// one would sign people in against a realm this deployment does not have.
const ISSUER = process.env.KC_ISSUER;
if (!ISSUER) throw new Error('KC_ISSUER must be set to the realm issuer');
let issuerUrl;
try {
  issuerUrl = new URL(ISSUER);
} catch {
  throw new Error(`KC_ISSUER is not a URL: ${ISSUER}`);
}
if (!/^https?:$/.test(issuerUrl.protocol)) {
  throw new Error(`KC_ISSUER must be an http(s) URL: ${ISSUER}`);
}
// OIDC paths are appended to the raw value: a query or
// fragment would turn every endpoint into a tainted path.
if (issuerUrl.search || issuerUrl.hash) {
  throw new Error(`KC_ISSUER must not carry a query or fragment: ${ISSUER}`);
}
// The same shape the scripts and the session service hold: a
// value without a realm builds endpoints no provider will answer.
const issuerSegments = issuerUrl.pathname.split('/').filter(Boolean);
const ISSUER_REALM = issuerSegments[issuerSegments.length - 1];
if (issuerSegments[issuerSegments.length - 2] !== 'realms' || !ISSUER_REALM) {
  throw new Error(`KC_ISSUER must name a realm: ${ISSUER}`);
}
if (issuerUrl.pathname.endsWith('/')) {
  throw new Error(`KC_ISSUER must not end at a slash: ${ISSUER}`);
}
// A value the parser had to normalize maps to another path.
if (issuerUrl.href !== ISSUER) {
  throw new Error(`KC_ISSUER must not need normalization: ${ISSUER}`);
}
// The provider's own origin, derived: the CSP and the account-console route
// must agree with the issuer, and a second copy is what drifts.
const ISSUER_ORIGIN = issuerUrl.origin;
// hostname, not host: the request side is port-stripped already.
const ISSUER_HOST = issuerUrl.hostname;
// The issuer's path, and whatever precedes /realms/<realm>, so a provider
// mounted under a prefix still matches its account console.
const ISSUER_PATH = issuerUrl.pathname;
const ISSUER_PREFIX = ISSUER_PATH.slice(0, -`/realms/${ISSUER_REALM}`.length);
const ACCOUNT_PATHS = [`${ISSUER_PATH}/account`, `${ISSUER_PREFIX}/realms/master/account`];
function isAccountPath(pathname) {
  return ACCOUNT_PATHS.some((base) => pathname === base || pathname.startsWith(`${base}/`));
}
const KC_CLIENT_ID = process.env.KC_CLIENT_ID || '';
const KC_CLIENT_SECRET = process.env.KC_CLIENT_SECRET || '';
// The only action the account page may request.
const LOGIN_ACTIONS = new Set(['CONFIGURE_TOTP']);
const CMS_COOKIE_SECRET = process.env.CMS_COOKIE_SECRET || '';
// Page views hash visitors with a secret of their own, never the session key.
const USAGE_HASH_SECRET = process.env.USAGE_HASH_SECRET || '';
// The internal port Traefik's OTLP access-log export is delivered to.
const USAGE_INGEST_PORT = Number(process.env.USAGE_INGEST_PORT || 0);
const USAGE_INGEST_MAX_BODY = Number(process.env.USAGE_INGEST_MAX_BODY || 8 * 1024 * 1024);
const USAGE_FLUSH_MS = Number(process.env.USAGE_FLUSH_MS || 30_000);
const USAGE_FINALISE_MS = Number(process.env.USAGE_FINALISE_MS || 60 * 60 * 1000);
const USAGE_MAX_KEYS = Number(process.env.USAGE_MAX_KEYS || 5000);
// Logins whose usage history is being erased: their views stay anonymous.
const erasingMembers = new Set();
// The realm idles a session out at 1800s; a portal cookie that outlives it
// answers "signed in" for a session the provider has already ended.
const TOKEN_TTL_MS = 30 * 60 * 1000;

// Signing a person up creates their account with a service account, not with
// their browser: the portal holds these and the provider only accepts the portal.
// Signing up writes a request onto the volume this pod shares with the seeder;
// the portal holds no identity-provider credential at all.
const { usableSession } = require('./session-guard');
const {
  loadProviders,
  providersForPage,
  authorizeUrl: providerAuthorizeUrl,
  stateCookie: providerStateCookie,
  exchange: exchangeProviderCode,
  sealValue,
  openValue,
  IDENTITY_TTL,
} = require('./social');
const {
  SITE_HOST_OK,
  PASSWORD_MIN,
  PASSWORD_MAX,
  validateSignup,
  recoveryProblem,
  suggestEmail,
  queueSignup,
  statusOf,
  held,
} = require('./signup');
const SIGNUP_DIR = process.env.SIGNUP_DIR || '';
// Export requests share the volume with the seeder, which builds the archive.
const EXPORT_DIR = process.env.EXPORT_DIR || '';
const EXPORT_ON = Boolean(EXPORT_DIR) && PLATFORM_REF === 'HEAD';
// The environment's backups bucket: the backoffice lists snapshots from it and
// queues backup/verify/restore/download requests in backup_requests for the
// backup runner; local and demo have no bucket.
const backups = require('./backups');
const BACKUP_S3_ON = backups.configured(process.env) && PLATFORM_REF === 'HEAD';
const BACKUP_RETENTION = Number(process.env.BACKUP_RETENTION_COUNT || 30) || 30;
// Backup downloads keep their own export queue: the seeder drains requests/ for
// members and would fail a backup record that names no member account.
const BACKUP_EXPORT_DIR = EXPORT_DIR ? require('node:path').join(EXPORT_DIR, 'backups') : '';
// Cloud import requests share the volume with the importer service; this key
// seals the provider token until the worker opens it.
const IMPORT_DIR = process.env.IMPORT_DIR || '';
const IMPORT_KEY = process.env.IMPORT_KEY || '';
// The portal signs each request's storage capability; the storage service
// verifies it and the importer only carries the value.
const IMPORT_CAPABILITY_KEY = process.env.IMPORT_CAPABILITY_KEY || '';
const IMPORT_ON =
  Boolean(IMPORT_DIR) && Boolean(IMPORT_KEY) && Boolean(IMPORT_CAPABILITY_KEY) && PLATFORM_REF === 'HEAD';
const IMPORT_CLIENTS = loadImportClients(process.env.IMPORT_CLIENTS || '');
const IMPORT_STATE_COOKIE = 'talos_cloud_import_state';
// Account removal requests live on the same volume the seeder mounts.
const DELETION_DIR = process.env.DELETION_DIR || '';
const {
  confirmationAccepted,
  requestDeletion,
  deletionStatus,
  deletionTombstoned,
  deletionProtected,
  deletionTokenOwners,
  deletionDeclaredAccounts,
  validSlug: validDeletionSlug,
} = require('./deletion');
// The platform administrator owns the seeder tokens and the platform org; a
// preview has no seeder watching its volume, so neither may schedule removal.
const PLATFORM_ADMIN_LOGIN = process.env.PLATFORM_ADMIN_LOGIN || '';
const ADMIN_GROUP = process.env.ADMIN_GROUP || 'talos-cloud-admins';
const VOUCHER_FILTER_ERRORS = {
  id: 'the voucher id must be a UUID',
  userId: 'the user id must be a UUID',
  state: 'the state must be all, used or unused',
  page: 'the page must be a whole number from 1',
  pageSize: 'the page size must be a whole number from 1 to 100',
};
const FEEDBACK_ADMIN_ADDRESS =
  PLATFORM_ADMIN_LOGIN || `${process.env.PLATFORM_NAME || 'talos-cloud'}-admin@${DEFAULT_DOMAIN}`;
const FEEDBACK_FIELD_ERRORS = {
  type: 'the type must be suggestion or bug',
  title: `the title must be text of at most ${FEEDBACK_MAX_TITLE} characters`,
  description: `the description must be text of at most ${FEEDBACK_MAX_DESCRIPTION} characters`,
  severity: 'a bug report needs a severity of blocker, major or minor',
  body: `the comment must be text of at most ${FEEDBACK_MAX_COMMENT} characters`,
  status: 'the status must be new, approved, rejected or done',
  page: 'the page must be a whole number from 1',
  screenshots: 'the screenshots could not be accepted',
};
const FEEDBACK_UPLOAD_ERRORS = {
  count: `a bug report carries at most ${FEEDBACK_MAX_SCREENSHOTS} screenshots`,
  size: `each screenshot is at most ${FEEDBACK_MAX_SCREENSHOT_BYTES / (1024 * 1024)} MB`,
  type: 'a screenshot must be a PNG, JPEG or WebP image',
  suggestion: 'only a bug report may carry screenshots',
};
const FEEDBACK_UUID =
  '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}';
const FEEDBACK_DETAIL_PATH = new RegExp(`^/feedback/reports/(${FEEDBACK_UUID})$`, 'i');
const FEEDBACK_COMMENTS_PATH = new RegExp(`^/feedback/reports/(${FEEDBACK_UUID})/comments$`, 'i');
const FEEDBACK_STATUS_PATH = new RegExp(`^/feedback/reports/(${FEEDBACK_UUID})/status$`, 'i');
const FEEDBACK_ATTACHMENT_PATH = new RegExp(
  `^/feedback/reports/(${FEEDBACK_UUID})/attachments/(${FEEDBACK_UUID})$`,
  'i',
);

const SIGNUP_KEY = process.env.SIGNUP_KEY || '';
// A branch instance has no seeder reading its volume: a queued signup there
// would wait forever, so the form is off.
const SIGNUP_ON = Boolean(process.env.SIGNUP_DIR) && Boolean(SIGNUP_KEY) && PLATFORM_REF === 'HEAD';
// The addresses are ours to give out, so the domain is the platform's own.
const SIGNUP_DOMAIN = process.env.SIGNUP_EMAIL_DOMAIN || DEFAULT_DOMAIN;
// The external providers a sign-up may use. The seeder reads the same catalogue
// and turns it into Keycloak identity providers for sign-in.
const SOCIAL_PROVIDERS = loadProviders(process.env.SOCIAL_PROVIDERS || '');
const SIGNUP_IDENTITY_COOKIE = 'talos_cloud_signup_identity';
const SIGNUP_STATE_COOKIE = 'talos_cloud_signup_state';

// Tester sign-ups keep one address with its creation date in the shared
// PostgreSQL's talos-cloud-core database, and answer through the configured SMTP.
const CORE_DB_HOST = process.env.CORE_DB_HOST || '';
const CORE_DB_PORT = Number(process.env.CORE_DB_PORT || 5432);
const CORE_DB_NAME = process.env.CORE_DB_NAME || '';
const CORE_DB_USER = process.env.CORE_DB_USER || '';
const CORE_DB_PASSWORD = process.env.CORE_DB_PASSWORD || '';
const MAIL_HOST = process.env.MAIL_HOST || '';
const MAIL_PORT = Number(process.env.MAIL_PORT || 1025);
const MAIL_SECURE = process.env.MAIL_SECURE === 'true';
const MAIL_USER = process.env.MAIL_USER || '';
const MAIL_PASSWORD = process.env.MAIL_PASSWORD || '';
const MAIL_FROM = process.env.MAIL_FROM || `Talos Cloud <no-reply@${DEFAULT_DOMAIN}>`;
// A preview writes nothing to the shared database.
const CORE_DB_ON =
  Boolean(CORE_DB_HOST && CORE_DB_NAME && CORE_DB_USER && CORE_DB_PASSWORD) &&
  PLATFORM_REF === 'HEAD';
// The tester sign-up needs the mail host as well as the database.
// The unsubscribe link is an HMAC over the address: without an unpredictable
// secret anyone who knows an address could forge the link, so the tester list
// is off until one is configured. New sign-ups also need mail; an existing
// unsubscribe link works without a mail host.
const TESTER_LIST_ON = CORE_DB_ON && SIGNUP_KEY.length >= 32;
const TESTER_ON = TESTER_LIST_ON && Boolean(MAIL_HOST);

let corePool = null;
let coreSchema = null;
let voucherSchema = null;
let complianceSchema = null;
let feedbackSchema = null;
let usageSchema = null;

function coreDatabase() {
  if (!CORE_DB_ON) return null;
  if (!corePool) {
    // Loaded only where a database is configured: the unit tests import this
    // module without the pg dependency installed.
    const { Pool } = require('pg');
    corePool = new Pool({
      host: CORE_DB_HOST,
      port: CORE_DB_PORT,
      database: CORE_DB_NAME,
      user: CORE_DB_USER,
      password: CORE_DB_PASSWORD,
      max: 2,
      connectionTimeoutMillis: 5_000,
      statement_timeout: 5_000,
      query_timeout: 5_000,
    });
    corePool.on('error', (error) => console.error('[tester] database pool error:', error.message));
  }
  return corePool;
}

function ensureTesterSchema() {
  const pool = coreDatabase();
  if (!pool) return Promise.resolve();
  if (!coreSchema) {
    coreSchema = ensureSchema(pool).catch((error) => {
      coreSchema = null;
      throw error;
    });
  }
  return coreSchema;
}

function ensureVoucherSchema() {
  const pool = coreDatabase();
  if (!pool) return Promise.resolve();
  if (!voucherSchema) {
    voucherSchema = ensureVouchersSchema(pool).catch((error) => {
      voucherSchema = null;
      throw error;
    });
  }
  return voucherSchema;
}

function ensureComplianceSchemaReady() {
  const pool = coreDatabase();
  if (!pool) return Promise.resolve();
  if (!complianceSchema) {
    complianceSchema = ensureComplianceSchema(pool).catch((error) => {
      complianceSchema = null;
      throw error;
    });
  }
  return complianceSchema;
}

function ensureFeedbackSchemaReady() {
  const pool = coreDatabase();
  if (!pool) return Promise.resolve();
  if (!feedbackSchema) {
    feedbackSchema = ensureFeedbackSchema(pool).catch((error) => {
      feedbackSchema = null;
      throw error;
    });
  }
  return feedbackSchema;
}

function ensureUsageSchemaReady() {
  const pool = coreDatabase();
  if (!pool) return Promise.resolve();
  if (!usageSchema) {
    usageSchema = ensureUsageSchema(pool).catch((error) => {
      usageSchema = null;
      throw error;
    });
  }
  return usageSchema;
}

let backupSchema = null;
function ensureBackupRequestsSchemaReady() {
  const pool = coreDatabase();
  if (!pool) return Promise.resolve();
  if (!backupSchema) {
    backupSchema = pool
      .query(
        `CREATE TABLE IF NOT EXISTS backup_requests (
          id text PRIMARY KEY,
          action text NOT NULL,
          stamp text NOT NULL DEFAULT '',
          requested_by text NOT NULL DEFAULT '',
          state text NOT NULL DEFAULT 'queued',
          error text NOT NULL DEFAULT '',
          created_at timestamptz NOT NULL DEFAULT now(),
          updated_at timestamptz NOT NULL DEFAULT now()
        )`,
      )
      .then(() =>
        // The live-row check is advisory: the index is what stops two
        // concurrent posts from both queueing a download of the same stamp.
        pool.query(
          `CREATE UNIQUE INDEX IF NOT EXISTS backup_requests_live_one
             ON backup_requests (action, stamp) WHERE state IN ('queued', 'running')`,
        ),
      )
      .catch((error) => {
        backupSchema = null;
        throw error;
      });
  }
  return backupSchema;
}

let usageBufferInstance = null;
function usageBuffer() {
  const pool = coreDatabase();
  if (!pool) return null;
  if (!usageBufferInstance) {
    usageBufferInstance = createViewBuffer({
      pool,
      ensureSchema: ensureUsageSchemaReady,
      secret: USAGE_HASH_SECRET,
      maxPending: Number(process.env.USAGE_MAX_PENDING || 1000),
      onError: (error) => console.error('[usage] the views could not be recorded:', error.message),
    });
    const timer = setInterval(
      () => void usageBufferInstance.flush(),
      Number(process.env.USAGE_VIEW_FLUSH_MS || 5000),
    );
    if (typeof timer.unref === 'function') timer.unref();
  }
  return usageBufferInstance;
}

let edgeAggregator = null;
function usageEdgeAggregator() {
  if (!edgeAggregator) {
    edgeAggregator = createAggregator({ secret: USAGE_HASH_SECRET, maxKeys: USAGE_MAX_KEYS });
  }
  return edgeAggregator;
}

let edgeFlushing = false;
let edgeInFlight = Promise.resolve();
let edgeWarned = false;
let lastUsageFinalise = 0;
function flushEdgeUsage() {
  if (edgeFlushing) return edgeInFlight;
  const pool = coreDatabase();
  if (!pool) return Promise.resolve();
  edgeFlushing = true;
  edgeInFlight = (async () => {
    try {
      const batch = usageEdgeAggregator().take();
      if (batch.daily.length || batch.visitors.length) {
        try {
          await recordUsage(pool, batch);
          if (edgeWarned) {
            console.log('[usage] edge flush recovered');
            edgeWarned = false;
          }
        } catch (error) {
          usageEdgeAggregator().merge(batch);
          if (!edgeWarned) {
            console.warn('[usage] edge flush failed:', error.message);
            edgeWarned = true;
          }
          return;
        }
      }
      const now = Date.now();
      if (now - lastUsageFinalise >= USAGE_FINALISE_MS) {
        try {
          await finaliseUsage(pool, dayOf());
          lastUsageFinalise = now;
        } catch (error) {
          if (!edgeWarned) {
            console.warn('[usage] finalise failed:', error.message);
            edgeWarned = true;
          }
        }
      }
    } finally {
      edgeFlushing = false;
    }
  })();
  return edgeInFlight;
}

// Traefik posts its OpenTelemetry access logs here over the cluster-internal
// service; only the ingress controller reaches the port (see the NetworkPolicy).
function startUsageIngest() {
  if (!USAGE_INGEST_PORT || !CORE_DB_ON) return null;
  const servedHosts = sitesHostsFrom({
    platformHosts: process.env.PLATFORM_HOSTS || '',
    users: process.env.USERS || '',
    orgs: process.env.ORGS || '',
    domain: process.env.TALOS_CLOUD_DOMAIN || DEFAULT_DOMAIN,
  });
  const ingest = http.createServer(async (req, res) => {
    const pathname = new URL(req.url, 'http://localhost').pathname;
    if (req.method !== 'POST' || pathname !== '/v1/logs') {
      res.writeHead(404, { 'content-type': 'text/plain' });
      res.end('not found');
      return;
    }
    const body = await readBody(req, USAGE_INGEST_MAX_BODY);
    if (!body.ok) {
      refuseBody(res, req, body.status);
      return;
    }
    let payload = body.body;
    const gzipped =
      String(req.headers['content-encoding'] || '').toLowerCase().includes('gzip') ||
      (payload.length > 2 && payload[0] === 0x1f && payload[1] === 0x8b);
    if (gzipped) {
      try {
        payload = zlib.gunzipSync(payload, { maxOutputLength: USAGE_INGEST_MAX_BODY });
      } catch (error) {
        console.error('[usage] the edge export could not be decompressed:', error.message);
        res.writeHead(400, { 'content-type': 'text/plain' });
        res.end('bad gzip');
        return;
      }
    }
    let dropped = 0;
    let stalled = false;
    try {
      for (const text of decodeOtlpLogs(payload)) {
        // Never add while a batch is being written: its restore must fit.
        if (edgeFlushing) await edgeInFlight;
        const view = classifyLogBody(text, { servedHosts });
        if (!view) continue;
        // A full visitor set is flushed mid-batch instead of dropping a hash;
        // a failing store leaves it full, so the rest of the batch is refused
        // and reported rather than dropped in silence.
        if (!stalled && usageEdgeAggregator().full) {
          await flushEdgeUsage();
          if (usageEdgeAggregator().full) stalled = true;
        }
        if (!stalled && usageEdgeAggregator().add(view)) continue;
        dropped += 1;
      }
    } catch (error) {
      console.error('[usage] the edge export could not be decoded:', error.message);
      res.writeHead(400, { 'content-type': 'text/plain' });
      res.end('bad otlp');
      return;
    }
    const partialSuccess = dropped
      ? { rejectedLogRecords: dropped, errorMessage: 'page-view store unavailable' }
      : {};
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ partialSuccess }));
  });
  ingest.listen(USAGE_INGEST_PORT, () =>
    console.log(`[usage] listening for Traefik access logs on ${USAGE_INGEST_PORT}`),
  );
  return ingest;
}

const sendMail = createMailer({
  host: MAIL_HOST,
  port: MAIL_PORT,
  secure: MAIL_SECURE,
  user: MAIL_USER,
  password: MAIL_PASSWORD,
  from: MAIL_FROM,
});

// Feedback mail is best-effort: the row is already saved, and a mail that cannot
// leave must not undo or refuse the member's action.
async function sendFeedbackAdminMail(feedback, { comment = null, attachments = [] } = {}) {
  if (!MAIL_HOST || !FEEDBACK_ADMIN_ADDRESS) return;
  const siteUrl = `https://${PLATFORM_SCOPE}`;
  try {
    const mail = feedbackAdminEmail({ feedback, comment, attachments, siteUrl });
    await sendMail(FEEDBACK_ADMIN_ADDRESS, mail);
  } catch (error) {
    console.warn(`[feedback] the admin mail could not be sent: ${error.message}`);
  }
}

async function sendFeedbackAuthorMail(feedback, authorLogin, options = {}) {
  if (!MAIL_HOST || !authorLogin) return;
  const siteUrl = `https://${PLATFORM_SCOPE}`;
  try {
    const mail = feedbackAuthorEmail({ ...options, feedback, siteUrl });
    await sendMail(authorLogin, mail);
  } catch (error) {
    console.warn(`[feedback] the author mail could not be sent: ${error.message}`);
  }
}

// user -> { token, obtained }. In memory on purpose: a restart costs one silent
// re-authorisation, since the grant already exists.
const sessions = new Map();
// Storage mutations in flight per namespace, so a removal request is not
// scheduled while a bucket or credential write is still completing.
const storageWrites = new Map();

// One recovery-address change per account at a time, so two open sessions
// cannot both decide which address was "previous". Deletion publication takes
// the same lock, so an in-flight change cannot cross the purge boundary.
const accountLocks = new Map();
function withAccountLock(key, task) {
  const previous = accountLocks.get(key) || Promise.resolve();
  const result = previous.then(task, task);
  const settled = result.catch(() => {});
  accountLocks.set(key, settled);
  return result.finally(() => {
    if (accountLocks.get(key) === settled) accountLocks.delete(key);
  });
}

// True when the address belongs to an account being (or already) erased: its
// login or any address hashed onto the deletion request when it was scheduled.
// The tombstone keeps those hashes, so a tester sign-up for an erased address
// is refused without a cross-process lock.
function addressBeingErased(email) {
  if (!DELETION_DIR) return false;
  let names = [];
  try {
    names = fs.readdirSync(DELETION_DIR).filter((name) => name.endsWith('.json'));
  } catch (error) {
    if (error.code === 'ENOENT') return false;
    throw error;
  }
  const address = String(email || '').trim().toLowerCase();
  const hash = crypto.createHash('sha256').update(address).digest('hex');
  for (const name of names) {
    let record;
    try {
      record = JSON.parse(fs.readFileSync(path.join(DELETION_DIR, name), 'utf8'));
    } catch (error) {
      throw new Error(`unreadable deletion record: ${error.message}`);
    }
    if (!record || typeof record !== 'object' || Array.isArray(record)) {
      throw new Error('malformed deletion record');
    }
    if (!['pending', 'deleted', 'failed', 'protected'].includes(record.status)) {
      throw new Error('unknown deletion record state');
    }
    if (record.status === 'failed') continue;
    if (
      !Array.isArray(record.emailHashes) ||
      record.emailHashes.length === 0 ||
      !record.emailHashes.every(
        (value) => typeof value === 'string' && /^[0-9a-f]{64}$/.test(value),
      )
    ) {
      throw new Error('incomplete deletion record');
    }
    if (typeof record.login === 'string' && record.login.toLowerCase() === address) return true;
    if (record.emailHashes.includes(hash)) return true;
  }
  return false;
}

function erasureHashes(emails) {
  const hashes = [];
  for (const value of emails) {
    if (typeof value !== 'string' || !value.trim()) continue;
    const hash = crypto.createHash('sha256').update(value.trim().toLowerCase()).digest('hex');
    if (!hashes.includes(hash)) hashes.push(hash);
  }
  return hashes;
}

async function withDeletionGuardLock(task) {
  if (!CORE_DB_ON) return { error: 'record' };
  const pool = coreDatabase();
  if (!pool) return { error: 'record' };
  const client = await pool.connect();
  let locked = false;
  try {
    const result = await client.query(
      "SELECT pg_try_advisory_lock(hashtext('talos-cloud:deletion')::bigint) AS locked",
    );
    locked = Boolean(result.rows && result.rows[0] && result.rows[0].locked);
    if (!locked) return { error: 'busy' };
    return await task(client);
  } finally {
    if (locked) {
      await client
        .query("SELECT pg_advisory_unlock(hashtext('talos-cloud:deletion')::bigint)")
        .catch(() => {});
    }
    client.release();
  }
}

// Writes the hashed addresses onto the durable database gate in one
// transaction, so a tester INSERT and a deletion purge cannot interleave for
// those addresses and a partial write leaves nothing behind.
async function recordErasureGuard(emails, client) {
  if (!CORE_DB_ON) return true;
  if (!client) return false;
  const hashes = erasureHashes(emails);
  if (!hashes.length) return true;
  try {
    await client.query('BEGIN');
    for (const hash of hashes) {
      await client.query(
        'INSERT INTO erasure_guard (email_hash, created_at) VALUES ($1, now()) ON CONFLICT (email_hash) DO UPDATE SET created_at = now()',
        [hash],
      );
    }
    await client.query('COMMIT');
    return true;
  } catch (error) {
    await client.query('ROLLBACK').catch(() => {});
    throw error;
  }
}

// Removes guard rows written for a request that could not be published, so a
// failed schedule cannot block tester sign-ups indefinitely. A hash another
// pending/deleted tombstone still carries (a shared recovery address) is kept.
async function forgiveErasureGuard(emails, client) {
  if (!CORE_DB_ON) return;
  const db = client || coreDatabase();
  if (!db) return;
  const hashes = erasureHashes(emails);
  if (!hashes.length) return;
  let protectedHashes = [];
  try {
    for (const name of fs.readdirSync(DELETION_DIR).filter((entry) => entry.endsWith('.json'))) {
      let record;
      try {
        record = JSON.parse(fs.readFileSync(path.join(DELETION_DIR, name), 'utf8'));
      } catch (error) {
        console.error('[deletion] could not read a deletion record; keeping erasure guards:', error.message);
        return;
      }
      if (!record || typeof record !== 'object' || Array.isArray(record)) {
        console.error('[deletion] malformed deletion record; keeping erasure guards');
        return;
      }
      if (record.status === 'failed') continue;
      if (record.status !== 'pending' && record.status !== 'deleted' && record.status !== 'protected') {
        console.error('[deletion] unknown deletion record state; keeping erasure guards');
        return;
      }
      if (
        !Array.isArray(record.emailHashes) ||
        record.emailHashes.length === 0 ||
        !record.emailHashes.every(
          (value) => typeof value === 'string' && /^[0-9a-f]{64}$/.test(value),
        )
      ) {
        console.error('[deletion] incomplete deletion record; keeping erasure guards');
        return;
      }
      protectedHashes.push(...record.emailHashes);
      if (typeof record.login === 'string' && record.login.trim()) {
        protectedHashes.push(
          crypto.createHash('sha256').update(record.login.trim().toLowerCase()).digest('hex'),
        );
      }
    }
  } catch (error) {
    if (error.code !== 'ENOENT') {
      // Cannot verify no other tombstone needs these hashes: keep them.
      console.error('[deletion] could not check active tombstones; keeping erasure guards');
      return;
    }
  }
  await db
    .query(
      'DELETE FROM erasure_guard WHERE email_hash = ANY($1::text[]) AND NOT (email_hash = ANY($2::text[]))',
      [hashes, protectedHashes],
    )
    .catch((error) => {
      console.error('[deletion] could not remove unused erasure guards:', error.message);
    });
}

// Walk down from the mount root, refusing any symlink: a build controls this
// tree, and a link here would otherwise read the server's own files.
function safeFile(anchor, relative) {
  let current = anchor;
  for (const part of relative.split(path.sep).filter(Boolean)) {
    if (part === '..') return null;
    current = path.join(current, part);
    let stat;
    try {
      stat = fs.lstatSync(current);
    } catch {
      return null;
    }
    if (stat.isSymbolicLink()) return null;
  }
  return current;
}

function resolveFile(root, requestPath) {
  const base = path.relative(DATA_DIR, root);
  if (!base || base.startsWith('..')) return null;

  // A path that is not valid percent-encoding is one request this server cannot
  // answer, never a reason to end the process every site shares.
  let decoded;
  try {
    decoded = decodeURIComponent(requestPath);
  } catch {
    return null;
  }
  // path.join would normalise '..' away before it could be refused.
  if (decoded.split(/[\\/]/).includes('..')) return null;

  const target = path.join(base, decoded);
  for (const candidate of [target, path.join(target, 'index.html')]) {
    const normalised = path.normalize(candidate);
    if (normalised !== base && !normalised.startsWith(`${base}${path.sep}`)) return null;
    const file = safeFile(DATA_DIR, normalised);
    if (file && fs.statSync(file).isFile()) return file;
  }
  return null;
}

function signValue(value) {
  return crypto.createHmac('sha256', CMS_COOKIE_SECRET).update(value).digest('base64url');
}

function exportDownloadToken(slug, subject, requestId, readyAt) {
  return crypto
    .createHmac('sha256', CMS_COOKIE_SECRET)
    .update(`export:${slug}:${subject}:${requestId}:${readyAt}`)
    .digest('base64url');
}

// One sign-in for every Talos Cloud host: portal and CMS
// alike; the cookie sits on the domain they share.
function cookieScope(host) {
  // The platform's own site is scoped to its instance, not to the domain: a
  // branch's session must not overwrite the shared one's.
  if (PLATFORM_HOSTS.has(host)) return PLATFORM_SCOPE;
  // A bare host or an IP has no parent to share with.
  if (!host.includes('.') || /^[\d.]+$/.test(host)) return '';
  return host.split('.').slice(-2).join('.');
}

function cookieAttributes(host) {
  const scope = cookieScope(host);
  return scope ? `; Domain=${scope}` : '';
}

function issueCookie(user, host) {
  // The login may contain dots, and two browsers may hold the same account: the
  // payload names the record (a nonce), so each browser keeps its own session.
  const value = `${Buffer.from(user).toString('base64url')}.${Date.now()}.${crypto
    .randomBytes(6)
    .toString('hex')}`;
  return `${CMS_COOKIE}=${value}.${signValue(value)}; Path=/${cookieAttributes(host)}; HttpOnly; Secure; SameSite=Lax; Max-Age=28800`;
}

function clearCookie(host) {
  return `${CMS_COOKIE}=; Path=/${cookieAttributes(host)}; HttpOnly; Secure; SameSite=Lax; Max-Age=0`;
}

// The provider's end-session URL: what ends a session whose id this server does
// not hold, and the destination a client follows when it cannot end it here.
function logoutUrl(origin, session) {
  if (!KC_CLIENT_ID) return `${origin}/`;
  const target = new URL(`${ISSUER}/protocol/openid-connect/logout`);
  target.searchParams.set('client_id', KC_CLIENT_ID);
  target.searchParams.set('post_logout_redirect_uri', `${origin}/`);
  if (session && session.idToken) target.searchParams.set('id_token_hint', session.idToken);
  return target.toString();
}

// The signed payload this browser holds: it names that browser's session.
function cookieValue(req) {
  const header = req.headers.cookie || '';
  const match = new RegExp(`(?:^|;\\s*)${CMS_COOKIE}=([^;]+)`).exec(header);
  if (!match || !CMS_COOKIE_SECRET) return null;
  const parts = match[1].split('.');
  if (parts.length !== 4) return null;
  const signature = parts.pop();
  const value = parts.join('.');
  if (!sameSecret(signValue(value), signature)) return null;
  const issued = Number(value.split('.')[1]);
  if (!issued || Date.now() - issued > TOKEN_TTL_MS) return null;
  return value;
}

function cookieValueOf(cookie) {
  return cookie.split(';')[0].slice(`${CMS_COOKIE}=`.length).split('.').slice(0, 3).join('.');
}

function loginOf(value) {
  return value ? Buffer.from(value.split('.')[0], 'base64url').toString('utf8') : '';
}

// One record per browser, so nothing else would ever remove an abandoned one.
function pruneSessions() {
  const now = Date.now();
  for (const [key, session] of sessions) {
    if (!usableSession(session, now, TOKEN_TTL_MS)) sessions.delete(key);
  }
}

function sessionFor(req) {
  const value = cookieValue(req);
  const session = value ? sessions.get(value) : null;
  if (session && !usableSession(session, Date.now(), TOKEN_TTL_MS)) {
    sessions.delete(value);
    return { value, session: null };
  }
  return { value, session: session || null };
}

function isAdmin(session) {
  return Boolean(
    session && Array.isArray(session.groups) && session.groups.includes(ADMIN_GROUP),
  );
}

// Dev-only apps exist per instance: the session
// answer says whether this one has them.
function sessionAnswer(session, env, exportOn = false, importOn = false) {
  if (!session) return { signedIn: false };
  const slug = slugFor(session.login);
  return {
    signedIn: true,
    user: session.login,
    email: session.email || '',
    slug: SITE_HOST_OK(slug) ? slug : '',
    dev: env === 'local',
    export: Boolean(exportOn),
    import: Boolean(importOn),
    admin: isAdmin(session),
  };
}

// Who may schedule account removal, and why not when they may not.
// While a removal request waits for the seeder, a write could still land after
// it has snapshotted what to erase; every write surface refuses until then.
function removalPending(session) {
  if (!DELETION_DIR || !session || !session.login) return false;
  const slug = slugFor(session.login);
  if (!slug) return false;
  const removal = deletionStatus(DELETION_DIR, slug);
  if (removal && (removal.status === 'pending' || removal.status === 'unreadable')) return true;
  return deletionProtected(DELETION_DIR, slug);
}

function deletionPolicy(session, dir) {
  if (PREVIEW) {
    return {
      removable: false,
      reason: 'preview',
      error: 'Account removal is not available on a preview instance.',
    };
  }
  if (!CORE_DB_ON) {
    return {
      removable: false,
      reason: 'policy-unavailable',
      error: 'Account removal is temporarily unavailable; try again later.',
    };
  }
  if (PLATFORM_ADMIN_LOGIN && session.login === PLATFORM_ADMIN_LOGIN) {
    return {
      removable: false,
      reason: 'platform-admin',
      error: 'The platform administrator account cannot be removed.',
    };
  }
  const owners = deletionTokenOwners(dir);
  const local = session.login.includes('@')
    ? session.login.slice(0, session.login.indexOf('@'))
    : session.login;
  if (owners.includes(local)) {
    return {
      removable: false,
      reason: 'token-owner',
      error: 'This account owns the platform service tokens and cannot be removed.',
    };
  }
  let declared;
  try {
    declared = deletionDeclaredAccounts(dir).map((login) => login.toLowerCase());
  } catch (error) {
    console.error('[deletion] the declared account list could not be read:', error.message);
    return {
      removable: false,
      reason: 'policy-unavailable',
      error: 'Account removal is temporarily unavailable; try again later.',
    };
  }
  if (declared.includes(String(session.login || '').toLowerCase())) {
    return {
      removable: false,
      reason: 'declared',
      error: 'This account is declared in the realm template; use the operator deletion procedure.',
    };
  }
  const slug = slugFor(session.login);
  const removal = deletionStatus(dir, slug);
  if (removal && removal.status === 'unreadable') {
    return {
      removable: false,
      reason: 'policy-unavailable',
      error: 'Account removal is temporarily unavailable; try again later.',
    };
  }
  if (deletionProtected(dir, slug)) {
    return {
      removable: false,
      reason: 'protected',
      error: 'This account is being removed by the operator; self-service removal is unavailable.',
    };
  }
  return { removable: true, reason: '', error: '' };
}

function sendJSON(res, status, body, headers = {}) {
  res.writeHead(status, { 'content-type': 'application/json', 'cache-control': 'no-store', ...headers });
  res.end(JSON.stringify(body));
}

// A refused body answers first and closes the connection second: the client may
// still be sending, and a socket left carrying those bytes is the whole problem.
function refuseBody(res, req, status) {
  res.on('finish', () => req.destroy());
  sendJSON(
    res,
    status,
    { error: status === 413 ? 'the request is too large' : 'the request was not read' },
    { connection: 'close' },
  );
}

// A refusal is for a person, not for a machine: the CMS callback is where a
// browser lands, so it explains itself and offers the way back.
function unsubscribeConfirm(res, email, token) {
  const escape = (value) =>
    String(value).replace(/[&<>"']/g, (char) => ({
      '&': '&amp;',
      '<': '&lt;',
      '>': '&gt;',
      '"': '&quot;',
      "'": '&#39;',
    })[char]);
  res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
  res.end(`<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>Unsubscribe — Talos Cloud</title></head>
<body style="font-family:system-ui,sans-serif;max-width:34rem;margin:4rem auto;padding:0 1rem;line-height:1.6">
  <h1 style="font-size:1.25rem;margin-bottom:.5rem">Unsubscribe from the tester list</h1>
  <p style="color:#444">Confirm that you want to remove <strong>${escape(email)}</strong> from the tester list.</p>
  <form method="post" action="/tester-signups/unsubscribe">
    <input type="hidden" name="email" value="${escape(email)}">
    <input type="hidden" name="token" value="${escape(token)}">
    <button type="submit" style="font:inherit;padding:.5rem 1rem;border-radius:6px;border:0;background:#215da5;color:#fff">Unsubscribe</button>
  </form>
  <p><a href="/">Back to the site</a></p>
</body></html>`);
}

function deny(res, message, status = 403) {
  res.writeHead(status, { 'content-type': 'text/html; charset=utf-8' });
  res.end(`<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>Not allowed — Talos Cloud</title></head>
<body style="font-family:system-ui,sans-serif;max-width:34rem;margin:4rem auto;padding:0 1rem;line-height:1.6">
  <h1 style="font-size:1.25rem;margin-bottom:.5rem">You cannot edit this site</h1>
  <p style="color:#444">${message}</p>
  <p><a href="/">Back to the site</a></p>
</body></html>`);
}

function redirect(res, location, status = 302, cookie = '') {
  const headers = { location };
  if (cookie) headers['set-cookie'] = cookie;
  res.writeHead(status, headers);
  res.end();
}

// A form is small and a person typed it: anything larger is not a form. The body
// arrives once, so it is read here rather than streamed into a handler.
async function readForm(req, limit = 4096) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > limit) return null;
    chunks.push(chunk);
  }
  return new URLSearchParams(Buffer.concat(chunks).toString('utf8'));
}

// A multipart form is parsed by the platform's own FormData reader; readBody
// already bounded the bytes, so the parse sees nothing past the cap.
async function readMultipart(req, body) {
  const type = String(req.headers['content-type'] || '');
  if (!/^multipart\/form-data/i.test(type)) throw new Error('not a multipart form');
  const request = new Request('http://localhost/feedback', {
    method: 'POST',
    headers: { 'content-type': type },
    body,
  });
  return request.formData();
}

// The size caps are one decision with `sites.yaml`'s memory limit: each request
// may hold a body and a reply at once, and the counters bound how many requests
// may do that together.
const ADMIN_API_MAX_BODY = Number(process.env.ADMIN_API_MAX_BODY || 8 * 1024 * 1024);
const ADMIN_API_MAX_RESPONSE = Number(process.env.ADMIN_API_MAX_RESPONSE || 8 * 1024 * 1024);
const ADMIN_API_MAX_INFLIGHT = Number(process.env.ADMIN_API_MAX_INFLIGHT || 4);
const BACKCHANNEL_MAX_BODY = 64 * 1024;
const BACKCHANNEL_MAX_INFLIGHT = Number(process.env.BACKCHANNEL_MAX_INFLIGHT || 8);
// A feedback upload is the largest body this server buffers: up to ~15 MiB of
// multipart, held again while parsed and copied per file — ~45 MiB per request
// at worst. Two at once stay far inside the pod's 1 GiB limit, and the counter
// keeps a flood from holding more together.
const FEEDBACK_MAX_INFLIGHT = Number(process.env.FEEDBACK_MAX_INFLIGHT || 2);

// The six endpoints Decap's Gitea backend actually calls, and nothing else: the
// batch `POST /contents` carries create, update and delete together, so no other
// method on it is reachable. Editorial workflow is off in every site config, so
// no pull-request path is admitted either. The branch read is `listFiles`
// asking for its head; its protection settings stay out of reach.
const ADMIN_API_ROUTES = Object.freeze([
  { method: 'GET', pattern: /^repos\/[^/]+\/[^/]+$/ },
  { method: 'GET', pattern: /^repos\/[^/]+\/[^/]+\/branches\/[^/]+$/ },
  { method: 'GET', pattern: /^repos\/[^/]+\/[^/]+\/commits$/ },
  { method: 'GET', pattern: /^repos\/[^/]+\/[^/]+\/git\/blobs\/[^/]+$/ },
  // `.+` would admit `../../admin/users`, which fetch normalises away.
  { method: 'GET', pattern: /^repos\/[^/]+\/[^/]+\/git\/trees\/(?!.*\.\.)[^/]+(?:\/[^/]+)*$/ },
  // The batch write, and the per-file write/read/delete the editor also makes:
  // a path segment after `contents/` is what tells them apart.
  { method: 'POST', pattern: /^repos\/[^/]+\/[^/]+\/contents(?:\/[^/]+)*$/ },
  { method: 'GET', pattern: /^repos\/[^/]+\/[^/]+\/contents(?:\/[^/]+)+$/ },
  { method: 'PUT', pattern: /^repos\/[^/]+\/[^/]+\/contents(?:\/[^/]+)+$/ },
  { method: 'DELETE', pattern: /^repos\/[^/]+\/[^/]+\/contents(?:\/[^/]+)+$/ },
]);

// `log` exists to re-derive the table on a developer's own cluster. Elsewhere
// it would be a way to run the platform with the control switched off.
const adminApiMode =
  process.env.ADMIN_API_ALLOWLIST === 'log' && process.env.TALOS_CLOUD_ENV === 'local'
    ? 'log'
    : 'enforce';

// The forge decodes what we hand it, so a percent-encoded dot segment or an
// encoded slash reaches a different endpoint than the one the table checked.
function admittablePath(rest) {
  if (/%2e|%2f|%5c|%00/i.test(rest)) return false;
  const segments = rest.split('/').map((segment) => segment.toLowerCase());
  return !segments.includes('..') && !segments.includes('.');
}

function isAdminApiRoute(method, rest) {
  const wanted = method === 'HEAD' ? 'GET' : method;
  if (!admittablePath(rest)) return false;
  return ADMIN_API_ROUTES.some((route) => route.method === wanted && route.pattern.test(rest));
}

// The caps bound one body; these bound how many bodies-and-replies may be
// resident together, which is what turns "64 KiB each" into a ceiling.
let adminBodiesInFlight = 0;
let feedbackBodiesInFlight = 0;
let backchannelBodiesInFlight = 0;

// A body above the cap is refused before it is buffered. The declared length is
// only an early exit — it can lie — so the running total is the enforcement.
async function readBody(req, limit) {
  const declared = Number(req.headers['content-length']);
  if (Number.isFinite(declared) && declared > limit) return { ok: false, status: 413 };
  const chunks = [];
  let size = 0;
  try {
    for await (const chunk of req) {
      size += chunk.length;
      if (size > limit) return { ok: false, status: 413 };
      chunks.push(chunk);
    }
  } catch {
    return { ok: false, status: 400 };
  }
  return { ok: true, body: Buffer.concat(chunks) };
}

// The reply is bounded the same way, and for a different reason: the request
// size is a client's choice, the reply size is repository content's — one
// committed 300 MB file would otherwise be four concurrent reads of it.
async function readUpstream(upstream, limit) {
  if (!upstream) return { ok: false };
  const declared = Number(upstream.headers.get('content-length'));
  const cancel = () =>
    upstream.body && typeof upstream.body.cancel === 'function'
      ? upstream.body.cancel().catch(() => {})
      : Promise.resolve();
  if (Number.isFinite(declared) && declared > limit) {
    await cancel();
    return { ok: false };
  }
  if (!upstream.body) return { ok: true, body: Buffer.alloc(0) };
  const chunks = [];
  let size = 0;
  try {
    for await (const chunk of upstream.body) {
      size += chunk.length;
      // Returning from inside `for await` cancels the source.
      if (size > limit) return { ok: false };
      chunks.push(Buffer.from(chunk));
    }
  } catch {
    return { ok: false };
  }
  return { ok: true, body: Buffer.concat(chunks) };
}

// A write the browser carries this site's cookie for must come from this site's
// own page. A form POST from a tenant host is same-site, so SameSite does not
// stop it and only the Origin tells the two apart.
function trustedWriteOrigin(req, host) {
  if (req.headers.origin === `https://${host}`) return true;
  // Our pages answer with Referrer-Policy: no-referrer, which makes a browser
  // post a native form with `Origin: null`; the fetch metadata still proves
  // the request came from our own page.
  return req.headers.origin === 'null' && req.headers['sec-fetch-site'] === 'same-origin';
}

// A sensitive action is never reported as done when its audit entry could not
// be written: the request fails instead of leaving an accountability gap.
function audited(res, entry, message = 'the action could not be recorded') {
  if (auditRecord(AUDIT_DIR, entry)) return true;
  sendJSON(res, 503, { error: message });
  return false;
}

// A refused request is answered before anything is read or written: the point of
// the limit is that a flood costs the server nothing. Returns true when answered.
function throttled(res, limiter, req, message) {
  const decision = limiter.take(clientAddress(req));
  if (decision.allowed) return false;
  // The caller may still be uploading; answering and leaving it to finish holds
  // the connection this refusal exists to shed.
  res.on('finish', () => req.destroy());
  sendJSON(
    res,
    429,
    { error: message },
    { 'retry-after': String(decision.retryAfterSeconds), connection: 'close' },
  );
  return true;
}

function loginStateName(state) {
  return /^[A-Za-z0-9_-]{1,128}$/.test(state) ? `talos_cloud_login_state_${state}` : '';
}

function spendLoginState(state) {
  const name = loginStateName(state);
  return name ? `${name}=; Path=/login; HttpOnly; Secure; SameSite=Lax; Max-Age=0` : '';
}

// The import consent state: the same signed-expiring shape as the sign-up
// state, scoped to the account page.
function importStateCookie(value, maxAge = 600) {
  return `${IMPORT_STATE_COOKIE}=${value}; Path=/account; HttpOnly; Secure; SameSite=Lax; Max-Age=${maxAge}`;
}

function cookieHeader(req) {
  const jar = new Map();
  for (const part of String(req.headers.cookie || '').split(';')) {
    const at = part.indexOf('=');
    if (at > 0) jar.set(part.slice(0, at).trim(), part.slice(at + 1).trim());
  }
  return jar;
}

// What the external provider just verified, read back from the sealed cookie
// the callback set. A provider this instance no longer offers — or an address
// the platform cannot accept as recovery — is ignored, leaving the password
// form's own field in charge.
function signupIdentity(req) {
  if (!SIGNUP_KEY) return null;
  const raw = cookieHeader(req).get(SIGNUP_IDENTITY_COOKIE);
  const payload = raw ? openValue(SIGNUP_KEY, raw) : null;
  if (!payload || typeof payload.provider !== 'string') return null;
  if (!Object.hasOwn(SOCIAL_PROVIDERS.providers, payload.provider)) return null;
  const email = String(payload.email || '').trim().toLowerCase();
  if (recoveryProblem(email, SIGNUP_DOMAIN)) return null;
  return {
    provider: payload.provider,
    sub: String(payload.sub || ''),
    email,
    emailVerified: payload.emailVerified === true,
    name: String(payload.name || ''),
  };
}

function clearSignupIdentity() {
  return `${SIGNUP_IDENTITY_COOKIE}=; Path=/signup; HttpOnly; Secure; SameSite=Lax; Max-Age=0`;
}

const SECOND_FACTOR_FLOW_TTL_SECONDS = 15 * 60;

async function sessionsRequest(pathname, method = 'GET', body, headers = {}) {
  if (!SESSIONS_URL || !SESSIONS_TOKEN) return null;
  return fetch(`${SESSIONS_URL}${pathname}`, {
    method,
    headers: { authorization: `Bearer ${SESSIONS_TOKEN}`, ...headers },
    body,
  }).catch(() => null);
}

async function armSecondFactor(sub, flowId, expiresAt) {
  const answer = await sessionsRequest(
    `/accounts/${encodeURIComponent(sub)}/second-factor`,
    'POST',
    JSON.stringify({ flow: flowId, expiresAt }),
    { 'content-type': 'application/json' },
  );
  return Boolean(answer && answer.ok);
}

async function clearSecondFactor(sub, flowId) {
  const answer = await sessionsRequest(
    `/accounts/${encodeURIComponent(sub)}/second-factor?flow=${encodeURIComponent(flowId)}`,
    'DELETE',
  );
  return Boolean(answer && answer.ok);
}

async function completeSecondFactor(sub, flowId) {
  const answer = await sessionsRequest(
    `/accounts/${encodeURIComponent(sub)}/second-factor?flow=${encodeURIComponent(flowId)}&complete=1`,
    'DELETE',
  );
  return Boolean(answer && answer.ok);
}

async function secondFactorFlowActive(sub, flowId) {
  const answer = await sessionsRequest(
    `/accounts/${encodeURIComponent(sub)}/second-factor?flow=${encodeURIComponent(flowId)}`,
  );
  if (!answer || !answer.ok) return false;
  const body = await answer.json().catch(() => null);
  return Boolean(body && body.active === true);
}

async function secondFactorState(sub) {
  const answer = await sessionsRequest(`/accounts/${encodeURIComponent(sub)}/second-factor`);
  if (!answer || !answer.ok) return null;
  const body = await answer.json().catch(() => null);
  if (!body || typeof body.configured !== 'boolean' || typeof body.armed !== 'boolean') return null;
  return body;
}

function secondFactorFlow(sub, flowId, expiresAt) {
  const signature = signValue(`second-factor:${sub}:${flowId}:${expiresAt}`);
  return `${sub}.${flowId}.${expiresAt}.${signature}`;
}

function secondFactorFlowParts(flow) {
  const parts = String(flow || '').split('.');
  if (parts.length !== 4) return null;
  const [subject, flowId, expiresText, signature] = parts;
  const expiresAt = Number(expiresText);
  if (!subject || !/^[A-Za-z0-9_-]{8,128}$/.test(flowId) || !Number.isInteger(expiresAt)) return null;
  if (!sameSecret(signValue(`second-factor:${subject}:${flowId}:${expiresAt}`), signature)) {
    return null;
  }
  if (expiresAt <= Math.floor(Date.now() / 1000)) return null;
  return { subject, flowId, expiresAt };
}

// The popup cannot say anything once it closes, so it tells the opener what
// happened and then closes itself.
function popupResult(res, status, payload, cookie, spendState) {
  const data = JSON.stringify(payload).replace(/</g, '\\u003c');
  const message = String(payload.error || 'You are signed in.').replace(/</g, '&lt;');
  const headers = { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' };
  // The state is spent whether the sign-in succeeded or not: leaving its cookie
  // set for its full ten minutes is a second callback this flow never needs.
  const cookies = [cookie, spendState].filter(Boolean);
  if (cookies.length) headers['set-cookie'] = cookies;
  res.writeHead(status, headers);
  res.end(`<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>Talos Cloud</title></head>
<body style="font-family:system-ui,sans-serif;max-width:30rem;margin:3rem auto;padding:0 1rem;line-height:1.6">
  <p>${message}</p>
  <script>
    if (window.opener) window.opener.postMessage(${data}, window.location.origin);
    window.close();
  </script>
</body></html>`);
}

// Full-page: back to account with the outcome.
function loginResult(res, status, payload, cookie, returnTo, spendState) {
  if (returnTo !== 'account') {
    popupResult(res, status, payload, cookie, spendState);
    return;
  }
  let outcome = 'failed';
  if (payload.type === 'talos-cloud-signed-in') outcome = 'success';
  if (payload.type === 'talos-cloud-action-cancelled') outcome = 'cancelled';
  const cookies = [cookie, spendState].filter(Boolean);
  const headers = {
    location: `/account?second-factor=${outcome}`,
    'cache-control': 'no-store',
  };
  if (cookies.length) headers['set-cookie'] = cookies;
  res.writeHead(303, headers);
  res.end();
}

// A missing page answers with the site's own 404 when it has one, so a dead URL
// belongs to the portal instead of leaving it.
function sendNotFound(res, owner) {
  const page = owner
    ? resolveFile(path.resolve(DATA_DIR, ownerKey(owner), 'published'), '404.html')
    : null;
  if (page) {
    res.writeHead(404, { 'content-type': MIME['.html'], 'cache-control': 'no-store' });
    res.end(fs.readFileSync(page));
    return;
  }
  res.writeHead(404, { 'content-type': 'text/plain; charset=utf-8' });
  res.end('not found');
}

// The platform's own build — the repository behind the portal — for the answers
// that belong to the platform rather than to a site host.
function platformOwner() {
  return PLATFORM_ORG ? { kind: 'org', name: PLATFORM_ORG, repo: 'website' } : null;
}

// A served page is one page view: fire and forget, so the response never waits
// on the store and a store failure cannot fail the page.
function recordSiteView(req) {
  if (!CORE_DB_ON) return;
  const buffer = usageBuffer();
  if (!buffer) return;
  const { session } = sessionFor(req);
  let login = session ? session.login : '';
  if (login && erasingMembers.has(login)) login = '';
  if (login && DELETION_DIR) {
    const removal = deletionStatus(DELETION_DIR, slugFor(login));
    // Views after a removal request stay anonymous, so erasure is not undone.
    if (removal && (removal.status === 'pending' || removal.status === 'unreadable')) login = '';
    else if (deletionProtected(DELETION_DIR, slugFor(login))) login = '';
  }
  const view = siteView({
    host: req.headers.host || '',
    path: new URL(req.url, 'http://localhost').pathname,
    method: req.method,
    status: 200,
    login,
    ip: clientAddress(req),
  });
  if (view) buffer.add(view);
}

// Serves one file out of an owner's published build: the host that names its
// owner, and the identity host, whose 404 is the portal's page.
function serveFromSite(res, owner, requestPath, req) {
  if (!owner) {
    res.writeHead(404, { 'content-type': 'text/plain' });
    res.end('no such site');
    return;
  }

  const root = path.resolve(DATA_DIR, ownerKey(owner), 'published');
  const relative = requestPath === '/' ? 'index.html' : requestPath.replace(/^\/+/, '');
  const file = resolveFile(root, relative);

  if (!file) {
    sendNotFound(res, owner);
    return;
  }

  // Checked as a path, opened without following a link, then re-checked through
  // the descriptor: a build owns this tree and can swap the file between any two
  // of those steps.
  let handle;
  try {
    handle = fs.openSync(file, fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW || 0));
  } catch {
    sendNotFound(res, owner);
    return;
  }
  try {
    const opened = fs.readlinkSync(`/proc/self/fd/${handle}`);
    if (!opened.startsWith(`${fs.realpathSync(root)}${path.sep}`)) {
      throw new Error('outside the site');
    }
  } catch {
    fs.closeSync(handle);
    sendNotFound(res, owner);
    return;
  }
  res.writeHead(200, { 'content-type': MIME[path.extname(file)] || 'application/octet-stream' });
  if (req && path.extname(file) === '.html') {
    try {
      recordSiteView(req);
    } catch (error) {
      console.error('[usage] the view could not be recorded:', error.message);
    }
  }
  fs.createReadStream(null, { fd: handle }).pipe(res);
}

function fetchJSON(url, init) {
  return fetch(url, init).then(async (response) => ({
    status: response.status,
    body: await response.json().catch(() => ({})),
  }));
}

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

// A host names its owner: a user's `site` repository, or an organisation's
// `website` repository. Everything downstream works on the owner, not the host.
function ownerFor(host) {
  if (PLATFORM_ORG && PLATFORM_HOSTS.has(host)) {
    return { kind: 'org', name: PLATFORM_ORG, repo: 'website' };
  }
  const slug = host.endsWith(`.${DEFAULT_DOMAIN}`) ? host.slice(0, -`.${DEFAULT_DOMAIN}`.length) : host;
  if (SITES.has(slug)) return { kind: 'user', name: SITES.get(slug), repo: 'site' };
  if (ORGS.has(slug)) return { kind: 'org', name: ORGS.get(slug), repo: 'website' };
  return null;
}

function ownerKey(owner) {
  return owner.kind === 'user' ? owner.name : `org-${owner.name}`;
}

// A session may edit only the site it was authorised for: the host decides.
function sameOwner(a, b) {
  return Boolean(a && b && a.kind === b.kind && a.name === b.name);
}

// A personal site belongs to the account whose login names it. The address is
// never proof: a visitor chooses it, and nothing has verified it.
async function mayEdit(owner, login) {
  // The login is the address Talos Cloud issued; the forge knows a person by its
  // local part, so both a personal site and an org team compare that name.
  const name = String(login).includes('@')
    ? String(login).slice(0, String(login).lastIndexOf('@'))
    : String(login);
  if (owner.kind === 'user') {
    return name === owner.name;
  }
  const teams = await fetchJSON(`${FORGEJO}/api/v1/orgs/${owner.name}/teams`, {
    headers: { authorization: `token ${TOKEN}` },
  }).catch(() => ({ status: 0, body: [] }));
  if (teams.status !== 200 || !Array.isArray(teams.body)) return false;
  for (const team of teams.body) {
    // Forgejo ranks teams read < write < admin < owner; all but read may edit.
    if (!['write', 'admin', 'owner'].includes(team.permission)) continue;
    const members = await fetchJSON(`${FORGEJO}/api/v1/teams/${team.id}/members`, {
      headers: { authorization: `token ${TOKEN}` },
    }).catch(() => ({ status: 0, body: [] }));
    if ((members.body || []).some((member) => member.login === name)) return true;
  }
  return false;
}

// The realm's signing keys, cached until a token arrives with an unknown kid.
let jwks = null;

async function realmKeys() {
  if (jwks) return jwks;
  const response = await fetch(`${ISSUER}/protocol/openid-connect/certs`).catch(() => null);
  if (!response || !response.ok) return [];
  const body = await response.json().catch(() => ({ keys: [] }));
  jwks = body.keys || [];
  return jwks;
}

// Constant time, because a comparison whose duration depends on how much of a
// signature matched is a comparison that answers questions. Lengths first:
// timingSafeEqual throws on a mismatch rather than answering false.
function sameSecret(offered, expected) {
  if (!offered || !expected) return false;
  const a = Buffer.from(String(offered));
  const b = Buffer.from(String(expected));
  if (a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

// A JWT's signature against the realm's current keys. Both token kinds share
// this and nothing else: what a token must *claim* differs between them.
async function verifiedPayload(token) {
  const parts = String(token || '').split('.');
  if (parts.length !== 3) return null;
  let header;
  let payload;
  try {
    header = JSON.parse(Buffer.from(parts[0], 'base64url').toString('utf8'));
    payload = JSON.parse(Buffer.from(parts[1], 'base64url').toString('utf8'));
  } catch {
    return null;
  }
  const keys = await realmKeys();
  const jwk = keys.find((key) => key.kid === header.kid);
  if (!jwk) {
    jwks = null; // the realm rotated keys; fetch them again next time
    return null;
  }
  let verified = false;
  try {
    verified = crypto.verify(
      'RSA-SHA256',
      Buffer.from(`${parts[0]}.${parts[1]}`),
      crypto.createPublicKey({ key: jwk, format: 'jwk' }),
      Buffer.from(parts[2], 'base64url'),
    );
  } catch {
    return null;
  }
  return verified ? payload : null;
}

// A back-channel logout token is a JWT with the logout event claim, no nonce, and
// either a session id or a subject. Only a token that verifies against the
// realm's keys may end a session.
async function verifyLogoutToken(token) {
  const payload = await verifiedPayload(token);
  if (!payload) return null;

  const events = payload.events || {};
  const isLogout = Object.keys(events).includes('http://schemas.openid.net/event/backchannel-logout');
  const audience = Array.isArray(payload.aud) ? payload.aud : [payload.aud];
  const fresh = Math.abs(Date.now() / 1000 - Number(payload.iat || 0)) < 300;
  if (!isLogout || payload.iss !== ISSUER || !audience.includes(KC_CLIENT_ID)) return null;
  if (!fresh || payload.nonce || (!payload.sid && !payload.sub)) return null;
  return payload;
}

// The claims are the authority, so the token carrying them is verified before it
// is read. Arriving over TLS says where it came from; it does not say this realm
// signed it.
async function verifyIdToken(idToken) {
  const payload = await verifiedPayload(idToken);
  if (!payload) return null;

  const audience = Array.isArray(payload.aud) ? payload.aud : [payload.aud];
  const now = Math.floor(Date.now() / 1000);
  if (payload.iss !== ISSUER) return null;
  if (!audience.includes(KC_CLIENT_ID)) return null;
  if (typeof payload.exp !== 'number' || payload.exp <= now) return null;
  if (typeof payload.iat === 'number' && Math.abs(now - payload.iat) > 300) return null;
  if (!payload.preferred_username) return null;

  return {
    login: payload.preferred_username,
    email: payload.email || '',
    sub: payload.sub,
    sid: payload.sid,
    groups: Array.isArray(payload.groups)
      ? payload.groups.filter((group) => typeof group === 'string')
      : [],
  };
}

// An anonymous caller supplies this body, so the per-body cap bounds bytes and
// the counter bounds how many of those bodies may be resident at once.
async function handleBackchannel(req, res) {
  if (backchannelBodiesInFlight >= BACKCHANNEL_MAX_INFLIGHT) {
    res.on('finish', () => req.destroy());
    sendJSON(
      res,
      503,
      { error: 'too many logout tokens at once' },
      { 'retry-after': '1', connection: 'close' },
    );
    return;
  }
  backchannelBodiesInFlight += 1;
  try {
    const read = await readBody(req, BACKCHANNEL_MAX_BODY);
    if (!read.ok) {
      refuseBody(res, req, read.status);
      return;
    }
    const token = new URLSearchParams(read.body.toString('utf8')).get('logout_token');
    const claims = token ? await verifyLogoutToken(token) : null;
    if (!claims) {
      sendJSON(res, 400, { error: 'invalid logout token' });
      return;
    }
    for (const [key, session] of sessions) {
      if ((claims.sid && session.sid === claims.sid) || (!claims.sid && session.sub === claims.sub)) {
        sessions.delete(key);
      }
    }
    sendJSON(res, 200, { ok: true });
  } finally {
    backchannelBodiesInFlight -= 1;
  }
}

// The headers these hosts answer with. They live here rather than in a Traefik
// middleware because the ingress also serves `auth.talos-cloud.local`, and the
// identity provider already sends stronger values than any platform default: an
// entrypoint middleware would replace them and weaken it.
//
// No `includeSubDomains`: the pin stops at the hosts this server serves, so it
// cannot reach into the provider's or the forge's own policy.
const SECURITY_HEADERS = {
  'strict-transport-security': 'max-age=86400',
  'x-content-type-options': 'nosniff',
  'referrer-policy': 'no-referrer',
  // frame-ancestors, not X-Frame-Options: single logout frames a sibling
  // subdomain, and only this directive can allow one.
  // Only the identity provider frames us (its front-channel sign-out loads
  // /sso/signout). A wildcard would let any tenant page frame the portal.
  'content-security-policy': `frame-ancestors 'self' ${ISSUER_ORIGIN}`,
};

// Buffers and validates one report's multipart body, uploads its screenshots and
// saves the rows. The caller holds the in-flight counter around this whole call,
// so the parsed screenshot buffers stay inside the memory bound while they live.
async function createFeedbackReport(req, res, session) {
  let form;
  try {
    const requestBody = await readBody(req, FEEDBACK_BODY_LIMIT);
    if (!requestBody.ok) {
      refuseBody(res, req, requestBody.status);
      return;
    }
    form = await readMultipart(req, requestBody.body);
  } catch {
    sendJSON(res, 400, { error: 'the feedback form was not read' });
    return;
  }
  // An unselected file input arrives as an empty File placeholder; it is no upload.
  const uploads = form
    .getAll('screenshot')
    .filter((value) => value && typeof value === 'object' && (value.size > 0 || Boolean(value.name)));
  if (uploads.length > FEEDBACK_MAX_SCREENSHOTS) {
    sendJSON(res, 400, { field: 'screenshots', error: FEEDBACK_UPLOAD_ERRORS.count });
    return;
  }
  const checked = validateFeedback({
    type: form.get('type'),
    title: form.get('title'),
    description: form.get('description'),
    severity: form.get('severity'),
  });
  if (checked.error) {
    sendJSON(res, 400, {
      field: checked.error,
      error: FEEDBACK_FIELD_ERRORS[checked.error] || 'the report is not valid',
    });
    return;
  }
  if (uploads.length && checked.values.type !== 'bug') {
    sendJSON(res, 400, { field: 'screenshots', error: FEEDBACK_UPLOAD_ERRORS.suggestion });
    return;
  }
  const files = [];
  for (const upload of uploads) {
    const bytes = Buffer.from(await upload.arrayBuffer());
    if (!bytes.length) {
      sendJSON(res, 400, { field: 'screenshots', error: FEEDBACK_UPLOAD_ERRORS.type });
      return;
    }
    if (bytes.length > FEEDBACK_MAX_SCREENSHOT_BYTES) {
      sendJSON(res, 400, { field: 'screenshots', error: FEEDBACK_UPLOAD_ERRORS.size });
      return;
    }
    const contentType = imageType(bytes);
    if (!contentType) {
      sendJSON(res, 400, { field: 'screenshots', error: FEEDBACK_UPLOAD_ERRORS.type });
      return;
    }
    const extension = FEEDBACK_IMAGE_EXTENSIONS[contentType];
    files.push({
      bytes,
      contentType,
      filename: cleanFilename(upload.name, extension),
      extension,
    });
  }
  // The parsed blobs are no longer needed once their bytes are copied out.
  form.delete('screenshot');
  if (files.length && (!STORAGE_URL || !STORAGE_TOKEN)) {
    sendJSON(res, 503, { error: 'the attachment store is not configured' });
    return;
  }
  const pool = coreDatabase();
  if (!pool) {
    sendJSON(res, 503, { error: 'the feedback store is not configured' });
    return;
  }
  const attachments = files.map((file) => {
    const id = uuidv7();
    return { ...file, id, objectKey: `${id}.${file.extension}`, uploaded: false };
  });
  const removeUploaded = async () => {
    for (const attachment of attachments) {
      if (!attachment.uploaded) continue;
      await fetch(`${STORAGE_URL}/feedback/objects/${encodeURIComponent(attachment.objectKey)}`, {
        method: 'DELETE',
        headers: { authorization: `Bearer ${STORAGE_TOKEN}` },
      }).catch((error) => {
        console.warn(
          `[feedback] the unsaved screenshot ${attachment.objectKey} could not be removed: ${error.message}`,
        );
      });
    }
  };
  let saved = false;
  try {
    for (const attachment of attachments) {
      const stored = await fetch(
        `${STORAGE_URL}/feedback/objects/${encodeURIComponent(attachment.objectKey)}`,
        {
          method: 'PUT',
          headers: {
            authorization: `Bearer ${STORAGE_TOKEN}`,
            'content-type': attachment.contentType,
          },
          body: attachment.bytes,
        },
      ).catch(() => null);
      if (!stored || !stored.ok) {
        console.warn(
          `[feedback] the screenshot could not be stored: ${stored ? stored.status : 'unreachable'}`,
        );
        await removeUploaded();
        sendJSON(res, 502, { error: 'the screenshot could not be stored' });
        return;
      }
      attachment.uploaded = true;
    }
    await ensureFeedbackSchemaReady();
    // A removal may have been scheduled while the screenshots were uploading.
    if (removalPending(session)) {
      await removeUploaded();
      sendJSON(res, 403, { error: 'this account is scheduled for removal' });
      return;
    }
    const answer = await createFeedback(pool, {
      ...checked.values,
      authorSub: session.sub,
      authorLogin: session.login,
      attachments: attachments.map((attachment) => ({
        id: attachment.id,
        objectKey: attachment.objectKey,
        filename: attachment.filename,
        contentType: attachment.contentType,
        size: attachment.bytes.length,
      })),
    });
    if (answer.erased) {
      await removeUploaded();
      sendJSON(res, 403, { error: 'this account is scheduled for removal' });
      return;
    }
    saved = true;
    await sendFeedbackAdminMail(answer.feedback, {
      attachments: attachments.map((attachment) => ({ filename: attachment.filename })),
    });
    sendJSON(res, 201, answer);
  } catch (error) {
    // The screenshots belong to the report only until its rows commit.
    if (!saved) await removeUploaded();
    console.error('[feedback] the report could not be saved:', error.message);
    sendJSON(res, 502, { error: 'the feedback could not be saved' });
  }
}

const server = http.createServer(async (req, res) => {
  for (const [name, value] of Object.entries(SECURITY_HEADERS)) res.setHeader(name, value);
  const url = new URL(req.url, 'http://localhost');

  if (url.pathname === '/healthz') {
    res.writeHead(200, { 'content-type': 'text/plain' });
    res.end('ok');
    return;
  }

  const host = (req.headers.host || '').split(':')[0].toLowerCase();
  const owner = ownerFor(host);
  const origin = `https://${host}`;

  // The portal is `talos-cloud.local`; the identity provider is not a destination.
  // Its account console is closed — a person manages their account in the portal
  // — so it answers the portal's own 404. The sign-in screen and every protocol
  // endpoint keep working, and /admin/ still admits `admin` alone.
  if (host === ISSUER_HOST && isAccountPath(url.pathname)) {
    sendNotFound(res, platformOwner());
    return;
  }

  // The page answering the closed account console is the portal's, so the files
  // it is built from answer here too; unserved they reach the provider, which has
  // neither, and the page arrives unstyled. Nothing else of a build is reachable.
  if (host === ISSUER_HOST && IDENTITY_ASSET.test(url.pathname)) {
    serveFromSite(res, platformOwner(), url.pathname, req);
    return;
  }

  const frontDoor = Boolean(PLATFORM_ORG) && PLATFORM_HOSTS.has(host);

  // ── the address a name may take ────────────────────────────────────────────
  // A suggestion is a resource with a query, not a verb: the page asks what this
  // name may be called, and the answer is the first address nobody holds.
  if (!SIGNUP_ON) {
    // Not configured here: the routes do not exist rather than failing for a
    // reason they cannot explain.
    if (
      frontDoor &&
      (url.pathname.startsWith('/signup/requests/') ||
        url.pathname === '/signup/providers' ||
        url.pathname === '/signup/identity' ||
        url.pathname.startsWith('/signup/oidc/'))
    ) {
      sendJSON(res, 404, { error: 'unknown' });
      return;
    }
    if (frontDoor && url.pathname === '/signup/account-suggestions') {
      sendNotFound(res, platformOwner());
      return;
    }
  }

  // Which providers this instance configured, so the static sign-up page shows
  // only those rather than buttons that lead nowhere.
  if (SIGNUP_ON && frontDoor && url.pathname === '/signup/providers' && req.method === 'GET') {
    sendJSON(res, 200, { providers: providersForPage(SOCIAL_PROVIDERS) });
    return;
  }

  // The identity the external provider just verified, for the page's prefill.
  // Absent is an ordinary answer: the form is still the password path.
  if (SIGNUP_ON && frontDoor && url.pathname === '/signup/identity' && req.method === 'GET') {
    const identity = signupIdentity(req);
    if (!identity) {
      sendJSON(res, 200, { provider: null });
      return;
    }
    const provider = SOCIAL_PROVIDERS.providers[identity.provider];
    sendJSON(res, 200, {
      provider: identity.provider,
      label: provider.label,
      email: identity.email,
      name: identity.name,
    });
    return;
  }

  // ── an external provider proves the sign-up's address ─────────────────────
  // The portal runs the provider exchange itself, then sends the person back to
  // the form with the verified address sealed in a cookie. Keycloak brokers the
  // same provider on sign-in; the seeder links the two when the account is made.
  const socialRoute = /^\/signup\/oidc\/([a-z0-9-]{1,32})\/(start|callback)$/.exec(url.pathname);
  if (SIGNUP_ON && frontDoor && socialRoute) {
    const alias = socialRoute[1];
    const provider = Object.hasOwn(SOCIAL_PROVIDERS.providers, alias)
      ? SOCIAL_PROVIDERS.providers[alias]
      : null;
    if (!provider || provider.kind === 'unsupported' || provider.signup === false) {
      redirect(res, '/signup/?error=provider', 303);
      return;
    }
    const callbackUri = `${origin}/signup/oidc/${alias}/callback`;
    if (socialRoute[2] === 'start' && req.method === 'GET') {
      if (throttled(res, SIGNUP_LIMIT, req, 'too many sign-ups from here')) return;
      const state = crypto.randomBytes(16).toString('base64url');
      const nonce = crypto.randomBytes(16).toString('base64url');
      const sealedState = sealValue(SIGNUP_KEY, { provider: alias, state, nonce }, 600);
      const target = providerAuthorizeUrl(provider, { redirectUri: callbackUri, state, nonce });
      res.writeHead(303, {
        location: target,
        'set-cookie': providerStateCookie(provider, sealedState, 600),
      });
      res.end();
      return;
    }
    if (socialRoute[2] === 'callback') {
      // Apple posts the code back when its response mode is form_post; every
      // other provider redirects with a query string.
      let params = url.searchParams;
      if (req.method === 'POST') {
        let form = null;
        try {
          form = await readForm(req);
        } catch {
          form = null;
        }
        if (!form) {
          redirect(res, '/signup/?error=provider', 303);
          return;
        }
        params = form;
      } else if (req.method !== 'GET') {
        sendJSON(res, 405, { error: 'method not allowed' });
        return;
      }
      const state = params.get('state') || '';
      const code = params.get('code') || '';
      const rawState = cookieHeader(req).get(SIGNUP_STATE_COOKIE);
      const openedState = rawState ? openValue(SIGNUP_KEY, rawState) : null;
      const spentState = providerStateCookie(provider, '', 0);
      if (
        !code ||
        !openedState ||
        openedState.provider !== alias ||
        !sameSecret(state, openedState.state)
      ) {
        redirect(res, '/signup/?error=provider', 303, spentState);
        return;
      }
      const result = await exchangeProviderCode(provider, {
        code,
        redirectUri: callbackUri,
        nonce: openedState.nonce,
      });
      if (result.error) {
        redirect(res, `/signup/?error=${result.error}`, 303, spentState);
        return;
      }
      const sealedIdentity = sealValue(SIGNUP_KEY, result.identity, IDENTITY_TTL);
      res.writeHead(303, {
        location: '/signup/',
        'set-cookie': [
          spentState,
          `${SIGNUP_IDENTITY_COOKIE}=${sealedIdentity}; Path=/signup; HttpOnly; Secure; SameSite=Lax; Max-Age=${IDENTITY_TTL}`,
        ],
      });
      res.end();
      return;
    }
    sendJSON(res, 405, { error: 'method not allowed' });
    return;
  }

  if (SIGNUP_ON && frontDoor && url.pathname === '/signup/account-suggestions' && req.method === 'GET') {
    const suggested = suggestEmail(
      url.searchParams.get('name') || '',
      SIGNUP_DOMAIN,
      held(SIGNUP_DIR),
    );
    if (suggested.error === 'name') {
      sendJSON(res, 400, { error: 'name' });
      return;
    }
    if (suggested.error === 'exhausted') {
      sendJSON(res, 409, { error: 'exhausted' });
      return;
    }
    sendJSON(res, 200, { email: suggested.email });
    return;
  }

  // The outcome of one request: creating, created, or failed with a reason.
  if (SIGNUP_ON && frontDoor && url.pathname.startsWith('/signup/requests/') && req.method === 'GET') {
    const email = decodeURIComponent(url.pathname.slice('/signup/requests/'.length));
    const state = statusOf(SIGNUP_DIR, email);
    if (!state) {
      sendJSON(res, 404, { error: 'unknown' });
      return;
    }
    sendJSON(res, 200, state);
    return;
  }

  // ── a visitor creates their account ────────────────────────────────────────
  // The form is part of the platform site, but the decision is here: the login a
  // person chooses becomes a hostname, and the account is created with a service
  // account the browser never sees. The form answers its own problems; this
  // answers the ones only the server can see.
  if (frontDoor && url.pathname === '/signup' && req.method === 'POST') {
    if (!SIGNUP_ON) {
      sendNotFound(res, platformOwner());
      return;
    }
    if (throttled(res, SIGNUP_LIMIT, req, 'too many sign-ups from here')) return;
    // A client that disconnects mid-form rejects the body iterator. That is one
    // request ending, not the process: an unhandled rejection would take every
    // site down with it.
    let form;
    try {
      form = await readForm(req);
    } catch (error) {
      console.error('[signup] the form could not be read:', error.message);
      if (!res.headersSent && !res.writableEnded) {
        res.writeHead(400, { 'content-type': 'text/plain; charset=utf-8' });
        res.end('the form was not read');
      }
      return;
    }
    // The form carries the local part; the domain is the platform's, and only
    // the platform may name it. When an external provider verified the person,
    // its address is the recovery one — the form's field cannot change it.
    const identity = signupIdentity(req);
    const fields = form ? Object.fromEntries(form) : null;
    const checked = fields
      ? validateSignup(
          {
            name: fields.name,
            email: `${String(fields.local || '').trim().toLowerCase()}@${SIGNUP_DOMAIN}`,
            recovery: identity ? identity.email : fields.recovery,
            password: fields.password,
            terms: fields.terms,
            identity,
            termsVersion: TERMS_VERSION,
          },
          SIGNUP_DOMAIN,
          // Every name the platform already serves, plus every request already
          // queued: two logins reduce to one label (`a.b` and `a_b` both give
          // `a-b`), and the second would share the first's storage. A queued
          // address is reserved before the seeder has created its account.
          // Organizations hold hostnames as well as people, so their labels are
          // names this form may not take either.
          new Set([
            ...SITES.keys(),
            ...ORGS.keys(),
            ...[...heldSignups(SIGNUP_DIR).emails].map((address) =>
              slugifyAddress(String(address).split('@')[0]),
            ),
          ]),
        )
      : { error: 'form' };
    if (checked.error) {
      redirect(res, `/signup/?error=${checked.error}`, 303);
      return;
    }
    const queued = queueSignup(SIGNUP_DIR, SIGNUP_KEY, checked.values);
    if (queued.error) {
      redirect(res, `/signup/?error=${queued.error}`, 303);
      return;
    }
    // The seeder creates the account within a minute; the page reports which.
    redirect(
      res,
      `/signup/done/?login=${encodeURIComponent(queued.email)}`,
      303,
      identity ? clearSignupIdentity() : '',
    );
    return;
  }

  // ── contact the company ────────────────────────────────────────────────────
  if (frontDoor && url.pathname === '/contact' && req.method === 'POST') {
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the site' });
      return;
    }
    if (throttled(res, CONTACT_LIMIT, req, 'too many contact messages from here')) return;
    let form;
    try {
      // 4,000 code units of 3-byte UTF-8 percent-encoded reach 36,000 bytes;
      // leave room for the other fields and the field names.
      form = await readForm(req, 65536);
    } catch {
      redirect(res, '/about?contact=invalid', 303);
      return;
    }
    const clean = (value, max) => {
      const text = String(value == null ? '' : value).replace(/[\r\n]+/g, ' ').trim();
      return text.length <= max ? text : '';
    };
    const name = clean(form && form.get('name'), 120);
    const email = clean(form && form.get('email'), 254).toLowerCase();
    const message = String((form && form.get('message')) || '').trim();
    if (!name || !email || !isEmail(email) || !message || message.length > 4000) {
      redirect(res, '/about?contact=invalid', 303);
      return;
    }
    const escape = (value) =>
      value.replace(/[&<>"']/g, (char) => ({
        '&': '&amp;',
        '<': '&lt;',
        '>': '&gt;',
        '"': '&quot;',
        "'": '&#39;',
      })[char]);
    const subject = `Talos Cloud contact from ${name}`;
    const text = `Name: ${name}\nEmail: ${email}\n\n${message}\n`;
    const html = `<p><strong>Name:</strong> ${escape(name)}</p><p><strong>Email:</strong> ${escape(email)}</p><p>${escape(message).replace(/\n/g, '<br>')}</p>`;
    let sent = false;
    try {
      sent = await sendMail(CONTROLLER_CONTACT, { subject, text, html });
    } catch (error) {
      console.error('[contact] the message could not be sent:', error.message);
      sent = false;
    }
    redirect(res, sent ? '/about?contact=sent' : '/about?contact=unavailable', 303);
    return;
  }

  // ── a visitor signs up as a tester ─────────────────────────────────────────
  // One address, kept once with its creation date, answered with a Talos Cloud
  // email. A repeat is not a failure and sends no second message.
  if (frontDoor && url.pathname === '/tester-signups/availability' && req.method === 'GET') {
    if (!TESTER_LIST_ON) {
      sendNotFound(res, platformOwner());
      return;
    }
    // The form needs mail, but the list — and so the unsubscribe confirmation —
    // exists whenever the database and signing key do.
    sendJSON(res, 200, { available: TESTER_ON });
    return;
  }
  if (frontDoor && url.pathname === '/tester-signups' && req.method === 'POST') {
    if (!TESTER_ON) {
      sendNotFound(res, platformOwner());
      return;
    }
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this sign-up must come from the site' });
      return;
    }
    if (throttled(res, TESTER_LIMIT, req, 'too many sign-ups from here')) return;
    let form;
    try {
      form = await readForm(req);
    } catch (error) {
      console.error('[tester] the form could not be read:', error.message);
      if (!res.headersSent && !res.writableEnded) {
        res.writeHead(400, { 'content-type': 'text/plain; charset=utf-8' });
        res.end('the form was not read');
      }
      return;
    }
    const fields = form ? Object.fromEntries(form) : null;
    const checked = validateTesterEmail(fields && fields.email);
    if (checked.error) {
      redirect(res, '/?tester=invalid#tester', 303);
      return;
    }
    if (validateTesterConsent(fields && fields.consent).error) {
      redirect(res, '/?tester=consent#tester', 303);
      return;
    }
    const token = crypto
      .createHmac('sha256', SIGNUP_KEY)
      .update(checked.email)
      .digest('hex')
      .slice(0, 32);
    const unsubscribeUrl =
      `${origin}/tester-signups/unsubscribe?email=${encodeURIComponent(checked.email)}` +
      `&token=${token}`;
    try {
      if (addressBeingErased(checked.email)) {
        redirect(res, '/?tester=unavailable#tester', 303);
        return;
      }
    } catch (error) {
      console.error('[tester] the deletion guard could not be read:', error.message);
      redirect(res, '/?tester=unavailable#tester', 303);
      return;
    }
    try {
      await ensureTesterSchema();
      await recordTesterSignup(
        coreDatabase(),
        async (message) => sendMail(checked.email, message),
        checked.email,
        {
          siteUrl: origin,
          consentAt: new Date().toISOString(),
          consentVersion: PRIVACY_VERSION,
          unsubscribeUrl,
        },
      );
    } catch (error) {
      console.error('[tester] the sign-up could not be recorded:', error.message);
      redirect(res, '/?tester=unavailable#tester', 303);
      return;
    }
    redirect(res, '/?tester=joined#tester', 303);
    return;
  }
  if (frontDoor && url.pathname === '/tester-signups/unsubscribe' && req.method === 'GET') {
    if (!TESTER_LIST_ON) {
      sendNotFound(res, platformOwner());
      return;
    }
    const email = String(url.searchParams.get('email') || '').trim().toLowerCase();
    const token = String(url.searchParams.get('token') || '');
    const checked = validateTesterEmail(email);
    const expected = crypto
      .createHmac('sha256', SIGNUP_KEY)
      .update(email)
      .digest('hex')
      .slice(0, 32);
    if (checked.error || token.length !== expected.length || !sameSecret(token, expected)) {
      redirect(res, '/?tester=invalid#tester', 303);
      return;
    }
    // A GET only shows the confirmation: mail scanners fetch links, and a
    // prefetch must never remove somebody's sign-up.
    unsubscribeConfirm(res, email, token);
    return;
  }
  if (frontDoor && url.pathname === '/tester-signups/unsubscribe' && req.method === 'POST') {
    if (!TESTER_LIST_ON) {
      sendNotFound(res, platformOwner());
      return;
    }
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the site' });
      return;
    }
    let form;
    try {
      form = await readForm(req);
    } catch {
      redirect(res, '/?tester=invalid#tester', 303);
      return;
    }
    const email = String((form && form.get('email')) || '').trim().toLowerCase();
    const token = String((form && form.get('token')) || '');
    const checked = validateTesterEmail(email);
    const expected = crypto
      .createHmac('sha256', SIGNUP_KEY)
      .update(email)
      .digest('hex')
      .slice(0, 32);
    if (checked.error || token.length !== expected.length || !sameSecret(token, expected)) {
      redirect(res, '/?tester=invalid#tester', 303);
      return;
    }
    try {
      await ensureTesterSchema();
      await removeTesterSignup(coreDatabase(), email);
    } catch (error) {
      console.error('[tester] the unsubscribe could not be recorded:', error.message);
      redirect(res, '/?tester=unavailable#tester', 303);
      return;
    }
    redirect(res, '/?tester=unsubscribed#tester', 303);
    return;
  }

  // ── the CMS signs in ──────────────────────────────────────────────────────
  // The CMS signs in at the identity provider itself, not through the forge.
  // That is what makes signing out complete: we hold an ID token, so Keycloak
  // ends the session without asking anyone, and no forge session is involved.
  if (url.pathname === '/admin/auth/start') {
    if (throttled(res, START_LIMIT, req, 'too many sign-in attempts')) return;
    if (!KC_CLIENT_ID || !KC_CLIENT_SECRET || !owner) {
      sendJSON(res, 503, { error: 'the CMS is not configured on this site' });
      return;
    }
    const state = crypto.randomBytes(16).toString('base64url');
    const target = new URL(`${ISSUER}/protocol/openid-connect/auth`);
    target.searchParams.set('client_id', KC_CLIENT_ID);
    target.searchParams.set('redirect_uri', `${origin}/admin/auth/callback`);
    target.searchParams.set('response_type', 'code');
    target.searchParams.set('scope', 'openid profile email groups');
    target.searchParams.set('state', state);
    res.writeHead(302, {
      location: target.toString(),
      'set-cookie': `${CMS_STATE_COOKIE}=${state}; Path=/admin/auth; HttpOnly; Secure; SameSite=Lax; Max-Age=600`,
    });
    res.end();
    return;
  }

  if (url.pathname === '/admin/auth/callback') {
    const state = url.searchParams.get('state') || '';
    const code = url.searchParams.get('code') || '';
    const expected = new RegExp(`(?:^|;\\s*)${CMS_STATE_COOKIE}=([^;]+)`).exec(req.headers.cookie || '');
    if (!code || !expected || !sameSecret(state, expected[1])) {
      deny(res, 'The sign-in link has expired or was tampered with. Start again from the CMS.', 400);
      return;
    }

    let exchanged;
    try {
      exchanged = await fetchJSON(`${ISSUER}/protocol/openid-connect/token`, {
        method: 'POST',
        headers: { 'content-type': 'application/x-www-form-urlencoded', accept: 'application/json' },
        body: new URLSearchParams({
          grant_type: 'authorization_code',
          client_id: KC_CLIENT_ID,
          client_secret: KC_CLIENT_SECRET,
          code,
          redirect_uri: `${origin}/admin/auth/callback`,
        }),
      });
    } catch (error) {
      console.error('[cms] the identity provider is unreachable:', error.message);
      deny(res, 'The identity provider is unreachable. Try again in a moment.', 502);
      return;
    }
    if (!exchanged.body.id_token) {
      console.error('[cms] token exchange failed', exchanged.status, JSON.stringify(exchanged.body));
      deny(res, 'Signing in failed. Try again in a moment.', 502);
      return;
    }

    // The claims are the authority: who is this, and may they edit this site.
    const claims = await verifyIdToken(exchanged.body.id_token);
    if (!claims) {
      deny(res, 'Signing in could not be verified. Try again in a moment.', 502);
      return;
    }
    const login = claims.login;
    const email = claims.email;
    if (!(await mayEdit(owner, login))) {
      deny(
        res,
        owner.kind === 'user'
          ? 'This is a personal site: only its owner can edit it.'
          : `This site belongs to an organisation. Ask one of its administrators to grant you access to <code>${owner.name}/${owner.repo}</code>.`,
      );
      return;
    }

    pruneSessions();
    const cookie = issueCookie(login, host);
    sessions.set(cookieValueOf(cookie), {
      login,
      email,
      sub: claims.sub,
      sid: claims.sid,
      groups: claims.groups,
      owner,
      idToken: exchanged.body.id_token,
      obtained: Date.now(),
    });
    res.writeHead(302, { location: '/admin/', 'set-cookie': cookie });
    res.end();
    return;
  }

  if (url.pathname === '/admin/auth/logout') {
    // The CMS navigates here, so a document — or a browser too old to say — is
    // the only fetch this answers. A tenant page's <img> arrives as `image`.
    const dest = req.headers['sec-fetch-dest'];
    if (dest && dest !== 'document') {
      sendJSON(res, 403, { error: 'signing out is a navigation, not a subresource' });
      return;
    }
    // We hold the ID token, so the provider ends its session without a question
    // and returns the browser to this site.
    const { value, session } = sessionFor(req);
    if (value) sessions.delete(value);
    res.writeHead(302, {
      location: logoutUrl(origin, session),
      'set-cookie': clearCookie(host),
    });
    res.end();
    return;
  }

  // The provider's back-channel: it posts a signed logout token when the session
  // ends anywhere, and this server drops the session it names. No browser is
  // involved, so signing out elsewhere ends this one too.
  if (url.pathname === '/admin/auth/backchannel') {
    await handleBackchannel(req, res);
    return;
  }

  if (url.pathname === '/admin/auth/session') {
    const { session } = sessionFor(req);
    // The session must be authorised for this host's site: a portal sign-in
    // opens no CMS, and no session opens someone else's.
    if (!session || !sameOwner(session.owner, owner)) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    // Decap only needs to believe it is authenticated; the credential that
    // reaches the forge is this server's, never the browser's.
    sendJSON(res, 200, { token: 'session', user: session.login, email: session.email });
    return;
  }

  // ── the portal signs in ────────────────────────────────────────────────────
  // One session for the platform: the portal, the CMS and every app the realm
  // grants share it. The popup opens this, the provider asks for a password, and
  // the callback tells the opener and closes itself.
  if (frontDoor && url.pathname === '/login/start') {
    // Without a client the authorize URL carries an empty id and the provider
    // answers an error page: say so here instead of sending the person there.
    if (!KC_CLIENT_ID || !KC_CLIENT_SECRET) {
      sendJSON(res, 503, { error: 'the identity provider is not configured' });
      return;
    }
    if (throttled(res, START_LIMIT, req, 'too many sign-in attempts')) return;
    const action = url.searchParams.get('kc_action');
    if (action !== null && !LOGIN_ACTIONS.has(action)) {
      sendJSON(res, 400, { error: 'that action is not available' });
      return;
    }
    let actionSub = '';
    let returnTo = '';
    let actionFlow = '';
    if (action) {
      const flowParts = secondFactorFlowParts(url.searchParams.get('flow') || '');
      if (!flowParts) {
        sendJSON(res, 400, { error: 'that action flow is not valid' });
        return;
      }
      if (!SESSIONS_URL || !SESSIONS_TOKEN) {
        sendJSON(res, 503, { error: 'the provider is not configured' });
        return;
      }
      if (!(await secondFactorFlowActive(flowParts.subject, flowParts.flowId))) {
        sendJSON(res, 400, { error: 'that action flow is not active' });
        return;
      }
      actionSub = flowParts.subject;
      actionFlow = flowParts.flowId;
      if (url.searchParams.get('return') === 'account') returnTo = 'account';
    }
    const state = crypto.randomBytes(16).toString('base64url');
    const target = new URL(`${ISSUER}/protocol/openid-connect/auth`);
    target.searchParams.set('client_id', KC_CLIENT_ID);
    target.searchParams.set('redirect_uri', `${origin}/login/callback`);
    target.searchParams.set('response_type', 'code');
    target.searchParams.set('scope', 'openid profile email groups');
    target.searchParams.set('state', state);
    // Per-flow cookie: the name carries the state.
    const flow = `${action || ''}.${actionSub}.${returnTo}.${actionFlow}`;
    const signed = `${flow}.${signValue(`${state}.${flow}`)}`;
    res.writeHead(302, {
      location: target.toString(),
      'set-cookie': `talos_cloud_login_state_${state}=${signed}; Path=/login; HttpOnly; Secure; SameSite=Lax; Max-Age=600`,
    });
    res.end();
    return;
  }

  if (frontDoor && url.pathname === '/login/callback') {
    const state = url.searchParams.get('state') || '';
    const code = url.searchParams.get('code') || '';
    const stateName = loginStateName(state);
    const raw = stateName ? cookieHeader(req).get(stateName) : undefined;
    const parts = raw !== undefined ? raw.split('.') : [];
    const signature = parts.length > 1 ? parts.pop() : '';
    const [requested = '', expectedSub = '', rawReturn = '', expectedFlow = ''] = parts;
    const requestedAction = LOGIN_ACTIONS.has(requested) ? requested : '';
    const returnTo = rawReturn === 'account' ? 'account' : '';
    const spent = spendLoginState(state);
    const finish = (status, payload, cookie) =>
      loginResult(res, status, payload, cookie, returnTo, spent);
    if (
      !stateName ||
      raw === undefined ||
      !signature ||
      !sameSecret(signValue(`${state}.${parts.join('.')}`), signature)
    ) {
      finish(400, {
        type: 'talos-cloud-sign-in-failed',
        error: 'The sign-in link has expired. Close this window and start again.',
      });
      return;
    }
    const fail = async (status, payload) => {
      if (requestedAction && expectedSub) {
        const cleared = expectedFlow
          ? await clearSecondFactor(expectedSub, expectedFlow)
          : false;
        if (!cleared) {
          finish(502, {
            type: 'talos-cloud-action-failed',
            error: 'The second factor could not be set up. Try again later.',
          });
          return;
        }
      }
      finish(status, payload);
    };
    const actionStatus = url.searchParams.get('kc_action_status') || '';
    const returnedAction = url.searchParams.get('kc_action') || '';
    if (actionStatus || returnedAction) {
      if (returnedAction !== requestedAction) {
        await fail(502, {
          type: 'talos-cloud-action-failed',
          error: 'The second factor could not be set up. Try again later.',
        });
        return;
      }
      if (actionStatus === 'cancelled') {
        await fail(200, {
          type: 'talos-cloud-action-cancelled',
          error: 'Cancelled. Nothing was changed.',
        });
        return;
      }
      if (actionStatus !== 'success') {
        await fail(502, {
          type: 'talos-cloud-action-failed',
          error: 'The second factor could not be set up. Try again later.',
        });
        return;
      }
    }
    if (!code) {
      await fail(400, {
        type: 'talos-cloud-sign-in-failed',
        error: 'The sign-in link has expired. Close this window and start again.',
      });
      return;
    }

    let exchanged;
    try {
      exchanged = await fetchJSON(`${ISSUER}/protocol/openid-connect/token`, {
        method: 'POST',
        headers: { 'content-type': 'application/x-www-form-urlencoded', accept: 'application/json' },
        body: new URLSearchParams({
          grant_type: 'authorization_code',
          client_id: KC_CLIENT_ID,
          client_secret: KC_CLIENT_SECRET,
          code,
          redirect_uri: `${origin}/login/callback`,
        }),
      });
    } catch (error) {
      console.error('[portal] the identity provider is unreachable:', error.message);
      await fail(502, {
        type: 'talos-cloud-sign-in-failed',
        error: 'The identity provider is unreachable. Try again in a moment.',
      });
      return;
    }
    if (!exchanged.body.id_token) {
      console.error('[portal] token exchange failed', exchanged.status, JSON.stringify(exchanged.body));
      await fail(502, {
        type: 'talos-cloud-sign-in-failed',
        error: 'Signing in failed. Try again in a moment.',
      });
      return;
    }

    const claims = await verifyIdToken(exchanged.body.id_token);
    if (!claims) {
      await fail(502, {
        type: 'talos-cloud-sign-in-failed',
        error: 'Signing in could not be verified. Try again in a moment.',
      });
      return;
    }
    if (requestedAction && claims.sub !== expectedSub) {
      await fail(502, {
        type: 'talos-cloud-action-failed',
        error: 'The second factor could not be set up. Try again later.',
      });
      return;
    }
    if (requestedAction) {
      const state = await secondFactorState(expectedSub);
      if (!state || state.configured !== true || state.armed !== false) {
        await fail(502, {
          type: 'talos-cloud-action-failed',
          error: 'The second factor could not be set up. Try again later.',
        });
        return;
      }
      if (!expectedFlow || !(await completeSecondFactor(expectedSub, expectedFlow))) {
        await fail(502, {
          type: 'talos-cloud-action-failed',
          error: 'The second factor could not be set up. Try again later.',
        });
        return;
      }
    }
    const login = claims.login;

    // Signing in at the front door grants no CMS rights: each site authorises
    // its own editors when they open its /admin/. A session already scoped to a
    // site keeps that scope.
    pruneSessions();
    const previous = [...sessions.values()].find((record) => record.login === login);
    const cookie = issueCookie(login, host);
    sessions.set(cookieValueOf(cookie), {
      login,
      email: claims.email || '',
      sub: claims.sub,
      sid: claims.sid,
      groups: claims.groups,
      owner: (previous && previous.owner) || null,
      idToken: exchanged.body.id_token,
      obtained: Date.now(),
    });
    finish(
      200,
      {
        type: 'talos-cloud-signed-in',
        user: login,
        ...(requestedAction ? { action: requestedAction } : {}),
      },
      cookie,
    );
    return;
  }

  if (frontDoor && url.pathname === '/login/session') {
    // `sessionFor` already answers null for one past its token's life, so the
    // rule lives in one place and this route only asks whether there is one.
    const { session } = sessionFor(req);
    const answer = sessionAnswer(session, process.env.TALOS_CLOUD_ENV, EXPORT_ON, IMPORT_ON);
    if (session) {
      const acceptance = readAcceptance(ACCEPTANCE_DIR, session.login);
      answer.terms = {
        current: TERMS_VERSION,
        acceptedVersion: acceptance ? acceptance.termsVersion : '',
        acceptedAt: acceptance ? acceptance.acceptedAt : '',
        accepted: Boolean(acceptance && acceptance.termsVersion === TERMS_VERSION),
      };
    }
    sendJSON(res, 200, answer);
    return;
  }

  // ── the platform administrator's backoffice ────────────────────────────────
  // The groups came from the verified ID token; the request cannot promote a
  // member, and both routes refuse before touching the database.
  if (frontDoor && url.pathname === '/backoffice/vouchers') {
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    if (!isAdmin(session)) {
      sendJSON(res, 403, { error: 'administrators only' });
      return;
    }
    if (req.method === 'GET') {
      const pool = coreDatabase();
      if (!pool) {
        sendJSON(res, 503, { error: 'the voucher store is not configured' });
        return;
      }
      try {
        await ensureVoucherSchema();
        const answer = await listVouchers(pool, {
          id: url.searchParams.get('id') || '',
          userId: url.searchParams.get('userId') || '',
          state: url.searchParams.get('state') || 'all',
          page: url.searchParams.get('page') || '',
          pageSize: url.searchParams.get('pageSize') || '',
        });
        if (answer.error) {
          sendJSON(res, 400, {
            error: VOUCHER_FILTER_ERRORS[answer.error] || 'the filter is not valid',
          });
          return;
        }
        sendJSON(res, 200, answer);
      } catch (error) {
        console.error('[vouchers] the list could not be read:', error.message);
        sendJSON(res, 502, { error: 'the voucher list could not be read' });
      }
      return;
    }
    if (req.method !== 'POST') {
      sendJSON(res, 405, { error: 'use GET or POST' }, { allow: 'GET, POST' });
      return;
    }
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the backoffice' });
      return;
    }
    if (throttled(res, VOUCHER_LIMIT, req, 'too many voucher requests from here')) return;
    let form;
    try {
      form = await readForm(req);
    } catch {
      sendJSON(res, 400, { error: 'the form was not read' });
      return;
    }
    const checked = validVoucherCount(form && form.get('count'));
    if (checked.error) {
      sendJSON(res, 400, { error: 'the count must be a whole number from 1 to 1000' });
      return;
    }
    const pool = coreDatabase();
    if (!pool) {
      sendJSON(res, 503, { error: 'the voucher store is not configured' });
      return;
    }
    try {
      await ensureVoucherSchema();
      const answer = await createVouchers(pool, checked.count);
      if (answer.error) {
        sendJSON(res, 400, { error: 'the count must be a whole number from 1 to 1000' });
        return;
      }
      sendJSON(res, 201, answer);
    } catch (error) {
      console.error('[vouchers] the codes could not be created:', error.message);
      sendJSON(res, 502, { error: 'the voucher codes could not be created' });
    }
    return;
  }

  // ── the platform administrator's compliance profile ────────────────────────
  // The same admin gate as the vouchers: the session's groups decide, and the
  // route refuses before touching the database.
  if (frontDoor && url.pathname === '/backoffice/compliance/profile') {
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    if (!isAdmin(session)) {
      sendJSON(res, 403, { error: 'administrators only' });
      return;
    }
    if (req.method === 'GET') {
      const pool = coreDatabase();
      if (!pool) {
        sendJSON(res, 503, { error: 'the compliance store is not configured' });
        return;
      }
      try {
        await ensureComplianceSchemaReady();
        const answer = await readComplianceProfile(pool);
        sendJSON(res, 200, answer);
      } catch (error) {
        console.error('[compliance] the profile could not be read:', error.message);
        sendJSON(res, 502, { error: 'the compliance profile could not be read' });
      }
      return;
    }
    if (req.method !== 'POST') {
      sendJSON(res, 405, { error: 'use GET or POST' }, { allow: 'GET, POST' });
      return;
    }
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the backoffice' });
      return;
    }
    if (throttled(res, PROFILE_LIMIT, req, 'too many compliance profile requests from here')) return;
    let form;
    try {
      form = await readForm(req, COMPLIANCE_FORM_BODY_LIMIT);
    } catch {
      sendJSON(res, 400, { error: 'the form was not read' });
      return;
    }
    if (!form) {
      sendJSON(res, 413, { error: 'the request is too large' });
      return;
    }
    const input = {};
    for (const field of COMPLIANCE_FIELDS) input[field] = form.get(field);
    const checked = validateComplianceProfile(input);
    if (checked.error) {
      sendJSON(res, 400, {
        field: checked.error,
        error: `the ${checked.error} field must be text of at most ${COMPLIANCE_MAX_LENGTH} characters`,
      });
      return;
    }
    const pool = coreDatabase();
    if (!pool) {
      sendJSON(res, 503, { error: 'the compliance store is not configured' });
      return;
    }
    try {
      await ensureComplianceSchemaReady();
      const answer = await writeComplianceProfile(pool, checked.values, session.login || '');
      sendJSON(res, 200, answer);
    } catch (error) {
      console.error('[compliance] the profile could not be saved:', error.message);
      sendJSON(res, 502, { error: 'the compliance profile could not be saved' });
    }
    return;
  }

  // ── the members' feedback board ────────────────────────────────────────────
  // Every signed-in member reads the board and sends reports; only the report's
  // author or a talos-cloud-admin comments, and only an admin sets a status. The
  // author always comes from the session, never from the request body.
  if (frontDoor && url.pathname === '/feedback/reports') {
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    if (req.method === 'GET') {
      const pool = coreDatabase();
      if (!pool) {
        sendJSON(res, 503, { error: 'the feedback store is not configured' });
        return;
      }
      try {
        await ensureFeedbackSchemaReady();
        const answer = await listFeedback(pool, {
          type: url.searchParams.get('type') || '',
          page: url.searchParams.get('page') || '',
        });
        if (answer.error) {
          sendJSON(res, 400, {
            error: FEEDBACK_FIELD_ERRORS[answer.error] || 'the filter is not valid',
          });
          return;
        }
        sendJSON(res, 200, answer);
      } catch (error) {
        console.error('[feedback] the list could not be read:', error.message);
        sendJSON(res, 502, { error: 'the feedback list could not be read' });
      }
      return;
    }
    if (req.method !== 'POST') {
      sendJSON(res, 405, { error: 'use GET or POST' }, { allow: 'GET, POST' });
      return;
    }
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the feedback page' });
      return;
    }
    if (removalPending(session)) {
      sendJSON(res, 403, { error: 'this account is scheduled for removal' });
      return;
    }
    if (throttled(res, FEEDBACK_LIMIT, req, 'too many feedback requests from here')) return;
    if (feedbackBodiesInFlight >= FEEDBACK_MAX_INFLIGHT) {
      res.on('finish', () => req.destroy());
      sendJSON(
        res,
        503,
        { error: 'too many requests at once' },
        { 'retry-after': '1', connection: 'close' },
      );
      return;
    }
    feedbackBodiesInFlight += 1;
    try {
      await createFeedbackReport(req, res, session);
    } finally {
      feedbackBodiesInFlight -= 1;
    }
    return;
  }

  const feedbackDetail =
    frontDoor && url.pathname.startsWith('/feedback/') ? FEEDBACK_DETAIL_PATH.exec(url.pathname) : null;
  if (frontDoor && feedbackDetail) {
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    if (req.method !== 'GET') {
      sendJSON(res, 405, { error: 'use GET' }, { allow: 'GET' });
      return;
    }
    const pool = coreDatabase();
    if (!pool) {
      sendJSON(res, 503, { error: 'the feedback store is not configured' });
      return;
    }
    try {
      await ensureFeedbackSchemaReady();
      const answer = await readFeedback(pool, feedbackDetail[1]);
      if (answer.error) {
        sendJSON(res, 404, { error: 'no such feedback' });
        return;
      }
      sendJSON(res, 200, {
        feedback: answer.feedback,
        comments: answer.comments,
        attachments: answer.attachments,
        mine: answer.authorSub === session.sub,
        admin: isAdmin(session),
      });
    } catch (error) {
      console.error('[feedback] the report could not be read:', error.message);
      sendJSON(res, 502, { error: 'the feedback could not be read' });
    }
    return;
  }

  const feedbackComments =
    frontDoor && url.pathname.startsWith('/feedback/') ? FEEDBACK_COMMENTS_PATH.exec(url.pathname) : null;
  if (frontDoor && feedbackComments) {
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    if (req.method !== 'POST') {
      sendJSON(res, 405, { error: 'use POST' }, { allow: 'POST' });
      return;
    }
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the feedback page' });
      return;
    }
    if (removalPending(session)) {
      sendJSON(res, 403, { error: 'this account is scheduled for removal' });
      return;
    }
    if (throttled(res, FEEDBACK_LIMIT, req, 'too many feedback requests from here')) return;
    let form;
    try {
      form = await readForm(req, FEEDBACK_MAX_COMMENT * 12 + 4096);
    } catch {
      form = null;
    }
    if (!form) {
      sendJSON(res, 400, { error: 'the comment was not read' });
      return;
    }
    const checked = validateComment(form.get('body'));
    if (checked.error) {
      sendJSON(res, 400, { field: 'body', error: FEEDBACK_FIELD_ERRORS.body });
      return;
    }
    const pool = coreDatabase();
    if (!pool) {
      sendJSON(res, 503, { error: 'the feedback store is not configured' });
      return;
    }
    try {
      await ensureFeedbackSchemaReady();
      const report = await readFeedback(pool, feedbackComments[1]);
      if (report.error) {
        sendJSON(res, 404, { error: 'no such feedback' });
        return;
      }
      const admin = isAdmin(session);
      const author = report.authorSub === session.sub;
      if (!author && !admin) {
        sendJSON(res, 403, { error: 'only the author or an administrator may comment' });
        return;
      }
      const answer = await addFeedbackComment(pool, feedbackComments[1], {
        authorSub: session.sub,
        authorLogin: session.login,
        authorAdmin: admin,
        body: checked.body,
      });
      if (answer.erased) {
        sendJSON(res, 403, { error: 'this account is scheduled for removal' });
        return;
      }
      if (answer.error) {
        sendJSON(res, 400, { field: 'body', error: FEEDBACK_FIELD_ERRORS.body });
        return;
      }
      const comment = { author: feedbackLocalPart(session.login), body: checked.body };
      if (admin && !author) {
        await sendFeedbackAuthorMail(report.feedback, report.authorLogin, {
          kind: 'reply',
          comment,
          attachments: report.attachments,
        });
      } else if (author) {
        await sendFeedbackAdminMail(report.feedback, {
          comment,
          attachments: report.attachments,
        });
      }
      sendJSON(res, 201, answer);
    } catch (error) {
      console.error('[feedback] the comment could not be saved:', error.message);
      sendJSON(res, 502, { error: 'the comment could not be saved' });
    }
    return;
  }

  const feedbackStatus =
    frontDoor && url.pathname.startsWith('/feedback/') ? FEEDBACK_STATUS_PATH.exec(url.pathname) : null;
  if (frontDoor && feedbackStatus) {
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    if (!isAdmin(session)) {
      sendJSON(res, 403, { error: 'administrators only' });
      return;
    }
    if (req.method !== 'POST') {
      sendJSON(res, 405, { error: 'use POST' }, { allow: 'POST' });
      return;
    }
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the feedback page' });
      return;
    }
    if (removalPending(session)) {
      sendJSON(res, 403, { error: 'this account is scheduled for removal' });
      return;
    }
    if (throttled(res, FEEDBACK_LIMIT, req, 'too many feedback requests from here')) return;
    let form;
    try {
      form = await readForm(req);
    } catch {
      form = null;
    }
    if (!form) {
      sendJSON(res, 400, { error: 'the status was not read' });
      return;
    }
    const checked = validateStatus(form.get('status'));
    if (checked.error) {
      sendJSON(res, 400, { field: 'status', error: FEEDBACK_FIELD_ERRORS.status });
      return;
    }
    const pool = coreDatabase();
    if (!pool) {
      sendJSON(res, 503, { error: 'the feedback store is not configured' });
      return;
    }
    try {
      await ensureFeedbackSchemaReady();
      const report = await readFeedback(pool, feedbackStatus[1]);
      if (report.error) {
        sendJSON(res, 404, { error: 'no such feedback' });
        return;
      }
      const answer = await setFeedbackStatus(pool, feedbackStatus[1], checked.status);
      if (answer.error) {
        sendJSON(res, 404, { error: 'no such feedback' });
        return;
      }
      if (!answer.changed) {
        sendJSON(res, 200, { feedback: { ...report.feedback, status: checked.status } });
        return;
      }
      await sendFeedbackAuthorMail(answer.feedback, answer.authorLogin, {
        kind: 'status',
        attachments: report.attachments,
      });
      sendJSON(res, 200, { feedback: answer.feedback });
    } catch (error) {
      console.error('[feedback] the status could not be saved:', error.message);
      sendJSON(res, 502, { error: 'the status could not be saved' });
    }
    return;
  }

  const feedbackAttachment =
    frontDoor && url.pathname.startsWith('/feedback/') ? FEEDBACK_ATTACHMENT_PATH.exec(url.pathname) : null;
  if (frontDoor && feedbackAttachment) {
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    if (req.method !== 'GET') {
      sendJSON(res, 405, { error: 'use GET' }, { allow: 'GET' });
      return;
    }
    const pool = coreDatabase();
    if (!pool) {
      sendJSON(res, 503, { error: 'the feedback store is not configured' });
      return;
    }
    if (!STORAGE_URL || !STORAGE_TOKEN) {
      sendJSON(res, 503, { error: 'the attachment store is not configured' });
      return;
    }
    try {
      await ensureFeedbackSchemaReady();
      const found = await readAttachment(pool, feedbackAttachment[1], feedbackAttachment[2]);
      if (found.error) {
        sendJSON(res, 404, { error: 'no such attachment' });
        return;
      }
      const stored = await fetch(
        `${STORAGE_URL}/feedback/objects/${encodeURIComponent(found.attachment.objectKey)}`,
        { headers: { authorization: `Bearer ${STORAGE_TOKEN}` } },
      ).catch(() => null);
      if (!stored) {
        sendJSON(res, 502, { error: 'the attachment store is unreachable' });
        return;
      }
      if (stored.status === 404) {
        sendJSON(res, 404, { error: 'no such attachment' });
        return;
      }
      if (!stored.ok || !stored.body) {
        sendJSON(res, 502, { error: 'the attachment could not be read' });
        return;
      }
      const contentType = FEEDBACK_IMAGE_EXTENSIONS[found.attachment.contentType]
        ? found.attachment.contentType
        : 'application/octet-stream';
      const filename = String(found.attachment.filename || 'screenshot').replace(/["\\\r\n]/g, '');
      const length = stored.headers.get('content-length');
      res.writeHead(200, {
        'content-type': contentType,
        'content-disposition': `inline; filename="${filename}"`,
        'cache-control': 'private, no-store',
        ...(length ? { 'content-length': length } : {}),
      });
      try {
        for await (const chunk of stored.body) res.write(Buffer.from(chunk));
        res.end();
      } catch (error) {
        console.error('[feedback] the attachment stream broke:', error.message);
        res.destroy();
      }
    } catch (error) {
      console.error('[feedback] the attachment could not be read:', error.message);
      sendJSON(res, 502, { error: 'the attachment could not be read' });
    }
    return;
  }

  // ── the platform administrator's usage report ──────────────────────────────
  // The same admin gate as the other backoffice routes; read-only. The path sits
  // below the page (/backoffice/usage) so the page itself stays a static file.
  if (frontDoor && url.pathname === '/backoffice/usage/report') {
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    if (!isAdmin(session)) {
      sendJSON(res, 403, { error: 'administrators only' });
      return;
    }
    if (req.method !== 'GET') {
      sendJSON(res, 405, { error: 'use GET' }, { allow: 'GET' });
      return;
    }
    const pool = coreDatabase();
    if (!pool) {
      sendJSON(res, 503, { error: 'the usage store is not configured' });
      return;
    }
    try {
      await ensureUsageSchemaReady();
      const answer = await queryUsage(pool, {
        days: url.searchParams.get('days') || '',
        host: url.searchParams.get('host') || '',
      });
      if (answer.error) {
        sendJSON(res, 400, {
          error:
            answer.error === 'host'
              ? 'the host filter is not valid'
              : 'the range must be a whole number of days from 1 to 365',
        });
        return;
      }
      sendJSON(res, 200, answer);
    } catch (error) {
      console.error('[usage] the report could not be read:', error.message);
      sendJSON(res, 502, { error: 'the usage report could not be read' });
    }
    return;
  }

  // ── the platform administrator's backups ───────────────────────────────────
  // The snapshots live in the environment's backups bucket; the portal reads
  // and prunes it and queues work for the backup runner (a row in
  // backup_requests). Restore and delete need the stamp typed on the page.
  if (frontDoor && url.pathname === '/backoffice/backups/list' && req.method === 'GET') {
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    if (!isAdmin(session)) {
      sendJSON(res, 403, { error: 'administrators only' });
      return;
    }
    if (!BACKUP_S3_ON) {
      sendJSON(res, 200, { configured: false, snapshots: [], retention: BACKUP_RETENTION });
      return;
    }
    try {
      const snapshots = await backups.listSnapshots(process.env);
      sendJSON(res, 200, { configured: true, retention: BACKUP_RETENTION, snapshots });
    } catch (error) {
      console.error('[backups] the snapshots could not be listed:', error.message);
      sendJSON(res, 502, { error: 'the backups bucket could not be read' });
    }
    return;
  }

  if (frontDoor && url.pathname === '/backoffice/backups/state' && req.method === 'GET') {
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    if (!isAdmin(session)) {
      sendJSON(res, 403, { error: 'administrators only' });
      return;
    }
    const pool = coreDatabase();
    if (!pool) {
      sendJSON(res, 503, { error: 'the core database is not configured' });
      return;
    }
    try {
      await ensureBackupRequestsSchemaReady();
      const rows = await pool.query(
        `SELECT id, action, stamp, requested_by, state, error, created_at, updated_at
           FROM backup_requests ORDER BY created_at DESC LIMIT 15`,
      );
      const requests = rows.rows.map((row) => {
        const entry = {
          id: row.id,
          action: row.action,
          stamp: row.stamp,
          requestedBy: row.requested_by,
          state: row.state,
          error: row.error,
          createdAt: new Date(row.created_at).toISOString(),
          updatedAt: new Date(row.updated_at).toISOString(),
        };
        if (row.action === 'download' && row.state === 'done' && row.stamp && EXPORT_ON) {
          // The slug names the request too: a second download of the same
          // stamp gets its own, so neither shadows the other in the queue.
          const slug = `backup-${String(row.stamp).toLowerCase()}-${row.id}`;
          const subject = session.sub || session.login || '';
          const state = exportStatus(BACKUP_EXPORT_DIR, slug, Date.now(), subject);
          if (state.status === 'ready') {
            const token = exportDownloadToken(slug, subject, state.requestId, state.readyAt);
            entry.downloadUrl =
              `/backoffice/backups/download?stamp=${encodeURIComponent(row.stamp)}` +
              `&request=${encodeURIComponent(row.id)}` +
              `&token=${encodeURIComponent(token)}`;
          }
        }
        return entry;
      });
      sendJSON(res, 200, { requests });
    } catch (error) {
      console.error('[backups] the requests could not be read:', error.message);
      sendJSON(res, 502, { error: 'the backup requests could not be read' });
    }
    return;
  }

  if (frontDoor && url.pathname === '/backoffice/backups/request' && req.method === 'POST') {
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    if (!isAdmin(session)) {
      sendJSON(res, 403, { error: 'administrators only' });
      return;
    }
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the backoffice' });
      return;
    }
    let form;
    try {
      form = await readForm(req);
    } catch {
      sendJSON(res, 400, { error: 'the form was not read' });
      return;
    }
    const action = String(form.get('action') || '');
    const stamp = String(form.get('stamp') || '');
    if (!['backup', 'verify', 'restore', 'download', 'delete'].includes(action)) {
      sendJSON(res, 400, { error: 'unknown backup action' });
      return;
    }
    if (action !== 'backup' && !backups.validStamp(stamp)) {
      sendJSON(res, 400, { error: 'the snapshot stamp is not valid' });
      return;
    }
    if (!BACKUP_S3_ON) {
      sendJSON(res, 503, { error: 'the backups bucket is not configured' });
      return;
    }
    // Every action is a row the runner carries out under the platform lock —
    // including delete, which must not race a restore reading the same stamp.
    const pool = coreDatabase();
    if (!pool) {
      sendJSON(res, 503, { error: 'the core database is not configured' });
      return;
    }
    try {
      await ensureBackupRequestsSchemaReady();
      // One live request per action and snapshot: a second download would
      // orphan the first archive, a second restore would queue behind the lease.
      const live = await pool.query(
        `SELECT id FROM backup_requests
          WHERE action = $1 AND stamp = $2 AND state IN ('queued', 'running') LIMIT 1`,
        [action, stamp],
      );
      if (live.rows.length > 0) {
        sendJSON(res, 409, { error: `a ${action} of this snapshot is already queued` });
        return;
      }
      const id = crypto.randomBytes(12).toString('hex');
      await pool.query(
        'INSERT INTO backup_requests (id, action, stamp, requested_by) VALUES ($1, $2, $3, $4)',
        [id, action, stamp, session.sub || session.login || ''],
      );
      sendJSON(res, 200, { id, action, stamp, state: 'queued' });
    } catch (error) {
      if (error.code === '23505') {
        sendJSON(res, 409, { error: `a ${action} of this snapshot is already queued` });
        return;
      }
      console.error('[backups] the request could not be queued:', error.message);
      sendJSON(res, 502, { error: 'the backup request could not be queued' });
    }
    return;
  }

  if (frontDoor && url.pathname === '/backoffice/backups/download' && req.method === 'GET') {
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    if (!isAdmin(session)) {
      sendJSON(res, 403, { error: 'administrators only' });
      return;
    }
    const stamp = url.searchParams.get('stamp') || '';
    if (!backups.validStamp(stamp)) {
      sendJSON(res, 400, { error: 'the snapshot stamp is not valid' });
      return;
    }
    if (!EXPORT_ON) {
      sendJSON(res, 503, { error: 'the export store is not configured' });
      return;
    }
    const requestId = url.searchParams.get('request') || '';
    if (!/^[0-9a-f]{24}$/.test(requestId)) {
      sendJSON(res, 400, { error: 'the download request is not valid' });
      return;
    }
    const subject = session.sub || session.login || '';
    const slug = `backup-${stamp.toLowerCase()}-${requestId}`;
    let state;
    try {
      state = exportStatus(BACKUP_EXPORT_DIR, slug, Date.now(), subject);
    } catch (error) {
      console.error('[backups] the download state could not be read:', error.message);
      sendJSON(res, 503, { error: 'the download state could not be read' });
      return;
    }
    if (state.status !== 'ready') {
      sendJSON(res, 404, { error: 'no backup download is ready' });
      return;
    }
    const token = exportDownloadToken(slug, subject, state.requestId, state.readyAt);
    if (!sameSecret(url.searchParams.get('token') || '', token)) {
      sendJSON(res, 403, { error: 'this download link is not valid' });
      return;
    }
    let archive;
    try {
      archive = claimExport(BACKUP_EXPORT_DIR, slug, subject);
    } catch (error) {
      console.error('[backups] the archive could not be claimed:', error.message);
      sendJSON(res, 503, { error: 'the backup download could not be read' });
      return;
    }
    if (!archive) {
      sendJSON(res, 404, { error: 'no backup download is ready' });
      return;
    }
    const cleanup = () => {
      try {
        fs.rmSync(archive, { force: true });
      } catch {
        // the export sweep collects what is left
      }
    };
    let size;
    try {
      size = fs.statSync(archive).size;
    } catch (error) {
      console.error('[backups] the archive could not be read:', error.message);
      cleanup();
      sendJSON(res, 404, { error: 'no backup download is ready' });
      return;
    }
    res.writeHead(200, {
      'content-type': 'application/zip',
      'content-length': size,
      'content-disposition': `attachment; filename="backup-${stamp}.zip"`,
      'cache-control': 'no-store',
    });
    const stream = fs.createReadStream(archive);
    stream.on('error', (error) => {
      console.error('[backups] the archive could not be read:', error.message);
      cleanup();
      if (!res.headersSent) sendJSON(res, 502, { error: 'the backup download could not be read' });
      else res.destroy();
    });
    res.on('finish', () => {
      cleanup();
      console.log(`[backups] archive for ${stamp} downloaded and removed`);
    });
    res.on('close', cleanup);
    stream.pipe(res);
    return;
  }

  // ── the person's own address ───────────────────────────────────────────────
  // Flow token binds start/cancel to one subject.
  if (frontDoor && url.pathname === '/account/second-factor/start' && req.method === 'POST') {
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the account page' });
      return;
    }
    const { session } = sessionFor(req);
    if (!session || !session.sub) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    if (!SESSIONS_URL || !SESSIONS_TOKEN) {
      sendJSON(res, 503, { error: 'the provider is not configured' });
      return;
    }
    const flowId = crypto.randomBytes(16).toString('base64url');
    const expiresAt = Math.floor(Date.now() / 1000) + SECOND_FACTOR_FLOW_TTL_SECONDS;
    if (!(await armSecondFactor(session.sub, flowId, expiresAt))) {
      sendJSON(res, 502, { error: 'the second factor could not be set up' });
      return;
    }
    sendJSON(res, 200, { flow: secondFactorFlow(session.sub, flowId, expiresAt) });
    return;
  }

  if (frontDoor && url.pathname === '/account/second-factor/cancel' && req.method === 'POST') {
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the account page' });
      return;
    }
    let form;
    try {
      form = await readForm(req);
    } catch {
      sendJSON(res, 400, { error: 'the form was not read' });
      return;
    }
    const flowParts = secondFactorFlowParts(String((form && form.get('flow')) || ''));
    if (!flowParts) {
      sendJSON(res, 400, { error: 'that action flow is not valid' });
      return;
    }
    if (!SESSIONS_URL || !SESSIONS_TOKEN) {
      sendJSON(res, 503, { error: 'the provider is not configured' });
      return;
    }
    if (!(await clearSecondFactor(flowParts.subject, flowParts.flowId))) {
      sendJSON(res, 502, { error: 'the second factor could not be cleared' });
      return;
    }
    res.writeHead(204, { 'cache-control': 'no-store' });
    res.end();
    return;
  }

  // ── removing the account ───────────────────────────────────────────────────
  // The portal records the request; the seeder's CronJob removes the account
  // after the 24-hour grace period. Nothing is deleted here.
  if (frontDoor && url.pathname === '/account/deletion') {
    if (req.method === 'GET') {
      const { session } = sessionFor(req);
      if (!session) {
        sendJSON(res, 401, { error: 'not signed in' });
        return;
      }
      const policy = deletionPolicy(session, DELETION_DIR);
      const slug = slugFor(session.login);
      if (!validDeletionSlug(slug)) {
        sendJSON(res, 200, {
          dueAt: null,
          removable: false,
          reason: 'invalid',
          failed: false,
          failure: '',
        });
        return;
      }
      const status = DELETION_DIR ? deletionStatus(DELETION_DIR, slug) : null;
      const failed = Boolean(status && status.status === 'failed');
      sendJSON(res, 200, {
        dueAt: status && status.status === 'pending' ? status.dueAt : null,
        removable: policy.removable,
        reason: policy.reason,
        failed,
        failure: failed ? status.reason : '',
      });
      return;
    }
    if (req.method !== 'POST') {
      sendJSON(res, 405, { error: 'use GET or POST' }, { allow: 'GET, POST' });
      return;
    }
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the account page' });
      return;
    }
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    const policy = deletionPolicy(session, DELETION_DIR);
    if (!policy.removable) {
      sendJSON(res, 403, { error: policy.error });
      return;
    }
    const slug = slugFor(session.login);
    if (!validDeletionSlug(slug)) {
      sendJSON(res, 400, { error: 'this account has no namespace' });
      return;
    }
    let form;
    try {
      form = await readForm(req);
    } catch {
      sendJSON(res, 400, { error: 'the form was not read' });
      return;
    }
    if (!confirmationAccepted(form && form.get('confirm'))) {
      sendJSON(res, 400, { error: 'Type "delete my account" to confirm.' });
      return;
    }
    if (!DELETION_DIR) {
      sendJSON(res, 503, { error: 'account removal is not configured' });
      return;
    }
    if ((storageWrites.get(slug) || 0) > 0) {
      sendJSON(res, 409, { error: 'A storage change is still finishing. Try again in a moment.' });
      return;
    }
    // Erase the usage history first, keep concurrent views anonymous, snapshot
    // the addresses, write the erasure guard and publish the request inside one
    // account-lock critical section so no /account/email change can cross it.
    const result = await withAccountLock(session.sub || session.login, async () => {
      const pool = coreDatabase();
      if (pool) {
        erasingMembers.add(session.login);
        try {
          await ensureUsageSchemaReady();
          const buffer = usageBuffer();
          if (buffer) await buffer.drain();
          await forgetMember(pool, session.login, USAGE_HASH_SECRET);
        } catch (error) {
          erasingMembers.delete(session.login);
          console.error('[usage] the member history could not be erased:', error.message);
          return { error: 'usage' };
        }
      }
      try {
        const knownEmails = [session.login];
        if (session.email) knownEmails.push(session.email);
        if (SESSIONS_URL && SESSIONS_TOKEN && session.sub) {
          const current = await fetch(
            `${SESSIONS_URL}/accounts/${encodeURIComponent(session.sub)}/email`,
            { headers: { authorization: `Bearer ${SESSIONS_TOKEN}` } },
          ).catch(() => null);
          const profile = current && current.ok ? await current.json().catch(() => null) : null;
          if (!profile || typeof profile.email !== 'string') return { error: 'record' };
          if (profile.email) knownEmails.push(profile.email);
        }
        try {
          knownEmails.push(...readEmailHistory(EMAIL_HISTORY_DIR, session.login));
        } catch {
          return { error: 'record' };
        }
        // The audit record comes first: a deletion whose audit write failed is
        // not scheduled at all, so no sensitive action can go unrecorded.
        if (
          !audited(
            res,
            {
              actor: session.login,
              subject: session.sub || session.login,
              action: 'deletion.request',
              outcome: 'pending',
            },
            'the removal could not be recorded; nothing was scheduled',
          )
        ) {
          return { replied: true };
        }
        if (CORE_DB_ON) {
          try {
            await ensureTesterSchema();
          } catch (error) {
            console.error('[deletion] could not prepare the erasure guard:', error.message);
            return { error: 'record' };
          }
        }
        let published;
        try {
          published = await withDeletionGuardLock(async (client) => {
            try {
              if (!(await recordErasureGuard(knownEmails, client))) return { error: 'record' };
            } catch (error) {
              console.error('[deletion] could not write the erasure guard:', error.message);
              return { error: 'record' };
            }
            const queued = requestDeletion(DELETION_DIR, { login: session.login, slug, sub: session.sub, emails: knownEmails });
            if (queued.error) {
              let stillPending = false;
              try {
                const status = deletionStatus(DELETION_DIR, slug);
                stillPending = Boolean(
                  status && (status.status === 'pending' || status.status === 'unreadable'),
                );
              } catch {
                stillPending = true;
              }
              if (!stillPending) await forgiveErasureGuard(knownEmails, client);
            }
            return queued;
          });
        } catch (error) {
          console.error('[deletion] could not serialise the removal request:', error.message);
          return { error: 'record' };
        }
        return published;
      } finally {
        erasingMembers.delete(session.login);
      }
    });
    if (result.replied) return;
    if (result.error === 'busy') {
      sendJSON(res, 409, { error: 'the account removal is being processed; try again' });
      return;
    }
    if (result.error === 'usage') {
      sendJSON(res, 502, {
        error: 'the account removal could not erase its usage history; try again',
      });
      return;
    }
    if (result.error === 'record') {
      sendJSON(res, 503, { error: 'the removal could not be recorded' });
      return;
    }
    if (result.error === 'invalid') {
      sendJSON(res, 400, { error: 'this account cannot be removed' });
      return;
    }
    if (result.error) {
      sendJSON(res, 502, { error: 'the removal could not be scheduled' });
      return;
    }
    sendJSON(res, 202, { dueAt: result.dueAt, created: result.created });
    return;
  }

  // The session proves who is asking; the session service holds the credential
  // that writes it. The address Talos Cloud issued is the username and is never set
  // here, so a member can change where a reset reaches them and nothing else.
  if (frontDoor && url.pathname === '/account/email' && req.method === 'POST') {
    // The recovery address is the account's way back in, so a request that can
    // change it is a request that can take the account: it must come from this
    // site's own page, not from a tenant's form carrying the same cookie.
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the account page' });
      return;
    }
    // `sessionFor` answers null for a session past its token's life.
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    let form;
    try {
      form = await readForm(req);
    } catch {
      sendJSON(res, 400, { error: 'the form was not read' });
      return;
    }
    const email = String((form && form.get('email')) || '').trim().toLowerCase();
    if (recoveryProblem(email, SIGNUP_DOMAIN)) {
      sendJSON(res, 400, { error: 'that address cannot be used for recovery' });
      return;
    }
    if (!SESSIONS_URL || !SESSIONS_TOKEN) {
      sendJSON(res, 503, { error: 'the provider is not configured' });
      return;
    }
    // Recorded before the provider is called: without the record the address
    // is not changed at all.
    if (
      !audited(
        res,
        {
          actor: session.login,
          subject: session.sub || session.login,
          action: 'rectification.email',
          outcome: 'requested',
        },
        'the change could not be recorded; the address was not changed',
      )
    ) {
      return;
    }
    // Serialized per account and reading the provider's current address: two
    // open sessions cannot both treat the same stale address as "previous",
    // and the address being replaced stays on record for erasure.
    const result = await withAccountLock(session.sub || session.login, async () =>
      withDeletionGuardLock(async () => {
      // Once removal is scheduled, the address cannot move again: the seeder
      // has already captured which addresses it will purge. Checked inside the
      // lock shared with deletion publication.
      if (DELETION_DIR) {
        const pending = deletionStatus(DELETION_DIR, slugFor(session.login));
        if (pending && (pending.status === 'pending' || pending.status === 'unreadable')) {
          return { error: 'pending' };
        }
        if (deletionProtected(DELETION_DIR, slugFor(session.login))) return { error: 'pending' };
      }
      const current = await fetch(
        `${SESSIONS_URL}/accounts/${encodeURIComponent(session.sub)}/email`,
        { headers: { authorization: `Bearer ${SESSIONS_TOKEN}` } },
      ).catch(() => null);
      if (!current || !current.ok) return { error: 'provider' };
      const profile = await current.json().catch(() => null);
      if (!profile || typeof profile.email !== 'string') return { error: 'provider' };
      const previous = profile.email.trim().toLowerCase();
      if (previous && previous !== email) {
        if (!recordEmailChange(EMAIL_HISTORY_DIR, session.login, previous)) {
          return { error: 'record' };
        }
      }
      if (
        session.email &&
        session.email.trim().toLowerCase() !== email &&
        session.email.trim().toLowerCase() !== previous
      ) {
        if (!recordEmailChange(EMAIL_HISTORY_DIR, session.login, session.email)) {
          return { error: 'record' };
        }
      }
      const changed = await fetch(
        `${SESSIONS_URL}/accounts/${encodeURIComponent(session.sub)}/email`,
        {
          method: 'POST',
          headers: {
            authorization: `Bearer ${SESSIONS_TOKEN}`,
            'content-type': 'application/json',
          },
          body: JSON.stringify({ email }),
        },
      ).catch(() => null);
      if (!changed || !changed.ok) return { error: 'provider' };
      return { ok: true };
      }),
    );
    if (result.error === 'busy') {
      sendJSON(res, 409, {
        error: 'this account is scheduled for removal; its recovery address cannot be changed',
      });
      return;
    }
    if (result.error === 'pending') {
      sendJSON(res, 409, {
        error: 'this account is scheduled for removal; its recovery address cannot be changed',
      });
      return;
    }
    if (result.error === 'record') {
      sendJSON(res, 503, {
        error: 'the change could not be recorded; the address was not changed',
      });
      return;
    }
    if (result.error) {
      sendJSON(res, 502, { error: 'the address could not be changed' });
      return;
    }
    // The portal's own copy is what every later answer reads, so it moves with
    // the realm: otherwise the next refresh paints the address just replaced.
    session.email = email;
    sendJSON(res, 200, { email });
    return;
  }
  if (frontDoor && url.pathname === '/account/name' && req.method === 'POST') {
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the account page' });
      return;
    }
    const { session } = sessionFor(req);
    if (!session || !session.sub) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    if (!SESSIONS_URL || !SESSIONS_TOKEN) {
      sendJSON(res, 503, { error: 'the provider is not configured' });
      return;
    }
    let form;
    try {
      form = await readForm(req);
    } catch {
      sendJSON(res, 400, { error: 'the form was not read' });
      return;
    }
    const firstName = String((form && form.get('firstName')) || '').trim();
    const lastName = String((form && form.get('lastName')) || '').trim();
    if (!firstName || firstName.length > 80 || lastName.length > 80) {
      sendJSON(res, 400, {
        error: 'a first name is required and both names may be at most 80 characters',
      });
      return;
    }
    // Recorded before the provider is called: without the record the name is
    // not changed at all.
    if (
      !audited(
        res,
        {
          actor: session.login,
          subject: session.sub || session.login,
          action: 'rectification.name',
          outcome: 'requested',
        },
        'the change could not be recorded; the name was not changed',
      )
    ) {
      return;
    }
    const answer = await fetch(`${SESSIONS_URL}/accounts/${encodeURIComponent(session.sub)}/name`, {
      method: 'POST',
      headers: { authorization: `Bearer ${SESSIONS_TOKEN}`, 'content-type': 'application/json' },
      body: JSON.stringify({ firstName, lastName }),
    }).catch(() => null);
    if (!answer || !answer.ok) {
      sendJSON(res, 502, { error: 'the name could not be changed' });
      return;
    }
    redirect(res, '/account', 303);
    return;
  }
  if (frontDoor && url.pathname === '/account/terms' && req.method === 'POST') {
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the account page' });
      return;
    }
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    let form;
    try {
      form = await readForm(req);
    } catch {
      sendJSON(res, 400, { error: 'the form was not read' });
      return;
    }
    const accepted = form && (form.get('terms') === 'on' || form.get('terms') === 'true');
    if (!accepted) {
      sendJSON(res, 400, { error: 'accept the Terms of Service to continue' });
      return;
    }
    const acceptedAt = new Date().toISOString();
    if (!recordAcceptance(ACCEPTANCE_DIR, session.login, TERMS_VERSION, acceptedAt)) {
      sendJSON(res, 503, { error: 'the acceptance could not be recorded' });
      return;
    }
    sendJSON(res, 200, {
      terms: {
        current: TERMS_VERSION,
        acceptedVersion: TERMS_VERSION,
        acceptedAt,
        accepted: true,
      },
    });
    return;
  }

  // The session says who is asking; the current password says they own it. The
  // session service checks it against the provider and writes the new one.
  if (frontDoor && url.pathname === '/account/password' && req.method === 'POST') {
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the account page' });
      return;
    }
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    let form;
    try {
      form = await readForm(req);
    } catch {
      sendJSON(res, 400, { error: 'the form was not read' });
      return;
    }
    const current = String((form && form.get('current')) || '');
    const password = String((form && form.get('password')) || '');
    const confirm = String((form && form.get('confirm')) || '');
    if (!current) {
      sendJSON(res, 400, { error: 'Enter your current password.' });
      return;
    }
    if (password !== confirm) {
      sendJSON(res, 400, { error: 'The two new passwords do not match.' });
      return;
    }
    if (password.length < PASSWORD_MIN) {
      sendJSON(res, 400, { error: 'The password needs at least twelve characters.' });
      return;
    }
    if (password.length > PASSWORD_MAX) {
      sendJSON(res, 400, { error: 'The password can be at most two hundred characters.' });
      return;
    }
    if (!SESSIONS_URL || !SESSIONS_TOKEN) {
      sendJSON(res, 503, { error: 'the provider is not configured' });
      return;
    }
    // Recorded before the provider is called: without the record the password
    // is not changed at all.
    if (
      !audited(
        res,
        {
          actor: session.login,
          subject: session.sub || session.login,
          action: 'rectification.password',
          outcome: 'requested',
        },
        'the change could not be recorded; the password was not changed',
      )
    ) {
      return;
    }
    const answer = await fetch(`${SESSIONS_URL}/accounts/${encodeURIComponent(session.sub)}/password`, {
      method: 'POST',
      headers: { authorization: `Bearer ${SESSIONS_TOKEN}`, 'content-type': 'application/json' },
      body: JSON.stringify({ current, password }),
    }).catch(() => null);
    if (!answer) {
      sendJSON(res, 502, { error: 'The password could not be changed just now. Try again.' });
      return;
    }
    if (answer.status === 403) {
      sendJSON(res, 400, { error: 'The current password is not correct.' });
      return;
    }
    if (answer.status === 409) {
      sendJSON(res, 400, {
        error: 'Your account is waiting for an action to finish. Complete it and try again.',
      });
      return;
    }
    if (!answer.ok) {
      const body = await answer.json().catch(() => ({}));
      if (answer.status === 400 && body && typeof body.detail === 'string' && body.detail) {
        sendJSON(res, 400, { error: body.detail });
        return;
      }
      sendJSON(res, 502, { error: 'The password could not be changed just now. Try again.' });
      return;
    }
    sendJSON(res, 200, { ok: true });
    return;
  }

  // ── bringing a member's data over from Google or Microsoft ─────────────────
  // The portal runs the read-only OAuth consent and queues one sealed request;
  // the importer service copies files, mail, calendar and contacts.
  if (frontDoor && url.pathname === '/account/import' && req.method === 'GET') {
    if (!IMPORT_ON) {
      sendJSON(res, 404, { error: 'unknown' });
      return;
    }
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    const slug = slugFor(session.login);
    if (!validImportSlug(slug) || !validExportLogin(session.login)) {
      sendJSON(res, 400, { error: 'this account has no import name' });
      return;
    }
    let answer;
    try {
      answer = importStatus(IMPORT_DIR, slug, Date.now(), session.sub || '');
    } catch (error) {
      console.error('[import] the import status could not be read:', error.message);
      sendJSON(res, 503, { error: 'the import status could not be read' });
      return;
    }
    sendJSON(res, 200, { ...answer, providers: importProviders(IMPORT_CLIENTS) });
    return;
  }

  const importRoute = /^\/account\/import\/([a-z0-9-]{1,32})\/(start|callback)$/.exec(url.pathname);
  if (frontDoor && importRoute) {
    if (!IMPORT_ON) {
      sendJSON(res, 404, { error: 'unknown' });
      return;
    }
    const alias = importRoute[1];
    const client = Object.hasOwn(IMPORT_CLIENTS, alias) ? IMPORT_CLIENTS[alias] : null;
    if (!client) {
      redirect(res, '/account?import=provider', 303);
      return;
    }
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    const slug = slugFor(session.login);
    if (!validImportSlug(slug) || !validExportLogin(session.login)) {
      redirect(res, '/account?import=name', 303);
      return;
    }
    if (removalPending(session)) {
      redirect(res, '/account?import=removed', 303);
      return;
    }
    // A session outlives the erasure pass: a deleted tombstone must never
    // start a new import either.
    if (DELETION_DIR && deletionTombstoned(DELETION_DIR, slug)) {
      redirect(res, '/account?import=removed', 303);
      return;
    }
    const callbackUri = `${origin}/account/import/${alias}/callback`;
    if (importRoute[2] === 'start' && req.method === 'GET') {
      if (throttled(res, START_LIMIT, req, 'too many import requests from here')) return;
      const state = crypto.randomBytes(16).toString('base64url');
      const sealedState = sealValue(
        IMPORT_KEY,
        { provider: alias, state, subject: session.sub || '' },
        600,
      );
      const target = importAuthorizeUrl(alias, {
        redirectUri: callbackUri,
        state,
        clientId: client.clientId,
      });
      res.writeHead(303, {
        location: target,
        'set-cookie': importStateCookie(sealedState, 600),
      });
      res.end();
      return;
    }
    if (importRoute[2] === 'callback' && req.method === 'GET') {
      const state = url.searchParams.get('state') || '';
      const code = url.searchParams.get('code') || '';
      const rawState = cookieHeader(req).get(IMPORT_STATE_COOKIE);
      const openedState = rawState ? openValue(IMPORT_KEY, rawState) : null;
      const spentState = importStateCookie('', 0);
      if (
        !code ||
        !openedState ||
        openedState.provider !== alias ||
        !sameSecret(state, openedState.state) ||
        openedState.subject !== (session.sub || '')
      ) {
        redirect(res, '/account?import=state', 303, spentState);
        return;
      }
      const exchanged = await importExchangeCode(alias, {
        clientId: client.clientId,
        clientSecret: client.clientSecret,
        code,
        redirectUri: callbackUri,
      });
      if (exchanged.error) {
        redirect(res, '/account?import=provider', 303, spentState);
        return;
      }
      // Removal may have started during the exchange: check again so a late
      // callback cannot enqueue a request after the cleanup pass ran.
      if (removalPending(session)) {
        redirect(res, '/account?import=removed', 303, spentState);
        return;
      }
      if (
        !audited(
          res,
          {
            actor: session.login,
            subject: session.sub || session.login,
            action: 'import.request',
            outcome: 'requested',
            provider: alias,
          },
          'the import could not be recorded; nothing was queued',
        )
      ) {
        return;
      }
      let queued;
      try {
        queued = queueImport(IMPORT_DIR, IMPORT_KEY, {
          slug,
          login: session.login,
          subject: session.sub || '',
          provider: alias,
          tokens: exchanged,
          capabilityKey: IMPORT_CAPABILITY_KEY,
        });
      } catch (error) {
        console.error('[import] the request could not be queued:', error.message);
        redirect(res, '/account?import=failed', 303, spentState);
        return;
      }
      if (queued.error) {
        redirect(res, `/account?import=${encodeURIComponent(queued.error)}`, 303, spentState);
        return;
      }
      redirect(res, '/account?import=started', 303, spentState);
      return;
    }
    sendJSON(res, 405, { error: 'method not allowed' });
    return;
  }

  // ── the member's own data export ───────────────────────────────────────────
  // The seeder builds the archive; this process queues and streams it.
  if (frontDoor && url.pathname === '/account/export' && req.method === 'POST') {
    if (!EXPORT_ON) {
      sendJSON(res, 404, { error: 'unknown' });
      return;
    }
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the account page' });
      return;
    }
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    const slug = slugFor(session.login);
    if (!validExportSlug(slug) || !validExportLogin(session.login)) {
      sendJSON(res, 400, { error: 'this account has no export name' });
      return;
    }
    // Recorded before queueing: without the record the export is not queued.
    if (
      !audited(
        res,
        {
          actor: session.login,
          subject: session.sub || session.login,
          action: 'export.request',
          outcome: 'requested',
        },
        'the export could not be recorded; nothing was queued',
      )
    ) {
      return;
    }
    let answer;
    try {
      answer = queueExport(EXPORT_DIR, slug, session.login, session.sub || '');
    } catch (error) {
      console.error('[export] the request could not be queued:', error.message);
      sendJSON(res, 503, { error: 'the export could not be queued' });
      return;
    }
    if (answer.status === 'ready') {
      answer.token = exportDownloadToken(
        slug,
        session.sub || '',
        answer.requestId,
        answer.readyAt,
      );
    }
    sendJSON(res, answer.status === 'ready' ? 200 : 202, answer);
    return;
  }

  if (frontDoor && url.pathname === '/account/export' && req.method === 'GET') {
    if (!EXPORT_ON) {
      sendJSON(res, 404, { error: 'unknown' });
      return;
    }
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    const slug = slugFor(session.login);
    if (!validExportSlug(slug) || !validExportLogin(session.login)) {
      sendJSON(res, 400, { error: 'this account has no export name' });
      return;
    }
    let answer;
    try {
      answer = exportStatus(EXPORT_DIR, slug, Date.now(), session.sub || '');
    } catch (error) {
      console.error('[export] the export status could not be read:', error.message);
      sendJSON(res, 503, { error: 'the export status could not be read' });
      return;
    }
    if (answer.status === 'ready') {
      answer.token = exportDownloadToken(
        slug,
        session.sub || '',
        answer.requestId,
        answer.readyAt,
      );
    }
    sendJSON(res, 200, answer);
    return;
  }

  if (frontDoor && url.pathname === '/account/export/download' && req.method === 'GET') {
    if (!EXPORT_ON) {
      sendJSON(res, 404, { error: 'unknown' });
      return;
    }
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    const slug = slugFor(session.login);
    if (!validExportSlug(slug) || !validExportLogin(session.login)) {
      sendJSON(res, 400, { error: 'this account has no export name' });
      return;
    }
    const subject = session.sub || '';
    let state;
    let archive;
    let token;
    try {
      state = exportStatus(EXPORT_DIR, slug, Date.now(), subject);
      if (state.status === 'ready') {
        token = exportDownloadToken(slug, subject, state.requestId, state.readyAt);
      }
    } catch (error) {
      console.error('[export] the download state could not be read:', error.message);
      sendJSON(res, 503, { error: 'the export status could not be read' });
      return;
    }
    if (state.status !== 'ready') {
      sendJSON(res, 404, { error: 'no export is ready' });
      return;
    }
    const offered = url.searchParams.get('token') || '';
    if (!sameSecret(offered, token)) {
      sendJSON(res, 403, { error: 'this download link is not valid' });
      return;
    }
    try {
      archive = claimExport(EXPORT_DIR, slug, subject);
    } catch (error) {
      console.error('[export] the archive could not be claimed:', error.message);
      sendJSON(res, 503, { error: 'the export could not be read' });
      return;
    }
    if (!archive) {
      sendJSON(res, 404, { error: 'no export is ready' });
      return;
    }
    const cleanup = () => {
      try {
        fs.rmSync(archive, { force: true });
      } catch (error) {
        console.error('[export] the archive could not be removed:', error.message);
      }
    };
    let size;
    try {
      size = fs.statSync(archive).size;
    } catch (error) {
      console.error('[export] the archive could not be read:', error.message);
      cleanup();
      sendJSON(res, 404, { error: 'no export is ready' });
      return;
    }
    res.writeHead(200, {
      'content-type': 'application/zip',
      'content-length': size,
      'content-disposition': `attachment; filename="${slug}.zip"`,
      'cache-control': 'no-store',
    });
    const stream = fs.createReadStream(archive);
    stream.on('error', (error) => {
      console.error('[export] the archive could not be read:', error.message);
      cleanup();
      if (!res.headersSent) sendJSON(res, 502, { error: 'the export could not be read' });
      else res.destroy();
    });
    res.on('finish', () => {
      cleanup();
      console.log(`[export] archive for ${slug} downloaded and removed`);
    });
    res.on('close', cleanup);
    stream.pipe(res);
    return;
  }

  // ── a member's own storage ─────────────────────────────────────────────────
  // The storage page lists buckets and mints credentials; the storage service
  // holds the one credential that administers the object store, so this process
  // only carries the session's name to it and never sees a key it issued.
  if (frontDoor && url.pathname.startsWith('/account/storage')) {
    if (req.method !== 'GET' && !trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'this change must come from the storage page' });
      return;
    }
    const { session } = sessionFor(req);
    if (!session) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    // The namespace is the account's own Keycloak user id, read from the session
    // rather than the request: a browser may name a bucket, never another
    // member's space.
    const slug = slugFor(session.login);
    const namespace = String(session.sub || '').toLowerCase();
    if (!slug || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(namespace)) {
      sendJSON(res, 400, { error: 'this account has no namespace' });
      return;
    }
    if (req.method !== 'GET' && removalPending(session)) {
      sendJSON(res, 403, { error: 'this account is scheduled for removal' });
      return;
    }
    if (!STORAGE_URL || !STORAGE_TOKEN) {
      sendJSON(res, 503, { error: 'storage is not configured' });
      return;
    }
    const write = req.method !== 'GET';
    if (write) storageWrites.set(slug, (storageWrites.get(slug) || 0) + 1);
    try {
      const rest = url.pathname.slice('/account/storage'.length);
      let payload;
      if (req.method !== 'GET' && req.method !== 'DELETE') {
        const read = await readBody(req, STORAGE_MAX_BODY);
        if (!read.ok) {
          sendJSON(res, read.status, { error: 'the request was not read' });
          return;
        }
        payload = read.body.toString('utf8');
      }
      const answer = await fetch(`${STORAGE_URL}/accounts/${encodeURIComponent(namespace)}${rest}`, {
        method: req.method,
        headers: {
          authorization: `Bearer ${STORAGE_TOKEN}`,
          ...(payload === undefined ? {} : { 'content-type': 'application/json' }),
        },
        body: payload,
      }).catch(() => null);
      if (!answer) {
        sendJSON(res, 502, { error: 'storage is unreachable' });
        return;
      }
      const body = answer.status === 204 ? null : await answer.json().catch(() => null);
      sendJSON(res, answer.status, body, { 'cache-control': 'no-store' });
    } finally {
      if (write) {
        const left = (storageWrites.get(slug) || 1) - 1;
        if (left > 0) storageWrites.set(slug, left);
        else storageWrites.delete(slug);
      }
    }
    return;
  }

  // Signing out ends this session here and the provider's by id, so the browser
  // never visits the provider: no window, no navigation, nothing to watch.
  if (frontDoor && url.pathname === '/logout' && req.method === 'POST') {
    // A form POST from a tenant page is same-site, so the cookie goes with it and
    // SameSite does not help: the Origin is the only thing that says this came
    // from the platform's own page.
    if (!trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'signing out must come from this site' });
      return;
    }
    const { value, session } = sessionFor(req);

    // Nothing is cleared until the provider has ended it: a failure has to leave
    // the page a session to hand to the full-page logout.
    let ended = true;
    if (session) {
      if (session.sid && SESSIONS_URL && SESSIONS_TOKEN) {
        const answer = await fetch(`${SESSIONS_URL}/sessions/${encodeURIComponent(session.sid)}`, {
          method: 'DELETE',
          headers: { authorization: `Bearer ${SESSIONS_TOKEN}` },
        }).catch(() => null);
        ended = Boolean(answer && (answer.ok || answer.status === 404));
      } else {
        ended = false; // no id to end it by: the browser has to visit the provider
      }
    }

    if (!ended) {
      // The provider session is still open, so the browser has to visit it. That
      // page ends the provider's session, so ours must not outlive it: the record
      // goes and the cookie is cleared before the client leaves, or the next load
      // reports a session that is already gone.
      const fallback = logoutUrl(origin, session);
      if (value) sessions.delete(value);
      res.writeHead(502, {
        'cache-control': 'no-store',
        'content-type': 'application/json',
        'set-cookie': clearCookie(host),
      });
      res.end(JSON.stringify({ error: 'the provider session is still open', logout_url: fallback }));
      return;
    }
    if (value) sessions.delete(value);
    res.writeHead(204, { 'set-cookie': clearCookie(host), 'cache-control': 'no-store' });
    res.end();
    return;
  }

  // Signing out at the portal ends the provider session for every app: the
  // provider ends it here, then drops the CMS by back-channel and the two proxies
  // through the front-channel page. Forgejo has no back-channel endpoint yet.
  if (frontDoor && url.pathname === '/logout') {
    // A GET is a navigation any page can trigger with an image tag, so signing
    // out is a request: anything but POST ends nothing and clears no cookie.
    res.writeHead(405, { allow: 'POST', 'cache-control': 'no-store' });
    res.end();
    return;
  }

  // The provider can only register one front-channel URL per client, and two
  // proxies share one client — so the provider iframes this page, and it iframes
  // each proxy's own sign-out. Each ends its session on a GET.
  if (url.pathname === '/sso/signout') {
    res.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' });
    res.end(`<!doctype html><html><head><title>Signing out</title></head><body>
${[`https://garage.${DEFAULT_DOMAIN}`, `https://traefik.${DEFAULT_DOMAIN}`]
  .map((host) => `<iframe src="${host}/oauth2/sign_out" style="display:none"></iframe>`)
  .join('')}
</body></html>`);
    return;
  }

  // ── the forge API, on the session's behalf ─────────────────────────────────
  // Decap talks to this origin and this server forwards to the forge with its own
  // token, refusing anything outside the site the session may edit.
  if (url.pathname.startsWith('/admin/api/')) {
    const { session } = sessionFor(req);
    if (!session || !sameOwner(session.owner, owner)) {
      sendJSON(res, 401, { error: 'not signed in' });
      return;
    }
    // A write carries the domain-wide cookie, and a tenant page can post a form
    // to this path: only this host's own page is the CMS.
    if (req.method !== 'GET' && req.method !== 'HEAD' && !trustedWriteOrigin(req, host)) {
      sendJSON(res, 403, { error: 'a write must come from this site' });
      return;
    }
    const rest = url.pathname.slice('/admin/api/'.length);
    if (rest === 'user') {
      sendJSON(res, 200, { login: session.login, email: session.email });
      return;
    }
    const scoped = /^repos\/([^/]+)\/([^/]+)(\/|$)/.exec(rest);
    if (!scoped || scoped[1] !== session.owner.name || scoped[2] !== session.owner.repo) {
      sendJSON(res, 403, { error: 'this session may not touch that repository' });
      return;
    }

    // A preview shows its own ref, and writes nothing: an edit here would land
    // on the repository the shared instance serves.
    if (PREVIEW) {
      if (req.method !== 'GET' && req.method !== 'HEAD') {
        sendJSON(res, 403, { error: 'this is a preview instance: the CMS is read-only' });
        return;
      }
      url.searchParams.set('branch', PLATFORM_REF);
    }

    // The allowlist runs before anything is read: an unlisted path is not the
    // CMS's, and it never reaches the forge with this server's token.
    if (!isAdminApiRoute(req.method, rest)) {
      if (adminApiMode === 'log') {
        console.warn(`[cms] unlisted path ${req.method} ${rest}`);
      } else {
        sendJSON(res, 403, { error: 'this path is not part of the CMS' });
        return;
      }
    }

    if (adminBodiesInFlight >= ADMIN_API_MAX_INFLIGHT) {
      res.on('finish', () => req.destroy());
      sendJSON(
        res,
        503,
        { error: 'too many requests at once' },
        { 'retry-after': '1', connection: 'close' },
      );
      return;
    }
    adminBodiesInFlight += 1;
    try {
      const request = await readBody(req, ADMIN_API_MAX_BODY);
      if (!request.ok) {
        refuseBody(res, req, request.status);
        return;
      }
      const upstream = await fetch(`${FORGEJO}/api/v1/${rest}${url.search}`, {
        method: req.method,
        headers: {
          authorization: `token ${TOKEN}`,
          accept: req.headers.accept || 'application/json',
          ...(req.headers['content-type'] ? { 'content-type': req.headers['content-type'] } : {}),
        },
        ...(request.body.length ? { body: request.body } : {}),
      }).catch(() => null);
      if (!upstream) {
        sendJSON(res, 502, { error: 'the forge is unreachable' });
        return;
      }
      const reply = await readUpstream(upstream, ADMIN_API_MAX_RESPONSE);
      if (!reply.ok) {
        sendJSON(res, 502, { error: 'the forge answered too large' });
        return;
      }
      res.writeHead(upstream.status, {
        'content-type': upstream.headers.get('content-type') || 'application/json',
        'cache-control': 'no-store',
      });
      res.end(reply.body);
      return;
    } finally {
      adminBodiesInFlight -= 1;
    }
  }

  // <slug>.talos-cloud.local -> that user's build. The host is the site's identity;
  // the path is the file inside it.
  serveFromSite(res, owner, url.pathname, req);
});

// The time limits are a decision, not a Node default.
server.requestTimeout = 30_000;
server.headersTimeout = 10_000;
server.keepAliveTimeout = 5_000;

// The unit tests import the readers; only the container starts the listener.
if (require.main === module) {
  ensureTesterSchema().catch((error) =>
    console.error('[tester] the schema could not be created:', error.message),
  );
  ensureVoucherSchema().catch((error) =>
    console.error('[vouchers] the schema could not be created:', error.message),
  );
  ensureFeedbackSchemaReady().catch((error) =>
    console.error('[feedback] the schema could not be created:', error.message),
  );
  ensureUsageSchemaReady().catch((error) =>
    console.error('[usage] the schema could not be created:', error.message),
  );
  startUsageIngest();
  const usageTimer = setInterval(() => void flushEdgeUsage(), USAGE_FLUSH_MS);
  if (typeof usageTimer.unref === 'function') usageTimer.unref();
  server.listen(PORT, () => {
    const hosts = [
      ...[...SITES.entries()].map(([s, u]) => `${s}.${DEFAULT_DOMAIN} -> ${u}`),
      ...[...ORGS.entries()].map(([s, o]) => `${s}.${DEFAULT_DOMAIN} -> org ${o}`),
    ];
    console.log(`[sites] listening on ${PORT} for: ${hosts.join(', ') || '<nobody yet>'}`);
  });
}

module.exports = {
  server,
  readBody,
  readUpstream,
  readForm,
  isAdminApiRoute,
  ADMIN_API_ROUTES,
  sameSecret,
  sessionAnswer,
  isAdmin,
};
