# MinIO Migration Evidence (Task 6)

## Scope

- MinIO runtime moved to `.k3s/apps/minio/k8s/`.
- Compose `minio` runtime path removed.
- Traefik `minio.kosmos.local` and `minio-api.kosmos.local` routes now target k3s MinIO NodePorts.

## Deployment workflow

1. `make .init-k8s`
2. `make .test-minio-k3s`

## Tool-scoped validation

- Canonical gate command: `make .test-minio-k3s`
- Playwright specs used:
  - `tests/e2e/specs/smoke.spec.js` with `-g "MinIO"`
  - `tests/e2e/specs/sso-login.spec.js` with `-g "MinIO"`
