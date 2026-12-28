# Inbuxa

The mail server for **staging and prod** — JMAP, IMAP, POP3, SMTP, CalDAV,
CardDAV and WebDAV in one Rust binary, under the AGPL-3.0. Local keeps
`smtp4dev` (the development inbox); the demo runs no mail server.

Image: `ghcr.io/inbuxa/inbuxa-server@sha256:5917b259…` (server `27.1-rc.65`, the
server the chart `27.1.0-rc.3` changelog names; the digest was resolved from
its `27.1-rc.65` tag).

**Release candidate.** Upstream marks the 27.1 line "not for live mail yet"
while its store layout can still change, and this brief deploys it to staging
and prod with the image pinned by digest. Take a store export before moving
to `27.1.0` when it ships (and before any later layout change).

## Raw manifests, not the chart

Upstream ships a Helm chart, and this module deliberately runs the server
binary as raw manifests instead:

- The chart's defaults spread two pods of each of its three groups across
  **two or more nodes** (`topologySpread: DoNotSchedule`), while every remote
  environment is a **single-node** k3s server.
- The chart supports Kubernetes 1.35–1.37 and is a release candidate
  (`27.1.0-rc.3`, "not for live mail yet"); the local cluster is k3s 1.31 and
  the remote channel is `stable`.
- The chart requires a **NATS** coordinator for its multiple replicas. One
  server pod needs none: the seed sets `Coordinator: Disabled`.
- Local applies raw manifests through the `Makefile` and remote environments
  reconcile Kustomize overlays through Argo CD; a Helm chart would be a second
  deployment mechanism.

What the chart got right is kept: the image is pinned by digest, the pod runs
non-root, read-only, with every capability dropped, the
`net.ipv4.ip_unprivileged_port_start` sysctl lets it bind 25/465/993, the
store is seeded once before the server starts, and probes use
`/healthz/live` and `/healthz/ready`.

## What it deploys

- One `Deployment` (`replicas: 1`, `Recreate`) running the server with the
  seed in an `initContainer`: `inbuxa --seed /etc/inbuxa/seed/seed.json` writes
  the defaults and the seed to a new store, exits 0 when the store was seeded
  before, and steps the store layout before the server starts.
- `inbuxa-mail` — a `LoadBalancer` with `externalTrafficPolicy: Local` on
  **25** (SMTP), **465** (submissions, implicit TLS) and **993** (IMAPS). The
  remote firewall profiles already open these ports for staging and prod.
- `inbuxa` — a ClusterIP on **8080**: JMAP, the admin API and the probes. It
  has no Ingress: nothing consumes public JMAP yet, and the admin API uses the
  administrator's password (kept inside the cluster).
- `config.json` (ConfigMap `inbuxa-config`): PostgreSQL on the shared
  `postgresql` Service, database/role `inbuxa`, password as a `File` reference.
- `seed.json` (ConfigMap `inbuxa-seed`): the rendered seed — the environment's
  domain, `mail.<domain>` as the default hostname and MX, automatic DKIM, a
  Let's Encrypt ACME provider over DNS-01, Hetzner Cloud DNS as the domain's
  DNS server (publishing MX, SPF, DKIM, DMARC, SRV, MTA-STS, TLS-RPT and
  autoconfig records), the `talos-cloud-<env>-inbuxa-blobs` S3 bucket, the
  system administrator and the `no-reply@<domain>` sender account.
- `NetworkPolicy`: mail ports from anywhere; 8080 from the seeder only; egress
  to PostgreSQL, DNS, port 25 for delivery and 443 for S3/ACME/DNS; and the
  egress allowances the senders (`keycloak`, `forgejo`, `nextcloud`, `sites`,
  `sites-importer`) and the `seeder` need to reach this app.

## Data layer

| Piece           | Where                                                                                                 |
| --------------- | ----------------------------------------------------------------------------------------------------- |
| Metadata        | shared PostgreSQL, database `inbuxa`, role `inbuxa` (`INBUXA_POSTGRESQL_*`)                           |
| Message blobs   | Hetzner Object Storage bucket `talos-cloud-<env>-inbuxa-blobs`, created by `src/platform/tofu/env/s3` |
| Coordinator     | disabled — one server pod                                                                             |
| TLS certificate | Inbuxa's own ACME (Let's Encrypt, DNS-01 through Hetzner Cloud DNS) for `mail.<domain>`               |

The bucket uses the environment's Console-created S3 key pair
(`TALOS_CLOUD_<ENV>_S3_ACCESS_KEY` / `_SECRET_KEY`) in the default `nbg1`
location. Overriding `TALOS_CLOUD_<ENV>_S3_ENDPOINT` or `_REGION` also needs the
matching `customEndpoint`/`customRegion` in the rendered `seed.json`.

## DNS, PTR and the firewall

- `src/platform/tofu/env/infra` owns the `mail` A record (`mail.stg` /
  `mail`) and the primary IP's PTR (`hcloud_rdns` → `mail.<domain>`).
- Inbuxa publishes the records inside the domain itself through the
  environment's Hetzner Cloud DNS credential (`TALOS_CLOUD_<ENV>_DNS_TOKEN`,
  the same token Traefik's ACME challenge uses), and keeps the DKIM keys
  rotated. Today it publishes **MX, SPF, DKIM, DMARC and TLS-RPT** only: the
  SRV, MTA-STS and autoconfig/autodiscover records point at an HTTPS front on
  `mail.<domain>` that does not exist yet (the JMAP/admin Service has no
  Ingress), so they stay off until one is added. DMARC and TLS reports go to
  the `no-reply` sender's mailbox.
- **Hetzner blocks outbound port 25 by default.** Before the environment's
  first outgoing delivery, ask Hetzner (Cloud Console support request) to
  unblock port 25 for the server. Inbound mail and in-cluster submission work
  meanwhile; outbound delivery waits in the queue. The firewall profile
  already opens 25/465/587/993.

## Secrets

The remote overlays are rendered from `gitops/remote-template/` (see
`NOTES.md` in the rendered environment). The operator creates, with
`src/scripts/demo-sops.sh`:

| Secret               | Keys                                                                                                                                           |
| -------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------- |
| `inbuxa-credentials` | `pg-password` (`INBUXA_POSTGRESQL_PASSWORD`), `s3-secret-key` (`TALOS_CLOUD_<ENV>_S3_SECRET_KEY`), `dns-token` (`TALOS_CLOUD_<ENV>_DNS_TOKEN`) |
| `inbuxa-seed`        | `admin-password` (`INBUXA_ADMIN_PASSWORD`), `sender-password` (`INBUXA_SMTP_PASSWORD`), `s3-access-key` (`TALOS_CLOUD_<ENV>_S3_ACCESS_KEY`)    |

The environment's `seeder-env` gains `INBUXA_URL` (default
`http://inbuxa:8080`), `INBUXA_ADMIN_PASSWORD` and `INBUXA_MAIL_PASSWORD`; its
`postgresql-consumers` secret gains `INBUXA_POSTGRESQL_{DATABASE,USERNAME,PASSWORD}`;
`nextcloud-credentials` gains `mail-master-password` (`INBUXA_MAIL_PASSWORD`);
`sites-mail` carries `host`/`port`/`secure`/`user`/`password` (the no-reply
sender); and `keycloak-realm`/`forgejo-config` are rendered with
`TALOS_CLOUD_ENV=<env>` and `INBUXA_SMTP_PASSWORD` set.

**Password policy and first-seed recovery.** Inbuxa requires account passwords
to be 8–128 characters with strength score ≥ 3 (zxcvbn), and it checks this
when it creates the seeded administrator and sender. `--seed` writes a
`started` marker before running its calls and refuses to run again on a store
that holds one, so a weak password (or a failure during the first seed) leaves
the init container crash-looping until the store is cleared: drop the `inbuxa`
database and let the fresh database re-run the seed (or clear the seed marker
`Ks` in the store's data). Choose passwords that pass the policy before the
first apply.

## Who sends through it

Staging and prod point every app's mail transport at Inbuxa's mail host
(`mail.<domain>`, port 465, implicit TLS) as `no-reply@<domain>`:

| App            | Transport                                                                                    |
| -------------- | -------------------------------------------------------------------------------------------- |
| Keycloak       | realm `smtpServer` → `mail.<domain>:465`, SSL, auth, no-reply credentials                    |
| Forgejo        | `[mailer]` → `PROTOCOL = smtps`, `mail.<domain>:465`, no-reply credentials                   |
| Nextcloud      | `smtp.config.php` through the `nextcloud-credentials` secret (chart values: SSL, 465, LOGIN) |
| Sites          | `sites-mail` secret → `mail.<domain>:465`, TLS + AUTH PLAIN in `mail.js`                     |
| Nextcloud Mail | every member's mailbox provisioned with IMAPS 993 / submissions 465 (SSL)                    |

Local keeps `smtp4dev`; the demo has no transport and no mail server.

## Mailboxes and the seeder

`src/scripts/seed-platform.sh` reconciles one Inbuxa `User` account per realm
member through the admin API (`http://inbuxa:8080/jmap`, HTTP Basic as
`admin@<domain>`), creating only missing accounts and matching by name and
domain. Account removal deletes the Inbuxa mailbox before the realm user (the
last step), keeping erasure complete; realm logins whose local part is `admin`
or `no-reply` are skipped because those are the seed's own accounts.

**Shared mailbox password.** Every member's mailbox is created with the same
`INBUXA_MAIL_PASSWORD`, which is also Nextcloud Mail's provisioning master
password. That is inherent to Nextcloud Mail's single `--master-password`
provisioning, and it is a real trade-off: any one member who obtains that
password (admin API read, Nextcloud admin/database read, leaked secret) can
authenticate as any member over IMAP/SMTP/JMAP, and rotation is all-or-nothing.
Per-member mailbox passwords with app passwords for clients are a follow-up (see
"Not here yet"). Mailbox passwords are not rotated on re-seed, like a
PostgreSQL role password: changing `INBUXA_MAIL_PASSWORD` is an operator action
through the admin API.

## Not here yet

- SSO sign-in to Inbuxa's webmail/console, per-member mailbox passwords and app
  passwords (which would replace the shared `INBUXA_MAIL_PASSWORD`); Inbuxa's
  own web UI is not deployed and its JMAP listener is live in-cluster only.
- An HTTPS route for `mail.<domain>` (JMAP and the admin API publicly), after
  which SRV, MTA-STS and autoconfig records can be published.
- DANE and a logger/monitoring integration.
