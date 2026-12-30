# oauth2-proxy

Puts the platform's admin surfaces behind Keycloak: Traefik's dashboard, the
Garage Web UI and the Inbuxa Admin console (`mail-admin.<domain>`) answer only
to members of the `talos-cloud-admins` group. The Inbuxa Admin gate is
remote-only and lives with its app in `src/apps/inbuxa-admin/k8s/oauth2-proxy.yaml`
and the `gitops/remote-template/manifests/talos-cloud/inbuxa-admin/` overlay.

Image: `quay.io/oauth2-proxy/oauth2-proxy:v7.15.6` (MIT)

## How it works

Each protected surface gets **its own instance, in proxy mode**: the IngressRoute
for that host points straight at the proxy, which forwards an authenticated
request to the upstream behind it. No middleware is involved, so there is exactly
one way a route is protected and no way for a route to be half-protected.

```
Traefik ──▶ oauth2-proxy (proxy mode) ──▶ upstream
   │                  │
   └── /oauth2/* ─────┘  (login + callback, no middleware)
```

Without a session the proxy redirects to Keycloak; the callback returns to
`https://<host>/oauth2/callback`, which Traefik routes to the proxy through an
Ingress that deliberately carries no middleware of its own.

The Keycloak client is `oauth2-proxy` (confidential), with a redirect URI per
protected host. The realm declares it (see `src/apps/keycloak`).

## Protecting a new route

Add a second instance, or point the new host's IngressRoute at an existing one:
the route must name the proxy as its **service**. There is no `forwardAuth`
middleware to annotate a route with — one existed and was never referenced by a
route, which is why it is gone (2026-11-29). A new local host also needs its
`/oauth2` path in `k8s/ingress-auth.yaml`, a remote-only host carries both paths
in its overlay Ingress (like
`gitops/remote-template/manifests/talos-cloud/inbuxa-admin/ingress.yaml`), and
every protected host needs its callback URI on the Keycloak client — otherwise
the login loops.

## Configuration

| Variable                     | Purpose                                         |
| ---------------------------- | ----------------------------------------------- |
| `OAUTH2_PROXY_CLIENT_SECRET` | the Keycloak client's secret                    |
| `OAUTH2_PROXY_COOKIE_SECRET` | session cookie key, base64url of 16/24/32 bytes |

Generate the cookie key with:

```sh
openssl rand -base64 32 | tr '+/' '-_' | tr -d '='
```

The group check is `--keycloak-group=talos-cloud-admins` + `--allowed-group=talos-cloud-admins`,
so a signed-in user outside that group is refused, not merely redirected.

## Trust

The issuer is `https://auth.talos-cloud.local`, signed by the local mkcert CA, so the
pod mounts `mkcert-ca` and points `SSL_CERT_FILE` at it — the same pattern as
Forgejo and the sites server.
