# Inbuxa Admin

The administration console for the Inbuxa mail server, served at
`mail-admin.<domain>` in **staging and prod** only (`ENVIRONMENTS`), behind an
oauth2-proxy instance that admits only members of `talos-cloud-admins`.

Image: upstream `registry.coffeylabs.org/inbuxa/inbuxa-admin:27.1-rc.32`
(AGPL-3.0-only, pinned by digest in `Dockerfile`), rebuilt as
`docker.io/library/talos-cloud-inbuxa-admin:27.1-rc.32` by
`scripts/build-image.sh` to carry the platform theme and brand. The upstream
image stays unpatched.

## Sign-in

Until the operator flips the SSO cutover flags the console signs in with the
seeded Inbuxa `admin@<domain>` credential through Inbuxa's own OAuth (the
`inbuxa-admin` OAuth client Inbuxa registers from `INBUXA_ADMIN_URL`). The
Keycloak SSO layer ships behind an explicit env setting and speaks to the
Keycloak OIDC directory the seeder reconciles for the mail domain.

The same-origin layer for the cutover ships behind an explicit env setting:

| Env                                  | Manifest default                                   | Purpose                                                                                                                                                       |
| ------------------------------------ | -------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `INBUXA_ADMIN_AUTH_MODE`             | `inbuxa`                                           | `inbuxa` keeps the current Inbuxa-OAuth sign-in; `keycloak` flips the console to Keycloak SSO at the operator cutover (`docs/runbooks/inbuxa-sso-cutover.md`) |
| `API_BASE_URL`                       | `https://mail-admin.<domain>`                      | the console origin; in `keycloak` mode the discovery document and `/oauth/*` are same-origin here and the CSP allows them                                     |
| `INBUXA_PUBLIC_URL`                  | `https://mail.<domain>`                            | the mail host the console talks to directly while `inbuxa` mode is on                                                                                         |
| `INBUXA_UPSTREAM_URL`                | `http://inbuxa.talos-cloud.svc.cluster.local:8080` | the readiness-gated `inbuxa` Service the same-origin API proxy uses in `keycloak` mode                                                                        |
| `KEYCLOAK_ISSUER` (or `AUTH_ISSUER`) | `https://auth.<domain>/realms/talos-cloud`         | the realm issuer named in the discovery document                                                                                                              |

The script defaults `INBUXA_ADMIN_AUTH_MODE` to `inbuxa`, falls back to
`API_BASE_URL` for `INBUXA_PUBLIC_URL` in that mode, and requires
`KEYCLOAK_ISSUER` (or `AUTH_ISSUER`) in `keycloak` mode.

In `keycloak` mode `50-inbuxa-admin-sso.sh` writes
`/tmp/inbuxa-admin/discovery.json` and `/tmp/inbuxa-admin/sso.conf` at start
(default.conf includes the latter): `/.well-known/openid-configuration` is a
same-origin discovery document whose issuer is the Keycloak realm and whose
`authorization_endpoint`, `token_endpoint` and `end_session_endpoint` are
`/oauth/authorize`, `/oauth/token` and `/oauth/logout` on the console host.
`/oauth/authorize` redirects to Keycloak with the allowlisted client params
and optional `login_hint`/`nonce` (dropping the console's hardcoded
`prompt=login` and `theme`), `/oauth/token`
proxies the code exchange, `/oauth/logout` forwards to Keycloak's end-session
with the console login as `post_logout_redirect_uri`, and `/jmap`, `/api/`,
`/auth/`, `/healthz/`, `/scim/` and `/logo` proxy to the Inbuxa Service
(preserving `Authorization` and bodies). `/login` and `/oauth/callback` stay
console SPA routes under the existing `try_files` fallback.

**Flipping the cutover**: the operator runbook is
[`docs/runbooks/inbuxa-sso-cutover.md`](../../../docs/runbooks/inbuxa-sso-cutover.md).
The two operator settings are independent and must end in agreement, flipped in
this order for staging first and then prod (an unprovisioned staging is an
operator waiver recorded in the runbook):

1. Set `INBUXA_DIRECTORY_SSO=1` in the environment's `seeder-env` SOPS Secret
   (default `0`/off) and wait for a seeder pass, so the seeder points the mail
   domain's `Domain.directoryId` and the server-default
   `x:Authentication.directoryId` at the Keycloak OIDC directory (audience
   `inbuxa`, pre-created Admin seeder account). Inbuxa then accepts the
   console's Keycloak bearer tokens and refuses password sign-in (DIR-29) — the
   console has no password page once the directory is OIDC.
2. Set `INBUXA_ADMIN_AUTH_MODE=keycloak` in the environment's
   `inbuxa-admin-env-patch.yaml`, commit and push, and let Argo CD roll the
   console Deployment. The default `inbuxa` value keeps the seeded Inbuxa OAuth
   sign-in working; setting it back restores it without rebuilding the image.
   In `inbuxa` mode the entrypoint re-runs the upstream `api-base-url` writer
   with `INBUXA_PUBLIC_URL`, so the console points at `https://mail.<domain>`
   exactly as before the cutover.

**Rollback**: set `INBUXA_DIRECTORY_SSO=0` and
`INBUXA_ADMIN_AUTH_MODE=inbuxa` and let the seeder run once: it sets the
domain's `directoryId` and the server default back to `null`, restoring the
internal directory the seeder's password sign-in expects; an operator can also
set both to `null` directly. Accounts, mailboxes and app passwords are preserved.

**Break-glass**: a domain whose OIDC directory is unreachable has no fallback
(DIR-4; there is no keyless fallback), though app passwords keep mail working.
Set `INBUXA_RECOVERY_MODE=1` with `INBUXA_RECOVERY_ADMIN=<user>:<password>`
(or `INBUXA_RECOVERY_ADMIN_FILE`) on the Inbuxa Deployment to start the
pre-directory full-permission recovery administrator, clear the domain's
`directoryId` and the server-default `x:Authentication.directoryId` to `null`,
or repair the directory, then remove the recovery env
and roll the normal Deployment back. Recovery mode starts only its recovery
listener (`INBUXA_RECOVERY_MODE_BIND` default `[::]`,
`INBUXA_RECOVERY_MODE_PORT` default `8080`, and `INBUXA_RECOVERY_MODE_URL`) and
disables the mail listeners while it runs. The recovery variables and listener
defaults are upstream Inbuxa's 27.1-rc server settings (upstream repository
`https://git.coffeylabs.org/inbuxa/inbuxa-server`); this platform pins that
server image (`27.1-rc.65`) in `src/apps/inbuxa/k8s/inbuxa.yaml`.

Access to the console host itself is already gated by oauth2-proxy: an
anonymous visit goes to Keycloak and must carry `talos-cloud-admins`. The
`oauth2-proxy` client declares the
`https://mail-admin.<domain>/oauth2/callback` redirect and the seeder
reconciles it.

## What it deploys

- Deployment `inbuxa-admin` — the derived nginx image, non-root, read-only
  root filesystem, all capabilities dropped, `/tmp` as an emptyDir, probes on
  `/`; `API_BASE_URL=https://mail-admin.<domain>` writes
  `<meta name="api-base-url">` and the CSP at container start, and the
  entrypoint layer writes the same-origin `sso.conf`/discovery files. Service
  `inbuxa-admin` on 8080.
- Deployment/Service `oauth2-proxy-mail-admin` — proxy mode, upstream
  `http://inbuxa-admin.talos-cloud.svc.cluster.local:8080/`,
  `--allowed-group=talos-cloud-admins`, distinct cookie `_mail_admin_oauth2`,
  same Keycloak `oauth2-proxy` client. The base mounts the local `mkcert-ca`;
  the remote overlay drops it because the remote issuer is publicly signed.
- NetworkPolicy — the console admits only the `oauth2-proxy-mail-admin` pods
  on 8080 (plus the kubelet probe address in the remote overlay) and in
  `keycloak` mode reaches the Inbuxa Service on 8080 and the Keycloak issuer
  through Traefik on 443 plus DNS. The Inbuxa pods admit the console pods
  on 8080. The proxy admits Traefik on 4180 and reaches the console, Traefik
  for Keycloak, and DNS only.
- Remote overlay `gitops/remote-template/manifests/talos-cloud/inbuxa-admin/`
  — renders the base manifests, the `mail-admin.<domain>` route (and its
  `/oauth2` callback path) to the proxy, the environment's `API_BASE_URL`,
  `INBUXA_PUBLIC_URL`, `KEYCLOAK_ISSUER` and default `INBUXA_ADMIN_AUTH_MODE`,
  the issuer/redirect patches, and the ksops generator for
  `oauth2-proxy-secrets`. The operator creates that SOPS secret with
  `client-secret` (`OAUTH2_PROXY_CLIENT_SECRET`) and `cookie-secret` (base64url
  of 32 random bytes; see `NOTES.md`).

## Theme

Like Forgejo and Nextcloud, the console wears the Talos Cloud design system:
`scripts/build-image.sh` generates `talos-cloud-tokens.css` from
`src/design-system/build.mjs --out` (with `--tc-*` aliases because the console
uses the same custom-property names as the tokens), copies the shared cookie
reader `src/design-system/js/talos-cloud-theme-cookie.js` and appends
`app/talos-cloud-theme-sync.js`, and copies the brand favicon/icons into the
build context. `app/talos-cloud-theme.css` maps the console's custom properties
onto the tokens in both modes with no literal colours and outranks the
console's own `.dark`/`data-palette` blocks; the sync script keeps `.dark`
matched to `data-mode` and clears `data-palette`, and the theme toggle is
hidden. The image links the stylesheets and script from `index.html`; the
upstream entrypoint copies that file to `/tmp/inbuxa-admin/index.html` and
injects `api-base-url` at start. `50-inbuxa-admin-sso.sh` runs after it and
writes the same-origin `sso.conf` and discovery document under the same `/tmp`
directory, so the base image's index.html/CSP machinery stays in place.

## Tests

`tests/Integration/src/apps/inbuxa-admin/` covers the scaffold, theme,
manifests/overlay/renderer and the nginx/entrypoint layer: the discovery
rewrite, prompt/theme stripping on `/oauth/authorize`, the proxied Inbuxa
paths versus the SPA routes, the flag-off behaviour and the rendered trees.

## Build

```sh
src/apps/inbuxa-admin/scripts/build-image.sh              # build, import into k3d, roll out
src/apps/inbuxa-admin/scripts/build-image.sh --no-import  # build only
```

Generated files live under `src/apps/inbuxa-admin/build/` (gitignored).
`src/scripts/env-images.sh` builds with `--no-import`, imports the image into
the remote server's containerd and rolls the deployment on staging/prod.

## Environment gating

`ENVIRONMENTS` is `staging prod`: local uses smtp4dev and the demo runs no mail
server. The GitOps renderer omits its overlay anywhere else.
