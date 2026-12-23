# Euro-Office

The editors behind Nextcloud Office: Word, Excel and PowerPoint documents, in
the browser, on our own infrastructure.

    https://office.talos-cloud.local

It is a second process, not a Nextcloud app. The drive stores the files and
decides who may open them; this pod renders and edits them. Neither works
without the other, and the browser talks to both.

## Why Euro-Office and not Collabora

They are two products with two connector apps. Collabora Online's connector is
`richdocuments`, published as "Nextcloud Office (Collabora)"; Euro-Office's is
`eurooffice`, published as "Nextcloud Office" — and the platform follows the
second: Euro-Office is the sovereign fork of ONLYOFFICE, published by Nextcloud
and its partners, with the OOXML fidelity the drive's users actually need.

Its licence is AGPL-3.0 with the additional terms of Section 7 (notice and
attribution retention, modifications recorded in `MODIFICATIONS.txt`). The image
ships those notices; nothing is removed in this deployment.

## How it is deployed

Raw manifests — the vendor publishes an image and no chart, so a HelmChart CR
would only be a chart of our own invention:

| File                      | What it carries                                                 |
| ------------------------- | --------------------------------------------------------------- |
| `k8s/workload.yaml`       | the Deployment and the Service, the JWT and the database wiring |
| `k8s/ingress.yaml`        | `office.talos-cloud.local`, Traefik, TLS                             |
| `k8s/storage.yaml`        | a hostPath PV under `storage/euro-office` and its claim         |
| `k8s/network-policy.yaml` | deny-all, the ingress in, two peers out                         |

`ghcr.io/euro-office/documentserver:v9.3.8` is pinned by tag and digest. It is
the vendor's image as shipped: nothing is built and no app is installed at run
time, which is the same rule that keeps `user_oidc` inside the Nextcloud image.

## The three addresses

The connector holds three, and they are not interchangeable:

| Key in Nextcloud            | Value                          | Who uses it                                  |
| --------------------------- | ------------------------------ | -------------------------------------------- |
| `DocumentServerUrl`         | `https://office.talos-cloud.local/` | the browser, to load the editor              |
| `DocumentServerInternalUrl` | `http://euro-office/`          | Nextcloud, for its health check and fonts    |
| `StorageUrl`                | `http://nextcloud:8080/`       | the document server, to fetch and save files |

The public one is the only address a browser can use. The other two keep
server-to-server traffic on the cluster network: no round trip back through
Traefik, no TLS to the platform's own CA, and nothing that depends on the host
resolving `*.talos-cloud.local`.

## The JWT

The editors do not authenticate anyone. The connector signs every request with a
secret both sides hold (`JWT_SECRET` in the container, `jwt_secret` in the
connector's app config), and the document server refuses a request it cannot
verify. That is the whole of its authorization.

`scripts/set-secrets.sh` generates it once and keeps it in
`euro-office-credentials`; an apply reuses what it finds. The Nextcloud seed
reads the same Secret, so the two cannot disagree — which matters because a
mismatch surfaces as "the document server cannot be reached", not as a secret
problem. HS256 refuses a key shorter than 32 characters, and the script refuses
one before it reaches the cluster.

**Rotating the JWT is one platform operation.** The script writes the new value
and restarts this deployment; the drive's connector keeps the old one until its
own seed runs. A full `make apply` converges both in one run — this app first, the
drive second. `make apply APP=euro-office` alone is a tool, and leaves the
editors and the drive disagreeing until the drive is applied.

**The database password rotates in one place too.** The postgresql app never
changes an existing role's password; when a credential differs from the one in
`euro-office-credentials`, `set-secrets.sh` calls the postgresql app's
`set-role-password.sh` (role, password and database ownership), then writes the
Secret and restarts the pod — so the role, the Secret and the container move
together.

## Why there is no SSO in front of it

`oauth2-proxy` would break it. The editor page is fetched by a browser that has
a Nextcloud session, not a Keycloak one, and the editor itself then calls the
document server directly over a websocket. Authorization is the JWT above; the
document server holds no files and no accounts, so there is nothing behind the
door to protect beyond the editing session itself.

What does bound it:

- `EXAMPLE_ENABLED=false` — the bundled `/example/` has no access control;
- `ADMINPANEL_ENABLED=false` — the administration panel is not started;
- the NetworkPolicy — the pod reaches the database, the drive and DNS, nothing
  else. Inbound it admits the ingress controller (browsers) and the drive's own
  pod (the connection check and font lookups).

## The database

The shared PostgreSQL, database and role `eurooffice` (`EURO_OFFICE_POSTGRESQL_*`
in `.env.dist`), provisioned by the postgresql app.

The image's own PostgreSQL is deliberately not used. Its datadir is created at
build time, and a fresh Kubernetes volume hides it, so the container exits on
first start — the vendor documents this. An external database is both the
platform's one-database-per-consumer rule and the only form that works here.

## What is on the volume

One hostPath PV, two subPaths: the cache of documents that are currently open,
and the runtime state under `/var/www/euro-office/Data`. Neither
`/etc/euro-office/documentserver` nor `/var/log/euro-office/documentserver` is
mounted: the image ships content in both — the configuration and the log
subdirectories supervisord writes into — and an empty mount hides it, so the
server does not start. Configuration arrives as environment variables, written
into `local.json` at every start.

The service logs therefore live in the container layer, not on the volume, and a
restart discards them: `kubectl logs` shows the entrypoint's startup output, and
the per-service logs are files under `/var/log/euro-office/documentserver` inside
the pod (and `/var/log/supervisord.log`) while it runs. Persisting them means an
init container that recreates the shipped tree on the volume first.

## Sizing, and the honest gap

|          | Value         | Why                                                     |
| -------- | ------------- | ------------------------------------------------------- |
| requests | 300m CPU, 1Gi | the drive beside it asks for 512Mi                      |
| limits   | 2 CPU, 2Gi    | 2Gi is the namespace LimitRange's per-container maximum |

The vendor asks for 4 GB of RAM and 8 GB for multi-user use, and it is
right: a large presentation will exhaust 2Gi. Raising that is a LimitRange and
quota decision for the whole namespace, not one this module can make alone, and
2Gi is recorded here as the gap rather than hidden behind a default.

The office is also what made the namespace's CPU ceiling visible. Its editors
want two cores, and the quota had been sized exactly to what the platform
already ran — so the next pod, including the platform's own cron jobs, was
refused for `limits.cpu`. `src/platform/k8s/namespace.yaml` raises the ceiling
by the margin the office needs, which is what that file is for.

## Verifying it

```sh
curl -s https://office.talos-cloud.local/healthcheck          # true
make creds                                               # the URL beside the rest
make e2e FILE=specs/nextcloud.spec.js                    # a document opens
```

The check that matters is the connector's own: `occ eurooffice:documentserver
--check` runs from the drive's pod, fetches an empty document through
`StorageUrl` and converts it — the seed runs it on every apply, so an apply that
leaves the office unreachable fails rather than looking successful.

## Credentials

There are none to sign in with. `euro-office-credentials` holds the JWT and the
database password, both consumed by the pods; neither is printed by `make creds`.
