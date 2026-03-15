# Authentik Continuity Plan (Task 7)

## Runtime substitution

- Compose `authentik` and `authentik-worker` services are retired.
- Runtime authority moves to `.k3s/apps/authentik/k8s/`.

## State and dependencies

- Authentik database remains PostgreSQL in compose (`AUTHENTIK_DB` on `postgresql`).
- Cache dependency remains compose Redis (`cache`).
- Bootstrap blueprint source remains `.infra/authentik/kosmos-sso-blueprint.yaml` and is projected into the Authentik server pod via ConfigMap.

## Routing and SSO contract

- `authentik.kosmos.local` is served by Traefik and forwarded to k3s Authentik NodePort.
- Traefik forward-auth middleware keeps using `/outpost.goauthentik.io/auth/traefik` against k3s Authentik.
- Existing product-service SSO launch contracts remain unchanged.

## Backup and restore continuity

- Backup source remains PostgreSQL auth schema via existing `make backup-authentik` and `make restore-authentik` targets.
- Restore validation checks should include:
  - `https://authentik.kosmos.local` login flow reachable.
  - Authentik application tiles and launch URLs resolve correctly for dependent services.
