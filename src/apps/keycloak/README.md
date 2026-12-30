# Keycloak

Identity and SSO provider for the Talos Cloud platform.

Image: `quay.io/keycloak/keycloak:26.8.2` (Apache-2.0)

## Role in the Talos Cloud stack

One realm, `talos-cloud`, is the platform's identity domain. Every application that
offers a login is an OIDC client of this realm.

| Group                | Purpose                                              |
| -------------------- | ---------------------------------------------------- |
| `talos-cloud-admins` | platform administrators, full access in every client |
| `talos-cloud-users`  | regular users; must not reach any admin backoffice   |

The realm, both groups, the admin user and the `forgejo` client are declared in
`config/realm.json` and imported at startup (`--import-realm`).

`scripts/set-config.sh` renders that template with the real secrets into the
`keycloak-realm` ConfigMap — the template is committed, the rendered JSON is
not. Keycloak imports a realm only when it does not exist yet, so **changing the
realm means deleting it** (or editing it in the console); a re-apply does not
rewrite a live realm.

## Configuration

| Variable                                           | Purpose                                                                                |
| -------------------------------------------------- | -------------------------------------------------------------------------------------- |
| `KEYCLOAK_ADMIN_USERNAME` / `_PASSWORD` / `_EMAIL` | `admin`: the Keycloak **server** administrator, in the master realm                    |
| `KEYCLOAK_REALM_ADMIN_*`                           | `talos-cloud-admin`: the **platform** administrator, a user of the `talos-cloud` realm |
| `KEYCLOAK_USER_*`, `KEYCLOAK_USER2_*`              | ordinary users of the `talos-cloud` realm                                              |
| `KEYCLOAK_POSTGRESQL_USERNAME` / `_PASSWORD`       | the database role provisioned by the `postgresql` app                                  |
| `FORGEJO_OIDC_CLIENT_SECRET`                       | the secret of the `forgejo` OIDC client                                                |

Two administrators, deliberately different identities: `admin` governs Keycloak
itself and cannot sign in to any application; `talos-cloud-admin` uses the platform
and cannot open the Keycloak console.

In development (`TALOS_CLOUD_ENV=local`, the default) and in the ephemeral
demo (`TALOS_CLOUD_ENV=demo`) every password **is** its username. For the
console administrator that is `admin`/`admin`; for the realm's users the
username is the address Talos Cloud issued — `<user>@talos-cloud.local` in
`local`, `<user>@talos-cloud.eu` in the demo — so `user1@talos-cloud.local` signs
in with `user1@talos-cloud.local`, and likewise `talos-cloud-admin@talos-cloud.local` and
`user2@talos-cloud.local`; in the demo the same three carry the `talos-cloud.eu`
suffix. `scripts/render-realm.sh` applies that when the seeder
creates a declared user; an existing user keeps the password it has, so a
password a member changed at `/account` survives the seed's minute pass.
On the local cluster, `make reset-credentials` restores every declared user's
password to the rendered value (`scripts/reset-users.sh`); the demo's route is
re-provisioning (`gitops/demo/README.md`).

Outside `local` and `demo` the realm carries a password policy, and it bites at
two different moments. A declared user **being created** takes its password from `.env` through
`kcadm`, so a value shorter than the policy — or equal to its username — fails the
apply. A declared user that **already exists** keeps the password it has: the
seeder prints `exists` and does not touch it, deliberately, because a real person
may have changed it. A realm therefore does not inherit the policy's floor on its
existing accounts, and moving one from `dev` to `staging` needs
`make reset-credentials` before the policy means anything. The floor is
`PASSWORD_MIN` in `src/apps/sites/signup.js`, which the portal enforces on
sign-up; a test holds the two numbers equal.

Secrets reach the pod as `keycloak-db-credentials` and
`keycloak-bootstrap-credentials`. `KEYCLOAK_HOSTNAME` is not configurable on
purpose: the issuer must be `https://auth.talos-cloud.local` so tokens carry the
same `iss` that clients validate.

## Realm attributes

The committed template carries no secret and no environment-specific setting.
`scripts/realm-attributes.sh` decides the ones that depend on where the platform
runs, and both consumers source it — so a fresh cluster and an existing one
cannot disagree. Two different axes decide them, which a single "dev and staging"
column used to hide:

| Attribute              | `local` (a developer's own cluster)   | `demo` (the ephemeral public box)      | `staging` / `prod`                                                              |
| ---------------------- | ------------------------------------- | -------------------------------------- | ------------------------------------------------------------------------------- |
| `smtpServer`           | `smtp4dev:1025`, no auth              | unset — there is no MTA                | `mail.<domain>:465`, SSL + auth (`no-reply` sender; password set by the seeder) |
| `resetPasswordAllowed` | `true`, since mail can be sent        | `false`, so no link that cannot send   | `true`, Inbuxa can send                                                         |
| `passwordPolicy`       | none — a dev password is the username | none — a demo password is the username | `length(12) and notUsername and notEmail`                                       |
| `bruteForceProtected`  | `true`                                | `true`                                 | `true`                                                                          |

The mail pair follows _whether a transport exists_ — the developer's cluster
runs smtp4dev, staging and prod run Inbuxa — while the policy follows _whether the credentials are disposable_,
which `local` and the ephemeral demo are and a shared instance is not. The
committed/rendered realm carries no sender password: in staging and prod the
seeder reconciles the no-reply Inbuxa app password into `smtpServer` over the
Admin API on every pass and rotates it with the `sites-mail` Secret.

Two paths write them, and both are needed: `scripts/render-realm.sh` renders the
template that `--import-realm` reads, which only runs for a realm that does not
exist yet; `scripts/bootstrap.sh` then applies the same values through
`kcadm.sh` on every apply, which is what reaches a realm that already exists.
Where Inbuxa runs, `bootstrap.sh` skips `smtpServer`: its password is a dynamic
app password the seeder reconciles through the Admin API, so an apply must not
reset it.

`render-realm.sh` is separately runnable:
`tests/Integration/src/apps/keycloak/realm-configuration-test.sh` renders it for
each environment and asserts the result, rather than grepping the scripts.

## Routing

`https://auth.talos-cloud.local` is the platform's identity page, not a destination:
the bare host redirects to the portal, and both realms' account-console paths
(`/realms/{talos-cloud,master}/account…`) are answered with the portal's own 404 — a
person manages their account inside the portal. Keycloak's own root would send a
visitor to the master-realm admin console, where a `talos-cloud` user appears signed
out and their password is refused — that console belongs to `admin` and is
reached explicitly at `/admin/`.

`k8s/ingressroute-account.yaml` carries those routes with an explicit router
priority because the Ingress for the same host outranks them by rule length. The
same file routes the assets the portal's 404 is built from (`/_astro/*` and
`/favicon.svg`): Astro builds them for `talos-cloud.local`, so left unrouted they reach
the provider instead and the page comes back unstyled. The integration test asks
the running cluster for the answer — the page, and each asset it links — because
a manifest check passes while the page is still broken. That image is not rebuilt
by the bootstrap: run `src/apps/sites/scripts/build-image.sh` and roll the
deployment, or a tree ahead of the image fails exactly as the defect does.

`https://auth.talos-cloud.local` through Traefik (`KC_HOSTNAME` +
`KC_PROXY_HEADERS=xforwarded`). The host machine needs the matching `/etc/hosts`
entry — the in-cluster CoreDNS block is built from the Ingress automatically, but
the browser resolves through the host file.

The container is **not** read-only-root: the first start rebuilds the server
image in place under `/opt/keycloak/lib/quarkus`, which ships prebuilt content, so
an overlay there would hide it. A custom image built with `kc.sh build` plus
`start --optimized` is the way to make it read-only again.

Health is served on the management port 9000 (`/health/started`, `/health/ready`,
`/health/live`), which is not routed.

## Themes

Two theme types, one palette. `theme/login/` covers the sign-in flow and
`theme/account/` the account console; both are children of the upstream theme for
their type, so neither forks a template and an upstream upgrade keeps working.

### The login pages

`theme/login/` makes the sign-in pages look like the rest of Talos Cloud — the same
palette, the same mono labels, the same quiet card. It **inherits** the upstream
`keycloak.v2` theme and replaces one template only: `footer.ftl` carries the
platform legal links (an explicit minimal override, projected into the pod by
`set-config.sh` and `k8s/keycloak.yaml`). Every other class the upstream templates
render comes from a `kc*Class` property in `theme.properties`.

### The account console

`theme/account/` inherits the upstream `keycloak.v3` theme (the React application)
and touches no component either. The console reads its whole palette from
`--pf-v5-*` custom properties, so `resources/css/talos-cloud.css` maps that family onto
the semantic tokens — one mapping repaints every screen, including the ones this
project never opens. Its inherited `index.ftl` loads the theme's styles **after**
the application's own bundle, which is what lets the mapping win, and its script in
the head, before the application mounts.

PatternFly names its ramp twice — `light-*` for content on dark chrome, `dark-*`
for dark chrome itself — and components remap between them. Talos Cloud has no dark
chrome, so both families land on the same tokens: the masthead is a quiet surface
rather than a black bar, and the upstream Keycloak logo is replaced by the realm's
name in the mono mark the site's labels use.

### Both

**The palette is generated, never committed.** `scripts/set-config.sh` runs
`src/design-system/build.mjs --out` at apply time and puts the result into the
`keycloak-theme` ConfigMap beside the stylesheets and the script. Keycloak reads a
theme as a directory, so the flat ConfigMap keys are mounted back out as
`{login,account}/{theme.properties,resources/{css,js}}` by `k8s/keycloak.yaml`.
Colours are named once, in `src/design-system/tokens/`; the integration test
refuses a literal colour in either stylesheet.

**Which variant is decided by the visitor.** A realm has one login theme, not one
per user, so the variant and the mode are applied in the browser exactly as the
site applies them: `data-talos-cloud` and `data-mode` on `<html>`, which the generated
token file switches on. The choice has to cross an origin — the site is
`talos-cloud.local`, the identity pages are `auth.talos-cloud.local`, and `localStorage`
does not follow — so the design system's runtime mirrors it into a
`talos-cloud-theme=<variant>:<mode>` cookie scoped to the parent domain. It carries the
**resolved** mode: an `auto` choice is written as the light or dark it resolved
to, because only the site knows the visitor's place. `resources/js/talos-cloud-theme.js`
reads that cookie in `<head>`, before the first paint, and both theme types share
that one file.

Consequences worth knowing:

- A visitor who has never opened the site, or who blocks the cookie, gets the
  default `slate`/`light`; with JavaScript off the tokens never apply and the page
  falls back to plain PatternFly.
- `darkMode=false` is deliberate in both themes: upstream's own dark palette
  follows the operating system, which would fight the choice saved on the site.
- `KC_SPI_THEME_STATIC_MAX_AGE=-1` is deliberate too: without it a browser keeps a
  stylesheet for 30 days and a theme change is invisible to everyone who has
  already visited.

**Applying one.** The realm import only runs for a realm that does not exist, so
`config/realm.json` carries `loginTheme` and `accountTheme` for a fresh
install and `scripts/bootstrap.sh` sets both through the admin API on an existing
one. Keycloak also caches themes in memory, so `bootstrap.sh` stamps the deployment
with a hash of the ConfigMap and rolls it when the theme files change. That restart
ends every in-memory session (`KC_CACHE=local`): a theme change signs everybody
out.

## Client scopes

`config/realm.json` declares the client scopes this platform needs: `openid`
(so a token's `scope` carries it by default, which Inbuxa requires), `profile`
(`preferred_username`, full name), `email` (`email`, `email_verified`), `groups`
(group membership) and `roles` (realm and client roles). `offline_access` and
`kc-admin-api` remain Keycloak's built-ins on the pinned 26.8.2 and resolve on
import without a declaration. The `forgejo` client lists `profile`, `email` and
`groups` as default scopes; `inbuxa-admin` lists `profile`, `email`, `groups`,
`openid` and `offline_access`.

Two import traps worth remembering:

- Declaring `clientScopes` supplies the scope definitions the realm needs: a scope
  a client requests and the realm neither declares nor ships built in comes back
  as `invalid_scope`.
- A group-membership mapper must set `claim.name` explicitly. Imported without it,
  the mapper runs but emits no claim at all.

## Identity providers

Social sign-in is brokered here; sign-up itself runs in the portal, which
verifies the external address and hands the seeder a subject to link. The
providers are not in the realm template: the seeder reconciles them from the
`sites-social` secret, which is the same catalogue the portal uses.

- One identity provider per configured provider alias, with the `talos-cloud social
login` first-login flow.
- That flow runs `idp-detect-existing-broker-user` then `idp-auto-link`: a
  provider signs in an existing account only, and the link needs the provider's
  own verified email. The catalogue's `emailVerification` decides `trustEmail`:
  a provider whose API shares only verified addresses is trusted, while a
  claim-carrying provider must assert `email_verified` (`trustEmail: false`).
  The flow never creates an account, because the portal's sign-up is where a
  Talos Cloud address is chosen, and the seeder leaves providers untouched when the
  flow is not fully built.
- Locally the same secret carries a `stub` section and the seeder creates a
  `social-stub` realm with test accounts, pointing every provider at it. The
  browser reaches it on `auth.talos-cloud.local`; token, userinfo and key calls use
  the `keycloak` Service inside the cluster.
- The login page draws the provider buttons from the realm's enabled identity
  providers; the theme needs no template of its own.
- Keycloak's egress policy opens 443 to every destination: provider endpoints
  are configured per environment (including arbitrary generic OIDC hosts), so a
  static allowlist cannot name them. The portal back-channel logout URL rides
  the same rule.

## Adding a client

Add it to `config/realm.json` — client id, redirect URIs, and the
`groups` protocol mapper when the client needs group membership in its tokens.
A client secret belongs in `.env`, never in the template.

The `inbuxa-admin` public PKCE client serves the mail console's sign-in at
`mail-admin.<domain>`; the `inbuxa-seeder` confidential service account lets
the seeder sign in to Inbuxa with a client-credentials token. The seeder client
requests `profile` and carries a hardcoded `upn` claim
`service-account-inbuxa-seeder@<domain>` so its token names the domain's
address and Inbuxa selects the domain's OIDC directory (DIR-2/DIR-28). Do not
set an `email` attribute on `service-account-inbuxa-seeder`: Inbuxa reads
`email` before `upn` when choosing a domain's directory. Both
carry the custom `inbuxa` audience access tokens must have, and
`src/scripts/seed-platform.sh` reconciles them (plus the `mail-admin` callback
on `oauth2-proxy`) on a realm imported before they existed. The seeder reads
the Keycloak-minted `inbuxa-seeder` client secret and publishes it, with the
issuer, in the `inbuxa-seeder` Secret (`client-id`, `client-secret`,
`issuer`), which it then uses as the bearer token for Inbuxa's admin API (with
password PKCE fallback while the mail domain keeps the internal directory).
