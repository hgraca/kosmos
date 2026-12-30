# Sites

One static site per Forgejo user or organisation, served at
`https://<slug>.talos-cloud.local/`.

Two Astro projects feed it, and neither is shared with the other:

| Project     | Repository                     | Serves                                       |
| ----------- | ------------------------------ | -------------------------------------------- |
| `template/` | `<user>/site`, `<org>/website` | `<slug>.talos-cloud.local`                   |
| `platform/` | `talos-cloud/website`          | `talos-cloud.local`, `www.talos-cloud.local` |

There is no separate website application: the platform's own site is a site like
the rest, held in its own repository.

Each user owns a `<user>/site` repository (seeded from `template/`) and edits it
through Decap at `/admin/`, signed in with their own Talos Cloud account.

The seed writes a site **once** and then leaves it alone — the repository is
where the owner edits, so re-seeding would overwrite their content. A change to
`template/` therefore reaches only sites seeded afterwards; an existing site
picks it up on a fresh seed (a reset or a new deployment), and a customised site
is migrated deliberately, never by the one-minute reconciler rewriting it.

## The session store is in memory, and that is a known limit

Sessions live in a `Map` in this process (`server.js`), keyed by the signed cookie
value, and the Deployment runs one replica with `strategy: Recreate`. Two
consequences, recorded rather than discovered:

- **A restart signs every editor out.** The CMS page notices and re-authorises
  silently — the realm grant is still there — so the cost is a round trip, not a
  lost edit.
- **The service cannot be scaled out.** Two replicas would each hold half the
  sessions, and a request landing on the wrong one would answer `401` to a person
  who is signed in. The throttling counts are per process for the same reason.

What ends this: a second replica, or the first shared deployment. Either one needs
the session moved out of the process — a signed cookie holding the grant, or a
store both replicas read — and the throttle's window moved with it. Until then the
limit is stated here so nobody scales the Deployment and wonders why sign-ins
became random.

## The portal sign-in

`Sign In` on the platform site opens the provider in a popup and the header swaps
when it reports back; the server does the code exchange with the secret, so the
browser never holds one. The routes serve the platform's hosts only (`frontDoor`):

| Route                 | Does                                                                                                                                                                                                                                                               |
| --------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `GET /login/start`    | `503` when no provider client is configured; an action flow arms the signed-in subject's required action, then sets a per-flow state cookie and sends the popup to the provider                                                                                    |
| `GET /login/callback` | checks the flow's state cookie, requires the subject to match, verifies the credential is configured and the action cleared, exchanges the code, writes the shared session, then posts the result to the opener and spends that state cookie                       |
| `GET /login/session`  | `{signedIn, user, email, slug, dev, export, admin}` for the header (its site tile uses `slug`, its dev-only tiles use `dev`: true only in `local`, its Backoffice tile uses `admin`: true only for `talos-cloud-admins`), `/account`, `/storage` and `/backoffice` |
| `POST /logout`        | ends the provider and portal sessions in place; a GET is `405`                                                                                                                                                                                                     |

The session is **identity only**: what it may edit is decided per host, by
`mayEdit`, when the CMS signs in, and the session records that host as its
`owner`. `/admin/auth/session` and every `/admin/api/*` path refuse a session
whose `owner` is another site, so a portal sign-in (owner `null`) opens no CMS.
The record expires with the realm's 30-minute idle timeout, and a write that the
domain-wide cookie authorises must come from this site's own page: a real
`Origin`, or `null` with `Sec-Fetch-Site: same-origin`. A browser that sends
`Origin: null` without Fetch Metadata is refused; `referrer-policy: same-origin`
on the portal hosts would avoid that at the cost of a same-origin referrer.

## The storage service

`sites-storage` (`storage.js`, same image, its own Deployment) is the only thing
in the cluster allowed to administer the S3 gateway: it creates a member's
buckets, mints their S3 keys and deletes both. It holds no session — the portal
asks it with a bearer token from the Secret `sites-storage`, carrying the
namespace derived from the session's own Keycloak subject (the user uuid) — and
the portal never holds a key it issued.

The portal serves `/account/storage/…` and forwards the rest of the path to the
service under the session's own namespace, so `/account/storage/buckets` reaches
`GET /accounts/<uuid>/buckets` here.

| Portal route                | Service route                              | Does                                                                |
| --------------------------- | ------------------------------------------ | ------------------------------------------------------------------- |
| `GET …/buckets`             | `GET /accounts/<uuid>/buckets`             | the member's buckets, with usage, quota and credentials             |
| `POST …/buckets`            | `POST /accounts/<uuid>/buckets`            | creates `<uuid>-<label>` and applies the quota policy               |
| `DELETE …/buckets/<label>`  | `DELETE /accounts/<uuid>/buckets/<label>`  | removes an empty bucket and every grant on it; `default` is refused |
| `POST …/credentials`        | `POST /accounts/<uuid>/credentials`        | mints a key on one bucket, with read/write and expiry               |
| `GET …/credentials/<id>`    | `GET /accounts/<uuid>/credentials/<id>`    | the key's secret, for the page's "show secret"                      |
| `DELETE …/credentials/<id>` | `DELETE /accounts/<uuid>/credentials/<id>` | deletes the key, which ends its access everywhere                   |

The service also keeps the platform's own feedback screenshots in a bucket of
its own, `feedback-attachments`, opened by one fixed key, `sites-feedback`; both
are ensured through the same administration token on first use. The portal asks
for them with the same bearer token:

| Service route                    | Does                                                            |
| -------------------------------- | --------------------------------------------------------------- |
| `PUT /feedback/objects/<key>`    | stores one screenshot; keys are UUID image names (`<uuid>.png`) |
| `GET /feedback/objects/<key>`    | streams the screenshot back                                     |
| `DELETE /feedback/objects/<key>` | removes the screenshot                                          |

Object requests travel to the gateway's S3 data path (`STORAGE_S3_URL`) signed
with that key by `s3.js`. The bucket sits outside every member's namespace, so no
member key can open it; the service's NetworkPolicy admits the gateway's data
path for these objects, and the single key granted on `feedback-attachments` is
what confines them to that bucket. The bucket is made with an
`owner-feedback-attachments` ownership record (read only, never handed out); an
existing bucket is used only when its grants are exactly that key and the record —
a foreign or missing grant is refused rather than adopted.

A credential's read and write are chosen when it is minted and cannot change
afterwards: the gateway's grant flags are per key per bucket, so tightening one
means a different key, and the page's answer is to remove the credential and mint
another. An account holds at most 20 buckets and a bucket at most 8 credentials
(`LIMITS` in `storage.js`): the quota is per bucket, and that cap is what bounds a
member's usage.

Anything but a read must come from the platform's own page (`trustedWriteOrigin`),
the same rule `/logout` and `/account/email` follow. The naming and ownership
rules — and why a bucket name is not proof of ownership — live in
`src/apps/s3-gateway/README.md`.

## The CMS sign-in

The CMS is a client of the **realm**, not of the forge, which is what makes
signing out complete: this server holds the ID token, so the identity provider
ends the session silently — no consent page, no confirmation, and no forge
session in between. The secret stays here and the browser only ever holds this
platform's own session cookie:

| Endpoint               | Does                                                                                                                             |
| ---------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `/admin/auth/start`    | sends the browser to the identity provider's authorize endpoint, with a state cookie                                             |
| `/admin/auth/callback` | checks the state, exchanges the code with the secret, refuses a token whose account does not own this host, sets a signed cookie |
| `/admin/auth/session`  | returns the token to the page, or `401`                                                                                          |

The cookie is `talos_cloud_cms`: HMAC-signed, `HttpOnly`, `Secure`, and set on the
parent domain, so one sign-in covers the portal, both platform hostnames and
every `<slug>` site. It names who is signed in and nothing more — what a session
may edit is decided on the server, from the host it was authorised for.

`src/pages/admin/index.astro` calls the session endpoint before Decap initialises
and seeds Decap's own session storage, so the CMS opens already signed in. Decap
then talks to `/admin/api/…` on this origin: the server forwards to the forge
with **its own** token, refusing any path outside the site the session may edit.
The browser never holds a forge credential.

Sessions live in memory, so a restart costs one silent re-authorisation.

### What the CMS wears

The document — the session shim that seeds Decap's session, the pinned
`decap-cms@3.17.3` bundle, and the `CMS_MANUAL_INIT` gate that starts the editor
only once that session settles — is one shared template,
`src/design-system/components/templates/CmsAdmin`. Both the platform site and
every seeded site open `/admin/` through it, so there is no second copy of the
sign-in plumbing to keep in step. It is built by Astro rather than served from
`public/`, because only a build knows the hashed name of a stylesheet.

### The vendored Decap bundle

Decap CMS is served from the site's own assets, never a CDN. The pinned
`decap-cms@3.17.3` bundle sits beside the admin config —
`public/admin/decap-cms.js` and `public/admin/decap-cms.js.LICENSE.txt` in both
`src/apps/sites/platform/public/admin/` and
`src/apps/sites/template/public/admin/` — and `CmsAdmin.astro` loads it from
`/admin/decap-cms.js` (same origin).

- Version: `decap-cms@3.17.3`, MIT.
- SHA-256 of `decap-cms.js`:
  `b96249532ab219c5a78b57ed4ac05eb92e6446819ac217ced6f81318a0d98e70`.
- Provenance: `https://unpkg.com/decap-cms@3.17.3/dist/decap-cms.js` and
  `.../decap-cms.js.LICENSE.txt`, fetched 2026-12-18;
  `tests/Integration/src/apps/sites/external-origins-test.sh` checks the digest.
- Existing tenant repositories are updated by
  `src/scripts/publish-tenant-sites.sh` (runbook in `src/apps/seeder/README.md`).

What a site supplies itself is its preview: the seeded template hands Decap its
own stylesheet as the preview style and registers a template for the `pages`
collection that renders an entry the way the site does — title, tagline, body —
so the preview pane reads like the page the visitor gets. That template is markup
kept in step with `src/pages/index.astro` by hand: a page component cannot be
bundled into Decap's frame, so a change to the article's shape is a change in two
places. The palette comes with the stylesheet: the preview frame names no variant,
so it wears the design system's default one and follows the operating system's
mode.

Decap's own chrome — sidebar, fields, toolbar — keeps its own look. The library
offers a logo and a preview style, and nothing that restyles the editor itself,
so an "admin colours" change would mean overriding internals rather than using
the API.

## Signing out

One sign-out ends every session the platform can reach, without the person
visiting each app:

| Step                      | What ends it                                                                                                                                 |
| ------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| CMS                       | `/admin/auth/logout` clears the cookie and drops the token                                                                                   |
| Provider session          | the same redirect carries the ID token, so Keycloak ends it silently and returns to the site                                                 |
| Garage console, dashboard | Keycloak iframes the single front-channel URL registered for the admin proxies — `/sso/signout` here — which iframes each `/oauth2/sign_out` |
| CMS again                 | Keycloak also POSTs a logout token to `/admin/auth/backchannel`, so the session dies even with no browser involved                           |

**Forgejo is not included, and cannot be.** Its logout is a CSRF-protected POST
and it has no front- or back-channel endpoint, so only a person can end that
session; it expires with `SESSION_LIFE_TIME` otherwise.

## Signing up

The platform's header carries **Sign Up**, and it leads to `/signup` — a page of
the platform site with a form. It asks for a name, the password, the address the
platform gives that name — which is what the person signs in with — the person's
own address, where a password reset reaches them, and acceptance of the Terms of
Service, shown in a modal opened from a link in the checkbox label.

**This app administers nothing.** It holds no realm credential and never calls
the realm's admin API: a compromised build or a tenant's code running in this
pod cannot create or change an account. The account is made by
[the seeder](../seeder/README.md), which already holds the realm credential it
needs. The external providers' own client secrets live here in `sites-social`,
because the portal runs the sign-up exchange (see below).

| Step                                     | What happens                                                                         |
| ---------------------------------------- | ------------------------------------------------------------------------------------ |
| `GET /signup`                            | the platform site's own page (`platform/src/pages/signup.astro`)                     |
| `GET /signup/account-suggestions?name=…` | the first address that name may take                                                 |
| `POST /signup`                           | validates the form, **reserves** the address, answers `303`                          |
| `GET /signup/requests/<address>`         | `creating`, `created` or `failed`                                                    |
| `GET /signup/done`                       | the waiting page, which polls the request and reports the outcome, and why it failed |

### Signing up with an external provider

The page also offers **Sign up with …** for whichever providers this instance
configured. `social.js` is the one catalogue: the twelve Keycloak social
providers plus Apple and a generic OpenID Connect provider. `set-secrets.sh`
renders it from `.env` into the `sites-social` secret — a provider exists only
when its client id and secret are set; local ignores them and points every
provider at the stub IdP (see [the keycloak README](../keycloak/README.md)).

Instagram, Stack Overflow and OpenShift share no email address through their
APIs, so they are configured for sign-in but are not offered as sign-up buttons
— the local stub returns a verified address for every alias, so all of them
work in `local`.

The portal runs the external code exchange itself; the seeder still creates the
account and links the provider identity:

| Step                                     | What happens                                                                                      |
| ---------------------------------------- | ------------------------------------------------------------------------------------------------- |
| `GET /signup/providers`                  | the providers the page may show                                                                   |
| `GET /signup/oidc/<alias>/start`         | seals the state in a cookie, sends the browser to the provider                                    |
| `GET/POST /signup/oidc/<alias>/callback` | checks the state, exchanges the code, requires a verified address, seals the identity in a cookie |
| `GET /signup/identity`                   | what the provider verified, for the form's prefill                                                |
| `POST /signup`                           | pins the recovery address to the verified one and carries the identity in the queued request      |

The state and the verified identity are HMAC-sealed with `signup-key`. The
state cookie is `SameSite=None` for a provider that calls back with a
cross-site POST (`response_mode=form_post`), so the callback can read it. The
identity cookie is cleared when the request is queued; the recovery field is
read-only on the page and the server ignores any value typed into it. A
provider that shares no address, or does not verify it, is refused with an
error code on the page.

## Tester sign-up

The landing page carries **Sign up as a tester to use Talos Cloud for free while
testing**: a form asking only for an email address. The copy and its messages
live in the platform site's content file, so the CMS edits them like every other
word on the page (`public/admin/config.yml` exposes the `tester` block).

| Route                              | Does                                                                                                                                                                                                                                                                                                                   |
| ---------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `GET /tester-signups/availability` | `{available: true}` where the sign-up can run; `404` on a preview, where the page hides the section                                                                                                                                                                                                                    |
| `POST /tester-signups`             | validates and normalises the address, stores it in `tester_signups` (`email` primary key, `created_at` timestamptz default now()) in the **`talos-cloud-core`** database, sends the Talos Cloud-styled confirmation mail, and answers `303` to `/?tester=joined#tester` (or `?tester=invalid` / `?tester=unavailable`) |

The sign-up is off on a preview instance (`PLATFORM_REF !== HEAD`), like account
sign-up: a branch cannot write the shared tester list. It is also off where no
mail host is configured, since the promised confirmation could not be sent. The
page asks the availability route and hides the section when it answers `404`.

The row is inserted once (`ON CONFLICT (email) DO NOTHING`): a repeat answers as
joined and sends no second mail. A request claims the row (`claimed_at`) before
sending, so concurrent submissions send one mail; a pending row stays claimable
after a crash (the claim lease is five minutes). When the SMTP send fails the new
row is removed so a retry can try again. The mail goes over the plain TCP
transport `smtp4dev:1025` in local, or through Inbuxa's authenticated TLS
submission (`mail.<domain>:465`) in staging and prod — `sites-mail` carries the
transport and `mail.js` speaks both. The seeder owns `sites-mail` in every
environment: it writes the transport and the no-reply app password where Inbuxa
runs, keeps the static smtp4dev values locally, and rolls this Deployment and
`sites-importer` when the transport changes.

`scripts/set-secrets.sh` rotates the role through
`src/apps/postgresql/scripts/set-role-password.sh` before writing the new
`sites-core-db` Secret and restarting the Deployment, so the role and the pod
stay in step. The local overlay's Secret is rendered by
`src/scripts/local-secrets.sh`, which writes it straight from `.env`: when the
password changes there, rotate the role with the same helper. In every sites
overlay a `PostSync` Job (`secrets-roll-job.yaml`) hashes `sites-core-db` into a
pod-template annotation, so a rotated credential rolls the Deployment on sync.

The database is provisioned by the postgresql app (`TALOS_CLOUD_CORE_POSTGRESQL_*`,
database `talos-cloud-core`, role `talos_cloud_core`); the portal reads the credentials from
the `sites-core-db` secret. Its NetworkPolicy admits PostgreSQL 5432, and the
smtp4dev app's policy carries the sites→smtp4dev 1025 edge so it exists only
where smtp4dev runs.

## Voucher backoffice

Members of the `talos-cloud-admins` group reach `/backoffice`, a compact left-rail
area for platform administration. The session keeps the ID token's `groups`
claim, so `/login/session` answers `admin: true` for an administrator and the
apps menu reveals the Backoffice tile only then; the routes refuse anyone else.

The first page manages voucher codes: UUIDv7 identifiers kept in the `vouchers`
table of the **`talos-cloud-core`** database (`id uuid PRIMARY KEY`,
`created_at timestamptz NOT NULL DEFAULT now()`, `used_at timestamptz`,
`used_by uuid`).

| Route                       | Does                                                                                                                                                                                                                                                                                                                                                                |
| --------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `GET /backoffice/vouchers`  | lists codes newest first, filtered by `id`, `userId` and `state` (`all`, `used`, `unused`), paged by `page` and `pageSize` (default 30, max 100); answers `400` with a sentence on an invalid filter, `401`/`403` without the admin group, `405` on another method, `429` when throttled, `502` on a database failure and `503` when the database is not configured |
| `POST /backoffice/vouchers` | mints `count` UUIDv7 codes (1–1000) in one statement and answers `201` with them; answers `400` on an invalid count, `401`/`403` without the admin group or off-origin, `405` on another method, `429` when throttled, `502` on a database failure and `503` when the database is not configured                                                                    |

Codes are minted and queried only; nothing spends a voucher yet.

## Compliance profile backoffice

The same `/backoffice` left rail carries **Compliance** (`/backoffice/compliance`). The
`compliance_profile` table in **`talos-cloud-core`** keeps one singleton row
(`id smallint PRIMARY KEY DEFAULT 1 CHECK (id = 1)`) with the eleven operator inputs
(`controller_identity`, `supervisory_authority`, `eu_representative`, `jurisdiction_languages`,
`imprint_fields`, `dpo_decision`, `retention_periods`, `privacy_contact`, `legal_reviewer`,
`lawful_basis_dpia_signoff`, `hosting_launch_scope`), `updated_at` and `updated_by`. The first
schema ensure seeds the row with the Dutch example values; saving updates it in place and records
the administrator's login.

| Route                                 | Does                                                                                                                                                                                                                                                                                                                             |
| ------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `GET /backoffice/compliance/profile`  | returns the singleton profile (`profile`) with its audit fields; answers `401`/`403` without the admin group, `405` on another method, `502` on a database failure and `503` when the database is not configured                                                                                                                 |
| `POST /backoffice/compliance/profile` | validates all eleven fields as text of at most 2000 characters, trims them, and upserts the row; answers `200` with the saved profile, `400` on an invalid field (naming it), `401`/`403` without the admin group or off-origin, `405` on another method, `413` on an oversized body, `429` when throttled, `502`/`503` as above |

Each field carries an (i) info callout in the page (`InfoCallout` molecule beside the `TextField`
label) that explains what the input is for.

## Feedback board

Signed-in members reach `/feedback` (the **Feedback** tile in the apps menu) to send a
**suggestion** or a **bug report** and read the whole board. Reports live in the `feedback`
table of **`talos-cloud-core`** (`id uuid PRIMARY KEY`, `type` `suggestion`/`bug`, `author_sub`
— the author's `session.sub` —, `author_login`, `title`, `description`, `status`
`new`/`approved`/`rejected`/`done`, `severity` `blocker`/`major`/`minor` for a bug only,
`created_at`, `updated_at`); comments in `feedback_comments` (`feedback_id`, `author_sub`,
`author_login`, `author_admin`, `body`, `created_at`); screenshot metadata in
`feedback_attachments` (`feedback_id`, `object_key`, `filename`, `content_type`, `size`).
`feedback_erasures` records a subject whose account was removed: report and comment inserts
carry a `WHERE NOT EXISTS` check against it, so a write that races the seeder cannot land
after the purge marks the subject (the seeder writes the marker before it deletes).

| Route                                                 | Does                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| ----------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `GET /feedback/reports`                               | lists reports newest first, 30 per page, filtered by `type` (`suggestion`, `bug`, or empty for all) and paged by `page`; `400` with a sentence on a bad filter or page, `401` without a session, `405` on another method, `502` on a database failure and `503` when the database is not configured                                                                                                                                                                                                                                                            |
| `POST /feedback/reports`                              | takes a multipart form — `type`, `title` (≤120), `description` (≤4000), `severity` for a bug, up to three `screenshot` files (≤5 MB each, PNG/JPEG/WebP by their bytes) — stores the screenshots in the `feedback-attachments` Garage bucket through `sites-storage`, writes the rows and mails the platform admin (`[SUGGESTION]` / `[BUG]` subject prefix); answers `201` with the report, `400` naming the field, `401`, `403` off-origin, `405`, `413` on an oversized body, `429` when throttled, `502`/`503` on a store failure or missing configuration |
| `GET /feedback/reports/:id`                           | one report with its thread and attachment names, plus `mine` and `admin` for the page; `401`, `404` when unknown, `405` on another method                                                                                                                                                                                                                                                                                                                                                                                                                      |
| `POST /feedback/reports/:id/comments`                 | adds a comment (`body` ≤2000) to the thread; only the report's author or a talos-cloud-admin may post (`403` otherwise); an admin reply mails the author, an author comment mails the admin; answers `201` with the comment, `400` on an invalid body, `401`, `403`, `404`, `405`, `429`                                                                                                                                                                                                                                                                       |
| `POST /feedback/reports/:id/status`                   | talos-cloud-admins only (`403` otherwise); sets `status` to `new`, `approved`, `rejected` or `done` and mails the author when it changed; answers `200` with the report, `400`, `401`, `403`, `404`, `405`, `429`                                                                                                                                                                                                                                                                                                                                              |
| `GET /feedback/reports/:id/attachments/:attachmentId` | streams one screenshot to a signed-in member from the storage service; `401`, `404` when unknown, `405`, `503` without the attachment store                                                                                                                                                                                                                                                                                                                                                                                                                    |

Both mails are Talos Cloud-styled, carry the report (title, author, type, status, severity,
description, the new comment, screenshot names) and a button to
`https://<platform host>/feedback?feedback=<id>`, which opens that report's modal. The
author mail goes to the stored author login — the Talos Cloud-issued address — and carries no
subject prefix (`Your suggestion has a new reply - Talos Cloud`, `… is now <status> - Talos Cloud`);
the admin mail goes to the platform administrator login with a `[SUGGESTION]` or `[BUG]`
prefix. Sending is best effort and skipped when no SMTP host is configured. A failed save
removes the screenshots it uploaded, and a report and its attachment rows commit in one
statement; an object left behind by a crash before that commit has no record and no sweep,
and is bounded by the bucket's quota. A preview writes nothing (`CORE_DB_ON`).

## Usage report

The same rail carries **Usage** (`/backoffice/usage`): page views and distinct visitors over time,
across the portal and the apps behind ingress. Views come from two collection points and land in
the **`talos-cloud-core`** database:

- **Sites pages** — `server.js` records an HTML `GET` `200` response as a page view, attributed to
  the session's login when the visitor is signed in. Views enter a bounded in-memory buffer
  (default 1000 events, flushed every 5 seconds, `USAGE_MAX_PENDING` / `USAGE_VIEW_FLUSH_MS`), so a
  traffic burst cannot pile unbounded writes onto the small pool; a full buffer drops new views.
  Operator surfaces (`/admin`, `/backoffice`) are not recorded, and encoded spellings are decoded
  before that check.
- **Other apps** — Traefik exports its access logs over OpenTelemetry (`experimental.otlpLogs`,
  `accessLog.otlp.http`) to the portal's cluster-internal `sites-usage-ingest` Service on port
  8092 (`POST /v1/logs`), while `dualOutput: true` keeps the stdio JSON log CrowdSec parses. The
  portal decodes the OTLP protobuf (`decodeOtlpLogs`) and counts the JSON bodies that are HTML
  navigations by non-bot clients. It receives `PLATFORM_HOSTS`, `USERS` and `ORGS` so it skips
  every host the sites server serves — portal and member sites are counted once, by `server.js`;
  only the remaining apps (Nextcloud, Forgejo, Keycloak, …) come from the edge log. The ingest
  Service has no ingress route and the NetworkPolicy admits only the Traefik pod. Edge rollups
  flush every 30 seconds; the portal has no host-log mount and runs no privileged sidecar. When a
  visitor set reaches its 5000-key cap the ingest flushes the window mid-batch rather than
  dropping a hash; only a failing store leaves the set full, and the response then reports
  rejected records while the failure is logged.

No IP is stored: a signed-out visitor is hashed with a key derived from the dedicated
`sites-usage` secret (`USAGE_HASH_SECRET`) and the UTC day, and signed-in visitors are hashed from
their login the same way, so a hash only tells visitors apart within a day. The collector holds
only that secret, never the CMS signing key. A missing secret means no visitor hash is recorded
(views still count).

Requesting account deletion marks the login as erasing, drains the view buffer, then erases the
member's raw views, per-member rollup rows and daily visitor hashes in one transaction
(`forgetMember`); the removal request is written only after that erase commits, so a failed erase
answers `502` with no deletion scheduled and the client can retry. Views after the request (or
while it runs) are recorded anonymously.

Each view writes the visitor hash for its host and again under the day-level host `*`; the report's
unfiltered "visitors" reads the `*` set (distinct across hosts within a source), while a host filter
reads that host's set. The portal and an edge app count the same person separately, since only the
portal knows the member login.

| Table                | Holds                                                                                    |
| -------------------- | ---------------------------------------------------------------------------------------- |
| `page_views`         | raw sites views (`day`, `host`, `path`, `status`, `member_login`, `visitor_hash`)        |
| `usage_daily`        | rollup by `(day, source, host, path, member_login)` → `views` (`source`: `sites`/`edge`) |
| `usage_visitors`     | daily distinct visitor hashes by `(day, source, host)`                                   |
| `usage_visitor_days` | finalised visitor counts by `(day, source, host)`, kept for the report                   |

An hourly finalise step (in the portal's edge flush timer) counts finished days into
`usage_visitor_days` and prunes `page_views` and `usage_visitors` older than 30 days (`day <
today - 30`); the rollups stay.

| Route                          | Does                                                                                                                                                                                                                                                                                                                                           |
| ------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `GET /backoffice/usage/report` | admin-only report for `days` (1–365, default 30) and an optional `host`: a dense daily series of `views` and `visitors`, hosts, top 20 paths and top 20 members; answers `400` on a bad range or host, `401`/`403` without the admin group, `405` on another method, `502` on a database failure and `503` when the database is not configured |

The page composes the design system (`Select`, `BarChart`) and draws the daily bars through
`@design-system/js/bar-chart.mjs`.

## Cloud import

The account page carries **Bring your data from Google or Microsoft**: a member connects
a Google or Microsoft account with read-only consent and the platform copies what they
own — files, mail, calendar and contacts — into their Talos Cloud account. Nothing in the
connected account is changed or deleted.

| Route                                     | Does                                                                                                                                                                                                                        |
| ----------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `GET /account/import`                     | the current import status, progress and report, plus the providers this instance offers (`{status, provider, phase, progress, report, providers}`); `401` without a session, `404` when the import is off                   |
| `GET /account/import/<provider>/start`    | stores the consent state in a signed, expiring cookie and redirects to the provider's authorize endpoint, read-only scopes only                                                                                             |
| `GET /account/import/<provider>/callback` | checks the state against the session subject, exchanges the code with the provider client secret, writes one sealed request onto `/data/import/requests/<slug>.<requestId>.json` and redirects to `/account?import=started` |

The provider clients are the **same registrations** the social sign-up uses
(`SOCIAL_GOOGLE_CLIENT_ID` / `SOCIAL_GOOGLE_CLIENT_SECRET`, `SOCIAL_MICROSOFT_CLIENT_ID` /
`SOCIAL_MICROSOFT_CLIENT_SECRET`), rendered into the `sites-import` secret along with the
key that seals the token, the capability key that binds a request's storage key to that
member and job, and the IMAP destination: `IMPORT_IMAP_HOST` defaulting to `smtp4dev`
where it runs (empty elsewhere), `IMPORT_IMAP_PORT` defaulting to `1143`,
`IMPORT_IMAP_SECURE`/`IMPORT_IMAP_USER`/`IMPORT_IMAP_PASSWORD` for a real server, and
`IMPORT_IMAP_SHARED` — true only where the dev inbox runs. A real deployment must
authenticate each member's own mailbox: a shared login (`IMPORT_IMAP_USER`, or
`IMPORT_IMAP_SHARED` on a real host) is refused outside the dev inbox, while a real
server without it uses the member's own address as the mailbox login. A real server defaults to TLS (implicit, `IMPORT_IMAP_PORT` 993);
plaintext is accepted only when both the `smtp4dev` hostname and the dev-inbox flag are
set. A provider appears on the page only while its client id and secret are set. The
import is off on a branch preview (`PLATFORM_REF`) or without its sealing or capability
keys, like the export.

**The importer service** (`import-worker.js`, Deployment `sites-importer`, same image
family, port 8093, its own image with LibreOffice headless) drains `/data/import/requests`
and runs one job at a time. It mounts only the shared volume's `import/` subtree
(`subPath: import`) — never the other queues or tenant repositories on `/data`. Office
conversion runs in a separate unprivileged Deployment (`sites-importer-converter`,
`import-converter.js`) over the shared import scratch: it holds no ServiceAccount token
and its NetworkPolicy allows no egress at all, so an exploit in the converter processing
a member-supplied document finds neither credentials nor a way out. The importer pod does
not automount a ServiceAccount token either; a projected token is mounted into its
container alone:

- **Files** — the source tree is mirrored under `Google Drive/` or `OneDrive/` in the
  member's drive (the `<uuid>-default` bucket). The importer holds no Secret: it asks
  the storage service — with a bearer narrower than the portal's, allowed only to read
  usage, mint its own temporary key and delete one it minted — for a short-lived
  **write-only** key on that bucket (`POST /accounts/<slug>/import-credential`) and
  deletes it when the job ends. The mint, delete and the minimal usage read (the default
  bucket's bytes and quota only) carry the request's capability, an HMAC only the portal
  and the storage service hold, binding them to that member's slug, that job and an
  expiry; a temporary key is named `import-<requestId>-<random>`, so only that job's
  capability can delete it, and the capability is revoked by the job at completion (the
  storage service persists revocations on its state volume — whose ownership is fixed by
  an init container — so a restart does not reopen it, and reports a failed persist so the
  worker retries) and erased with the sealed token; a job whose temporary-key cleanup or
  revocation is pending keeps the capability value for the retry. Member-created credential names may not start with `import-`. The importer's
  NetworkPolicy names every destination it may reach (DNS, storage, Nextcloud, the gateway,
  the dev inbox, a real IMAP server on 143/993, the provider APIs on public 443 and the
  API server) instead of leaving egress open. Two files with the same
  sibling name (which Drive allows, and which a Google Doc's `.odt` export can also
  collide with) get a stable, deterministic source-id suffix instead of one overwriting
  the other, and duplicate sibling folder names carry the same suffix (assigned in
  source-id order) so their files never merge; destinations are planned before the
  unchanged check, and conversions that map two files onto one name get distinct
  destinations without deleting a path another item is landing on. Before an
  unconditional PUT to a path the map does not own, the worker asks the storage service
  whether the object already exists (a capability-bound probe that mints and deletes an
  ephemeral read key, since the import key is write-only; only a 404 counts as absent and
  any other failure skips the file) and writes a suffixed name instead — existing member
  data is never overwritten. The probe also returns the object's ETag: a changed source
  replaces only the exact object this map recorded, so a member's edit is never
  overwritten. The probe and the PUT are separate calls — the store ignores S3 conditional
  writes — so a member creating the path in that instant is the one race left; a
  conditional-create write would need object-store support. Editable office
  formats — Google documents/sheets/slides and
  OOXML/legacy Office files — are converted to OpenDocument (`.odt`/`.ods`/`.odp`) with
  headless LibreOffice; a file that cannot be converted is **skipped and listed** in the
  report, never stored under a wrong name. Open formats (PDF, images, text, …) are copied
  byte-for-byte. One file is buffered in memory to convert and upload it, so a file larger
  than `IMPORT_MAX_FILE_BYTES` (100 MiB) is skipped and listed in the report — the cap is
  enforced while the download streams (a native Google export whose size is unknown up
  front included) and again on the converted output before it is read. A renamed or moved
  file also deletes its old object after the new one lands; the landed path is recorded
  either way, and a failed old-object delete is tracked separately so the next run retries
  the delete without uploading the file again.
- **Mail** — Gmail labels and Outlook folders are mirrored as IMAP folders under `Google/`
  and `Outlook/` through the protocol (`CREATE` folder + `APPEND` raw RFC 822 message) to
  the endpoint and credentials in `sites-import` — `smtp4dev:1143` locally (no TLS, any
  login), a real IMAP server elsewhere with `IMPORT_IMAP_HOST`/`IMPORT_IMAP_PORT`/
  `IMPORT_IMAP_SECURE` and user/password. On a real server the member's own Talos Cloud
  address is the mailbox login unless `IMPORT_IMAP_USER` is set, so each member's mail
  lands in their own mailbox; locally smtp4dev is one shared, in-memory mailbox with a
  500-message cap — accepted dev limits, not the importer's design. Spam and Trash (and
  the junk/deleted folders) are skipped; a Gmail message with several labels appears in
  each label's folder (the map keys mail by folder and message id); messages are copied
  verbatim, a cursor-paged `APPEND` at a time (each page and each message capped by bytes
  — an oversized or failed message is reported and skipped, never buffered — and
  Google's size is checked from metadata before its raw form is fetched), the access
  token refreshed before every page, with the source date carried into IMAP `APPEND`.
- **Calendar and contacts** — merged into the member's default Nextcloud calendar and
  address book. The importer sweeps any leftover `talos-import-*` app password for the
  member (one import per member at a time), mints one named for the attempt
  (`talos-import-<requestId>-<attempt>`) — sweeping only token names shaped like an
  attempt (`talos-import-<24 hex>-<8 hex>`), never a member's own token — through
  `occ user:auth-tokens:add`
  (its ServiceAccount resolves only the Nextcloud Deployment and may exec into it — the
  only cluster privileges it holds; the `kubectl` call is asynchronous and bounded so the
  worker heartbeats while it waits), writes ICS events
  and vCard contacts through CalDAV and CardDAV named by each record's UID plus a digest
  of it (so a lossy name sanitization cannot merge two records, and a reordered listing
  never overwrites another one), and revokes that job name when the job
  ends — never a credential the member created. Every long phase heartbeats the status
  and its claim lock (a timer covers long provider or conversion calls too), checks
  cancellation before every event and contact write too, so a running job keeps its lease; the lock file's owner is authoritative, so a takeover fences the
  old worker at every update and immediately before each external write (upload, mail
  append, DAV write, old-object delete) and from releasing the lock or cleaning up. The egress `smtp4dev` rule admits SMTP
  1025 as well, and the storage, Nextcloud and gateway policies admit the importer as an
  ingress source. A worker that lost its lease skips the sweep and the revoke, so a
  stale attempt never touches a replacement's credential. A missing default calendar or
  address book, or a failed revoke, is listed in the report.
- **Quota** — before starting, the measurable part (the file sizes) is compared with the
  member's remaining bucket quota and the import is **refused** if it does not fit; a
  running cap stops the copy when the unmeasurable parts (mail) reach the quota and the
  report says where it stopped. A file that replaces an object in place counts only its
  signed size change — a shrinking replacement offsets other files — while a renamed or
  moved file earns no credit and its old object is deleted after the new one lands. The
  10 GiB bucket quota is unchanged.
- **Re-runs and idempotency** — a per-account map (`/data/import/maps/<slug>.json`) records
  the remote id of every imported file and every appended mail message, saved after each
  success so an interrupted run resumes without repeating work, and never pruned (the
  mail markers are what keep a later re-import from duplicating mail); a later import
  skips unchanged files and messages and re-runs the rest, without counting already
  imported files against the quota check (a changed file counts only its size change, so
  replacing an object does not need its old size free again). Recurring events keep their
  recurrence rule (RRULE). The sealed provider token stays on the request while the job
  runs (AES-256-GCM) so a crashed worker's stale job can still be resumed, and is erased
  when the job reaches a terminal state — the terminal status is recorded first and the
  next sweep erases a token left behind by a crash.
- **Account removal** — before any destructive cleanup the seeder's removal pass marks the
  member's slug cancelled and drains any worker (a queued request is never claimed,
  re-checked under the claim lock, and a running worker stops at its next step; the wait
  counts a held claim lock as active, and fails the pass keeping the status and marker if
  the worker has not stopped). Only then does it erase account data and, after that, the
  member's import requests, statuses, reports and map. The report is written before the
  terminal status, so nothing is written once removal sees the worker stopped. The portal
  refuses an import start (and re-checks after the code exchange) while a removal request
  is pending, and a deleted account's tombstone also refuses one while a session outlives
  the erasure. A temporary storage key that could not be deleted is recorded in the report
  and retried by the next job.
- **Progress, report and mail** — status/progress/report files under `/data/import/`; the
  page polls `GET /account/import`, shows the report, and the worker sends a
  "Your import has finished" mail through the platform SMTP transport.

Not imported: Google Photos (the Photos Library API can no longer enumerate a member's
existing library), shared-with-me items, shared drives, shared calendars and delegated
mailboxes.

## The account page

| Route                    | What it does                                                                                 |
| ------------------------ | -------------------------------------------------------------------------------------------- |
| `GET /account`           | the account's own details: both addresses and the second factor                              |
| `POST /account/email`    | sets the recovery address, through the session service; never the address Talos Cloud issued |
| `GET /account/deletion`  | the pending account removal's due time, if there is one                                      |
| `POST /account/deletion` | confirms `delete my account` and records the removal request due 24 hours later              |

**Download your data.** The bottom of the account page queues an export for the
signed-in member: `POST /account/export` writes a request onto the shared volume
under the member's own slug and `GET /account/export` reports `none`, `preparing`,
`ready` or `failed`. The seeder CronJob builds the archive; `GET
/account/export/download` streams it once to its owner and then removes it, and
any archive left untouched expires after 24 hours. The seeder holds the
privileged credentials and builds the archive; the portal uses none of its own
scoped tokens for the export and only streams the finished archive to its owner.
The routes and the control are off on a branch preview (`PLATFORM_REF`), where
no seeder drains the volume.

`/account` is a static page of the platform site, so whoever owns the session is
who the page describes. The one attribute it may write is the person's own
address: the page posts here, this server asks [the session service](#signing-out)
with the credential only it holds, and that service writes the realm's `email`
through the admin API. The address Talos Cloud issued is the username, and no route
writes it.

The second-factor control opens a blank popup synchronously, asks
`POST /account/second-factor/start` for a signed flow token carrying a per-flow
nonce and expiry, and navigates the popup to
`/login/start?kc_action=CONFIGURE_TOTP&flow=…`; the start endpoint arms the
provider's own `CONFIGURE_TOTP` required action for that signed-in portal subject,
so the existing SSO session lands directly on the QR code and manual key.
Completing it creates the credential and clears the action; the portal never sees
or stores the secret. Each flow gets its own state cookie and popup window, so
concurrent tabs do not overwrite each other's state or results; the session
service serializes and persists per-subject flow holds keyed by nonce on its small
state volume, so one closing does not disarm another, a restart can still clear an
abandoned flow, expired holds are swept, and actions queued before a flow are left
alone; because the provider replaces the whole action list, each write re-reads
and re-merges only its own action after a concurrent change. A failed cleanup
keeps its hold for retry and surfaces the failure. The
login start only accepts a flow token that is active and unexpired, and the
callback only accepts the flow when the verified token subject matches the
initiating subject and the provider reports both the OTP credential present and
the required action cleared; success also requires completing the flow, which
invalidates every other hold for that subject, and closing the popup POSTs the
flow token to `/account/second-factor/cancel` to release its hold. If the popup is
blocked, the same flow navigates in the page and returns to
`/account?second-factor=…`, where the page shows the outcome.

The page asks `GET /login/session` for `{signedIn, user, email, slug, dev}` and
renders nothing until the answer arrives; the header uses `slug` as the site
editor's host and reveals the dev-only apps when `dev` is true (local alone).
`user` is the realm **username**,
which is the address Talos Cloud issued; `email` is the person's own recovery address —
two different attributes, shown as two rows, and the page never derives one from
the other. A visitor with no session is told to sign in; a failed request says so
rather than impersonating a signed-out visitor.

### Removing the account

The bottom of `/account` carries a **Remove your account** card. It opens a
design-system `ConfirmDialog` that asks the member to type `delete my account`;
the confirm button stays disabled until the text matches, and the server refuses
any other value. On confirmation the portal writes a pending deletion request
`/data/deletions/<sha256(slug)>.pending.json` — the same shared volume as
sign-up — with a due time 24 hours out, and the page reports that the account
and all its data will be removed after 24 hours. When the seeder finalizes the
removal it rewrites the record as an immutable tombstone
`/data/deletions/<sha256(slug)>.<requestId>.json`. Asking again keeps the first
due time rather than extending the wait.

The portal deletes nothing itself: the seeder's CronJob runs every minute (and
`make seed` on the host reads the same deletion directory), and on the first pass
after `dueAt` it removes the account everywhere — Nextcloud user and drive mount,
Forgejo user with repositories and organisations, every bucket in the
`<uuid>-` namespace whose grant proves it is the account's (emptied first, with
only keys that are unique and confined to those buckets deleted), the account's
Secret, the member's site data and git cache, the member's feedback reports,
comments and screenshots (screenshots first, matched by the Keycloak subject the request
records),
the sign-up reservation, and finally the realm user. The seeder rewrites the
request as a minimised tombstone (`status: "deleted"` with hashed slug/login
keys and address hashes only — no plain login or slug) and removes it after 30
days; a later removal confirmation from a new account with the same address
writes a new request file (sign-up itself leaves the tombstone alone). A step
that fails leaves the request pending and stops the pass there — no later
destructive step runs until it succeeds, and a step already done is idempotent —
so the Keycloak user, removed last, outlives every failed attempt.

The control is disabled on branch previews, where no seeder watches the volume,
and for the platform administrator login, every account that owns a cached
seeder token, and every realm-declared account. Their removal would purge the
Forgejo admin whose cached tokens the seed reuses, or a realm fixture the
reconciler would recreate; the seeder resolves the token owners through Forgejo
and publishes them as `.token-owner` and the declared logins as `.declared`
beside the requests, and a refused request is shown to the member instead of
hidden; the server refuses all three with a visible reason. Declared accounts
must use the operator procedure in `src/apps/seeder/README.md` after removing
their declaration. While a request is pending, storage-page writes are
refused, and so are feedback reports, comments and status changes, and scheduling
is refused while a storage write is still in flight, so
no bucket is created after the purge snapshot. `deletions` and
`signup` are reserved slugs: an account with either name would collide with a
control directory on the shared volume.

Nextcloud's **User account deletion** (`drop_account`) app was reviewed and not
installed: it deletes only the Nextcloud account, skips users from non-database
backends such as `user_oidc`, and would leave the realm, forge, site and buckets
behind. The delayed purge it implements (mark, wait, then delete) is the idea
this platform adopted, with the seeder as the single owner of every deletion.
The Nextcloud step follows the vendor's erasure procedure — removing the
account's rows from the comments tables before `occ user:delete` — but Nextcloud
itself documents residual records it does not erase (audit log, backups, shared
files kept by recipients, federated shares and some conversation records); see
`src/apps/nextcloud/README.md`.

### The address

A name yields `first.last@talos-cloud.local`, then a middle initial taken from the
right (`aaaa.c.dddd`), then the whole thing numbered (`aaaa.c.dddd.1`, to `.50`).
One name is the address on its own — `ada`, then `ada.1` to `ada.50`.
The address's **local part is the site's hostname** (`aaaa.c.dddd` →
`aaaa-c-dddd.talos-cloud.local`) and the **forge username** — one identity, and no `@`
where a username is expected. A local part that would shadow a platform host
(`auth`, `git`, `garage`, `www`, …) or take an organisation's hostname is refused.

What the ladder may offer is not decided here: the seeder publishes
`directory.json` on the volume — the addresses and organisation hostnames the
realm actually holds — and the portal answers from that plus the requests still
waiting.

### The request, and why it is a file

The portal and the seeder share a volume (`/data/signup`). A sign-up is a file
named after the address, created with `O_EXCL`:

- **the file is the reservation** — two people racing for one address cannot both
  win; the second is told it is taken, exactly as if the realm held it;
- **the password is sealed** with a key both pods carry (`signup-key`, AES-256-CBC
  with a SHA-256 key), so the volume never holds a readable credential, and the
  seeder deletes the payload the moment it reads it;
- **the outcome is on the request**, so the waiting page shows _created_ or
  _failed_ — never a quietly substituted address. A failure is a failure.

The seeder creates the account: the name's first word is the given name and the
rest the surname, empty when the name is one word. It joins `talos-cloud-users`, and marks the request. Everything the account owns
then follows from the realm in the same run: a Forgejo account, `<local-part>-org`,
a `site` repository, an ingress rule, a `sites-sync` entry and a bucket. The site
itself appears when the sync loop builds it, so the page says "within a minute"
rather than pretending it is there.

**Out of scope on a development cluster:** email verification, captcha and rate
limiting. Every account is created with `emailVerified: true`, and nothing
throttles the route itself. Keycloak's transport points at smtp4dev in local
and at Inbuxa in staging and prod, which makes the password-reset link work in
both; the demo has no transport and offers no reset link rather than one that
cannot send. Verification and a captcha are still required before this route
serves anything but a development cluster.

## The storage page

| Route          | What it does                                                                                  |
| -------------- | --------------------------------------------------------------------------------------------- |
| `GET /storage` | the signed-in member's buckets, credentials, S3 endpoint and a link to the drive in Nextcloud |

`/storage` is a static page of the platform site, like `/account`: it asks
`GET /login/session` and renders nothing until the answer arrives. The bucket and
credential controls call the portal routes under [The storage service](#the-storage-service).
Its "Open your drive in Nextcloud" link points at `cloud.talos-cloud.local/apps/files/`.

## Organisation sites

A host can belong to a person or to an organisation. A person's site is built
from `<user>/site` and only that account may edit it; an organisation's site is
built from `<org>/website` and **whoever the forge grants push on that repository
may edit it** — so the organisation's admins manage access with teams, and this
server simply asks.

An organisation is declared by a `<name>-admins` group in the realm. `make seed`
creates the Forgejo organisation under its first admin, puts the other admins in
the Owners team, creates and seeds `<org>/website`, and serves it at
`<org>.talos-cloud.local`. The forge's OIDC source maps `<org>-admins` to that
organisation's Owners team: `scripts/register-oidc.sh` reconciles that map from
the realm, and the overlay's `register-oidc-job.yaml` registers the platform's
own map. An admin added to the group later joins the team on their next
sign-in rather than needing a re-seed. The
platform's own organisation is skipped by that loop: its site is seeded
separately, from `platform/`.

## The platform site

`platform/` is the Talos Cloud landing page — its own Astro project, with its own
dependencies: Tailwind 4 through `@tailwindcss/vite` and daisyUI 5 on the
`dracula` theme, dark only. The user-site template keeps none of that framework,
but it wears the same design-system tokens: it composes them in plain CSS, so a
seeded site is on-brand without the utility toolchain.

Every word of copy lives in `src/content/site/index.md` frontmatter, and
`public/admin/config.yml` exposes each field to Decap, so the page is editable
end to end — the collection is a single file because the landing page is a single
document.

The seed writes `talos-cloud/website` from `platform/` **only while that content file
is absent**, then leaves the repository alone. From the first seed on, the
repository is the source: an edit made through the CMS or straight out of git is
never overwritten by a later `make seed`.

That guard freezes the whole project, not only the copy, so the seed is not how a
project change ships: **`make sites-publish` is.** It runs
`src/scripts/publish-platform-site.sh`, which stages `platform/` and
`src/design-system/` into a working clone of `talos-cloud/website`, leaves
`src/content/` as the CMS has it, commits and pushes — the sites service rebuilds
within a minute. `CONTENT=1` takes this repository's copy of the content as well.

Deleting `src/content/site/index.md` in `talos-cloud/website` and re-running `make seed`
still replaces the live project whole. Treat that as recovery for a repository that
lost its content file, not as the publishing path: it overwrites everything, so the
previous content has to be restored and any CMS edits re-applied.

To see a change before it is published, `make sites-dev` runs the project's own
Astro dev server in the background at `http://127.0.0.1:4321`, with hot reload
across `platform/` and `src/design-system/`. `make sites-dev-status`,
`make sites-dev-logs` (`FOLLOW=1` to tail) and `make sites-dev-stop` drive it;
`SITE_DEV_HOST` and `SITE_DEV_PORT` move it.

`make qa <branch>` does the whole loop for a branch: it checks the branch out on
the main checkout (releasing its worktree), rebuilds and rolls the sites app when
the branch changes it, publishes when the repository differs, and returns only
once the site serves the branch's page — so a rebuild is never guessed at.

## How it works

Three workloads share one image, so a repository's code never runs beside the
platform's secrets:

| Workload                          | Runs                                                                                                                                                       | Holds                                                          |
| --------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------- |
| `sites` (Deployment)              | serves `/data/<owner>/published` and the identity routes, and publishes what the CMS edits                                                                 | the OIDC client secret, the cookie secret, a forge write token |
| `sites-sync` (Deployment)         | watches each owner's HEAD, exports the tree into `/data/<owner>/repo`, creates the build Job, and promotes a finished build into `/data/<owner>/published` | a read-only forge token, the right to create Jobs              |
| `sites-build-<owner>-<sha>` (Job) | `npm ci && npm run build` on the checkout the controller exported                                                                                          | no credential at all, and only that owner's `repo` subtree     |

The Job mounts the data volume at `/data/<owner>` through `subPath`, so a build
script can read no other site, and it is handed no remote: the clone lives in
the controller, so a script cannot read another site's repository either. Only
the controller writes `published`, so a build — even a hostile one — cannot reach
what is being served. `ttlSecondsAfterFinished` removes it once it ends.
`npm ci` needs the lockfile both templates ship.

A finished build is promoted into `published` and stamped by the controller, which is
also what skips an unchanged commit —
so a push is what starts work, not the interval.

The user list and the read-only token arrive through the `sites-sync` secret,
which `src/scripts/seed-platform.sh` writes. Nothing here is per-user state in
Kubernetes: adding a user re-runs the seed and the next sync picks the site up.

## Routing

The `sites` service publishes no static Ingress. `seed-platform.sh` generates one
Ingress (`sites-users`) that routes every site **by host** to this service — one
rule each for `<slug>.talos-cloud.local`, `talos-cloud.local` and `www.talos-cloud.local` —
because the host list is data, not configuration.

The identity host is not one of them: `auth.talos-cloud.local` is routed from
`src/apps/keycloak/k8s/ingressroute-account.yaml`, because its rules are the
provider's, not a site's. Two of those rules reach this service — the closed
account console, which answers the portal's 404, and the rule for the assets that
404 is built from, `/_astro/*` and `/favicon.svg`. They are served out of the
platform's own build, since the identity host owns no build of its own, and they
are the only paths of any site reachable through it; everything else on that host
is Keycloak's.

## Egress

The build needs the public npm registry, so the policy allows TCP 443 out. Clones
go through Traefik to Forgejo, which is why 443 is also listed for `kube-system`.

## Building the image

```sh
docker build -t talos-cloud-sites:local src/apps/sites
k3d image import talos-cloud-sites:local -c talos-cloud
```

The manifests pull that tag **never**, so an imported image reaches nothing until
the pods are replaced: `make sites-rebuild` runs the import above and restarts the
three deployments (`src/apps/sites/scripts/rebuild.sh`). A source change to this
app is live only after it.
