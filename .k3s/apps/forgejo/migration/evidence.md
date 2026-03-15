# Forgejo Migration Evidence (Task 10)

## Scope

- Forgejo runtime moved to `.k3s/apps/forgejo/k8s/`.
- Compose `forgejo` runtime path removed.
- Traefik routes for `forgejo.kosmos.local` now target k3s Forgejo NodePort.

## Deployment workflow

1. `make .init-k8s`

## Tool-scoped validation

- Canonical gate command: `make .test-forgejo-k3s`
