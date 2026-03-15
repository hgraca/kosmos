# Blocklist Migration Evidence (Task 13)

## Scope

- Blocklist (ip-reputation-filter) runtime moved to `.k3s/apps/blocklist/k8s/`.
- Compose `ip-reputation-filter` runtime path removed.
- Traefik `ip-reputation-filter@file` middleware now targets k3s Blocklist NodePort.

## Deployment workflow

1. `make .init-k8s`

## Tool-scoped validation

- Canonical gate command: `make .test-k8s` (includes blocklist deployment check).
