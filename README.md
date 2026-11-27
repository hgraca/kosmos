# Kosmos

A self-hosted, EU-sovereign alternative to Google, built from free software. One
account on one instance gives a person email, a website, git hosting and file
sync — without handing their data to a hyperscaler.

Today the platform is the substrate for that: an identity provider every
application trusts, per-user git and web hosting, per-user object storage, and one
ingress controller in front of all of it. Everything runs as a single-node k3d
cluster driven by one `Makefile`.

## Seeded users

`make seed` creates the realm, its users and everything attached to them, so
these accounts work on a fresh cluster with no manual setup.

| User           | Password       | Group            | Can                                                                                                                                                                        |
| -------------- | -------------- | ---------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `kosmos-admin` | `kosmos-admin` | `kosmos-admins`  | the platform administrator: Garage console, Traefik dashboard, Forgejo instance admin, own site at `kosmos-admin.kosmos.local`, own S3 bucket, owner of `kosmos-admin-org` |
| `user1`        | `user1`        | `kosmos-users`   | own site at `user1.kosmos.local` with its CMS, own `user1/site` repository and `user1-org`, own S3 bucket — no admin surfaces                                              |
| `user2`        | `user2`        | `kosmos-users`   | same as `user1`, at `user2.kosmos.local` and `user2-org`                                                                                                                   |
| `admin`        | `admin`        | — (master realm) | Keycloak's own console at `auth.kosmos.local/admin/`; **not** a user of any application                                                                                    |

Two administrators, deliberately different identities: `kosmos-admin` uses the
platform and cannot open the Keycloak console, `admin` governs Keycloak and cannot
sign in to any application. `make creds` prints them, plus the Traefik dashboard's basic-auth pair
(`admin` / `admin`).

**These passwords exist because `KOSMOS_ENV=dev` is the default: in development
every password is its own username.** Any other environment takes real secrets
from `.env` and the seeder stops applying that rule. Two details worth knowing
before the first login:

- `admin` signs in at `/admin/` (the console); `kosmos-admin` signs in at the
  account console or any application.
- The platform admin's site is `kosmos-admin.kosmos.local`: a site answers on its
  owner's login, not on the local part of their email.

Add a user by declaring it in `src/apps/keycloak/config/kosmos-realm.json` and
running `make seed`: its Forgejo account, organisation, site repository, ingress
rule and S3 bucket follow automatically. A visitor can also create their own
account from the **Sign Up** button on `kosmos.local` — the login they choose is
the address they get, and the seeder provisions the rest within a minute.

Forgejo signs in through Keycloak only — its own username/password form is
disabled and the button reads "Sign in with Kosmos". Members of `kosmos-admins`
are the instance administrators; every user additionally owns `<user>-org`.

## Who can do what

Four personas, from the outside in:

| Persona            | Identity                          | Signs in at                        |
| ------------------ | --------------------------------- | ---------------------------------- |
| **Visitor**        | anonymous                         | nothing                            |
| **Member**         | `user1`, `user2` — `kosmos-users` | any app, through Keycloak          |
| **Platform admin** | `kosmos-admin` — `kosmos-admins`  | any app, plus the admin panels     |
| **Realm admin**    | `admin` — master realm only       | the Keycloak console, nothing else |

| Surface                                          | Visitor           | Member                        | Platform admin                 | Realm admin          |
| ------------------------------------------------ | ----------------- | ----------------------------- | ------------------------------ | -------------------- |
| `kosmos.local`, `www.kosmos.local` — public site | read              | read                          | read                           | read                 |
| `<slug>.kosmos.local` — a user's site            | read              | read                          | read                           | read                 |
| `<slug>.kosmos.local/admin/` — that site's CMS   | ✗                 | own site                      | own site                       | ✗                    |
| `git.kosmos.local` — forge                       | public repos only | own repos, own `<user>-org`   | everything, incl. `/-/admin`   | ✗                    |
| `auth.kosmos.local` — own account                | ✗                 | own profile, sessions, groups | same                           | ✗                    |
| `auth.kosmos.local/admin/` — Keycloak console    | ✗                 | ✗                             | ✗                              | full                 |
| `garage.kosmos.local` — storage console          | ✗                 | 403                           | all buckets                    | ✗                    |
| `s3.kosmos.local` — object storage               | ✗                 | own bucket, read/write        | own bucket                     | ✗                    |
| `traefik.kosmos.local` — dashboard               | ✗                 | 403                           | routing, services, middlewares | ✗                    |
| `traefik-fallback.kosmos.local` — break-glass    | ✗                 | ✗                             | basic auth (`admin`)           | basic auth (`admin`) |
| `mailpit.kosmos.local` — dev mail                | read              | read                          | read                           | read                 |

## Applications

| App            | What                                                                               | Reached at                                                                 |
| -------------- | ---------------------------------------------------------------------------------- | -------------------------------------------------------------------------- |
| `traefik`      | ingress, TLS, dashboards                                                           | `traefik.kosmos.local` (SSO), `traefik-fallback.kosmos.local` (basic auth) |
| `keycloak`     | identity and SSO, realm `kosmos`                                                   | `auth.kosmos.local`                                                        |
| `forgejo`      | git hosting, OIDC client                                                           | `git.kosmos.local`, SSH on `2222`                                          |
| `sites`        | every site: the platform's, one per user, one per organisation — Astro + Decap CMS | `kosmos.local`, `www.`, `<slug>.`, `<org>.`                                |
| `garage`       | S3 object storage; one bucket and key per user                                     | `s3.kosmos.local` (region `garage`)                                        |
| `garage-webui` | storage console, `kosmos-admins` only                                              | `garage.kosmos.local`                                                      |
| `oauth2-proxy` | puts the admin surfaces behind Keycloak                                            | internal                                                                   |
| `postgresql`   | database for Keycloak and Forgejo                                                  | internal                                                                   |
| `mailpit`      | catch-all SMTP for development, never shipped                                      | `mailpit.kosmos.local`                                                     |
| `coredns`      | in-cluster resolution of `*.kosmos.local`                                          | internal                                                                   |

`openbao` and `valkey` are parked in the tree with a `DISABLED` marker: they are
not applied and hold no data.

## Running it

```sh
make up        # create the cluster, install ingress, import local images
make apply     # apply every app
make seed      # realm users, Forgejo accounts, sites, S3 buckets and keys
make creds     # the credentials above, read from the cluster
make test      # integration suite + browser end-to-end flows
make qa <br>   # put a branch on this checkout and wait until the site serves it
```

`make reset` does all of it from scratch; `make purge` deletes the cluster and the
data under `storage/`.

Everything answers on `*.kosmos.local` at `127.0.0.2` with locally-trusted mkcert
TLS. Per-user sites need a wildcard name, which `/etc/hosts` cannot express, so
host DNS goes through the packaged dnsmasq — `scripts/install-host-dns.sh`
installs it and `make host-dns-check` verifies it.

### The cluster's subnet

The cluster brings its own Docker network, and Docker hands networks out of
`172.16/12` by default — the same range most VPNs use. A bridge that lands on a
VPN subnet makes `dev br-…` win over the VPN route, and every host behind it goes
unreachable, in unrelated projects too. So the cluster is pinned to `198.18.0.0/16`
(`K3D_SUBNET`, reserved for benchmarking and unused in practice) and `make up`
runs `scripts/check-subnet.sh` first, which refuses any subnet this host already
routes somewhere other than a gateway. Set `K3D_SUBNET` to move it; the check runs
on creation, so change it before `make up`, not after.

## In-cluster DNS

Pods cannot use the host's `/etc/hosts`, so during `make apply`
`src/apps/coredns/scripts/set-coredns-hosts.sh` maps every Ingress hostname to
Traefik's ClusterIP in the `coredns-custom` ConfigMap. This is not cosmetic:
Forgejo calls Keycloak's token endpoint at `https://auth.kosmos.local`, and the
issuer must match the public URL exactly, so that call has to traverse Traefik
rather than the service. A new app with an Ingress gets coverage on the next
apply.

## Where to look next

| Question                                  | Go to                                                       |
| ----------------------------------------- | ----------------------------------------------------------- |
| what an app deploys and needs             | `src/apps/<app>/README.md`                                  |
| apply order, hooks, per-app special cases | `Makefile`                                                  |
| routing, TLS, ingress contracts           | `src/apps/traefik/`                                         |
| users, groups, SSO contracts              | `src/apps/keycloak/README.md`, `src/apps/forgejo/README.md` |
| test conventions                          | `tests/Integration/` (mirrors `src/`), `tests/e2e/`         |
