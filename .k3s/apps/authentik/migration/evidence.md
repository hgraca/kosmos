# Authentik Migration Evidence (Task 7)

## Scope

- Authentik runtime moved to `.k3s/apps/authentik/k8s/`.
- Compose `authentik` and `authentik-worker` runtime paths removed.
- Traefik Authentik ingress and forward-auth integration now target k3s Authentik NodePort.

## Deployment workflow

1. `make .init-k8s`
2. `make .init-sso-authentik`
3. `make .test-authentik-k3s`

## Tool-scoped validation

- Canonical gate command: `make .test-authentik-k3s`
- Playwright specs used:
  - `tests/e2e/specs/smoke.spec.js` (`Authentik landing page is reachable`)
  - `tests/e2e/specs/sso-login.spec.js` (`authentik Nextcloud tile signs in to Nextcloud directly`)
