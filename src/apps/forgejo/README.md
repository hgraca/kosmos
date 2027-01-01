# Forgejo

Self-hosted git forge (GitHub clone) for the Talos Cloud platform.

Image: `codeberg.org/forgejo/forgejo:17.0.1` (GPL-3.0-or-later)

## Role in the Talos Cloud stack

Git hosting with web UI, issues and pull requests. **There is no local password
login**: `app.ini` sets `DISABLE_REGISTRATION` and
`ALLOW_ONLY_EXTERNAL_REGISTRATION`, and the only authentication source is
Keycloak.

The source is registered by `scripts/register-oidc.sh`, or in GitOps by the
overlay's `register-oidc-job.yaml`, after the CoreDNS hosts block exists. The
discovery URL is the configured issuer, `TALOS_CLOUD_ISSUER`, not a literal:

```
forgejo admin auth add-oauth --provider openidConnect \
  --auto-discover-url "${TALOS_CLOUD_ISSUER}/.well-known/openid-configuration" \
  --scopes "openid email profile groups" \
  --group-claim-name groups --admin-group talos-cloud-admins \
  --group-team-map '{"talos-cloud-admins": {"talos-cloud": ["Owners"]},
                     "acme-admins": {"acme": ["Owners"]}}'
```

`groups` is requested like any other scope: the realm declares it as a client
scope carrying the group-membership mapper, and the Forgejo client has it as a
default scope. Without that, Keycloak answers `invalid_scope`.

**Members of `talos-cloud-admins` are the forge's instance administrators.** That is
the platform organisation's admin group, and it is the only group passed as
`--admin-group`; the instance flag is computed from that one group at every
sign-in and is not part of the team map.

**Every other organisation's admins govern that organisation and nothing more.**
`<org>-admins` is mapped to the `<org>` Forgejo organisation's Owners team in
`--group-team-map`, one entry per declared organisation, read from the realm at
apply time. The map is enumerated rather than patterned: a group can only match
its own entry, so a second organisation reaches its own organisation's Owners
and never the platform's, or the instance flag. Forgejo applies the map at every
sign-in and only ever adds team membership, so a grant an owner made by hand
survives. Removal is deliberately left off (`--group-team-map-removal`): taking
someone out of `<org>-admins` must not silently strip what the organisation's
owners granted them.

Every user also owns a Forgejo organisation of their own — `make seed` creates
`<user>-org` and leaves that user as its owner (Forgejo shares one namespace
between users and organisations, which is why the suffix is needed).

**One sign-in reaches the forge.** `LANDING_PAGE = login` sends an unauthenticated
visit to the sign-in route, and the `forgejo-login-redirect` Traefik Middleware
sends `/user/login` (carrying any `redirect_to`) to the OIDC source,
`/user/oauth2/<name>`. An existing Keycloak session answers silently and returns
signed in; without one the visitor gets the provider's login form.
`ENABLE_INTERNAL_SIGNIN = false` still removes every local form, and the button
offers only the identity provider, which is named after the organisation,
`FORGEJO_IDENTITY_NAME` (default `TalosCloud`, handed to the manifests as an
envsubst variable). Because that name is part of the callback path
(`/user/oauth2/<name>/callback`), the Keycloak client allows
`https://git.talos-cloud.local/user/oauth2/*`. Because the proxy intercepts
`/user/login`, a failed token exchange returns the browser to the provider
rather than reaching Forgejo's own flash page.

Because the source lives in Forgejo's database rather than in `app.ini`, the
script converges it: `update-oauth --id <n>` when it exists, `add-oauth` when it
does not. A re-apply is therefore safe and idempotent.

## OIDC through Traefik

The issuer must be the public URL, so the token exchange goes out through
Traefik (egress to `kube-system:443`) rather than to the Keycloak Service. The
pod trusts the local CA through `SSL_CERT_FILE`, mounted from the `mkcert-ca`
ConfigMap. In-cluster name resolution of `auth.talos-cloud.local` comes from the
CoreDNS custom block that the hosts refresh builds from the Ingresses.

## Look

The forge wears the Talos Cloud design system. Forgejo paints itself almost entirely
through the CSS custom properties in its own theme file, so `theme/talos-cloud.css`
repoints those properties at the shared tokens instead of restating a palette:
one stylesheet serves every variant in both modes. The derived shades Forgejo
expects (`primary-light-3`, `secondary-dark-7`, `primary-alpha-40`, …) are
computed with `color-mix()` from the tokens, which keeps the same relationship
in light and dark where Forgejo ships two hand-tuned ladders.

The files:

| Path                                   | Owns                                                                     |
| -------------------------------------- | ------------------------------------------------------------------------ |
| `theme/header.tmpl`                    | the `custom/header` hook Forgejo renders at the end of `<head>`          |
| `theme/talos-cloud.css`                | the mapping from Forgejo's variables to the tokens, plus component fixes |
| _(generated)_ `talos-cloud-tokens.css` | every variant, built from `src/design-system/tokens` at apply time       |
| `src/design-system/assets/brand/…`     | the logo, favicon, app tiles and default avatar                          |

`scripts/set-config.sh` runs `src/design-system/build.mjs --out` and publishes the
template, the stylesheets and the brand images from
`src/design-system/assets/brand/` as the `forgejo-theme` ConfigMap: `logo.svg` and
`favicon.svg` come from
`icon/favicon.svg` (the navbar renders the logo at 30 px, below the size where the
circuit traces stay legible), `favicon.png` and `apple-touch-icon.png` from
`icon/apple-touch-icon-180.png`, `logo.png` from `icon/icon-512.png`, and
`avatar_default.png` from `icon/icon-192.png`. The workload mounts the template at
`/data/gitea/templates/custom/header.tmpl`, the stylesheets at
`/data/gitea/public/assets/css/` and the brand images at
`/data/gitea/public/assets/img/`, which Forgejo serves at `/assets` ahead of its
embedded copies — hence `GITEA_CUSTOM=/data/gitea`, stated explicitly so the mounts
follow the paths the application actually reads. The product name and tagline come
from `app.ini`: `APP_NAME = Talos`, `APP_SLOGAN = The European Cloud` and
`APP_DISPLAY_NAME_FORMAT = {APP_NAME} — {APP_SLOGAN}`.

**The variant is the visitor's, not the instance's.** The site saves its choice
in localStorage, which does not cross origins, so the design system's runtime
mirrors it into a `talos-cloud-theme=<variant>:<mode>` cookie on the shared parent
domain; the hook reads that cookie and sets `data-talos-cloud` and `data-mode` before
the first paint. The transport is the same one the Keycloak login theme reads.
A visit with no cookie — straight to the forge, never having seen the site —
falls back to Slate and to the operating system's preference.

Because the palette arrives from the tokens, Forgejo's own theme picker would
change nothing: `app.ini` offers `forgejo-auto` only. Anything that must stay
Forgejo-chosen is overridden explicitly — the Fomantic buttons compiled with the
framework's own defaults, the Chroma and CodeMirror syntax palettes that would
otherwise switch on the operating system instead of on the choice, and the
light/dark markup images.

The type family comes from the token contract (`--font-sans`). No webfont is
served: Inter is used when the visitor has it and the platform's sans-serif
otherwise, the same behaviour as the login theme.

## Configuration

| Variable                                                  | Purpose                                       |
| --------------------------------------------------------- | --------------------------------------------- |
| `FORGEJO_POSTGRESQL_DATABASE` / `_USERNAME` / `_PASSWORD` | database, provisioned by the `postgresql` app |
| `FORGEJO_SECRET_KEY`                                      | instance secret key                           |
| `FORGEJO_INTERNAL_TOKEN`                                  | internal API token                            |
| `FORGEJO_OIDC_CLIENT_ID` / `_CLIENT_SECRET`               | the Keycloak client                           |
| `FORGEJO_IDENTITY_NAME`                                   | the OIDC source name (default `TalosCloud`)   |

`scripts/set-config.sh` applies `scripts/render-config.sh`, which renders
`config/app.ini.template` into the `forgejo-config` ConfigMap: the template is
committed, the rendered file (which carries the database password) is not.
In the GitOps environments `app.ini` is the encrypted
`forgejo-config.sops.yaml` their overlay carries; after a template change,
re-render it with `TALOS_CLOUD_ENV=<env> src/scripts/demo-forgejo-config.sh
gitops/<env>/manifests/talos-cloud/forgejo`, which also updates the config hash.
The renderer carries each environment's hash forward, so a re-render keeps it.

## Mail

Forgejo can send notification mail. Under `local` every message is caught by
smtp4dev (`config/mailer.ini`, `smtp4dev:1025`, no TLS or credentials); in
staging and prod `config/mailer-inbuxa.ini` submits through Inbuxa
(`PROTOCOL = smtps` to `mail.<domain>:465` as the `no-reply` sender). The
sender password is a dynamic Inbuxa app password the seeder owns in the
`sites-mail` Secret and wires into the Deployment as `GITEA__mailer__PASSWD`,
so no credential is rendered into `app.ini` and Argo CD cannot revert a
rotation. `render-config.sh` appends the matching transport — with
`ENABLE_NOTIFY_MAIL = true` — only where that mail server runs
(`src/scripts/app-applies.sh`, the shared environment rule). The demo runs no
mail server and the rendered `app.ini` carries no `[mailer]`. Each mail
server's policy admits the egress; the forge's own policy opens nothing else.

## Storage

`manual`-class hostPath volume, 5Gi, mounted at `/data` — repositories, LFS
objects, avatars and `app.ini`'s runtime state all live there.

## SSH access

Git over SSH is served by Forgejo itself (`START_SSH_SERVER`), listening on 22 in
the pod and advertised as port **2222**:

```sh
git clone ssh://git@git.talos-cloud.local:2222/<owner>/<repo>.git
# or, with the port in ~/.ssh/config for git.talos-cloud.local: Port 2222
git clone git@git.talos-cloud.local:<owner>/<repo>.git
```

The host keys live in `/data/ssh` on the data volume, so they survive a pod
restart and clients keep trusting the host.

The Service is a **LoadBalancer** — the only one in the platform besides Traefik —
because k3d's load balancer reaches a node port only through klipper, which serves
LoadBalancer services. `make up` maps `127.0.0.2:2222` to it. The network policy
admits 22 from the node and pod CIDRs, since that path has no namespace to select
on; authentication is the SSH key.
