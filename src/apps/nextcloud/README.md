# Nextcloud

The platform's drive, calendar and contacts: one sign-in through Keycloak, the
platform's hostname, and the platform's design tokens.

    https://cloud.talos-cloud.local

## How it is deployed

A `HelmChart` on the upstream `nextcloud` chart, configured to reuse what is
already running rather than deploy its own stack:

| Setting                      | Value                                     | Why                                                         |
| ---------------------------- | ----------------------------------------- | ----------------------------------------------------------- |
| `internalDatabase`           | disabled                                  | the shared PostgreSQL instance                              |
| `externalDatabase`           | `postgresql`, `nextcloud-db-credentials`  | one database + role per consumer                            |
| `mariadb`, `redis` subcharts | disabled                                  | nothing is deployed twice                                   |
| `redis` (cache)              | the Valkey app                            | distributed cache, transactional locking and PHP sessions   |
| `ingress`                    | disabled                                  | `k8s/ingress.yaml` carries Traefik and the security headers |
| `persistence`                | `existingClaim: nextcloud-data-pvc`       | `k8s/storage.yaml`, a hostPath PV under `storage/nextcloud` |
| `image`                      | `library/talos-cloud-nextcloud:35-apache` | built by `scripts/build-image.sh`                           |
| `cronjob`                    | sidecar                                   | background jobs, without a second PVC mount                 |

`k8s/helmchart.yaml` is applied **as-is** — the Makefile does not run `envsubst`
over chart files — so no value in it may carry a `${…}` placeholder.

## The image

`nextcloud:35-apache` plus the apps and the theme the release does not ship.
Every app-store app arrives pinned inside the image; installing one at run time
would reach `apps.nextcloud.com` from a sovereignty-first platform, the same
objection that keeps Decap's bundle off an unpkg CDN. `scripts/seed.sh` enables
them, and `talos_cloud_theme` is ours.

- **`user_oidc`** v8.13.0, the OIDC backend.
- **`calendar`** v6.6.7 and **`contacts`** v8.10.1, the groupware the drive is
  meant to come with.
- **`eurooffice`** v11.0.7, the connector for the office suite.
- **`mail`** v5.13.7, the mail client whose inbox is the dev server.
- **`user_migration`** v10.5.0, the exporter behind `occ user:export` (see
  [User data export](#user-data-export)).
- **the extensions**, listed under [Extensions](#extensions).
- **the runtime tools**, `ffmpeg`, `libimage-exiftool-perl`, `poppler-utils`
  and `catdoc`, plus LibreSign's pinned helper binaries under
  `/usr/share/talos-cloud/libresign` (see [Extra services](#extra-services)).
- **`talos_cloud_theme`**, the app in `app/talos_cloud_theme`, with the token sheet
  generated from `src/design-system` and the channel triplets Nextcloud's
  overlays are built from.

`scripts/build-image.sh` generates both CSS files, copies the platform's mkcert
root CA into the image (the issuer is signed by it, not by a public CA), builds,
imports into k3d, and rolls the deployment when one already exists — a rebuilt
image under an unchanged tag is invisible to kubelet.

## Extensions

The app-only extensions fill the ordinary gaps in the suite — notes, tasks,
boards, forms, polls, wiki, tables, shared budgets, appointments, passwords,
music, RSS, announcements and external links — and carry `unroundedcorners`,
which squares the interface's corners (see [Unrounded corners](#unrounded-corners)).
They ride in the image from pinned releases, the chart's `before-starting` hook
copies them into an instance that already exists, and `scripts/seed.sh` enables
each one.

| App                  | Version   | Release source                                |
| -------------------- | --------- | --------------------------------------------- |
| `external`           | 10.0.1    | `nextcloud-releases/external`                 |
| `announcementcenter` | 7.5.2     | `nextcloud-releases/announcementcenter`       |
| `notes`              | 6.1.2     | `nextcloud-releases/notes`                    |
| `tasks`              | 0.18.1    | `nextcloud/tasks`                             |
| `deck`               | 1.19.0    | `nextcloud-releases/deck`                     |
| `forms`              | 5.5.0     | `nextcloud-releases/forms`                    |
| `polls`              | 9.3.0     | `nextcloud-releases/polls`                    |
| `collectives`        | 4.8.0     | `nextcloud/collectives`                       |
| `tables`             | 2.5.0     | `nextcloud-releases/tables`                   |
| `cospend`            | 4.6.1     | `julien-nc/cospend-nc`                        |
| `appointments`       | 2.9.0     | `SergeyMosin/Appointments` tag build artifact |
| `passwords`          | 2026.11.0 | `git.mdns.eu` project 45 package              |
| `music`              | 3.3.1     | `nc-music/music`                              |
| `news`               | 29.0.0    | `nextcloud/news`                              |
| `unroundedcorners`   | 1.1.6     | `OliverParoczai/nextcloud-unroundedcorners`   |

Seven of the fifteen come from `nextcloud-releases` as exact-version tarballs;
the rest come from each upstream project's own pinned release, in the same
Dockerfile build. `passwords` is pinned by its package path version (`2026.11.0`);
the appinfo inside reports `2026.11.20`. Every tarball is checked against the
SHA-256 digest beside its pin.

`tests/Integration/src/apps/nextcloud/app-only-extensions-test.sh` pins the set:
the extension list matches the image pins, every release URL derives from its
pinned version, every pin has a digest, the hook copies exactly the baked apps,
the seed enables them plus the platform extras, and the table above carries each
pinned version.

### Extra configuration

Three extension candidates need configuration beyond a pin and an enable. They
come from `nextcloud-releases` tarballs like the pinned apps above, copied onto
an existing instance by the chart's before-starting hook, and enabled by
`scripts/seed.sh`:

| App                   | Version | Configuration                                                    |
| --------------------- | ------- | ---------------------------------------------------------------- |
| `groupfolders`        | 23.0.3  | default quota is the bucket-quota policy                         |
| `files_accesscontrol` | 6.0.2   | no seeded rules; `workflowengine` stays enabled                  |
| `previewgenerator`    | 5.15.0  | minimal preview sizes, five-minute job cap, cron background mode |

**Group folders** are admin-managed: create them in the Group folders settings
and grant them to the `talos-cloud-users` or `talos-cloud-admins` groups `user_oidc`
provisions. Their data lives on the instance volume (`__groupfolders`), not in
the member's Garage bucket, so the seed pins `groupfolders.quota.default` to the
bucket-quota policy rather than leaving them unlimited. No folder is seeded.

**File access control** has no instance-level configuration: rules are created
in Flow, and the seed enables `workflowengine` so its operation is registered.
Its storage wrapper skips CLI requests, so `occ` and the cron sidecar are not
subject to the rules.

**Preview Generator** pre-generates previews through the existing cron sidecar:
the seed pins `backgroundjobs_mode` to `cron`, keeps the background job enabled
with its five-minute execution cap, and reduces the generated sizes to the ones
the files, photos and activity apps request — square 64/256 and aspect-ratio
256/4096, with the width, height and cover families skipped. It never runs
`preview:generate-all` at seed time: existing files get previews on demand, and
new writes queue through the background job.

`tests/Integration/src/apps/nextcloud/extensions-extra-config-test.sh` pins the
tier: the image pins all three, the hook copies them, the seed enables them and
applies the configuration above.

### Client and configuration caveats

Two extension candidates need a backing process and configuration beyond a pin
and an enable: `maps` comes from a `nextcloud-releases` tarball and `drawio` from
its own upstream release, both copied onto an existing instance by the chart's
before-starting hook and enabled by `scripts/seed.sh`.

| App      | Version | Backing service                                                   |
| -------- | ------- | ----------------------------------------------------------------- |
| `maps`   | 1.8.0   | self-hosted OSRM (`src/apps/maps-routing`), car/bicycle/foot      |
| `drawio` | 4.3.11  | self-hosted diagrams.net editor (`src/apps/drawio`), offline mode |

**Maps** draws its base map from OpenStreetMap's public raster tile servers
(`tile.openstreetmap.org`) and resolves addresses through
`nominatim.openstreetmap.org`; the app has no setting to replace either, so
those two external hosts stay documented. Its `maplibreStreetStyleURL` setting
exists in the admin UI but is not read by the 1.8.0 frontend — upstream commit
`864b2a63` dropped the MapLibre branch during the Leaflet port — so the seed
leaves it empty. Directions go to the self-hosted OSRM engines in
`src/apps/maps-routing`: `osrmCarURL`, `osrmBikeURL` and `osrmFootURL` all carry
`https://routing.talos-cloud.local/route/v1`, and the plugin appends the profile
(`car`, `bicycle`, `foot`) and coordinates; the seed pins `osrmDEMO=0` so the
public demo server is never offered.

**Diagramming** is the diagrams.net editor. The seed points `DrawioUrl` at the
self-hosted editor in `src/apps/drawio` (`https://drawio.talos-cloud.local`) and pins
`DrawioOffline=yes`, which turns off the editor's remote operations and features
(and forces the editor UI to English). Real-time collaboration is not available
on a self-hosted editor; that is a diagrams.net-hosted feature.

`tests/Integration/src/apps/nextcloud/client-caveat-extensions-test.sh` pins the
tier: the image pins both, the hook copies them, the seed enables them and
applies the configuration above.

### Extra services

Five more extension candidates need binaries or separate services besides the
pin and the enable. They ride in the image like the tiers above; their
configuration and services are here:

| App                    | Version | Release source                            | Needs                                                                       |
| ---------------------- | ------- | ----------------------------------------- | --------------------------------------------------------------------------- |
| `memories`             | 11.1.5  | `pulsejet/memories`                       | `ffmpeg` and `exiftool` in the image; cron-sidecar indexing                 |
| `fulltextsearch`       | 35.0.1  | `nextcloud-releases/fulltextsearch`       | core framework; cron-sidecar indexing                                       |
| `files_fulltextsearch` | 35.0.2  | `nextcloud-releases/files_fulltextsearch` | Files provider: the external drive and group folders are indexed            |
| `fulltextsearch_pgsql` | 1.8.1   | `surfcu/fulltextsearch_pgsql`             | PostgreSQL platform; `poppler-utils` and `catdoc` extract text              |
| `libresign`            | 15.0.12 | `LibreSign/libresign`                     | pinned helper binaries under `/usr/share/talos-cloud/libresign`; signing CA |
| `whiteboard`           | 2.1.3   | `nextcloud-releases/whiteboard`           | collaboration server at `whiteboard.talos-cloud.local`                      |
| `spreed`               | 25.0.9  | `nextcloud-releases/spreed`               | Talk HPB and TURN/STUN at `signaling.talos-cloud.local`                     |

**Memories** reads the drive's photos through the existing cron sidecar and
Valkey; the image carries `ffmpeg`/`ffprobe` and `exiftool` (`libimage-exiftool-perl`).
Its video transcoding stays at the upstream default (off) and no separate
transcoder service runs; the seed does not run a mass `memories:index`.

**Full text search** uses PostgreSQL, which Nextcloud already runs, so the
platform is `fulltextsearch_pgsql` with the `english` text search
configuration. The member drive is an external S3 mount and group folders are a
separate source, so the seed opts the Files provider into both
(`files_external` and `files_group_folders`). The platform app enables `pg_trgm`
itself because the Nextcloud role owns its database; `poppler-utils` and
`catdoc` extract PDF and legacy Office text in the image. New and changed files
are queued by the Files listeners and indexed by the framework's cron job; files
that predate the feature need the one-time operator scan
`occ fulltextsearch:index --no-readline`, which the seed deliberately does not
run.

**LibreSign** verifies its helper binaries against the signed metadata it ships,
so the image carries the exact pinned releases (a JRE 21.0.8+9, PDFtk 3.3.3
and JSignPdf 3.1.0) under `/usr/share/talos-cloud/libresign/x86_64`; the seed points
the app at those paths and never invokes `libresign:install`. The signing root
CA is generated with `libresign:configure:openssl` the first time only — the
seed skips it once `rootCert` exists, since regenerating it would orphan every
signature made before.

**Whiteboard** needs the collaboration server in `src/apps/whiteboard` at
`whiteboard.talos-cloud.local`: the seed writes the backend URL into the app and
shares the JWT from `whiteboard-credentials` with it, marked sensitive.

**Talk** (`spreed`) needs the high-performance backend and TURN service in
`src/apps/talk` at `signaling.talos-cloud.local` — the browser opens the signaling
websocket over `wss://` through Traefik, and TURN/STUN answers on
`signaling.talos-cloud.local:3478` through the k3d host mappings. The seed points
Talk at both with the secrets from `talk-credentials`, and removes the upstream
default external STUN server.

Both new service modules are applied before the drive: the drive's seed reads
their Secrets, and `talk` and `whiteboard` sort after `nextcloud`, so the apply
loop names them ahead of the glob.

`tests/Integration/src/apps/nextcloud/extensions-extra-services-test.sh` pins
the tier: the image pins the seven apps and the binaries, the hook copies every
app, the seed enables and configures them, and the tables above carry each
pinned version.

## Sign-in

Keycloak is the only door. The realm declares a confidential `nextcloud` client
(PKCE S256, scopes `profile email groups`), and `scripts/seed.sh` registers the
provider on every apply:

- discovery at `${TALOS_CLOUD_ISSUER}/.well-known/openid-configuration`;
- `--mapping-uid=preferred_username`, because the realm's username **is** the
  address Talos Cloud issued, and it is the login everywhere else in the platform.
  A claim carrying only the local part would be absent for exactly the people who
  sign up, which is the flow that must not break;
- `--group-provisioning=1`, so `talos-cloud-users` and `talos-cloud-admins` arrive;
- `allow_multiple_user_backends=0`, so no password form is offered. The local
  form stays reachable at `?direct=1` to break the glass if the provider is
  unreachable, and `occ` never needs it.

The realm import only fires for a realm that does not exist yet, so
`scripts/bootstrap.sh` provisions the client into a live realm through
`src/apps/keycloak/scripts/provision-client.sh`.

**The local admin is break-glass, deliberately.** `admin` is a local account with
a password — outside the realm's groups, its MFA and its brute-force protection —
and `?direct=1` is the only way to reach it while the provider is the only door.
It exists because a drive whose identity provider is unreachable otherwise has no
way in at all, and `occ` does not need it. It is a platform administrator's
account in the same sense `talos-cloud-admin` is, and `make creds` prints it. Anything
that signs in as it can read every member's files: treat it as the operator
account it is, and change its password outside `local`.

## The look

`talos_cloud_theme` is a small Nextcloud app — the only supported way to add assets
to the instance's own chrome. Its boot class adds, in order:

| File                     | What it is                                                               |
| ------------------------ | ------------------------------------------------------------------------ |
| `talos-cloud-tokens.css` | generated from `src/design-system` — every variant, both modes           |
| `talos-cloud-rgb.css`    | the channel triplets, computed by `app/tools/rgb-vars.mjs`               |
| `talos-cloud.css`        | Nextcloud's `--color-…` variables repointed at the tokens                |
| `talos-cloud-theme.js`   | the shared `talos-cloud-theme` cookie → `data-talos-cloud` / `data-mode` |

Nextcloud's light/dark switch is deliberately not consulted: one product means
one place where the look is chosen. The mapping keys on `:root[data-talos-cloud]` and
lands on body too, so it outranks the theming app's own `:root` and body
`[data-theme-*]` blocks whatever order the stylesheets land in; it removes
Nextcloud's default wallpaper (`--image-background: none`) so the page paints
from `--background`, maps the remaining surfaces, status tints/text, borders,
radii, placeholders and font face from the tokens, and draws dashboard widgets
as raised cards. The cookie reader replaces the server-set `data-theme-default`
with the chosen mode's `data-theme-light`/`dark` and `data-themes`, so the rules
and icons Nextcloud keys on those attributes follow the Talos Cloud mode instead of
the operating system. Components that query `prefers-color-scheme` directly
still see the operating system's mode — a Nextcloud limitation. The theming app
still supplies the instance name, the logo, the favicon and the slogan, and
`disable-user-theming` keeps a person from repainting what the platform decided.

### Why the SSRF guard is off, and what bounds it

`user_oidc` reaches the issuer over HTTP, and the issuer resolves to Traefik's
cluster address — a private one, which Nextcloud's guard refuses. v8.13.0, the
release this image carries, has no per-app `httpclient.allowlocal` (it is on
`main`, unreleased), so the choice is the global `allow_local_remote_servers` or
no SSO at all.

What bounds it is the pod's egress policy, not the flag: PostgreSQL, Valkey,
smtp4dev, the office document server, DNS and Traefik — nothing else. A
user-supplied URL therefore cannot
reach the cloud metadata address or another pod; kube-router drops it before
Nextcloud's client sees an answer. What it _can_ reach is the public hostnames
Traefik fronts, which are reachable from anywhere the platform is. When
`user_oidc` ships the per-app flag, the global switch goes and this paragraph
with it.

## Office

The drive has no editors of its own. `eurooffice` — the Nextcloud Office
connector, baked into the image from a pinned release like `user_oidc` — hands
every `.docx`, `.xlsx` and `.pptx` to the Euro-Office Document Server, which is
the `euro-office` app beside this one (`src/apps/euro-office/`).

Three addresses, and none of them is the others:

| Key                         | Value                               | Who uses it                                                      |
| --------------------------- | ----------------------------------- | ---------------------------------------------------------------- |
| `DocumentServerUrl`         | `https://office.talos-cloud.local/` | the browser, to load the editor                                  |
| `DocumentServerInternalUrl` | `http://euro-office/`               | this app, for its connection check and fonts                     |
| `StorageUrl`                | `http://nextcloud:8080/`            | the document server, to fetch and save files through the Service |

`trusted_domains` therefore carries `nextcloud` beside `cloud.talos-cloud.local`:
the document server fetches documents with the Service name as its Host header,
and an untrusted host answers 400 — which surfaces in the editor as a failed
download, not as a domain problem.

The JWT is the shared secret from `euro-office-credentials`, written into the
connector's `jwt_secret` marked sensitive. `scripts/seed.sh` sets all four on
every apply and then runs `occ eurooffice:documentserver --check`, which fetches
an empty document through `StorageUrl` and converts it — a configured address is
not a working editor, so an apply that leaves the office unreachable fails here.

## Sessions and cache

`memcache.distributed` and `memcache.locking` are Valkey's, and so are the PHP
sessions — which is what lets the drive run more than one pod without sticky
routing.

The session ini is the **image's** to write: its entrypoint generates
`conf.d/redis-session.ini` at every start from `REDIS_HOST`, `REDIS_HOST_PORT`,
`REDIS_HOST_USER` and `REDIS_HOST_PASSWORD`, with the phpredis locking settings
the handler needs. Do not write a second one: a later-scanned ini wins, and one
built from the password alone authenticates as `default`, which the ACL refuses —
the symptom is a login that returns _"The received state has expired"_, because
the session it stored is not there when the provider calls back.

The Valkey ACL admits `~nextcloud:*` **and** `~PHPREDIS_SESSION:*`: phpredis
writes session keys under a fixed prefix no setting can rename, so the consumer
names that pattern in `NEXTCLOUD_VALKEY_KEY_PATTERNS`.

## Member storage

The drive's files are the member's own default bucket `<uuid>-default`: the
`files_external` app mounts it with the Amazon S3 backend (`amazons3`, static
`amazons3::accesskey` credentials) at `/`. `ConfigAdapter` maps `/` onto the
user's `files/` root, so the mount shadows the local home folder and the bucket's
objects are what the drive shows. The same files stay reachable with the
member's S3 key at `https://s3.talos-cloud.local`. Only the seeded default bucket is
mounted; buckets the member creates on `/storage` stay S3-only. Files that lived
in the local home before the mount are shadowed rather than migrated — local
installs start fresh. Group folders are the exception: their contents stay on
the instance volume (`__groupfolders`), not in the bucket — see
[Extensions](#extensions).

The mount reuses the seeded key in Secret `s3-member-<slug>` — it is not listed
on `/storage`, so it remains separate from the credentials a member mints. The
server reaches the S3 gateway over the in-cluster Service `http://s3-gateway:9000`
(path style, region `talos-cloud`, no TLS); the NetworkPolicy pair admits only the
S3 port 9000, never the administration port. The mount enables sharing and checks for
changes on direct access (`filesystem_check_changes=1`), so an object written
straight into the bucket is picked up on the next folder read. Trash and versions
stay in the local data directory, as external storage keeps them.

The seeder's reconcile pass (`src/scripts/seed-platform.sh` §14) owns the
provisioning: it pre-creates a realm account through `user_oidc`'s OCS
provisioning API only while the account is missing (rechecked immediately before
the call, since the provisioning API copies the skeleton over existing files),
converges the member's mount idempotently (creating it, or updating drifted
configuration and verifying it answers when it changed), and seeds any missing
skeleton files into the bucket once per mount through `files:put`, recorded as a
`talos_cloud_skeleton_seeded` mount option. Existing accounts are never
re-provisioned and the marker keeps the skeleton from being copied again once it
has landed — a member's edits or deletions are left alone. Personal external
mounts stay off:
`scripts/seed.sh` pins `allow_user_mounting` false and clears
`user_mounting_backends`. A failed step is logged as a warning and retried on the
next one-minute run; a person signing in before the seeder reaches them still
gets an account from the token.

The quota has one source: `src/apps/s3-gateway/config/bucket-quotas.json` (10 GiB).
The seed applies that figure to member buckets and the gateway enforces it on the
data path, so **the member's bucket quota is the drive's effective cap**.
Nextcloud's `default_quota` (and the per-user quota set when an account is
provisioned) are read from the same file for the local home storage, but the
mounted external drive is not wrapped by Nextcloud's quota wrapper and its S3
backend reports no free space: a member sees no quota figure on the drive root
and a write past the limit is refused by the gateway. `make backup` archives the
gateway's state volume with Garage's volumes, because that is where the member's
own files and credentials live; group-folder contents are archived with the
instance volume (`nextcloud-data.tar`).

## What a new account gets

The seeder pre-provisions the account through `user_oidc`'s provisioning API and
attaches its mount, so the first sign-in lands on a ready drive. A person who signs
up and opens the drive before the next one-minute reconcile still gets the
account from the token at first sign-in; the mount and bucket follow on the next
pass. `scripts/seed.sh` sets the instance side — `files.default_quota` from the
bucket quota policy, `en_GB` language and locale, the platform's logo and slogan.

## What a new account finds

`skeletondirectory` points at `app/skeleton`, baked into the image: one
`Welcome.md` that names the platform, the address that is the login, and the
calendar beside the files. It is read when the instance initialises a person's
files, and the seeder copies any missing skeleton file into the bucket once the
mount is attached, marking the mount so it never re-copies the skeleton over a
member's edits; an existing account keeps whatever it has. The backend ignores S3
conditional writes (`If-None-Match`), so the seed checks the folder immediately
before writing each missing file rather than relying on a storage-level
create-if-absent; a concurrent direct-S3 write of the same name in that instant is
subject to last-writer-wins semantics.

The first-run wizard (`firstrunwizard`) is disabled by the seed: a member meets
the drive, not Nextcloud's onboarding splash or its app-recommendation
notifications.

## Mail

The Mail app (`mail` v5.13.7) is baked into the image like the other apps the
release does not ship and enabled by `scripts/seed.sh`. Its server is the
development inbox in local: share notices go to smtp4dev where it runs — or to
Inbuxa in staging and prod, as the `no-reply` sender over implicit TLS on 465.
`scripts/set-secrets.sh` writes the host for whichever runs (and an empty host
in the demo, which makes `smtp.config.php` write no transport at all). In the
Inbuxa environments the sender password is the no-reply app password the seeder
owns in the `sites-mail` Secret; the chart mounts it and sets
`TALOS_CLOUD_SMTP_PASSWORD_FILE`; the `zz-talos-cloud-smtp.config.php` override
applies it when readable and leaves the SOPS-managed `nextcloud-credentials`
fallback for first boot, so Argo CD never reverts the rotation.

Where a mail server runs, `scripts/seed.sh` configures Nextcloud Mail's account
provisioning (`mail:provisioning:create`) for every member, backed by smtp4dev
(`smtp4dev:1143`/`1025`, no TLS) in local or Inbuxa (`mail.<domain>:993`/`465`,
SSL) in staging and prod, with the issued Talos Cloud address as the account
email and login. Provisioning uses `--no-master-password` because `user_oidc`
members have no Nextcloud login password and no shared mailbox password exists.
The seeder (`src/scripts/seed-platform.sh` §14) provisions each member's
account as it stores their password, one member at a time: a global apply
matches the wildcard for every Nextcloud user, including the break-glass
`admin`, and leaves it passwordless. It also removes any provisioned account
left for a non-member. Under Inbuxa it reads each member's stored Mail password,
reconciles an Inbuxa app password (`x:AppPassword`) with the seeder's
description fingerprint, and stores the secret encrypted on the provisioned
account through Mail's provisioning manager, destroying stale app passwords
afterwards; it never edits or deletes a member-added account. Under local
smtp4dev, which accepts any credential, it stores the fixed development value
`smtp4dev` so the account always has a credential. The image patches Mail
v5.13.7's provisioning password sync so the empty login password `user_oidc`
supplies leaves the seeder-store password untouched instead of overwriting it,
and its `ProvisioningMiddleware` so only member accounts (address usernames) are
provisioned when Mail loads — the break-glass admin never gets one.
The old derivation-key scheme (`INBUXA_MAIL_DERIVATION_KEY` /
`mail-derivation-key`) is retired and ignored; existing accounts keep their old
primary mailbox password in Inbuxa and converge to an app password on the next
seeder run. No member holds a shared password and one member's password cannot
authenticate another's mailbox. A provisioned account hides its server settings
and delete action in Mail and is recreated on the next Mail request if removed,
while `allow_new_mail_accounts` stays true so a member can add their own IMAP
accounts. A local cluster upgraded from the earlier direct seeding keeps that
account beside the provisioned one; a fresh cluster has only the provisioned
one. The dev inbox serves one shared mailbox, which is what a development
catch-all is for, and accepts any credential.

The dashboard's system layout is pinned to `calendar,mail`: Upcoming events on
the left, Important mail on the right, in two columns. A member who reorders
their own dashboard keeps that choice; the default is the platform's.

## User data export

The account page's export assembles a ZIP containing the member's account record,
website repository, Nextcloud data, storage buckets and Talos Cloud mailbox. The
Nextcloud slice is `occ user:export` from `user_migration` v10.5.0, pinned and
baked into the image like every other app and enabled by `scripts/seed.sh`: it
exports the profile, settings, files, calendars, contacts and whatever migrators
installed apps register (Forms, Cospend). The seeder requests the migrators
explicitly: `tables` is left out because its migrator fails on an empty `WHERE`,
and `mail_account` is left out because the IMAP exporter replaces it. The drive
is an external S3 mount, which the Files migrator leaves out; the seeder's
`storage/` slice carries every bucket object, so the drive's files still travel
in the archive. Tables data is therefore not included in the automated export
until the upstream migrator is fixed; the manifest records the `nextcloud/tables`
exclusion and the DSAR procedure's operator step delivers the requester's CSV
export as `nextcloud-tables.zip` separately over the verified privacy channel
(never through the portal's one-time archive download). Every app with a
working migrator is exported.

Nextcloud's **Data Request** (`data_request`) app is deliberately not installed.
It adds two Personal Settings buttons that email every administrator — "Request
data export" and "Request account deletion" — and performs no export or deletion
itself; the platform's seeder does the work.

The mailbox slice is read over IMAP by `app/export/mail_export.py`, fed by
`app/export/mail_config.php` with the member's Nextcloud Mail account (host,
port, TLS mode, user and decrypted password from the instance's own key). It
writes every folder's messages as raw RFC 822 `.eml` files under
`mail/<address>/` and connects to whatever IMAP server the Mail account names —
`smtp4dev:1143` in local, a real mail server elsewhere — never to smtp4dev's own
API. Both exports stage under `/tmp`, a size-limited `emptyDir` on the pod, so a
large mailbox cannot fill its writable layer.

## Unrounded corners

`unroundedcorners` v1.1.6 squares the interface's corners: buttons, fields,
menus and the app's own cards take a 4px radius, overriding the radii
`talos_cloud_theme` maps from the tokens. The theme's dashboard panel keeps the
container radius, which its own rule sets from the token directly.

## Account deletion

The app-store **User account deletion** (`drop_account`) app is deliberately not
installed. It offers a delete button in Nextcloud's personal settings, confirms
the password, disables the account and delays its purge (24 hours by default)
before a background job deletes it — but it deletes only the Nextcloud account,
and it refuses backends that are not local database users, which excludes every
member provisioned through `user_oidc`. Accounting for an account's whole life
needs the realm, Forgejo, the site, the storage buckets and the Nextcloud user
together, so removal is orchestrated by the portal and the seeder
(`src/scripts/seed-platform.sh`): it takes `drop_account`'s delay-then-purge
idea, and deletes the Nextcloud user (plus its external mount) with `occ
user:delete` on the same schedule as everything else.

Following Nextcloud's "Responding to data subject requests" procedure, the
seeder deletes the account's rows from `oc_comments` (file comments and Talk
messages) and `oc_comments_read_markers` before running `occ user:delete`.
Nextcloud documents what `user:delete` still does not erase: the system audit
log, backups, files shared with other users until a recipient or administrator
removes them, federated shares held on remote instances, and some Talk
conversation records retained in conversation history. Those remain as known
Nextcloud limitations, not as rows the seeder deletes.

## Credentials

| Secret                         | Holds                                                   |
| ------------------------------ | ------------------------------------------------------- |
| `nextcloud-credentials`        | admin account, SMTP host                                |
| `nextcloud-db-credentials`     | the PostgreSQL host, database, role and password        |
| `nextcloud-valkey-credentials` | the cache user and password (written by the valkey app) |

`make creds` prints the admin account and the URL.
