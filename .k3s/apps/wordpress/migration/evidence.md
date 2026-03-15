# WordPress Migration Evidence (Task 8)

## Scope

- WordPress and MariaDB runtime moved to `.k3s/apps/wordpress/k8s/`.
- Compose `wordpress`, `wordpress-bootstrap`, and `mariadb` runtime paths removed.
- Traefik routes for `www.kosmos.local` and `kosmos.local` now target k3s WordPress NodePort.

## Deployment workflow

1. `make .init-k8s`
2. `make .init-wordpress-bootstrap`

## Tool-scoped validation

- Canonical gate command: `make .test-wordpress-k3s`
- Playwright specs used:
  - `tests/e2e/specs/wordpress-marketing.spec.js`
  - `tests/e2e/specs/smoke.spec.js` (WordPress sections)
