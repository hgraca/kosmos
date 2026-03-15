# Blocklist Continuity Plan (Task 13)

## Runtime substitution

- Compose `ip-reputation-filter` service is retired.
- Runtime authority moves to `.k3s/apps/blocklist/k8s/`.

## State location

- Blocklist script: `.infra/blocklist/` → k3d hostPath `/blocklist` (mounted via bootstrap).

## Contract checks

- Blocklist service reachable at k3s NodePort 32100.
- Traefik `ip-reputation-filter@file` middleware now points to `http://k3d-kosmos-local-server-0:32100`.
