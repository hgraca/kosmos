# CrowdSec Migration Evidence (Task 12)

## Scope

- CrowdSec runtime moved to `.k3s/apps/crowdsec/k8s/`.
- Compose `crowdsec` runtime path removed.
- Traefik bouncer plugin now connects to k3s CrowdSec NodePort.

## Deployment workflow

1. `make .init-k8s`

## Tool-scoped validation

- Canonical gate command: `make .test-k8s` (includes CrowdSec deployment check).
