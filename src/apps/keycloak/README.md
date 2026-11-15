# Keycloak

Identity and SSO provider for the Kosmos platform.

Image: `quay.io/keycloak/keycloak:26.8.2` (Apache-2.0)

## Role in the Kosmos stack

One realm, `kosmos`, is the platform's identity domain. Every application that
offers a login is an OIDC client of this realm.

| Group           | Purpose                                              |
| --------------- | ---------------------------------------------------- |
| `kosmos-admins` | platform administrators, full access in every client |
| `kosmos-users`  | regular users; must not reach any admin backoffice   |

The realm, both groups, the admin user and the `forgejo` client are declared in
`config/kosmos-realm.json` and imported at startup (`--import-realm`).

`scripts/set-config.sh` renders that template with the real secrets into the
`keycloak-realm` ConfigMap — the template is committed, the rendered JSON is
not. Keycloak imports a realm only when it does not exist yet, so **changing the
realm means deleting it** (or editing it in the console); a re-apply does not
rewrite a live realm.

## Configuration

| Variable                                           | Purpose                                                                                  |
| -------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| `KEYCLOAK_ADMIN_USERNAME` / `_PASSWORD` / `_EMAIL` | `admin`: the Keycloak **server** administrator, in the master realm                      |
| `KEYCLOAK_REALM_ADMIN_*`                           | `kosmos-admin`: the **platform** administrator, a user of the `kosmos` realm             |
| `KEYCLOAK_USER_*`, `KEYCLOAK_USER2_*`              | ordinary users of the `kosmos` realm                                                     |
| `KEYCLOAK_POSTGRESQL_USERNAME` / `_PASSWORD`       | the database role provisioned by the `postgresql` app                                    |
| `FORGEJO_OIDC_CLIENT_SECRET`                       | the secret of the `forgejo` OIDC client                                                  |

Two administrators, deliberately different identities: `admin` governs Keycloak
itself and cannot sign in to any application; `kosmos-admin` uses the platform
and cannot open the Keycloak console.

In development (`KOSMOS_ENV=dev`, the default) every password **is** its
username — `admin`/`admin`, `kosmos-admin`/`kosmos-admin`, `user1`/`user1`,
`user2`/`user2`. `scripts/set-config.sh` applies that, and the seeder enforces it
on users that already exist.

Secrets reach the pod as `keycloak-db-credentials` and
`keycloak-bootstrap-credentials`. `KEYCLOAK_HOSTNAME` is not configurable on
purpose: the issuer must be `https://auth.kosmos.local` so tokens carry the
same `iss` that clients validate.

## Routing

`https://auth.kosmos.local` is the platform's identity page and lands on the
`kosmos` account console. Keycloak's own root would send a visitor to the
master-realm admin console, where a `kosmos` user appears signed out and their
password is refused — that console belongs to `admin` and is reached explicitly
at `/admin/`. `k8s/ingressroute-account.yaml` carries that redirect, with an
explicit router priority because the Ingress for the same host outranks it by rule
length.


`https://auth.kosmos.local` through Traefik (`KC_HOSTNAME` +
`KC_PROXY_HEADERS=xforwarded`). The host machine needs the matching `/etc/hosts`
entry — the in-cluster CoreDNS block is built from the Ingress automatically, but
the browser resolves through the host file.

The container is **not** read-only-root: the first start rebuilds the server
image in place under `/opt/keycloak/lib/quarkus`, which ships prebuilt content, so
an overlay there would hide it. A custom image built with `kc.sh build` plus
`start --optimized` is the way to make it read-only again.

Health is served on the management port 9000 (`/health/started`, `/health/ready`,
`/health/live`), which is not routed.

## Client scopes

A realm imported from JSON does **not** get Keycloak's built-in client scopes, so
`config/kosmos-realm.json` declares the ones this platform needs: `profile`
(`preferred_username`, full name), `email` (`email`, `email_verified`) and `groups`
(group membership). The `forgejo` client lists all three as default scopes.

Two import traps worth remembering:

- Declaring `clientScopes` replaces the built-ins: anything a client requests and
  the realm does not declare comes back as `invalid_scope`.
- A group-membership mapper must set `claim.name` explicitly. Imported without it,
  the mapper runs but emits no claim at all.

## Adding a client

Add it to `config/kosmos-realm.json` — client id, redirect URIs, and the
`groups` protocol mapper when the client needs group membership in its tokens.
A client secret belongs in `.env`, never in the template.
