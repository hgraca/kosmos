# OpenBao Migration Evidence (Task 5)

## Scope

- OpenBao runtime moved to `.k3s/apps/openbao/k8s/`.
- Compose `openbao` runtime path removed.
- Traefik `openbao.kosmos.local` router now forwards to k3s OpenBao NodePort endpoint.

## Deployment workflow

1. `make .init-k8s`
2. OpenBao bootstrap is applied as part of `make` lifecycle (`.init-sso-openbao`).

## Tool-scoped validation

- Canonical gate command: `make .test-openbao-k3s`
- Playwright spec: `tests/e2e/specs/openbao-sso.spec.js`
- Playwright spec: `tests/e2e/specs/openbao-secrets.spec.js`
- Validation result during Task 5 implementation: pass.
