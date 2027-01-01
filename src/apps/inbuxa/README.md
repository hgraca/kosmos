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
`net.ipv4.ip_unprivileged_port_start` sysctl lets it bind 25/465/993/995, the
store is seeded once before the server starts, and probes use
`/healthz/live` and `/healthz/ready`.

## What it deploys

- One `Deployment` (`replicas: 1`, `Recreate`) running the server with the
  seed in an `initContainer`: `inbuxa --seed /etc/inbuxa/seed/seed.json` writes
  the defaults and the seed to a new store, exits 0 when the store was seeded
  before, and steps the store layout before the server starts.
- `inbuxa-mail-headless` — a headless Service (`clusterIP: None`) exposing the
  PROXY-aware listener ports **10025** (SMTP), **10465** (submissions, implicit
  TLS), **10993** (IMAPS) and **10995** (POP3S) directly on the pod IP. It has
  its own name because a Service's `clusterIP` is immutable, so the old
  `inbuxa-mail` ClusterIP cannot be converted in place. The hostNetwork edge
  proxy in `kube-system` owns the public ports **25**, **465**, **993** and
  **995**; the remote firewall profiles open them for staging and prod (a
  firewall change reaches a running server only when `tofu apply` runs in its
  workspace).
- `inbuxa` — a readiness-gated ClusterIP on **8080**: JMAP, the admin API and
  the probes. The remote overlay puts an Ingress in front of it for the five
  mail web names — `mail`, `mta-sts`, `autoconfig`, `autodiscover` and
  `ua-auto-config` under the domain — routed through Traefik with the platform
  security headers. It leaves entrypoints and TLS unpinned so Traefik serves
  its wildcard `*.<domain>` certificate, which covers all five. HTTP Basic
  stays on DAV only: JMAP and the admin API take bearer tokens. The HTTPS
  front serves the server's own endpoints (JMAP, the admin API, and the
  anonymous discovery and MTA-STS endpoints); the administration console is
  the separate Inbuxa Admin app at `mail-admin.<domain>`, behind the Talos
  Cloud admin SSO gate (`src/apps/inbuxa-admin/`).
- `inbuxa-admin-api` — a headless Service on **8080** with
  `publishNotReadyAddresses: true`, used by the seeder. A banned front door
  fails the readiness probe, so publishing unready addresses lets the seed pass
  still reach the admin API and add the allowed IP; the public `inbuxa` Service
  stays readiness-gated for Traefik. The name keeps clear of the Inbuxa Admin
  console's `inbuxa-admin` Service.
- `config.json` (ConfigMap `inbuxa-config`): PostgreSQL on the shared
  `postgresql` Service, database/role `inbuxa`, password as a `File` reference.
- `seed.json` (ConfigMap `inbuxa-seed`): the rendered seed — the environment's
  domain, `mail.<domain>` as the default hostname and MX, automatic DKIM, a
  Let's Encrypt ACME provider over DNS-01, Hetzner Cloud DNS as the domain's
  DNS server (publishing MX, DKIM, DMARC, SRV, MTA-STS, TLS-RPT and
  autoconfig records), the `talos-cloud-<env>-inbuxa-blobs` S3 bucket, the
  system administrator and the `no-reply@<domain>` sender account.
- `NetworkPolicy`: the PROXY-aware listener copies from the node address only
  (remote overlay); 8080 from the seeder and Traefik pods (plus the kubelet's
  probe address in the remote overlay); egress to PostgreSQL, DNS, port 25 for
  delivery, 443 for S3/ACME/DNS, and 443/8443 to the Traefik and k3s
  serviceLB pods for the Keycloak OIDC directory's discovery and JWKS; and the
  egress allowances the senders (`keycloak`, `forgejo`, `nextcloud`, `sites`,
  `sites-importer`) and the `seeder` need to reach this app.
- `mail-proxy` — a hostNetwork HAProxy in `kube-system` on **25**, **465**,
  **993** and **995** forwarding to the headless `inbuxa-mail-headless` Service
  with a PROXY v2 header, so Inbuxa sees each client's real IP. HAProxy re-resolves the
  headless name through kube-dns (`resolvers kube`, parsed from the pod's
  `/etc/resolv.conf`) so a pod roll does not leave it dialing a stale IP.

## Keeping the client's address

SPF, bans and rate limits are judged on the client address, so the mail ports
must not be SNATed. k3s ServiceLB (`klipper-lb`) is not an option: its pods
MASQUERADE every forwarded connection, so `externalTrafficPolicy: Local` does
not preserve the source address. NodePorts cannot use the privileged ports
25/465/993/995 (the default range is 30000–32767) and an external load balancer
is not part of the server's provisioning. A hostNetwork Inbuxa pod is also out:
the `talos-cloud` namespace enforces PodSecurity `baseline`, which rejects
`hostNetwork` and `hostPort`, and putting it in a privileged namespace or on
the node would bypass its NetworkPolicies and break its in-cluster Service
names.

The edge proxy therefore runs hostNetwork in `kube-system` (which has no
PodSecurity baseline). It is the only component that binds 25/465/993/995, and
it sends each connection to Inbuxa's PROXY-aware listener copies
(`INBUXA_MAIL_PROXY_LISTENERS=smtp=10025,submissions=10465,imaps=10993,pop3s=10995`)
with a
PROXY v2 header from the node's pinned address `10.200.0.12`. Inbuxa trusts a
PROXY header only from `10.200.0.12/32`
(`INBUXA_MAIL_PROXY_TRUSTED_NETWORKS`), set by the remote overlay; never widen
it to the node or pod range. HostNetwork pods bypass NetworkPolicies, so the
proxy is not covered by one; the Inbuxa pod stays on the CNI, and its
NetworkPolicy admits the PROXY ports only from that node address.

Inbuxa writes its listeners only once, to a store that has none:
`INBUXA_LISTENER_PORTS` seeds a new store and changes nothing after that. An
existing store therefore gets the `pop3s` listener from the seeder, which adds
it through the admin API beside `publishRecords`; the 10995 PROXY copy follows
on the settings reload the write triggers.

The proxy dials the **headless** `inbuxa-mail-headless` Service
(`clusterIP: None`) on 10025/10465/10993/10995, so DNS returns the pod IP directly:
there is no ClusterIP DNAT and therefore no SNAT of the proxy's bound
`10.200.0.12` source address, which Inbuxa must see to accept the PROXY v2
header. A normal ClusterIP would turn that source into the service gateway
(`10.42.0.1`), and Inbuxa would distrust the header. HAProxy declares
`resolvers kube` with
`parse-resolv-conf` (kube-dns from the pod's /etc/resolv.conf) and
`init-addr last,libc,none` on each server line, so the headless name is
re-resolved when the Inbuxa pod rolls instead of keeping a stale IP.

The proxy uses `Recreate` and binds its node ports at startup. Its ConfigMap is
generated with Kustomize's content-hash suffix, so changing `haproxy.cfg` alters
the pod template and rolls the proxy with the new configuration.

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
  rotated. It publishes **MX, DKIM, DMARC, TLS-RPT, SRV, MTA-STS and the
  autoconfig/autodiscover records** (including legacy autoconfig and Microsoft
  Autodiscover), which point at the HTTPS front on the mail and discovery
  hosts the overlay routes through Traefik. It does **not** publish SPF: the
  mail domains' apex TXT rrsets belong to `src/platform/tofu/env/infra`
  (`txt_rrsets`), which holds the SPF record beside Google Postmaster's
  domain verification — one owner per rrset. The SPF record Inbuxa published
  before the flag was turned off stays in the zone: a publish never deletes a
  family that is not ticked. MTA-STS stays at its default
  **testing** mode. Because `--seed` runs only against a new store, the seeder
  reconciles these `publishRecords` flags on an existing store through the
  admin API on every pass. DMARC and TLS reports go to the `no-reply` sender's
  mailbox.

## Bans and the proxy address

Inbuxa bans addresses that fail a scan/auth probe threshold. Behind the HTTPS
front every request arrives from a pod — Traefik's (and the kubelet's probes
from the node's `10.42.0.1` gateway) — so without help the automatic scan ban
catches the proxy's pod IP: the readiness probe fails, the pod goes NotReady,
the Service loses its endpoints and every mail port is refused.

Two settings prevent it, recommended by Inbuxa for a front proxy, and both are
in `seed.json` for new stores and reconciled by the seeder on already-seeded
stores:

- HTTP `useXForwarded: true` (Obtain remote IP from Forwarded header) — and
  `INBUXA_HTTP_USE_FORWARDED=true` on the Deployment, so the setting comes
  from the manifest and cannot drift — so HTTP bans act on the real client
  address Traefik forwards rather than on the proxy pod.
- an Allowed IP entry for the pod network `10.42.0.0/16` (kubelet probes,
  Traefik, any pod IP), so no proxy address is ever blocked automatically and
  anything already recorded as a ban on it stops applying. The exemption
  assumes the cluster carries platform workloads only — member workloads live
  on their own cluster in production.

Because `--seed` only runs once, `src/scripts/seed-platform.sh` converges both
through the admin API on every pass, beside `publishRecords`. The seeder uses
the `inbuxa-admin-api` Service, which publishes the pod even when it is not
ready, so it can create the Allowed IP even after a ban has already failed the
readiness probe.

- **Hetzner blocks outbound port 25 by default.** Before the environment's
  first outgoing delivery, ask Hetzner (Cloud Console support request) to
  unblock port 25 for the server. Inbound mail and in-cluster submission work
  meanwhile; outbound delivery waits in the queue. The firewall profile
  already opens 25/465/993/995.

## Secrets

The remote overlays are rendered from `gitops/remote-template/` (see
`NOTES.md` in the rendered environment). The operator creates, with
`src/scripts/demo-sops.sh`:

| Secret               | Keys                                                                                                                                           |
| -------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------- |
| `inbuxa-credentials` | `pg-password` (`INBUXA_POSTGRESQL_PASSWORD`), `s3-secret-key` (`TALOS_CLOUD_<ENV>_S3_SECRET_KEY`), `dns-token` (`TALOS_CLOUD_<ENV>_DNS_TOKEN`) |
| `inbuxa-seed`        | `admin-password` (`INBUXA_ADMIN_PASSWORD`), `sender-password` (`INBUXA_SMTP_PASSWORD`), `s3-access-key` (`TALOS_CLOUD_<ENV>_S3_ACCESS_KEY`)    |

The environment's `seeder-env` gains `INBUXA_URL` (default
`http://inbuxa-admin-api:8080`; the legacy `http://inbuxa:8080` and
`http://inbuxa-admin:8080` are mapped to it), `INBUXA_ADMIN_PASSWORD` and
`INBUXA_DIRECTORY_SSO` (default `0`, off); its `postgresql-consumers` secret
gains `INBUXA_POSTGRESQL_{DATABASE,USERNAME,PASSWORD}`. The `inbuxa-seeder`
Secret (`client-id`, `client-secret`, `issuer`) is published by the seeder's
Keycloak client reconciliation. `sites-mail` is no longer an
operator SOPS secret: the seeder owns it and writes `host`/`port`/`secure`/
`user`/`password`, where the password is the no-reply sender's app password.
`keycloak-realm` and `forgejo-config` are rendered with `TALOS_CLOUD_ENV=<env>`
but no sender password; the seeder reconciles the realm's `smtpServer` through
the Keycloak Admin API, Forgejo reads `GITEA__mailer__PASSWD` from `sites-mail`,
and Nextcloud reads `sites-mail`'s `password` through `TALOS_CLOUD_SMTP_PASSWORD_FILE`.
`INBUXA_SMTP_PASSWORD` now only seeds the `no-reply` account's initial password
(`inbuxa-seed`'s `sender-password`) and is not a sender credential.

**Password policy and first-seed recovery.** Inbuxa requires account passwords
to be 8–128 characters with strength score ≥ 3 (zxcvbn), and it checks this
when it creates the seeded administrator and sender. `--seed` writes a
`started` marker before running its calls and refuses to run again on a store
that holds one, so a weak password (or a failure during the first seed) leaves
the init container crash-looping until the store is cleared: drop the `inbuxa`
database and let the fresh database re-run the seed (or clear the seed marker
`Ks` in the store's data). Choose passwords that pass the policy before the
first seed.

## Who sends through it

Staging and prod point every app's mail transport at Inbuxa's mail host
(`mail.<domain>`, port 465, implicit TLS) as `no-reply@<domain>`:

| App            | Transport                                                                                                         |
| -------------- | ----------------------------------------------------------------------------------------------------------------- |
| Keycloak       | realm `smtpServer` → `mail.<domain>:465`, SSL, auth, no-reply app password (Admin API)                            |
| Forgejo        | `[mailer]` → `PROTOCOL = smtps`, `mail.<domain>:465`, `GITEA__mailer__PASSWD` from `sites-mail`                   |
| Nextcloud      | `zz-talos-cloud-smtp.config.php` reads `TALOS_CLOUD_SMTP_PASSWORD_FILE` from the seeder-owned `sites-mail` secret |
| Sites          | `sites-mail` secret → `mail.<domain>:465`, TLS + AUTH PLAIN in `mail.js`                                          |
| Nextcloud Mail | every member's mailbox provisioned with IMAPS 993 / submissions 465 (SSL)                                         |

Local keeps `smtp4dev`; the demo has no transport and no mail server.

## Sign-in directory, roles and the Keycloak cutover

Inbuxa signs users in through a per-domain `x:Directory` of `@type: "Oidc"` for
the platform's Keycloak realm:

- `description` is non-empty, `issuerUrl` is
  `https://auth.<domain>/realms/talos-cloud`, `requireAudience` is `inbuxa`,
  `requireScopes` is `{"openid": true, "email": true}`, `claimUsername` is
  `preferred_username`, `usernameDomain` is `<domain>`, `claimName` is `name`
  and `claimGroups` is `groups`. `opaqueTokens` stays unset (the default
  rejects opaque tokens; every consumer sends a Keycloak JWT with the `inbuxa`
  audience). These fields and the `requireAudience`/`opaqueTokens` validation
  were checked against the pinned server image `27.1-rc.65` registry schema.
- `seed.json` creates the directory and a passwordless
  `service-account-inbuxa-seeder@<domain>` account with the `Admin` role on a
  new store, but leaves `Domain.directoryId` and the server-default
  `x:Authentication.directoryId` unset so the store starts on the internal
  directory. The seeder reconciles the directory on every pass by listing
  `x:Directory/get {"ids": null}` and matching the issuer (the object has no
  queryable index beyond `memberTenantId`), ensures the seeder account exists
  with `Admin` (never a password credential), and only then points the domain's
  `directoryId` at it. It also points the server-default
  `x:Authentication.directoryId` at the same directory: Inbuxa picks a token's
  directory from its address claims with `email` first (DIR-2), and a member's
  `email` is their secondary address on another domain, so the console's
  Keycloak token reaches the OIDC directory only through this default.

**The switch and rollback (operator-gated).** The directory is off by default.
Flip the two operator settings in order: `INBUXA_DIRECTORY_SSO=1` in
`seeder-env` (default `0`) so the seeder points `Domain.directoryId` and the
server-default `x:Authentication.directoryId` at the OIDC directory, then
`INBUXA_ADMIN_AUTH_MODE=keycloak` on the Inbuxa Admin console
(`src/apps/inbuxa-admin/README.md`). With the domain's directory OIDC, Inbuxa
refuses password sign-in (DIR-29) and the console has no password page, while
app passwords/API keys and already-issued server tokens keep working (DIR-3,
DIR-8). Roll back by setting `INBUXA_DIRECTORY_SSO=0` and the console back to
`inbuxa`: the seeder sets `Domain.directoryId` and the server default to `null`,
which restores the internal directory without a restart (DIR-17); existing
server-issued tokens are not revoked. An operator can also set both to `null`
directly over the admin API.

The full operator procedure — preconditions, staging-then-prod steps,
verification, rollback, break-glass and the retired SOPS values cleanup — is
[`docs/runbooks/inbuxa-sso-cutover.md`](../../../docs/runbooks/inbuxa-sso-cutover.md).

**Seeder sign-in.** The seeder prefers a Keycloak client-credentials token for
the `inbuxa-seeder` client, minted from the `inbuxa-seeder` Secret
(`client-id`, `client-secret`, `issuer`) the Keycloak reconciliation publishes,
and uses it as the JMAP bearer token. The `inbuxa-seeder` client requests the
`profile` scope and carries a hardcoded `upn` claim
`service-account-inbuxa-seeder@<domain>`, so its token names the mail domain's
address (Inbuxa selects the domain's directory by address claim, DIR-2) and
DIR-28 resolves the account. Do not set an `email` attribute on
`service-account-inbuxa-seeder`: Inbuxa reads `email` before `upn` when
choosing a domain's directory (DIR-2). While the domain is internal the server refuses
that token, so the seeder falls back to its password PKCE sign-in at
`/api/auth` as `admin@<domain>` (the `inbuxa-admin` client, redirect
`https://mail-admin.<domain>/oauth/callback`). The token obtained before a
directory switch stays valid after it (DIR-8), so the run that flips the
directory finishes with the token it authenticated with; the next run
authenticates with the service token because the seeder account already exists
with `Admin`.

**Admin role mapping.** On every pass the seeder reads
`talos-cloud-admins` membership through the Keycloak Admin API
(`/groups` → `/groups/<id>/members`) and reconciles each member's Inbuxa
account role: admins get `{"@type": "Admin"}`, other members `User`. Existing
accounts are updated when membership changes; the role patch touches only
`roles`, leaving the app-password credentials untouched. The seeded
`admin@<domain>` (Admin) and `no-reply@<domain>` (User) accounts are never
touched by the member loop.

**Break-glass.** A domain whose directory is unreachable has no fallback
(DIR-4) — sign-in fails while app passwords keep mail working, and a Keycloak
outage has no keyless fallback. Set `INBUXA_RECOVERY_MODE=1` and
`INBUXA_RECOVERY_ADMIN=<user>:<password>` (or
`INBUXA_RECOVERY_ADMIN_FILE`) on the Inbuxa Deployment to start the
pre-directory recovery administrator, which holds every permission even when
the OIDC directory is broken; use it to set the domain's `directoryId` and the
server-default `x:Authentication.directoryId` back to `null`, or repair the
directory. The recovery listener uses
`INBUXA_RECOVERY_MODE_BIND` (default `[::]`), `INBUXA_RECOVERY_MODE_PORT`
(default `8080`) and `INBUXA_RECOVERY_MODE_URL` (upstream Inbuxa 27.1-rc server
settings, repository `https://git.coffeylabs.org/inbuxa/inbuxa-server`; this
platform pins that server image (`27.1-rc.65`) in
`src/apps/inbuxa/k8s/inbuxa.yaml`). Recovery mode disables the mail listeners,
so remove those variables and roll back to the normal Deployment afterwards.

## Mailboxes and the seeder

`src/scripts/seed-platform.sh` reconciles one Inbuxa `User` account per realm
member through the admin API (`http://inbuxa-admin-api:8080/jmap`), using the
`inbuxa-seeder` Keycloak service token with the integrated password PKCE
fallback described above, creating missing accounts while matching by name and
domain (the role comes from `talos-cloud-admins` membership). Account removal
deletes the Inbuxa mailbox before the realm user (the last step), keeping
erasure complete; realm logins whose local part is `admin` or `no-reply` are
skipped because those are the seed's own accounts.

**App passwords, not a derivation key.** Every member and the `no-reply` sender
authenticate with an Inbuxa app password (`x:AppPassword`). The server generates
the secret and returns it only at creation. The seeder tags each credential's
description with a 12-hex fingerprint of the secret a consumer holds
(`Talos Cloud Nextcloud Mail <fingerprint>` for members, `Talos Cloud platform
sender <fingerprint>` for `no-reply`), so a run that reads the same stored value
converges on the existing credential; when the stored value is missing, cannot
be decrypted or does not match, the seeder creates a new credential, stores it,
and only then destroys the stale ones. A fingerprint is not the secret.

Members' app passwords are stored encrypted in their provisioned Nextcloud Mail
account through Mail's provisioning manager; the seeder reads the stored value
back before deciding. On the internal directory new Inbuxa member accounts get a random,
never-published primary password because app passwords are the authentication
path; on an OIDC domain Inbuxa refuses password credentials on the external
directory (DIR-13), so the account is created without one and its app password
is still the credential. **Existing
mailboxes keep working**: their primary password is left untouched, and the next
seeder run creates a member app password, replaces the stored Nextcloud Mail
password, and records the credential marker; there is no manual migration. The
old derivation key (`INBUXA_MAIL_DERIVATION_KEY`) and `mail-derivation-key` in
`nextcloud-credentials` are retired and ignored — remove them at leisure; no
code reads them. Local smtp4dev accepts any credential, so local members get the
fixed development value `smtp4dev` instead of an Inbuxa app password. (Anyone who
can read Nextcloud's database together with its app secret can decrypt the
stored Mail credentials.)

The `no-reply` app password is distributed to every sender: the seeder writes
it into the `sites-mail` Secret, updates the Keycloak realm's `smtpServer`
through the Admin API, and rolls Sites, Forgejo and Nextcloud when that Secret
changes. Forgejo consumes it as `GITEA__mailer__PASSWD` (overriding `app.ini`),
Nextcloud through `TALOS_CLOUD_SMTP_PASSWORD_FILE`, Sites through `sites-mail`, and Keycloak
reads the realm setting live. A stale sender app password is removed only after
all four consumers have the new value.

## Not here yet

- Webmail and a member-facing app-password UI (the seeder provisions members'
  app passwords onto Nextcloud Mail).
- MTA-STS enforced delivery; the policy stays in testing mode by default.
- DANE and a logger/monitoring integration.

The administration console is **here**, not on the list above: it is deployed at
`mail-admin.<domain>` in staging and prod (`src/apps/inbuxa-admin/`), behind the
`talos-cloud-admins` gate. It signs in with the seeded Inbuxa `admin@<domain>`
credential through Inbuxa's own OAuth while the operator cutover flags are off,
and with Keycloak SSO once both `INBUXA_DIRECTORY_SSO=1` and
`INBUXA_ADMIN_AUTH_MODE=keycloak` are on; the HTTPS front serves only the
server's own endpoints. Operator steps are in
[`docs/runbooks/inbuxa-sso-cutover.md`](../../../docs/runbooks/inbuxa-sso-cutover.md).
