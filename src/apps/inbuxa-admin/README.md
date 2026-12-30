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

Until the later SSO cutover, the console signs in with the seeded Inbuxa
`admin@<domain>` credential through Inbuxa's own OAuth (the `inbuxa-admin`
OAuth client Inbuxa registers from `INBUXA_ADMIN_URL`). A later task switches
the console to Keycloak SSO.

Access to the console host itself is already gated by oauth2-proxy: an
anonymous visit goes to Keycloak and must carry `talos-cloud-admins`. The
Keycloak client needs the `https://mail-admin.<domain>/oauth2/callback`
redirect; that redirect is added with the Keycloak client task.

## What it deploys

- Deployment `inbuxa-admin` — the derived nginx image, non-root, read-only
  root filesystem, all capabilities dropped, `/tmp` as an emptyDir, probes on
  `/`; `API_BASE_URL=https://mail.<domain>` writes `<meta name="api-base-url">`
  and the CSP at container start. Service `inbuxa-admin` on 8080.
- Deployment/Service `oauth2-proxy-mail-admin` — proxy mode, upstream
  `http://inbuxa-admin.talos-cloud.svc.cluster.local:8080/`,
  `--allowed-group=talos-cloud-admins`, distinct cookie `_mail_admin_oauth2`,
  same Keycloak `oauth2-proxy` client. The base mounts the local `mkcert-ca`;
  the remote overlay drops it because the remote issuer is publicly signed.
- NetworkPolicy — the console admits only the `oauth2-proxy-mail-admin` pods
  on 8080 (plus the kubelet probe address in the remote overlay) and has no
  egress. The proxy admits Traefik on 4180 and reaches the console, Traefik
  for Keycloak, and DNS only.
- Remote overlay `gitops/remote-template/manifests/talos-cloud/inbuxa-admin/`
  — renders the base manifests, the `mail-admin.<domain>` route (and its
  `/oauth2` callback path) to the proxy, the issuer/redirect patches, and the
  ksops generator for `oauth2-proxy-secrets`. The operator creates that SOPS
  secret with `client-secret` (`OAUTH2_PROXY_CLIENT_SECRET`) and
  `cookie-secret` (base64url of 32 random bytes; see `NOTES.md`).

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
injects `api-base-url` at start.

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
server. `make apply APP=inbuxa-admin` refuses anywhere else.
