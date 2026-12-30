# Record of Processing Activities (Art. 30)

> **Status:** DRAFT — pending legal review.
> **Controller:** [controller.md](controller.md). **Lawful bases:**
> [lawful-bases.md](lawful-bases.md). **Retention and enforcing mechanisms:**
> [retention-schedule.md](retention-schedule.md).

## Contractual requirement (Art. 13(2)(e))

Creating a Talos Cloud account requires a name, the issued login address
(`first.last@talos-cloud.local`), a recovery email address and a password. Providing
that data is a contractual requirement to enter the service contract and to keep
the account; without it the account cannot be created or provided. The issued
address is suggested from the name and editable by the person before submission;
the recovery address is the person's own.

## Activities

**Hosting provider.** Every activity runs on infrastructure operated by the
hosting provider recorded in `talos-cloud-core.compliance_profile.hosting_launch_scope`
(**operator confirmation pending** — `TODO(operator)`). The provider's role,
location, transfer mechanism and DPA are unresolved in
[processors-and-transfers.md](processors-and-transfers.md); recipient and
transfer statements inside an activity cover only the self-hosted software
components until that classification is confirmed.

### 1. Identity and authentication — Keycloak

- **Purpose:** create and authenticate accounts, single sign-on across the suite,
  group membership and authorisation, second-factor enrolment.
- **Data subjects:** members (including platform administrators).
- **Personal data:** username (the issued address `first.last@talos-cloud.local`),
  recovery email address, first and last name, groups (`talos-cloud-users`,
  `talos-cloud-admins`, organisation groups), realm roles, `enabled`, `emailVerified`,
  password hash, TOTP secret when enrolled, required actions, creation timestamp,
  OIDC sessions. Terms acceptance version and timestamp (`terms_version`,
  `terms_accepted_at`) are planned to be stored as Keycloak attributes in S3
  Task 2 — not persisted today (the sign-up validates the checkbox only).
- **Lawful basis:** Art. 6(1)(b) contract.
- **Recipients / processors:** the self-hosted OIDC clients (`nextcloud`,
  `forgejo`, `oauth2-proxy`, `sites`) receive identity claims; the internal
  `sites-sessions` service writes account attributes. Hosting provider: external
  recipient, role/DPA `TODO(operator)` — see
  [processors-and-transfers.md](processors-and-transfers.md).
- **Third-country transfers:** none.
- **Retention:** account data while the account exists; self-service deletion is
  executed 24 hours after a confirmed request
  (`DELETION_DELAY_SECONDS = 24 * 60 * 60`, 86 400 s, `src/apps/sites/deletion.js`).
  **Exception:** the platform administrator and accounts owning cached Forgejo
  tokens are refused self-service deletion (`deletionPolicy` in
  `src/apps/sites/server.js`) and retained until the operator procedure handles
  them (S4 Task 6); the same operator procedure applies to realm-declared
  accounts (published in `.declared`). Sessions idle out after 30 minutes
  (`ssoSessionIdleTimeout: 1800`); Keycloak events 90 days once enabled (S7/S6).
- **Security measures:** Keycloak password hashing and built-in TOTP; group-based
  authorisation; TLS terminated at Traefik; secrets in Kubernetes Secrets; the
  shared PostgreSQL is reached over in-cluster plain TCP (accepted risk reviewed
  in S7 Task 4).

### 2. Portal sign-up and sessions — sites

- **Purpose:** reserve an issued address, queue account creation for the seeder,
  hold the portal and CMS session; terms acceptance recording is planned in S3
  (not persisted today).
- **Data subjects:** applicants and members.
- **Personal data:** name, issued email, recovery email, sealed password (sealed
  with the shared `signup-key`, deleted by the seeder when read), request status
  and timestamps; server-side session record (login, email, OIDC subject and
  session id, group claims, owner slug, ID token, issue time);
  cookies (`talos_cloud_cms`, `talos_cloud_cms_state`, `talos_cloud_login_state_*`,
  `talos-cloud-theme`).
- **Lawful basis:** Art. 6(1)(b) contract (steps requested before entering the
  contract and performance of it).
- **Recipients / processors:** the in-cluster seeder reads the request and
  provisions Keycloak, Forgejo, Nextcloud and Garage. Hosting provider: external
  recipient, role/DPA `TODO(operator)` — see
  [processors-and-transfers.md](processors-and-transfers.md).
- **Third-country transfers:** none.
- **Retention:** today the request file keeps name, recovery, issued address and
  status after creation (the sealed password is deleted by the seeder); the
  `{status, at}` minimisation and sweep are planned in S4 Task 2 and S6 Task 4
  (default 24 hours — gap); the server-side session record expires after 30
  minutes (`TOKEN_TTL_MS = 30 * 60 * 1000`); cookies per
  [retention-schedule.md](retention-schedule.md).
- **Security measures:** address reservation with `O_EXCL` files; sealed password;
  signed `HttpOnly`/`Secure`/`SameSite=Lax` cookies; Origin check
  (`trustedWriteOrigin`); rate limits (`src/apps/sites/ratelimit.js`).

### 3. Drive and collaboration — Nextcloud + Garage

- **Purpose:** file storage for each member (drive in the member's
  `<uuid>-default` bucket, reached through the S3 gateway and mounted via
  `files_external`) and the groupware apps baked into
  the Nextcloud image (Calendar, Contacts, Mail, Deck, Tasks, Notes, Forms,
  Polls, Appointments, Collectives, Tables, Cospend, Memories, Passwords,
  LibreSign, Whiteboard, Talk and related apps). Document editing runs through
  the self-hosted Euro-Office document server (`office.talos-cloud.local`, Nextcloud
  Office connector); real-time collaboration runs through the self-hosted
  Whiteboard websocket server (`whiteboard.talos-cloud.local`) and the Talk
  high-performance backend/SFU and TURN services (`signaling.talos-cloud.local`).
- **Data subjects:** members and the people they share with.
- **Personal data:** OIDC account (uid = username, display name, email, groups),
  profile and settings, files and object metadata, quotas, group folders, shares,
  comments and activity, calendar/contact/mail/deck/notes/forms/polls/tables and
  other app data, LibreSign documents and certificates, Talk conversation
  records; document editing adds the Euro-Office cache of documents currently
  open and runtime state on the hostPath volume `storage/euro-office`, and the
  `eurooffice` database. Whiteboard edits and recordings and Talk signaling and
  media pass through their self-hosted services; boards and conversations are
  stored in Nextcloud.
- **Lawful basis:** Art. 6(1)(b) contract.
- **Recipients / processors:** self-hosted Nextcloud, the S3 gateway (Garage in
  local/demo, Hetzner Object Storage in staging/prod), the shared
  `nextcloud` database, Valkey cache, the Euro-Office document server
  (`office.talos-cloud.local`, database `eurooffice`, hostPath PV
  `storage/euro-office`), the Whiteboard websocket server
  (`whiteboard.talos-cloud.local`) and the Talk HPB/SFU/TURN services
  (`signaling.talos-cloud.local`). Hosting provider: external recipient, role/DPA
  `TODO(operator)` — see [processors-and-transfers.md](processors-and-transfers.md).
- **Third-country transfers:** none.
- **Retention:** while the account exists; account removal (PR #60) deletes the
  account, its external mount and `oc_comments` rows. The Whiteboard and Talk
  services keep no persistent store of their own (emptyDir scratch cleared with
  the pod; abandoned TURN allocations expire after two minutes); boards and
  conversations follow the Nextcloud retention. Documented residuals — Nextcloud
  audit log, files already shared with recipients, federated shares and some Talk
  conversation records — are tracked in S4 Task 5.
- **Security measures:** OIDC login (`user_oidc`); per-account bucket isolation;
  10 GiB per-bucket quota; file access control; group folders; TLS through
  Traefik.

### 4. Mail — Nextcloud Mail, Inbuxa (staging/prod) and smtp4dev (local)

- **Purpose:** the Talos Cloud mailbox (Nextcloud Mail against the self-hosted
  Inbuxa in staging and prod, against the local smtp4dev in `local`), platform
  notification email (account, share, forge and tester messages), and members
  connecting their own external IMAP/SMTP accounts in Nextcloud Mail.
- **Data subjects:** members; tester applicants (see activity 7).
- **Personal data:** email addresses, message content, mailbox and account
  settings (stored encrypted in Nextcloud), delivery metadata; in staging and
  prod the self-hosted Inbuxa keeps mailbox metadata in its `inbuxa` database
  on the shared PostgreSQL and message blobs in the Hetzner Object Storage
  bucket `talos-cloud-<env>-inbuxa-blobs`; for member-added accounts the
  configured IMAP/SMTP server, port, username and encrypted password, and the
  message content synced from that provider.
- **Lawful basis:** Art. 6(1)(b) contract for the Talos Cloud mailbox, service notices
  and member-added accounts the member connects (the member instructs the
  connection; `TODO(operator/legal)` confirm the framing); the tester-list
  confirmation mail rests on the consent in activity 7.
- **Recipients / processors:** Talos Cloud mailbox — the self-hosted Inbuxa in
  staging and prod (`mail.<domain>:465`, IMAPS 993 / submissions 465; metadata
  in the `inbuxa` database, message blobs in the Hetzner Object Storage bucket
  `talos-cloud-<env>-inbuxa-blobs`) and the self-hosted smtp4dev service in
  `local` (in-memory, local only); no external mail provider is configured by
  Talos Cloud. Member-added accounts — the external IMAP/SMTP provider the
  member configures; Nextcloud (and the export path,
  `src/apps/nextcloud/README.md` "User data export") connects to the server the
  member names. That provider is chosen by the member, not a Talos Cloud
  processor. Hosting provider (including the Inbuxa Object Storage bucket):
  external recipient, role/DPA `TODO(operator)` — see
  [processors-and-transfers.md](processors-and-transfers.md).
- **Third-country transfers:** Talos Cloud mailbox — none confirmed while the
  hosting location is unverified: Inbuxa's message blobs sit in Hetzner Object
  Storage on the hosting provider, whose location is `TODO(operator)` in
  [processors-and-transfers.md](processors-and-transfers.md); confirm it is in
  the EEA before relying on the absence of a transfer. Any external mail
  provider must be added to [processors-and-transfers.md](processors-and-transfers.md)
  first. Member-added
  accounts — if the member chooses a provider outside the EEA, the data flows
  between Nextcloud and that provider on the member's instruction;
  `TODO(operator/legal)` record the transparency wording and the transfer note
  in the processor register before relying on it.
- **Retention:** Nextcloud Mail data while the account exists, removed with the
  account; the seeder deletes the member's Inbuxa mailbox before the realm user;
  smtp4dev message store is in memory and cleared on restart (local only).
- **Security measures:** smtp4dev runs only where `ENVIRONMENTS=local`; members
  and the `no-reply` sender authenticate to Inbuxa with app passwords
  (`x:AppPassword`), members' credentials stored encrypted in Nextcloud Mail and
  the sender's app password distributed through `sites-mail` (Sites, Nextcloud),
  the Keycloak realm and Forgejo; the Inbuxa Admin console sits behind the
  talos-cloud-admins gate and signs in through Keycloak SSO once the cutover
  flags are set; the retired derivation key (`INBUXA_MAIL_DERIVATION_KEY`) is
  ignored.

### 5. Git forge — Forgejo

- **Purpose:** code hosting, organisations, repositories, issues and reviews,
  access tokens and SSH keys; member and organisation websites source.
- **Data subjects:** members and organisation members.
- **Personal data:** forge user (`username` from the login's local part, `email`
  = recovery address, administrator flag from `talos-cloud-admins`, OIDC source),
  personal organisation `<user>-org`, repositories (`<user>/site`, org
  `<org>/website`), commits and issues, access tokens, SSH keys.
- **Lawful basis:** Art. 6(1)(b) contract.
- **Recipients / processors:** self-hosted Forgejo and the shared `forgejo`
  database; hosting provider: external recipient, role/DPA `TODO(operator)` — see
  [processors-and-transfers.md](processors-and-transfers.md).
- **Third-country transfers:** none.
- **Retention:** while the account exists; `forgejo admin user delete --purge`
  removes the user, repositories and organisations on account removal (PR #60).
- **Security measures:** OIDC only (`ENABLE_INTERNAL_SIGNIN=false`); group-derived
  administration; TLS through Traefik.

### 6. Member websites and CMS — sites, Astro, Decap

- **Purpose:** host personal and organisation websites, edit them through the
  CMS backed by the Forgejo repository, build and serve the static sites.
- **Data subjects:** members, organisation members and site editors.
- **Personal data:** site content and media in the site repository, build state
  and caches, site sync records, ingress and hostname configuration, session
  identity, CMS editor data.
- **Lawful basis:** Art. 6(1)(b) contract.
- **Recipients / processors:** Forgejo holds the repository; the sites builder
  builds it in-cluster; hosting provider: external recipient, role/DPA
  `TODO(operator)` — see [processors-and-transfers.md](processors-and-transfers.md).
  Decap CMS is served from the site's own `/admin/decap-cms.js` (vendored
  `decap-cms@3.17.3`, S8); no third-party request.
- **Third-country transfers:** none (Decap CMS vendored locally, S8; hosting
  provider confirmation pending as above).
- **Retention:** while the account exists; account removal removes the owner's
  site tree, build jobs and caches (PR #60).
- **Security measures:** per-owner site isolation and build Jobs; signed cookies;
  Origin checks on writes; TLS through Traefik.

### 7. Tester sign-up list — `talos-cloud-core.tester_signups`

- **Purpose:** record interest in the tester launch and send the confirmation
  mail.
- **Data subjects:** tester applicants (not necessarily account holders).
- **Personal data:** email address, `created_at`, `notified_at`, `claimed_at`.
  Consent timestamp/version (`consent_at`, `consent_version`) and an unsubscribe
  mechanism are planned in S3 Task 4 — not captured today (gap).
- **Lawful basis:** Art. 6(1)(a) consent (Art. 7) — **contingent on S3 Task 4**:
  today the form collects only an email address with no consent control and no
  unsubscribe; until S3 Task 4 lands the list cannot demonstrate consent
  (`TODO(operator/legal)`: decide whether to pause the form or change the basis).
- **Recipients / processors:** self-hosted SMTP transport (smtp4dev locally);
  hosting provider: external recipient, role/DPA `TODO(operator)` — see
  [processors-and-transfers.md](processors-and-transfers.md).
- **Third-country transfers:** none.
- **Retention:** default 12 months (proposed; operator confirms) enforced by the
  S6 Task 3 sweep; currently stored indefinitely (gap).
- **Security measures:** row stored in the `talos-cloud-core` database; request
  throttled; no other fields collected.

### 8. Backups and restores — `make backup`

- **Purpose:** disaster recovery and continuity of the service.
- **Data subjects:** all members and testers (full copies).
- **Personal data:** `postgres.dump` (all databases, including identity, forge,
  Nextcloud and tester rows), `forgejo-data.tar`, `nextcloud-data.tar`,
  `garage-data.tar` (drive and buckets), `garage-secrets.json`,
  `s3-gateway-state.tar` and `s3-gateway-secrets.json`, `MANIFEST`.
- **Lawful basis:** Art. 6(1)(f) legitimate interest (service continuity and
  security — see the assessment in [lawful-bases.md](lawful-bases.md)).
- **Recipients / processors:** hosting provider (infrastructure holding the host
  path), role/DPA `TODO(operator)` — see
  [processors-and-transfers.md](processors-and-transfers.md); written to
  `storage/backups/<UTC>/` (gitignored) by `src/scripts/backup.sh`.
- **Third-country transfers:** none.
- **Retention:** default 30 days (proposed; operator confirms) pruned on every
  `make backup` (S6 Task 1); currently manual and unbounded (gap). Erased data
  persists in backups until rotation (S4 Task 4).
- **Security measures:** one run at a time under a Lease; access restriction to
  be added in S7 Task 3 (directory `0700`, files `0600`); the archive holds
  secrets and must be protected accordingly.

### 9. Security and audit logs

- **Purpose:** security monitoring, accountability and breach detection.
- **Data subjects:** members, administrators and visitors (technical log data).
- **Personal data:** Keycloak authentication and admin events (enabled in S7
  Task 1); the portal audit record for deletion, export and rectification
  requests — timestamp, actor, subject, action and outcome, no passwords or tokens
  (implemented in S7 Task 2); seeder job logs; container/pod logs.
- **Lawful basis:** Art. 6(1)(f) legitimate interest (security — see
  [lawful-bases.md](lawful-bases.md)).
- **Recipients / processors:** logs stay in the cluster; no log collector
  (SigNoz) is deployed; hosting provider: external recipient, role/DPA
  `TODO(operator)` — see [processors-and-transfers.md](processors-and-transfers.md).
- **Third-country transfers:** none.
- **Retention:** Keycloak events 90 days once the S6 Task 2 expiry is set
  (`eventsExpiration`); portal audit record 12 months (proposed, swept by S6
  Task 7); pod logs per cluster log rotation (S6 Task 6).
- **Security measures:** access limited to platform operators/administrators;
  usage statistics are recorded separately (activity 12).

### 10. Deletion and export request queues — sites + seeder

- **Purpose:** handle erasure (Art. 17) and portability (Art. 20) requests and
  record their state.
- **Data subjects:** requesting members.
- **Personal data:** pending deletion request (`login`, `slug`, `sub`, status,
  timestamps, address hashes) for the 24-hour grace window; the deleted
  tombstone is minimised to hashed slug and login keys, status, `deletedAt` and
  address hashes (no plain login or slug); export request, result and archive
  files (the archive contains `account.json` with terms acceptance and tester
  records, the website git bundle, Nextcloud data, mail and storage buckets;
  Nextcloud tables are retrieved separately as `nextcloud-tables.zip` by the
  DSAR operator procedure over the verified privacy channel).
- **Lawful basis:** Art. 6(1)(b) contract (performing the member's request) and
  Art. 6(1)(f) for the accountability record; counsel may prefer Art. 6(1)(c)
  where a legal obligation to handle requests applies.
- **Recipients / processors:** the in-cluster seeder builds and executes; the
  portal streams a finished export once to its owner. Hosting provider: external
  recipient, role/DPA `TODO(operator)` — see
  [processors-and-transfers.md](processors-and-transfers.md).
- **Third-country transfers:** none.
- **Retention:** export request, result and archive files 24 hours
  (`TTL_MS = 24 * 60 * 60 * 1000` = 86 400 000 ms in
  `src/apps/sites/export.js`; immutable request files removed by
  `export_cleanup`); deletion tombstones 30 days.
- **Security measures:** signed session for the portal; one-time download token;
  immutable atomic request files on the shared volume.

### 11. Operator compliance profile — `talos-cloud-core.compliance_profile`

- **Purpose:** record the controller's legal identity and data-protection
  decisions used by this register set and the legal pages.
- **Data subjects:** the controller's contact persons (business contact data).
- **Personal data:** the eleven compliance inputs in
  [README.md](README.md), including contact email, reviewer and imprint
  representative details; `updated_at`, `updated_by` (administrator login).
- **Lawful basis:** Art. 6(1)(f) legitimate interest (operating the service
  compliantly); Art. 30 requires the record itself.
- **Recipients / processors:** self-hosted `talos-cloud-core` database; hosting
  provider: external recipient, role/DPA `TODO(operator)` — see
  [processors-and-transfers.md](processors-and-transfers.md).
- **Third-country transfers:** none.
- **Retention:** while the platform operates; updated in place.
- **Security measures:** admin-only backoffice with origin check, rate limit and
  parameterised SQL (PR #65).

### 12. Page-view usage statistics — `talos-cloud-core` usage tables

- **Purpose:** measure how the platform and its applications are used over time
  (page views and distinct daily visitors per host and path) to operate, secure
  and improve the service.
- **Data subjects:** members (signed-in views attributed by login) and visitors
  (anonymous aggregate).
- **Personal data:** signed-in views carry the member login, host, path, day and
  timestamp; signed-out views carry a daily-rotated HMAC of the client IP that
  cannot be reversed and does not persist across days; no IP address is stored.
  Raw views (`page_views`) and daily visitor hashes (`usage_visitors`) are kept
  30 days; the daily rollups (`usage_daily`, `usage_visitor_days`) hold counts —
  `usage_daily` also keeps the member login and per-member daily view counts for
  the report; requesting account deletion erases the member's raw views,
  per-member rollup rows and daily visitor hashes, and later views are recorded
  anonymously.
- **Lawful basis:** Art. 6(1)(f) legitimate interest (service operation and
  improvement; see [lawful-bases.md](lawful-bases.md), assessment E).
- **Recipients / processors:** stored in the in-cluster `talos-cloud-core` PostgreSQL;
  readable only by members of `talos-cloud-admins` through `/backoffice/usage`. No
  third-party analytics or tracking service is involved. Hosting provider:
  external recipient, role/DPA `TODO(operator)` — see
  [processors-and-transfers.md](processors-and-transfers.md).
- **Third-country transfers:** none.
- **Retention:** raw views and daily visitor hashes 30 days (pruned by the
  portal's hourly finalise step); daily rollups (views, finalised visitor
  counts and the per-member daily counts in `usage_daily`) kept for the report;
  requesting account deletion erases the member's rows before scheduling the
  removal, and later views stay anonymous.
- **Security measures:** admin-only backoffice route behind the session gate;
  first-party only, no cookies or tracking scripts; visitor hash keyed with the
  dedicated usage-hash secret (`sites-usage`, not the session signing key) and
  rotated by UTC day.
