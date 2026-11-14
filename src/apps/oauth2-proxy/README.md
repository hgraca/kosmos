# oauth2-proxy

Puts the platform's admin surfaces behind Keycloak: Traefik's dashboard and the
Garage Web UI answer only to members of the `kosmos-admins` group.

Image: `quay.io/oauth2-proxy/oauth2-proxy:v7.15.6` (MIT)

## How it works

Traefik asks oauth2-proxy about every request to a protected route
(`forwardAuth` → `/oauth2/auth`). Without a session the proxy redirects to
Keycloak; the callback returns to `https://<host>/oauth2/callback`, which
Traefik routes to the proxy through an Ingress that deliberately carries no
middleware of its own.

```
Traefik ──forwardAuth──▶ oauth2-proxy ──/oauth2/auth──▶ 202 or redirect
   │                          │
   └── /oauth2/* ─────────────┘  (login + callback, unprotected)
```

The Keycloak client is `oauth2-proxy` (confidential), with a redirect URI per
protected host. The seed creates it.

## Protecting a route

An Ingress annotation:

```yaml
traefik.ingress.kubernetes.io/router.middlewares: kosmos-sso@kubernetescrd
```

A new host also needs its `/oauth2` path in `k8s/ingress-auth.yaml` and its
callback URI on the Keycloak client — otherwise the login loops.

## Configuration

| Variable | Purpose |
| --- | --- |
| `OAUTH2_PROXY_CLIENT_SECRET` | the Keycloak client's secret |
| `OAUTH2_PROXY_COOKIE_SECRET` | session cookie key, base64url of 16/24/32 bytes |

Generate the cookie key with:

```sh
openssl rand -base64 32 | tr '+/' '-_' | tr -d '='
```

The group check is `--keycloak-group=kosmos-admins` + `--allowed-group=kosmos-admins`,
so a signed-in user outside that group is refused, not merely redirected.

## Trust

The issuer is `https://auth.kosmos.local`, signed by the local mkcert CA, so the
pod mounts `mkcert-ca` and points `SSL_CERT_FILE` at it — the same pattern as
Forgejo and the sites server.
