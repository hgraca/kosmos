# Changelog

## 2026-12-16

### The account page changes the password, and drops a stray label

- `/account` gains a **Change your password** section: the current password, the new password twice, and the strength bar the sign-up form uses on the new one. The portal enforces the same twelve-character floor as sign-up and hands the new password to the session service, which proves the current one with a password grant through the `sites-sessions` client and writes the new one with the admin API; the realm's own policy still has the last word.
- The recovery-address field no longer repeats the "New recovery address" label: the section heading already says what it changes, and the input keeps that label for screen readers only (`TextField` gained a `hideLabel` prop).
- The `sites-sessions` client gains Direct Access Grants — the password grant that verifies a current password — and the seeder switches it on for an existing realm too. The realm's direct grant flow loses its conditional OTP step (`bootstrap.sh`), because a password grant cannot supply a TOTP code and would otherwise refuse every correct password of a member who enrolled the second factor; the same run revokes the grant from every other client (the public `admin-cli` included), so only the confidential session client can use it. A pending required action answers its own message instead of "current password is not correct".

### The drive carries the app-only Nextcloud extensions

- Nextcloud's app-only extensions are baked into the image from pinned releases — External sites, Announcement center, Notes, Tasks, Deck, Forms, Polls, Collectives, Tables, Cospend, Appointments, Passwords, Music and News — and enabled by `scripts/seed.sh`; the chart's before-starting hook copies them into an existing instance, and an integration test pins the set: exact versions and SHA-256 digests in the image, URLs derived from the pins, hook copies, seed enables, and the README table's versions.
- Seven come from `nextcloud-releases` like the existing apps; Tasks, Collectives, Cospend, Appointments, Passwords, Music and News come from each project's own pinned release, and every tarball is verified against a SHA-256 digest.

### A fresh cluster boots without manual repair

- Nextcloud's `fix-permissions` init container creates the volume's subPath mount directories before chowning them to `www-data`; kubelet had created them root-owned after init ran, so `config/` could not take `config.php` and the image's install failed on a wiped cluster. The chart also probes startup separately so first-boot init is not killed by the liveness probe, and `bootstrap.sh` installs before waiting for the rollout.
- Every HelmChart-backed bootstrap (Deployment or StatefulSet, OpenBao included) waits for its workload to exist before asking for its rollout status (`src/scripts/wait-for-workload.sh`), so `make up` no longer fails when the chart controller has not created it yet.
- The k3d node raises kubelet's image-GC thresholds to 95/90: it shares the host filesystem, and the 85% default pruned the locally imported app images whenever the host disk was busy. An existing cluster created without them is refused by `make up` until recreated with `make purge && make up`.
- The `kosmos-platform` ResourceQuota `limits.cpu` is 14 instead of 10, admitting the minute seeder (500m) and the four 1-CPU site-build Jobs a fresh seed starts together.

### The dev inbox becomes smtp4dev and Nextcloud Mail reads it

- Mailpit is replaced by smtp4dev for the local development inbox: SMTP on `1025`, IMAP on `1143` (admitted to Nextcloud only) and the web UI at `smtp4dev.kosmos.local` on `8080`, still local-only, in-memory and unable to relay. Keycloak, Forgejo and Nextcloud transports point at `smtp4dev`; the network-policy allowances and the mail-routing contract moved with them.
- smtp4dev ships no theme hook, so a thin derived image adds the design-system token sheet, an Element Plus variable mapping and the shared `kosmos-theme` cookie reader to its static UI; the reader is shared by Nextcloud and smtp4dev from `src/design-system/js/kosmos-theme-cookie.js` at image build (Keycloak keeps its inline reader).
- Nextcloud carries the pinned Mail app 5.13.7 and enables it in the seed. The dashboard's system layout is pinned to `calendar,mail` — Upcoming events on the left and Important mail on the right in two columns. The seeder reads existing mail accounts in one query and creates each member's account against smtp4dev's IMAP and SMTP, addressed by the Kosmos-issued address rather than the recovery address.

### The header names the app you are on beside its menu trigger

- The signed-in menu trigger draws a 3x3 grid of dots instead of the hamburger and carries the current page's app (Account on `/account`, Storage on `/storage`) with its icon and label inside the same button, matching the Nextcloud app bar; the label is hidden on pages outside the menu's apps and whenever the browser is signed out.
- The app menu lays its tiles out in one uniform three-column grid — Account and Storage in the top row with the third slot empty, Site, Cloud and Git in the second — so every tile is the same size and aligned, instead of two wide tiles above three narrow ones.

## 2026-12-15

### `.env` only carries overrides over `.env.dist`

- `.env` is now a layer over `.env.dist` rather than a stand-alone file: the Makefile, branch-instance scripts, realm import test and OpenBao hooks read `.env.dist` first and apply `.env` on top, with `.env` winning. A caller's environment still beats both, so `KOSMOS_ENV=staging make …` sees staging.
- OpenBao's hooks merge into a temporary file before validating and copying, so the placeholder rule reads the same resolved file the pod and store receive. `src/scripts/merge-env.sh` prints that merge and `src/scripts/load-env.sh` applies it in the shell scripts while keeping caller-provided values.
- **Migrating a checkout that predates this:** an existing `.env` still overrides `.env.dist`; remove the `KEYCLOAK_*` username and email lines so the two-address values in `.env.dist` take effect. A locally stale `.env` is what left `/account` showing `user1` as the Kosmos address and `user1@kosmos.local` as the recovery address.

### The forge signs in from the platform session

- Visiting `git.kosmos.local` after signing in at the platform now lands signed in: Forgejo's landing page is the sign-in flow (`LANDING_PAGE = login`) and a Traefik `forgejo-login-redirect` middleware sends `/user/login` — preserving `redirect_to` — to the Keycloak OIDC source, where an active realm session returns immediately. A visitor without a realm session gets the provider's login form instead of a Forgejo page; the source name comes from `FORGEJO_IDENTITY_NAME`, passed to the manifests through the same envsubst pipeline as the issuer.

### The site editor joins the apps menu and the account page drops the duplicates

- The signed-in menu gains a Site tile, after Account, opening the member's editor at `https://<slug>.kosmos.local/admin/`; `GET /login/session` now reports the site `slug` so the header can build that host, and the globe enters the shared `Icon` atom. The tiles lay out in two rows — Account and Storage, then Site, Cloud and Git — and Site opens in a new tab like Cloud and Git.
- The account page drops the Your site, Your git, Your editor and Your storage rows, which the menu now carries, and its recovery-address heading reads "Change your recovery address".

### The drive wears the platform theme all the way through

- The drive no longer paints Nextcloud's own wallpaper over the Kosmos background: `kosmos_theme` sets `--image-background: none`, maps the remaining Nextcloud surface, status, element, radius, placeholder and font variables from the design tokens, and draws dashboard widgets as raised cards with the token border and shadow.
- The Kosmos theme cookie replaces Nextcloud's server-set `data-theme-default` with the chosen mode's `data-theme-light`/`dark` and `data-themes`, while the token mapping also lands on body to outrank Nextcloud's palette block, and mode-based invert filters follow the choice; dark mode drives the Nextcloud rules and icons keyed on those attributes even when the operating system is light. Components that query `prefers-color-scheme` directly remain OS-driven (a Nextcloud limitation). The dashboard header's hard-coded dark veil now reads the page token.
- The theme integration test and `nextcloud.spec.js` pin the wallpaper removal, the mapped tokens, the card surface and the light/dark body theme mirroring.

### The account page opens the provider's second-factor enrolment directly

- Clicking **Set it up** on `/account` used to arm `CONFIGURE_TOTP` through the admin API and ask the person to sign out and back in before the QR code appeared. It now arms the provider's `CONFIGURE_TOTP` required action for the signed-in portal subject and opens the provider's enrolment popup directly, so the active SSO session goes straight to the QR code and manual key; completing it creates the credential and clears the action for the next sign-in.
- `/account/second-factor/start` opens the popup synchronously, issues a signed per-flow nonce token with expiry, and arms the allowlisted `CONFIGURE_TOTP` required action for the signed-in portal subject; `/login/start` only accepts an unexpired token backed by an active hold and never passes an unbound application-initiated action; `/login/callback` validates its signed state cookie first, requires the verified subject to match and the provider to report the OTP credential configured and action cleared, requires the flow hold to be released before reporting success, reports failure without signing in, and clears the armed action on failure. A blocked popup returns to `/account?second-factor=…` to show the outcome.
- The portal still never sees or stores the TOTP secret; the provider owns the secret, the portal arms and verifies its required action through the session service, and closing the popup sends the flow token to `/account/second-factor/cancel` so only that flow's hold is released. The session service serializes and persists per-subject flow holds keyed by nonce on its own state volume, sweeps expired holds, preserves actions queued before a flow started, re-merges its own action after a concurrent provider write, keeps its hold on a failed cleanup for retry, and a completed enrollment invalidates any sibling flows; a failed cleanup is surfaced instead of reported as unchanged.

### The header's member controls become one menu

- A signed-in member no longer sees separate Account and Sign out buttons: one icon button opens a popup carrying the apps they have access to (Account, Storage, Cloud, Git) as icon tiles and Sign out below a divider. Cloud and Git open in a new tab; the tile for the page a member is on is marked `aria-current="page"` and painted selected. The trigger and menu (`data-member`, `data-account-menu`, `data-account-menu-toggle`) are hidden until the session says the browser is signed in, matching the sign-in swap; the menu closes on Escape, outside click and following an app link.
- The object store gained a page of its own: the S3 configuration and bucket/credential management moved from `/account` to `/storage`, which opens from a fourth menu tile and carries the "Open your drive in Nextcloud" link (`cloud.kosmos.local/apps/files/`). The account page keeps a row linking to it.
- The profile, menu, git-branch, cloud, storage and logout icons join the shared `Icon` atom, so the header keeps drawing from the design system. The e2e helpers and specs now open the menu before asserting or clicking Sign out, and the contract tests assert the menu starts closed and links all four apps.

### The edge filters by source IP in three layers

- Three Traefik middlewares are attached at the `websecure` entrypoint, so every host — including the identity provider and the dashboard — is filtered by default and a route added later is covered the day it is added. They write no response header, which is why the entrypoint rule that keeps `security-headers` per host still holds (test 9 now forbids only a headers middleware there and asserts the chain's order).
- **Blocklist** (`security-blocklist`, `denyip` plugin): a curated deny list edited in `src/apps/traefik/k8s/security-middlewares.yaml`, seeded from FireHOL's attack-source list; no network dependency.
- **Reputation** (`security-reputation`, `threatdb` plugin): downloads FireHOL level1 every six hours, checks cached sets from memory, rejects truncated downloads (`minEntries`), keeps the last good copy and fails open; private addresses and all four cluster ranges are excluded so internal traffic is never blocked.
- **CrowdSec** (`security-crowdsec`, bouncer plugin in `stream` mode): new `src/apps/crowdsec` app — the official chart (`crowdsec-0.24.3`, image pinned to `v1.8.2@sha256`) runs the LAPI and a log-reading agent over containerd's container logs with the `crowdsecurity/traefik` collection. Traefik now emits JSON access logs with headers dropped except `User-Agent`. The agent reads the node's `/var/log` through a read-only PV/PVC because PodSecurity `baseline` rejects a `hostPath` volume in a pod spec.
- One `BOUNCER_KEY_traefik` lives in `crowdsec-bouncer-key` (kube-system, mounted into Traefik) and `crowdsec-keys` (kosmos, registered by the LAPI); `src/apps/traefik/scripts/set-secrets.sh` mints and keeps it and `.wait-traefik` runs that before the chart, or a fresh cluster has nothing to mount. `CROWDSEC_BOUNCER_KEY` in `.env` overrides it; its placeholder is the same "generate and keep" signal as Euro-Office's JWT.
- AppSec/WAF stays off (deferred), and the agent's metrics port stays closed until SigNoz scrapes it. In local the client address is the k3d proxy and trusted, so a browser cannot prove a ban; a `# requires-cluster` runtime test asserts the wiring instead — traffic still serves, the middlewares exist, the logs are JSON, and the bouncer streams from the LAPI while the agent tails Traefik's log.

## 2026-12-14

### The pull request gate runs what needs no cluster

- `.github/workflows/tests.yml` runs on every pull request in two parallel slices — the unit suite (`make ci-unit`) and the integration tests that need no live cluster (`make ci-integration`) — under a parent `test` job, which is the single required check and passes only when both slices succeeded. GitHub-hosted runners have no cluster, so the seven integration tests that need one (the live health check, runtime posture, request hardening, backup/restore round trip, identity front door, realm import and security headers) and the e2e suite still run through `make test` on a machine with the platform up.
- A cluster test declares itself with a `# requires-cluster` header line, and `ci-integration` skips marked files — a live test added later is excluded from CI by its own declaration instead of a list in the workflow. `make integration` still runs every test, marked or not.

### The drive is backed by the member's bucket

- Each member's Nextcloud drive is now their Garage bucket `user-<slug>`, mounted through the `files_external` app (Amazon S3 backend, static key) at `/` — the mount shadows the local home `files/` root, so the files in the drive are the bucket's objects and stay reachable with the member's S3 key at `https://s3.kosmos.local`. Only the seeded default bucket is mounted; buckets created on `/account` remain S3-only.
- The mount reuses the seeded key in Secret `garage-s3-<slug>`, reaches Garage over the in-cluster Service on `http://garage:3900` (path style, region `garage`), enables sharing and checks for direct S3 changes on access. A NetworkPolicy pair admits only the S3 API port 3900 between the two pods, never Garage's administration port.
- The seeder's one-minute reconcile pass pre-provisions a realm account through `user_oidc`'s OCS provisioning API only while the account is missing and converges the member's mount idempotently — creating it, fixing drifted configuration, verifying it answers — and copies missing skeleton files into the bucket once per mount through `files:put`, marked on the mount so a member's edit or deletion of `Welcome.md` is never overwritten. A failed step is logged and retried next run; first sign-in still works from the token in the meantime. Personal external mounts are pinned off (`allow_user_mounting=false`, empty mounting backends).
- Quota is one figure from `src/apps/garage/config/bucket-quotas.json`: 10 GiB for every Garage bucket — and so for the mounted drive's effective cap — and Nextcloud's `default_quota` for the local home storage, instead of the 100 MiB bucket guard disagreeing with the drive's 10 GiB. The external mount is not wrapped by Nextcloud's quota wrapper, so the bucket quota is what enforces the drive limit. `make backup` now archives Garage's `garage-meta-pvc` and `garage-data-pvc` volumes and its `garage-*` Secrets with the drive — stopping the store before the snapshots are taken and restarting it through a helper pod — and `restore.sh` puts them back before the drive serves.

### A template placeholder never becomes a real credential

- Every app that publishes a credential now refuses a value still starting with `CHANGE_ME_` outside `local` — `keycloak`, `forgejo` (its secrets hook and the config render that writes `app.ini`), `nextcloud` (its secrets hook and the install hook), `postgresql`'s bootstrap and role rotation helper, `valkey`'s admin and per-consumer hooks, `seeder`, `oauth2-proxy`, `garage` and OpenBao's parked env hooks (which read `.env` from disk, so the rule reads the file) — through one shared rule, `src/scripts/template-secrets.sh`. The admin, superuser and secret-key passwords were already refused (in `local` too) by their own hooks; the consumer and service credentials were not, so a shared instance could apply with the public template placeholder as a role password and a Secret. `euro-office`'s inline check moves to the same helper.
- `local` keeps accepting the placeholder for those consumer credentials — one developer's cluster — so the rule only refuses where a credential is a real secret. The postgresql bootstrap declares its consumers in one list that the required-variable check, the template refusal and the provisioning all read, so a consumer cannot be guarded in one place and forgotten in another; the role rotation helper asks the same rule, since it is an entry point of its own; and the Makefile hands `KOSMOS_ENV` to every hook it runs — `set-config.sh` and `reset-credentials.sh` included — instead of leaving it to make's export rules.
- Because a writer added later would otherwise be guarded nowhere, `make apply` (and `seed`, `set-secrets`, `set-configs`, `reset-credentials`) refuses before any hook runs when the environment still exports a `CHANGE_ME`-valued password, secret, token or key outside `local`, naming every offender. `EURO_OFFICE_JWT_SECRET` is excepted: its placeholder is the documented "generate one and keep it" signal.

### The drive opens documents

- Nextcloud Office is Euro-Office: the document server runs beside the drive at `office.kosmos.local` and the `eurooffice` connector, baked into the drive's image from a pinned release, hands it every `.docx`, `.xlsx` and `.pptx` a member opens. The epic line that said "Collabora Online" named the other product with the other connector (`richdocuments`); the task name and this deployment follow Euro-Office.
- The connector holds three addresses and none of them is the others: the browser loads the editors from the public host, the drive checks the server through its Service, and the server fetches and saves files through the drive's Service — so no traffic that can stay inside the cluster goes back out through Traefik. `occ eurooffice:documentserver --check` proves the whole chain on every apply, which is what turns "configured" into "works".
- One JWT secret is generated once into `euro-office-credentials` and read by both sides — the document server as `JWT_SECRET`, the drive as `eurooffice`'s `jwt_secret`, marked sensitive. HS256 refuses a key under 32 characters, and the script refuses one before it reaches the cluster, because the symptom of a short key is a connection error rather than a secret error.
- The database is the shared PostgreSQL, one consumer more. The image's own PostgreSQL cannot be used on Kubernetes: its datadir is baked into the image and a fresh volume hides it, so the container exits.
- The editors are the only member-data application reachable without SSO, and that is the design: the editor page is fetched by a browser holding a Nextcloud session, and the authorization is the JWT. `EXAMPLE_ENABLED` and `ADMINPANEL_ENABLED` are off, and the NetworkPolicy leaves the pod with the database, the drive and DNS.
- It runs under the namespace ceiling and made that ceiling visible: the editors want two cores, the quota had been sized exactly to what the platform already ran, and the next pod — the platform's own cron jobs included — was refused for `limits.cpu`. `src/platform/k8s/namespace.yaml` now leaves the margin the office needs. Memory stays at 2Gi per container against the vendor's 4 GB, which is recorded in the module README as a shared-instance decision rather than hidden behind a default.

## 2026-12-13

### Storage becomes something a member can actually use

- The seed had been creating a `user-<slug>` bucket and a bucket-scoped key per user since 2026-11-29, but nothing consumed the bucket and nothing delivered the key: `make creds` printed every secret to the operator's terminal, and the only S3 console is the operator one behind `kosmos-admins`. The bucket was an entitlement with no holder.
- The account page now gives it a holder: a **Your storage** card lists the member's buckets with usage and quota, creates new ones, and mints credentials with read and write chosen separately and an optional expiry. The member connects with any S3 client to `https://s3.kosmos.local`.
- New `sites-storage` service (`src/apps/sites/storage.js`) is the only thing allowed to administer Garage. It runs on a Garage administration token scoped to the eleven endpoints it calls, never the master token, and the portal carries the session's namespace to it behind a bearer token.
- Isolation is **a bucket per scope**: Garage implements neither S3 ACLs nor bucket policies, so a credential is granted per bucket, never per prefix. The global name is `user-<slug>--<label>`; the label is also a local alias on the credential, so the member's client says `s3.kosmos.local/<label>`.
- The double dash is load-bearing, not decoration: a slug can never contain it and a label may not, so no member bucket can be spelled as any account's default bucket — a member cannot pre-claim the storage of an account that signs up tomorrow.
- A bucket is never adopted: `ann` naming one `bob` would land on `user-ann--bob`, which is nobody else's, and the seed verifies that every key already granted on a bucket is the user's own before it grants on it.
- Every bucket carries a default quota of 100 MiB, declared once in `src/apps/garage/config/bucket-quotas.json`, published as the `garage-bucket-quotas` ConfigMap, and applied by both the seed and the service. A quota is per bucket, so the service caps an account at 20 buckets and a bucket at 8 credentials. `byAccountType` is reserved for the per-account-type overrides that follow.
- The design system gains a `Checkbox` atom, which the read/write pair needed.
- A credential's read and write are fixed when it is minted: Garage's flags are per key per bucket, so tightening one means a new key — remove the credential and mint another. That deviation from the plan is recorded where the decision lives.
- `tests/e2e/specs/member.spec.js` covers the flow end to end: create a bucket, mint a credential, reach it over S3 by its short name, be refused another member's bucket, remove the credential and watch the key stop working.

**Handing out a key ends the "logout ends storage" idea:** an S3 key is static, so no sign-out revokes it. The optional per-credential expiry is the only time bound Garage offers; removing the credential is the revocation.

### A backup and a restore take a lock

- `make backup` and `make restore` — and the seeder's minute pass, which writes to the same database — now take one Kubernetes Lease (`platform-lock`) before they read anything, so two runs can no longer trample each other's fence or a dump: the defect that survived sixteen review rounds because ownership of the fence lived in a process. A second run names the holder and waits; a run that cannot wait leaves. The holder renews while it works, so a long restore is not taken over mid-write, and a run that loses the lease stops rather than writing beside the new holder — and leaves the fence alone, since it may be that holder's now.
- The seeder's lock moved into the same `src/scripts/lease-lock.sh`, so the platform has one expiring lock rather than one implementation per job — and the move exposed two defects. Its patch addressed `/spec.renewTime`, a member that does not exist (`renewTime` lives under `spec`), so a renewal and an expired-lease takeover had never applied. And a JSON Patch `test` on a lease timestamp is rejected by the API, which compares the raw JSON of a `MicroTime` whose representation is not stable; every write is now guarded by the object's `resourceVersion`, taken from the same read as the expiry decision.
- The drive's fence is one operation with one inverse (`src/scripts/drive-fence.sh`): maintenance mode for the web side, the cron sidecar's crontab and any job already running for the worker, and a database closed to new connections for a replace. It records what it found, once, and the inverse puts back exactly that — a fence found up stays up, a crontab found absent stays absent, a database found closed is refused rather than taken over — including across the restore's restart, where the fresh pod brings a crontab that is fenced as soon as it answers. Every read fails closed: an unreadable deployment, pod or maintenance state fails the run rather than silently fencing nothing, and a fence it cannot clear fails the run and names itself.
- The design stays "fenced in place, never stopped for the copy", and the reason now lives beside the scripts instead of in a review thread: stopping the pod costs an outage per backup and risks the node evicting a locally-built image while nothing runs it. A drive that cannot answer at all is still stopped — the lost-cluster restore has no pod to extract through.
- The suite now starts two copies at once and asserts the property that would have caught the concurrency class: a held lock refuses a run that will not wait, two backups compete for the release and complete one at a time, and the maintenance flag and the crontab come back byte for byte as they were found.

### A backup is no longer an outage

- The drive was scaled to zero for its own backup, so every backup took it down — and on a cluster that runs a locally-built image, a stopped pod can lose that image to the node's garbage collector and come back to `ImagePullBackOff`. It is now quiesced in maintenance mode and copied from inside the running pod; a restore extracts the same way, ends the drive's database connections for the dump instead of its pod, recreates the pod so its opcache and mounts are the restored ones, and leaves maintenance mode last. `config/` is overwritten rather than emptied, because the chart mounts files inside it.
- The posture probe now says when it never started — an evicted probe image, an unfinished pod — instead of reporting it as a port that refused. Retrying costs one round and only for a pull failure.
- `make qa` names each shared app the branch changed and says its version is not what answers: sharing is right for a fixed hostname or a cluster-scoped volume, but it means a change to that app is QA'd against the main instance.
- A new account finds `Welcome.md` in its drive rather than Nextcloud's own welcome files, and the signup spec proves it end to end.

### Nextcloud joins the platform

- The drive, the calendar and the contacts answer on `cloud.kosmos.local`, signed in through Keycloak and drawn from the design system. The realm declares a confidential `nextcloud` client, `user_oidc` carries the sign-in, and the local password form is switched off — Keycloak is the only door, with `?direct=1` left as the way in when the provider is unreachable.
- The realm import only fires for a realm that does not exist yet, so a client added to the template never reached a live one; deleting the realm or clicking the client together were the only routes. `src/apps/keycloak/scripts/provision-client.sh` now creates or updates a declared client from the rendered realm, and the nextcloud app calls it on every apply.
- `kosmos_theme`, a small Nextcloud app, loads the generated token sheet and the shared `kosmos-theme` cookie reader and repoints Nextcloud's own `--color-…` variables at the semantic tokens, so the drive follows the variant a visitor chose on the site. Nextcloud builds its overlays from channel triplets, which an oklch token cannot express, so `app/tools/rgb-vars.mjs` computes them from the generated sheet.
- Sessions and the file lock live in Valkey, which is what lets the drive run more than one pod. The session ini is the image's to write — its entrypoint generates it at every start from `REDIS_HOST*`, locking settings included — so the module writes only a `before-starting` hook that re-copies the theme app out of the image, which the entrypoint otherwise syncs on install or upgrade alone.
- Valkey itself is now raw manifests — the Bitnami chart answers 403 for every user agent — and it admits one consumer, on 6379, with the ACL extended to the `PHPREDIS_SESSION:` prefix phpredis writes and cannot rename. It is no longer parked.

### An explicit apply cannot bypass an app's declaration

- `make apply APP=<app>` deployed an app even when its `DISABLED` marker or its `ENVIRONMENTS` file said this environment must not run it, so one command could hand a shared instance a development-only app. One guard target now reads the rule before anything is generated or applied — certificates and the shared cluster secret included — and names the file that decides it. The apply loop, the guard and the mail transports ask the same rule, `src/scripts/app-applies.sh`.

### Development mail is caught, never delivered

- Forgejo now carries a `[mailer]` pointed at Mailpit under `local`, so its notification mail lands in the dev inbox instead of being silently dropped — and is never handed to a real address. It is rendered by `scripts/render-config.sh` from `config/mailer.ini` only where Mailpit runs; any other environment's `app.ini` carries no `[mailer]` at all.
- One rule decides that for every app that can send: `src/scripts/app-applies.sh`, the rule the Keycloak realm already carried, now one file both source. Mailpit's policy admits Forgejo's egress beside Keycloak's, and its relay and forward options stay off.

### Mailpit keeps its own look

- The pinned `axllent/mailpit:v1.33.1` embeds its UI in the binary and offers no theme, stylesheet or logo override — `--label` is the only branding flag. A custom image and a rewriting proxy were considered and rejected for a developer-only surface; the decision and its reasoning are in `src/apps/smtp4dev/README.md`; that decision was reversed on 2026-12-16 when smtp4dev replaced Mailpit, whose static UI can carry the tokens.

### The CMS preview reads like the site

- Decap's preview pane rendered an entry in Decap's own typography, so the editor never showed what a visitor would see. The admin page is now built by Astro — `src/pages/admin/index.astro` instead of a file in `public/` — and hands the site's own stylesheet to the editor as its preview style: the same typeface, scale, spacing and layout, and the design system's default palette (following the operating system's mode), because a preview frame names no variant of its own.
- The document the editor is served — the session shim, the pinned bundle and the init gate — is now one shared template, `src/design-system/components/templates/CmsAdmin`. The platform site and every seeded site open `/admin/` through it, so the copy the platform kept in `public/admin/index.html` is gone.
- A preview template for the `pages` collection renders the entry as the site does — title, tagline, body — instead of a list of fields.
- The preview frame names no variant, so it wears the design system's default one — Slate, unless the operating system asks for dark. Decap's own chrome keeps its look: the library themes the preview only, and offers no hook for the editor around it.

### The design system dresses a document that names no variant

- Colour tokens were emitted only under `:root[data-kosmos="<variant>"]`, so any surface without our root — a CMS preview frame, an email, an embed — had no palette at all and rendered unstyled.
- The contract now declares `meta.defaultVariant` (Slate), and the generator emits that palette on a plain `:root` too, with `prefers-color-scheme` choosing the mode. A document that sets `data-kosmos` is unaffected: the variant selector outranks the plain root. The Keycloak and Forgejo themes receive the same block and ignore it for the same reason.

## 2026-12-12

### A fresh cluster seeds in one pass

- The seed restarted `sites` while wiring the session service, before it had created the `sites-sync` Secret — and `sites` reads `FORGE_TOKEN` and `USERS` from that Secret, both required. On a fresh cluster the pod could not start, the rollout timed out, and `make up` stopped half-seeded.
- `sites` is now restarted there only when that Secret already exists; a fresh cluster starts it later, once the seed has written the Secret and restarts it with the new accounts.

### One command rebuilds and rolls the sites image

- The image is tagged `kosmos-sites:local` and pulled never, so an imported build reached no pod until the pod was replaced — and nothing in the Makefile replaced it. A source change to the app stayed invisible until the whole cluster was rebuilt.
- `make sites-rebuild` runs `src/apps/sites/scripts/rebuild.sh`: build the image, import it into the k3d node, restart `sites`, `sites-sessions` and `sites-sync`, and wait for each roll. The app README points at it from the image section.

### A seeded site wears the platform's design

- The user-site template — the source every `<user>/site` and `<org>/website` is seeded from — now composes the shared design-system tokens in plain CSS: the same palette, type scale and spacing as the platform, without the Tailwind/daisyUI toolchain the platform carries. It loads the Inter typeface the token stack names first, and reads the shared `kosmos-theme` cookie before paint so a site matches the visitor's chosen variant and mode, exactly as the Keycloak and Forgejo themes do.
- The shared `--font-sans` stack now names the loaded **`Inter Variable`** face. The token said `Inter`, but `@fontsource-variable/inter` registers `Inter Variable`, so the face never matched and every app — the platform included — silently fell back to `system-ui`. The stack now lists the variable face first, so the platform and a seeded site both render Inter.
- `seed_site` copies `src/design-system` into every seeded site, and now fails loudly if a named shared directory is missing rather than seeding a repository that cannot build. Both the user and the organisation site seeds pass it.
- `tests/Integration/src/apps/sites/template-tokens-test.sh` holds the contract: it asserts the template imports and builds against the tokens, that both seed calls copy the design system, and that a seeded template resolves and generates them.

### The realm issuer is one value

- `KOSMOS_ISSUER` is the single declaration of the realm's public issuer. The portal, the session service, both oauth2-proxy instances, the forge's OIDC registration, the seed, the branch realm helper and `make creds` read it instead of repeating the URL.
- Keycloak's `KC_HOSTNAME`, its ingress and the account-console routes render that address, so a host change cannot leave them publishing another.
- The portal and the session service refuse to boot without `KC_ISSUER`, and the in-cluster seeder receives the issuer through `seeder-env`.

**Migrating a checkout that predates this:** `.env` is gitignored and will not carry `KOSMOS_ISSUER`; the Makefile default covers it, so nothing has to change unless your issuer is not `https://auth.kosmos.local/realms/kosmos`.

### Password recovery and the second factor gain end-to-end coverage

- `tests/e2e/specs/password-recovery.spec.js` walks the provider's own reset as a person does: the login page's **Forgot Password?** link, the one-time mail read out of Mailpit through its API, the new password set from the link, and a fresh sign-in that only the new password opens. It runs for a member and for the platform admin, and is skipped outside `local`, where the realm ships `resetPasswordAllowed=false`.
- `tests/e2e/specs/second-factor.spec.js` arms the second factor from `/account`, reads the TOTP secret from the provider's enrolment page, and proves the password alone stops at the code challenge before completing the sign-in with a code. The provider refuses a code it has already seen and spends it for the policy's window, so the challenge takes a code from a later window; `helpers/totp.js` computes it, and `make unit` checks the generator against RFC 6238's vectors.
- Both specs start from the account's declared password with no pending action, and put it back in a `finally`, through the admin API (`helpers/keycloak-admin.js`) — a failed run must not lock a seeded account out of the rest of the suite. The recovery address is read from the realm's `email`, not from `.env`, which can drift from it.

### A malformed path no longer takes every site down

- `sites` decodes the request path in `resolveFile`, which the handler reaches for every host. A path that is not valid percent-encoding made `decodeURIComponent` throw, and on Node 24 that rejects out of the async handler: with no listener for it, the process ends and every site — the portal included — goes with it. Verified against an unguarded server: `/%E0%A4%A` killed it on the first request. The decode now answers the same 404 as any other path this server cannot serve, and `builder-isolation-test.sh` asserts both the 404 and that the server is still alive afterwards.

### The portal's sign-in edges are hardened

- `GET /login/start` answers `503` when the provider client is not configured, instead of redirecting to an authorize URL with an empty `client_id` and a provider error page.
- `GET /login/callback` spends the `kosmos_login_state` cookie on every outcome, so a completed or failed sign-in does not leave it valid for its full ten minutes.
- The header trusts only its own popup's `message` (`event.source`), falls back to a full-page sign-in when `window.open` returns `null`, and re-reads the session on `focus` in case the popup's report was missed.
- `src/apps/sites/README.md` documents the portal's `/login/*` routes and `POST /logout`, and the owner guard that keeps a session to the one site it was authorised for.

## 2026-12-11

### The compose-era policy validators are retired

- `tests/policy.rego` and `tests/policy-validator.py` are deleted. They evaluated a compose document (`input.services` / `input.networks`) the repository no longer has, and nothing invoked them: no `make` target, no `tests/Integration` script, no CI workflow.
- The Python validator could not run as committed — it loaded `tests/policy.yaml` and `.infra/docker-compose.yml`, neither of which exists.
- The rules themselves were never executed and were not migrated into the current test suite. Kubernetes has direct equivalents — probes for healthchecks, `restartPolicy`, Service ports, `PersistentVolumeClaim`s — and some are asserted by `tests/Integration/platform/` and the per-app manifest tests, but no test checks them together the way the validator intended.

### The portal's 404 on the identity host loads its own assets

- `auth.kosmos.local` routes `/_astro/*` and `/favicon.svg` to `sites`. The page answering the closed account console is built by Astro for `kosmos.local`, so with those paths unrouted its stylesheet resolved to Keycloak and the page arrived unstyled — while every routing rule above it still read correct.
- `sites` serves those two paths out of the platform's own build on the identity host, and serves nothing else there: the account-console paths still answer the portal's 404, and every other path on that host is the provider's. `tests/Integration/src/apps/sites/builder-isolation-test.sh` proves it against a started server, including traversal refusal and the case with no platform organisation configured.
- `tests/Integration/src/apps/keycloak/ingress-front-door-test.sh` asks the running cluster instead of grepping the manifest: it fetches the account-console path, proves by the body that the portal answered, requires 200 for every path the page's `<link>` and `<script>` tags name, and requires `/admin/` and the realm's JWKS to still be the provider's. The grep is what hid this defect, and a check that the answer is not the portal's 404 is what the old `/admin` grep claimed but never made.

## 2026-11-29

### Two addresses per person, and an environment called what it is

- `KOSMOS_ENV` is **`local`** where it was `dev`: one person's own cluster, as against `staging`, the first shared instance. The default, `.env.dist`, every script that keyed on the old name, and the tests that named it follow.
- Mailpit's `ENVIRONMENTS` names `local` alone, so the unauthenticated inbox cannot reach a shared instance; the realm's mail transport derives from that same file.
- `/signup` asks for the person's **own address**, required, and refuses one on the Kosmos domain. It travels with the request and the seeder stores it as the realm's `email` — where a password reset is sent — instead of the address Kosmos issued.
- `/account` can change it: the page posts to the portal, the portal asks the session service with the credential only it holds, and that service writes the attribute through the admin API. Nothing is stored locally, and no route writes the address Kosmos issued.
- The seeded fixtures follow the model: `user1@kosmos.local` signs in with `user1@kosmos.local`, and holds `user1@example.com` as its recovery address.
- `src/apps/keycloak/scripts/bootstrap.sh` no longer carries an apostrophe inside the pod script that closed it; the file parses again.

**Migrating a checkout that predates this:** `.env` is gitignored, so it keeps the old usernames until you change it. Re-copy the `KEYCLOAK_*` block from `.env.dist`, and re-seed — `make purge` gives a realm whose fixtures match it. Until then the two-address model is simply not in effect.

### A member's own page, and a realm that can send mail

- Added `/account` to the platform site: the two addresses a person holds — the Kosmos address Kosmos issued and their own recovery address, each from its own realm attribute — plus the site, the repository behind it and a link to its editor. It reads the server's session and renders nothing until the answer arrives, so a visitor sees a sign-in prompt and never a guess.
- The portal's header grows an **Account** control beside **Sign out** once someone is signed in; the navigation above it never changes shape.
- `GET /login/session` also reports the realm's `email`, which is the recovery address, not the login.
- The `kosmos` realm now carries a mail transport, a password policy and brute-force protection. `scripts/realm-attributes.sh` decides each per environment and both the template render and `bootstrap.sh` source it, so a fresh cluster and an existing one cannot disagree; `--import-realm` only runs for a realm that does not exist yet, so the second path is what reaches a live one.
- Development sends through Mailpit and offers a working password reset; any other environment offers no reset link rather than one that cannot send, and carries `length(12) and notUsername and notEmail`. `PASSWORD_MIN` in `signup.js` is the same 12, and a test holds the two numbers equal.
- `/signup` now demands twelve characters, matching the realm.
- Mailpit's NetworkPolicy admits Keycloak's egress: without it the reset mail was dropped while the login page promised it was sent.
- `Notice`, `Card` and `Container` emit their `class` once, so a caller's own classes are no longer dropped; added `Code` and a `Link` inline variant to the design system.

### QA a branch in an instance of its own

- `make qa <branch>` no longer touches the main checkout: the branch is put in `.agents/worktrees/<slug>` if it has no worktree, and everything the instance runs comes from there.
- Each branch gets namespace `qa-<slug>` and host `<slug>.kosmos.local`, so several branches are up at once and none of them replaces the shared instance. A branch already checked out on the main checkout is refused rather than moved.
- The branch's site is its own: the image is built from its worktree, its platform site is published onto the ref `qa-<slug>` of `kosmos/website`, and the instance serves it from its own volume under `storage/qa/<slug>`.
- `src/scripts/qa-render.sh` is the single place a manifest becomes a branch instance — its namespace, its platform hosts, its image tag, its ref and its storage. App manifests stay the source of what an app deploys.
- Shared on purpose: Keycloak, Forgejo, Garage, PostgreSQL and the ingress. The branch's two callback URLs are added to the shared realm's `sites` client so sign-in works on its host, and the certificate is re-issued with `www.<slug>.kosmos.local`, which the wildcard does not cover.
- Added `make qa-down <branch>` (namespace, data, realm URLs, certificate, worktree) and `make qa-list`.
- `sites` gained `PLATFORM_HOSTS` and `PLATFORM_REF`; `publish-platform-site.sh` gained `--ref` and `KOSMOS_PUBLISH_SOURCE`.
- Added `tests/Integration/src/scripts/{qa-render,qa-instance-hosts,qa-instance-lifecycle}-test.sh` and rewrote `qa-branch-test.sh` for the new contract; `src/apps/sites/test/hosts.test.js` covers the two new settings.

### A single name is a whole address

- `/signup` offers a one-word name as the address itself (`ada@kosmos.local`), numbered only once that is held (`ada.1@kosmos.local`); the reserved-host and organisation rules apply as they do to any name.
- The name field's hint and the refusal message say that, instead of promising a first and a last name.

## 2026-11-28

### Userland builds run in their own Job, away from the site's secrets

- Split the sites app into three workloads over one image: the server (sessions and `dist`), `sites-sync` (reads each owner's HEAD with `git ls-remote` and creates a Job when it moved), and a per-build Job `sites-build-<owner>-<sha>` that runs `npm ci && npm run build`.
- The server no longer spawns a child process — it keeps the CMS's write token and the session secrets, while the build Job holds neither and is handed no remote, so a repository's build script can reach neither another site's repository nor the client secret.
- Narrowed the sites token to `read:repository`, minted beside the seeding token rather than reusing it.
- Added a `sites-sync` ServiceAccount and Role (create/get/list/delete Jobs) and NetworkPolicies for the controller and the builder pods.
- A Job mounts only its owner's subtree of the data volume, and `ttlSecondsAfterFinished` removes it; an unchanged commit is not rebuilt because the stamp is what the sync compares against.
- Added `tests/Integration/src/apps/sites/builder-isolation-test.sh`: the contract, plus a scratch repository built once, skipped while unchanged, and rebuilt after a new commit.

### QA a branch on the main checkout

- Added `make qa <branch>` (or `make qa BRANCH=<branch>`): releases the branch from a linked worktree, checks it out on the main checkout, rebuilds and rolls the sites image when the branch changes the server, publishes the platform site, and returns only once the page being served is the one the branch builds.
- Refuses to remove a worktree with uncommitted changes, and prints the local changes it carries across the switch rather than discarding them.
- Compares the served page by its inline modules and hashed assets: the sites service reports nothing when it rebuilds, and the copy is the CMS's, not this repository's.
- Added `tests/Integration/src/scripts/qa-branch-test.sh`, which runs the worktree half against a scratch repository.

## 2026-11-27

### Anyone can create an account

- Turned the header's inert Sign Up into a link to `/signup`, a form of the platform site. It asks for a name, gives that name an address (`first.last@kosmos.local`, then a middle initial, then a number), and shows the site the address will own — `first-last.kosmos.local`.
- The address is the login and the forge username is its local part: one identity, and no `@` where a username is expected.
- `POST /signup` validates the form with the platform's own hosts reserved, then **reserves the address** as a file on a volume the seeder also mounts — created exclusively, so two people cannot both be given it. The password is sealed with a key both pods carry; the portal holds no identity-provider credential at all.
- The [seeder](../src/apps/seeder/README.md) creates the account with the credential it already had, splits the display name into the two the profile asks for, and marks the request `created` or `failed`. The waiting page polls it and reports which — a failure is never answered with a different address.
- Deleting the `signup` client, its roles and its `signup-oauth` secret: the pod that builds and serves tenant repositories no longer holds anything that can administer the realm.
- Added `src/apps/seeder`: the platform seed on a one-minute CronJob under a namespace-scoped ServiceAccount, so an account created without a workstation still becomes a forge account, an organisation, a site, an ingress rule and a bucket.
- Made the seed safe to re-run: it reuses the stored forge token, writes `sites-sync` and restarts `sites` only when the account list changed, and skips a realm name that is not a safe hostname and argument.
- A site now answers on its **login** rather than its email's local part. `kosmos-admin`'s site moves from `admin.kosmos.local` to `kosmos-admin.kosmos.local`; the old repository, bucket and key are not pruned — `make purge` resets them.
- Added `node --test` unit tests for the ladder, the reservation, the sealing and the outcome, `bash -n` over every shell file in `make unit`, and a `signup.spec.js` e2e that signs up and waits for the account.

### One sign-in for every Kosmos hostname

- Set the `kosmos_cms` session cookie on the parent domain, so `kosmos.local` and `www.kosmos.local` share one sign-in; a bare host or an IP address keeps a host-only cookie.
- Cleared it through the same helper the issue path uses, so a sign-out on either hostname ends both.
- Asserted the cookie's own `Domain` and both sign-in directions in `portal-login.spec.js`, and taught `portal-signin-test.sh` the helper's shape.
- Recorded the reach in `src/apps/sites/README.md`: the cookie is identity only — authorisation stays per host.

### Signing out without leaving the page

- Turned the portal's `Sign out` into a button that opens `/logout` in a centred popup, so the page keeps its URL and scroll position the way `Sign In` already did.
- Followed the session rather than the window: the header swaps as soon as `/login/session` reports signed out, and the popup is closed only once the identity provider has sent it back.
- Kept single sign-out intact — the redirect still carries `id_token_hint` — and fell back to the old full-page navigation when the sign-out popup is blocked.
- Asserted the popup, the closed window and the preserved scroll in `portal-login.spec.js`, and the button and the fallback in `portal-signin-test.sh`.

## 2026-11-18

### Forgejo wears the Kosmos design system

- Repointed Forgejo's palette properties at the shared tokens: `src/apps/forgejo/theme/` holds a `custom/header` hook and a mapping stylesheet, and `scripts/set-config.sh` generates the variant tokens at apply time into the `forgejo-theme` ConfigMap, mounted under the custom root the image sets (`GITEA_CUSTOM=/data/gitea`).
- The variant and mode follow the choice made on the Kosmos site, carried by the `kosmos-theme` cookie on the shared parent domain — the same transport the Keycloak login theme reads.
- Restricted `app.ini` to `forgejo-auto`: the palette now comes from the tokens, so Forgejo's own theme picker would change nothing.
- Overrode the Fomantic buttons and the Chroma/CodeMirror palettes that were compiled against their own defaults, and made syntax highlighting follow the chosen mode rather than the operating system's.
- Added `tests/Integration/src/apps/forgejo/theme-configuration-test.sh` and extended the manifest test with the theme mounts.

### Keycloak wears the Kosmos design system

- Added `theme/login/` and `theme/account/`: `keycloak.v2` and `keycloak.v3` child themes that re-skin both identity surfaces, copying no upstream template.
- Generated the palette at apply time (`build.mjs --out`) into the `keycloak-theme` ConfigMap, mounted back out as `{login,account}/…`; the themes name no colour of their own.
- Mapped PatternFly 5's palette variables onto the tokens for the account console, so one mapping repaints a React application this project never opens.
- Read the `kosmos-theme` cookie on `auth.kosmos.local`, so the variant and its resolved mode follow the choice made on the site instead of the operating system.
- Pointed the realm at both themes in the template and, for an existing realm that import never rewrites, through `scripts/bootstrap.sh`, which rolls the deployment when the theme files change.
- Turned the theme static cache off: a stylesheet cached for 30 days left every theme change invisible to returning visitors.
- Added `tests/Integration/src/apps/keycloak/theme-configuration-test.sh`.

## 2026-03-25

### Consolidated credentials output target

- Rewired `make creds` to a single platform-level script (`src/scripts/show-credentials.sh`) that prints a consolidated credentials table for all app modules.
- Added secret-first with env-fallback credential reporting for WordPress admin/DB/Valkey, MariaDB root, Valkey admin, and Authentik PostgreSQL credentials.
- Added platform integration coverage (`tests/Integration/platform/consolidated-credentials-target-test.sh`) to lock Makefile wiring and output contract.
- Hardened Authentik bootstrap credential reporting to avoid exposing placeholder fallback (`CHANGE_ME*`) as usable login values; output now marks non-operational bootstrap credentials explicitly when not set in secret.

### Authentik login redirect-flow 404 fix

- Restored Authentik login entry behavior by deploying required worker runtime alongside the server workload in `src/apps/authentik/k8s/authentik.yaml`, preventing `/flows/-/default/authentication/?next=/` from returning 404.
- Added integration safeguards for runtime flow availability and worker manifest requirements under `tests/Integration/src/apps/authentik/`.

## 2026-03-24

### Authentik ingress discovery and apply env hardening

- Restored Authentik route discovery in Traefik by explicitly wiring ingress class in `src/apps/authentik/k8s/ingress.yaml`, preventing default Traefik 404 behavior for `https://authentik.kosmos.local`.
- Added Authentik env-template safeguards by introducing required `AUTHENTIK_BOOTSTRAP_TOKEN` and `AUTHENTIK_SECRET_KEY` entries in `.env.dist` (synced into `.env`) plus integration coverage to prevent future `make apply` failures from missing secret keys.
- Restored Authentik runtime availability by adding app-local PostgreSQL manifests (`src/apps/authentik/k8s/postgresql.yml` + `storage.yaml`), wiring explicit Authentik backend hosts for PostgreSQL/Redis, and tightening Authentik network policy egress so `https://authentik.kosmos.local` no longer returns Traefik `no available server`.

## 2026-03-23

### Authentik app onboarding and admin ingress hardening

- Added app-scoped Authentik module scaffolding under `src/apps/authentik/` with local manifests, script hook wiring, deny-by-default network policies, and baseline documentation.
- Added Authentik admin ingress at `authentik.kosmos.local` with TLS/websecure routing and internal-only service exposure (`ClusterIP`).
- Added integration coverage under `tests/Integration/src/apps/authentik/` for scaffold guardrails, ingress/routing contracts, and manifest hardening checks (including host-level exposure guards).

## 2026-03-21

### Manifest-managed persistent volumes per app

- Replaced platform-level storage orchestration with app-local Kubernetes storage manifests (`src/apps/<app>/k8s/storage.yaml`) for MariaDB, Valkey, OpenBao, and WordPress.
- Updated workload manifests to consume explicit app-local PVC resources and removed the obsolete platform storage script flow.
- Expanded integration coverage to validate per-app storage manifests, removal of legacy Makefile storage hooks, and end-to-end apply/test behavior.

## 2026-03-14

### Epic menu - account navigation, redirects, and registration lifecycle

- Updated Authentik launch behavior so `Kosmos WordPress` opens the public WordPress frontpage while preserving protected wp-admin SSO access via the dedicated admin tile.
- Finalized account-menu runtime behavior with placeholder-driven visibility: `User` resolves to front-end `/profile`, `Dashboard` resolves to Authentik dashboard, and `Account` remains non-clickable with stable submenu hierarchy.
- Enforced deterministic auth redirect contracts: login success lands at `https://authentik.kosmos.local/if/user/#/`, frontpage logout performs Authentik end-session and returns to `https://www.kosmos.local`, with generic recovery messaging for failure paths.
- Added theme-consistent profile UX refinements plus front-end registration flow with Authentik provisioning parity and post-registration auto-login to Authentik dashboard.
- Expanded deterministic coverage across menu mapping, security/redirect guardrails, non-JS profile/registration flows, and cross-app logout invalidation checks.

## 2026-03-12

### Epic login-2 - Frontpage menu login widget

- Added a frontpage menu login experience on `https://www.kosmos.local` using the pinned WP Menu Login integration, with logged-out controls (`username/email`, `password`, `registration`) and deterministic authenticated state rendering.
- Standardized authentication outcomes: successful login now redirects to `https://authentik.kosmos.local/if/user/#/`, logout returns users to `https://www.kosmos.local`, and registration links to the Authentik self-service flow.
- Hardened user-facing failure behavior with canonical generic messaging only, preventing credential/provider-detail leakage while preserving deterministic non-JS and server-rendered behavior.
- Expanded deterministic validation coverage across widget states, keyboard/focus and responsive behavior, redirect paths, failure classes, and guardrails ensuring `https://www.kosmos.local` remains publicly reachable.

### Epic menu - Primary navigation managed through WordPress menu data

- Added deterministic bootstrap management for `Primary Navigation` menu data (not hardcoded front-end markup) with ordered items: Sample Page, Platform, Pricing, Security, Contact, Account (`#`), User, Profile, Login | Logout, Register.
- Preserved admin-driven menu behavior while ensuring required baseline navigation is created idempotently and validated via automated checks.

## 2026-03-08

### Full platform backup and restore contract

- Added a canonical backup contract with repository-level `backups/<timestamp>/` output, one gzip artifact per tool, and deterministic artifact naming.
- Added per-tool Makefile targets (`backup-<tool>` and `restore-<tool>`) for data-layer, platform-state, and app services, with fail-fast restore validation using `BACKUP_DIR=...`.
- Added full orchestration targets `make backup-all` and `make restore-all BACKUP_DIR=...` with manifest output and dependency-safe restore order.
- Added automated contract validation in test flow to verify target availability, timestamped backup layout, one-artifact-per-tool output, and `.gitignore` coverage for `backups/`.
- Updated runbook documentation with full and per-tool backup/restore operations, compatibility aliases for WordPress commands, and destructive-restore maintenance-window guidance.

### WordPress backup and restore workflow

- Added `make wordpress-backup` to create timestamped WordPress recovery snapshots including database dump, full WordPress filesystem archive, and snapshot manifest metadata.
- Added `make wordpress-restore BACKUP=...` with fail-fast artifact validation and deterministic recovery for both WordPress files and MariaDB data.
- Updated operations documentation with backup/restore usage, included data scope, relative/absolute backup path behavior, and restore overwrite warnings.

## 2026-03-07

### WordPress OIDC bootstrap with Authentik

- Added deterministic first-boot installation and activation of WordPress `openid-connect-generic` from manifest-pinned metadata (source, checksum, SPDX evidence).
- Added automatic OpenID Connect Generic configuration against Authentik endpoints and WordPress callback URL, using environment-provided client credentials.
- Extended Authentik SSO bootstrap with a dedicated WordPress OAuth/OIDC application and provider, plus test coverage for provider/app presence and WordPress plugin configuration.
- Updated operator documentation and environment templates for new WordPress Authentik client variables.

## 2026-03-06

### Epic 02 - Unibiz-based creative marketing experience

- Added a deterministic Unibiz-based WordPress theming flow with a Kosmos child theme, tokenized visual system, and bootstrap versioning.
- Upgraded marketing IA/content with richer narrative pages (`home`, `platform`, `pricing`, `security`, `contact`), stronger CTA journeys, and managed menu migration rules.
- Added compliance controls for theme artifacts (license/provenance/checksum evidence) and deterministic plugin-policy enforcement.
- Added and expanded WordPress marketing validation coverage for routing/auth invariants, bootstrap idempotency, responsive behavior, and accessibility smoke checks.
- Updated operator runbook documentation for compliance gates, backup/recovery expectations, and Epic 02 maintenance workflow.

## 2026-03-04

### Epic 01 - WordPress marketing entrypoint and Nextcloud domain move

- Added a public marketing website entrypoint at `https://www.kosmos.local` served by WordPress through Traefik.
- Moved Nextcloud user entrypoint to `https://nextcloud.kosmos.local` while preserving authenticated product access behavior.
- Protected WordPress admin routes (`/wp-admin`, `/wp-login.php`) via Authentik while keeping public marketing pages unauthenticated.
- Added deterministic first-boot WordPress bootstrap for baseline theme/pages/navigation with persistence and idempotent reruns.
- Added migration/rollback and routing/auth/bootstrap validation coverage to the existing test workflow.
