# Seeder

Runs the platform seed inside the cluster, once a minute, so an account that
appears in the realm becomes everything it owns: a forge account, `<login>-org`,
`<login>/site` seeded from the template, the `sites-users` ingress rule, the
`sites-sync` entry, the storage bucket through the S3 gateway, and the pre-provisioned Nextcloud account
with its drive mounted on that bucket.

It exists because a sign-up happens with nobody at a workstation, and
`make seed` is the only thing that knows how to provision an account. Rather than
write a second provisioner, the same idempotent script runs here.

## Sign-up

A sign-up on the portal is a file it writes onto the volume this CronJob also
mounts (`/data/signup/requests/<address>.json`). Before the seed reconciles the
realm, it processes them: the password is opened with the `signup-key` both pods
carry, the account is created in `talos-cloud-users`, and the request is marked
`created` or `failed` — which is what the waiting page reports. The realm has
then changed, so the same run provisions everything the account owns.

The portal cannot do this itself: it holds no credential that can administer the
realm, deliberately, because it is the pod that builds and serves tenant code.

When the request came from an external provider, it also carries
`identity: {provider, sub, email}`. The seeder checks the provider alias and
subject and that the email matches the recovery address, then creates the
account and adds the provider subject as a federated identity
(`users/<id>/federated-identity/<provider>`). If linking fails the half-made
user is removed and the next pass retries. A retry that finds the account with
the same subject already linked treats the request as created.

## Social identity providers

The same catalogue the portal reads from `sites-social` becomes Keycloak
identity providers in this run: one per configured provider, using the
`talos-cloud social login` first-login flow. That flow only accepts an existing
account (detect existing broker user) and links it automatically when the
provider verified the address (auto-link); it creates no account. `trustEmail`
follows the catalogue's `emailVerification`: a provider that only shares
verified addresses is trusted, a claim-carrying provider must assert
`email_verified`. A provider removed from the catalogue is removed from the
realm, and an incomplete flow leaves the providers untouched.

Locally `sites-social` carries a `stub` section: the seeder creates the
`social-stub` realm on this Keycloak, its `talos-cloud-social` client and two test
accounts (`social1@example.com`, `social2@example.com`, password = the
address), and points every provider at it. That is how the social buttons and
the sign-in broker work in local and e2e without a third-party application.

## Inbuxa and console clients

The seed reconciles the Keycloak clients the mail console and the seeder use:
the `oauth2-proxy` admin-panel client gains the `mail-admin.<domain>` callback
and origin, the public PKCE `inbuxa-admin` client prepares the console's
sign-in, and the confidential service-account `inbuxa-seeder` client lets the
seeder mint a client-credentials token for Inbuxa. Both Inbuxa clients carry
the custom `inbuxa` audience on access tokens. When
`OAUTH2_PROXY_CLIENT_SECRET` is absent from the seeder env the existing client
secret is read from the Keycloak Admin API and kept (or from the
`oauth2-proxy-secrets` Secret when the client is missing); if neither yields
one the seed warns and leaves the client alone. The `inbuxa-seeder` client
secret is left to Keycloak and written to the `inbuxa-seeder` Secret
(`client-id`, `client-secret`, `issuer`), which the Inbuxa reconcile consumes
as its JMAP bearer token (falling back to Inbuxa password PKCE while the domain
keeps the internal directory).

## Account data exports

A member can ask the account page for a copy of their data. The portal writes an
immutable request to `/data/export/requests/<slug>.<requestId>.json` on the
volume both pods mount; this CronJob builds only the newest request for that
slug (by `requestedAt`, then request id), marks it `preparing`, builds
`/data/export/archives/<slug>-<requestId>.zip` and marks it `ready`. A
replacement request gets its own immutable file and removes the previous one; a
concurrent racing body that loses the newest-wins selection is never built and
is removed by the 24-hour sweep. Request, result and archive files older than
24 hours are removed by the sweep. The archive contains `manifest.json`,
`account.json` (the Keycloak login, recovery address, groups, terms acceptance
and tester records — no credentials), `website.bundle` (the member's
`<user>/site` repository), `nextcloud/` (`occ user:export` from `user_migration`),
`mail/` (the Mail account read over IMAP and saved as raw `.eml` files) and
`storage/` (every bucket in the member's `<uuid>-` namespace, copied through the
S3 gateway with a temporary read-only key that expires after an hour and is
deleted on the success path). `manifest.json` records any content the automated export omits and why:
`nextcloud/tables` is retrieved as `nextcloud-tables.zip` by the DSAR operator
procedure (`docs/legal/dsar-procedure.md`), and `mail_account` settings are
replaced by the IMAP `mail/` export. The portal streams the archive once and
removes it; an archive left for 24 hours; a build stuck in `preparing` for two
minutes is reported failed so the member can retry. A failure leaves no partial
archive and records the reason so the page can offer a retry. Staging happens in
the seeder pod's size-limited `/tmp` emptyDir, and the
Nextcloud pod's export temp is its own size-limited `/tmp` emptyDir; the staged
and final archive sizes are bounded by `EXPORT_MAX_BYTES` (1 GiB by default), so
a large bucket cannot fill the shared volume. In local the smtp4dev inbox is one
shared catch-all, so the exporter filters those messages by the member's
address; a real IMAP server isolates each mailbox and is exported whole.

Why here and not in the portal: the seeder already holds the credentials and
`kubectl exec` access to every service, while the portal deliberately holds none
and is the pod that serves tenant code. The mail export is IMAP, using the
server configured in the member's Nextcloud Mail account (`smtp4dev:1143` in
local, a real mail server elsewhere), so no code path depends on smtp4dev's own
API or database.

## Account removal

The portal writes a pending removal request
(`/data/deletions/<sha256(slug)>.pending.json`) after a member types
`delete my account` on `/account`; it carries a `dueAt` 24 hours out. The
filename uses the hashed slug, never the plain slug. When the seeder finishes
the removal it rewrites that pending record as an immutable tombstone
`/data/deletions/<sha256(slug)>.<requestId>.json` carrying only the hashed
slug/login keys and address hashes; a replacement request cannot race a
tombstone cleanup. On the first run after that time this CronJob removes the
account and all its data, idempotently and in this order: the Nextcloud account
and its external mount (comments tables first, then `occ user:delete`), the
Forgejo account (`--purge`, including repositories and organisations), every
bucket in the member's `<uuid>-` namespace through the S3 gateway (emptied with
`aws-cli`, then deleted together with its keys and `s3-member-<slug>` Secret),
the site data and
git cache, the sign-up reservation, and finally the Keycloak user. The pass
stops at the first step that fails, leaving the request pending for the next
run; no later destructive step runs until it succeeds, and the realm user is
removed last.

Storage cleanup proves ownership before touching anything: the default bucket
needs the seeded key's grant, other namespace buckets need the unique ownership
marker's grant, and only keys that are unique by id and confined to those owned
buckets are deleted. An unproven namespace bucket leaves the removal incomplete
without deleting anything, preserving the ownership evidence for manual
resolution; credential keys are removed before their bucket so a failed bucket
delete cannot orphan them. Sign-in is disabled at the identity provider first, while the identity stays
disabled for retries, so the member cannot sign back in and re-provision the
Nextcloud account after it is deleted; Nextcloud absence is verified again
before the realm user is removed. A single-user Nextcloud mount is deleted
rather than made global, and a shared mount only loses the departing user's
applicability; a missing Nextcloud deployment keeps the request pending because
its retained volume may still hold data. Storage cleanup persists verified key ids in `.storage-<slug>.json` across
retries, revalidates buckets before and after removing evidence, and deletes
keys only by their proven id rather than by name. Before deleting site data the seeder pauses `sites-sync`, drains the
owner's build Jobs, removes the owner tree and cache, and verifies they stay
absent; sync resumes after the user list is updated. `deletions` and
`signup` are reserved slugs so no account directory shadows a control directory.
The platform administrator login, every account that owns a cached seeder
token, and every realm-declared account are refused by both the portal and the
seeder (the seeder resolves the token owners through Forgejo and publishes them
in `.token-owner`, and publishes the realm-declared logins in `.declared`),
because purging one would remove the Forgejo admin whose cached tokens the seed
reuses, the platform organisation it owns, or a realm fixture. Declared accounts
must be removed through the operator procedure below after removing their
declaration from `.env` / the realm template; the reconciler therefore does not
rely on an expiring tombstone to keep them deleted.

When removal completes, the request file is rewritten as a minimised tombstone
(`status: "deleted"` with `deletedAt`, `slugHash`, `loginHash` and the hashed
`emailHashes` only — no plain login or slug) and the tombstone is kept for 30
days before the sweep removes it. `make seed` reads the same directory at
`<project>/storage/sites/deletions` and cleans the sign-up reservation from the
sibling `signup` directory. A later removal confirmation from a new account with
the same address writes a new request file; sign-up itself does not.

## How it runs

| Piece       | File                     | What it does                                                                                    |
| ----------- | ------------------------ | ----------------------------------------------------------------------------------------------- |
| CronJob     | `k8s/cronjob.yaml`       | `*/1 * * * *`, `concurrencyPolicy: Forbid`, stops a run after 10 minutes                        |
| RBAC        | `k8s/rbac.yaml`          | namespace-scoped: pods + `pods/exec`, secrets, configmaps, deployments, statefulsets, ingresses |
| Credentials | `scripts/set-secrets.sh` | the values `make seed` reads from `.env`, as Secret `seeder-env`                                |
| Image       | `Dockerfile`             | the seed, the site template and the platform project, on Alpine with `kubectl`                  |

The seed is safe to re-run: it changes nothing when the realm and the cluster
already agree, and it restarts `sites` only when the accounts it serves have
changed. `make seed` on the workstation and this CronJob are the same script,
and the `platform-lock` Lease serialises them: a workstation run waits for it and
the CronJob skips a pass it cannot take, so export cleanup, temporary keys and
archive staging are never shared by concurrent runs.

## Why the cluster is trusted with this

The seed reaches Forgejo, Keycloak, the S3 gateway and Nextcloud by `kubectl exec` into their pods,
and writes the `sites-sync` Secret, the `sites-users` Ingress and the `sites`
deployment. That is a namespace-wide privilege. It is deliberately _not_ given to
the `sites` pod, which builds and serves untrusted user sites: the front door and
the provisioner are separate concerns, and only the provisioner holds credentials.

### The secret grant is namespace-wide, on purpose

`k8s/rbac.yaml` grants get/list/create/update/patch on **every** Secret in
`talos-cloud`, with no `resourceNames`. That is wider than the seed needs for any one
run, and it is recorded here rather than narrowed (2026-11-29):

- `list` cannot be scoped. A rule with `resourceNames` lists nothing it does not
  name, so narrowing any part of this would have to drop `list` — and the seed
  reads the Secret it is about to update before deciding whether to restart a pod,
  which is a read by name, not a list.
- The set is not stable. The seed writes `keycloak-db-credentials`,
  `keycloak-bootstrap-credentials`, `oauth2-proxy-secrets`, `decap-oauth`,
  `inbuxa-seeder`, `sites-sessions`, `sites-sync`, `sites-users`,
  `postgresql-credentials` and the Traefik basic-auth Secret, and reads several
  more. A `resourceNames` allowlist
  would fail **closed** the next time an app adds one — and it would fail inside a
  CronJob whose output nobody is watching, which is how a seed stops silently.
- The failure a `resourceNames` list prevents is already prevented elsewhere: the
  seed runs as its own ServiceAccount, its Role is namespaced to `talos-cloud`, and the
  pods it execs into are the ones it provisions.

An honest narrowing would be a separate ServiceAccount per app with a Role bound
to that app's Secrets — worth doing when there is more than one provisioner. Until
then this is the documented boundary, and `k8s/rbac.yaml` carries the same note
beside the rule.

## Not in scope

Email verification and captcha: every account is created with `emailVerified:
true`, and no captcha stands in front of the form. The sign-up route itself _is_
throttled — the portal answers `429` after five requests a minute from one client
(`SIGNUP_LIMIT`, `src/apps/sites/ratelimit.js`), which bounds both the disk and the
realm. Keycloak points at smtp4dev in local and at Inbuxa in staging and prod,
which is what makes the password-reset link work in both. Verification and a
captcha are still owed before a public deployment.

## Mailboxes

In the environments that run Inbuxa (staging and prod), the seed reconciles one
Inbuxa mailbox per realm member through its admin API (`/jmap`, bearer tokens
only). It authenticates with the `inbuxa-seeder` Keycloak service-account token
and falls back to Inbuxa's own password PKCE sign-in at `/api/auth` as
`admin@<domain>` while the domain keeps the internal directory; an
already-issued token stays valid in the pass that switches the directory
(Inbuxa DIR-8). It reconciles the Keycloak OIDC directory (`x:Directory` of
type `Oidc`, audience `inbuxa`, claims `preferred_username`/`name`/`groups`
with `usernameDomain=<domain>`), pre-creates the passwordless Admin
`service-account-inbuxa-seeder@<domain>` account, and only points
`Domain.directoryId` and the server-default `x:Authentication.directoryId` at
the directory when `INBUXA_DIRECTORY_SSO=1` is set (default `0`/off; `0` sets
both back to `null` as rollback). It creates
missing member accounts on the internal directory with a random primary
password nobody holds, and without a password credential on an OIDC domain
(Inbuxa refuses one on an external directory, DIR-13), and reconciles each
member's role from `talos-cloud-admins` membership (Admin for its members, User
for others; only `roles` is patched, app-password credentials are untouched).
An unreadable Keycloak admin token or group list leaves existing roles
unchanged, creates any missing mailboxes as `User`, and lets the mailbox pass
continue with a warning naming the failure. Each member's provisioned Nextcloud Mail account authenticates
with an Inbuxa app password (`x:AppPassword`): the server generates the secret
once, the seeder tags the credential with a description fingerprint of the
stored value, and stores the secret encrypted in the member's provisioned Mail
account. A rerun converges on the matching credential or rotates when the
stored value cannot be verified, then destroys stale credentials with the same
label. The old derivation-key scheme (`INBUXA_MAIL_DERIVATION_KEY`) is retired;
existing mailboxes keep their primary password and converge to an app password
on the next pass. It also reconciles the domain's `publishRecords` on every
pass, because `--seed` only runs against a new store. Account removal deletes
the mailbox before the Keycloak user. The operator cutover, verification,
rollback, break-glass and retired-SOPS-values cleanup are in
[`docs/runbooks/inbuxa-sso-cutover.md`](../../../docs/runbooks/inbuxa-sso-cutover.md).

The same app-password helper creates the no-reply sender credential and
distributes it: the seeder writes the `sites-mail` Secret (host, port, secure,
user, password), updates the Keycloak realm's `smtpServer` password through the
Keycloak Admin API, and rolls Sites, Forgejo and Nextcloud when the Secret
changes. Forgejo reads `GITEA__mailer__PASSWD` from `sites-mail`; Nextcloud
reads `TALOS_CLOUD_SMTP_PASSWORD_FILE` from it; Keycloak gets the realm value live.

## Operator deletion for protected accounts

Self-service removal refuses the platform administrator, accounts owning cached
Forgejo tokens, and realm-declared accounts (the last published in `.declared`).
To erase a protected account safely:

1. Record the login, the current recovery email and every address listed in the
   address history (`/data/emails/<sha256(login)>.json`), then publish the
   erasure guard **before** changing the declaration: from a checkout with
   cluster access run `src/scripts/guard-erasure.sh <login> <slug>
<current-recovery> [former addresses]` (it defaults to
   `<project>/storage/sites/deletions`; set `DELETION_DIR` when the volume is
   elsewhere). It refuses while a pending self-service request exists for the
   slug, writes a minimised record with `status: "protected"` under
   `/data/deletions` and inserts the address hashes into
   `talos-cloud-core.erasure_guard`, so tester sign-ups and in-flight inserts cannot
   survive the manual purge; keep the printed tombstone path and address list.
2. Remove the declaration from `.env` / the realm template so the reconciler
   cannot recreate it (declared accounts are refused by the portal and seeder
   until this is done; the protected record also blocks portal self-service
   removal).
3. Revoke the account's cached Forgejo token (see `.token-owner`).
4. Disable the Keycloak identity, delete the Nextcloud account and mount, the
   Forgejo user (`--purge`), the storage buckets/keys/Secret and the sites data.
5. Using the addresses recorded in step 1, delete any `tester_signups` rows for
   the login, the current recovery email and every address listed in the
   address history while the Keycloak user is still present — under the same
   exclusive table lock as the automated executor: run `src/scripts/guard-erasure.sh
purge <login> <current-recovery> [former addresses]` (it executes
   `BEGIN; LOCK TABLE tester_signups IN EXCLUSIVE MODE; DELETE ...; COMMIT;`).
   On the sites volume also remove the account's terms-acceptance record
   (`/data/acceptances/<sha256(login)>.json`) and, for an account created by
   sign-up, its request file `/data/signup/requests/<login>.json` and
   `.slug-<namespace>` reservation when present (the tombstone sweep may
   already have removed the acceptance and history files).
6. Delete the Keycloak user, then re-run the `tester_signups` purge once more
   for the same addresses with `src/scripts/guard-erasure.sh purge ...` and
   only then remove the history file, so a tester submission that arrived
   during the procedure is removed too. Then mark the protection complete with
   `src/scripts/guard-erasure.sh complete <tombstone-file>`; that starts the
   30-day retention clock, after which the normal tombstone and orphan-guard
   sweeps reclaim the record and its hashes.

Backups keep deleted data until they are pruned. The 30-day window is enforced
by the automatic prune on every `make backup` (S6 Task 1). Restoring a backup
reintroduces deleted data and the account must be re-erased.

## Updating existing tenant sites

Seeding copies the shared design system and the vendored Decap CMS bundle into a
tenant repository once and then leaves it alone. A later change to either reaches
existing repositories through `src/scripts/publish-tenant-sites.sh`:

```sh
# One owner/repo per tenant repository (<user>/site, <org>/website)
src/scripts/publish-tenant-sites.sh publish talos-cloud-admin/site user1/site
```

The script clones each repository, copies `design-system/` and
`public/admin/decap-cms.js` (with its licence notice) from this repository,
commits when something changed and pushes `main`. The tenant's own `src/`,
content and `public/admin/config.yml` are left untouched. `stage <dir>` performs
the copy step alone, for tests.

## Troubleshooting

```sh
# The latest runs, and why one stopped
devbot kube run . -- -n talos-cloud get jobs -l app.kubernetes.io/name=seeder
devbot kube run . -- -n talos-cloud logs -l app.kubernetes.io/name=seeder --tail=100
```

A failed run leaves its pod behind for two runs: `kubectl logs` names the step
the seed stopped at.
