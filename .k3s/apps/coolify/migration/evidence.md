# Coolify Migration Evidence (Task 11)

## Scope

- Coolify runtime moved to `.k3s/apps/coolify/k8s/`.
- Compose `coolify` and `coolify-realtime` runtime paths removed.
- Traefik routes for `coolify.kosmos.local` now target k3s Coolify NodePort.

## Deployment workflow

1. `make .init-k8s`
2. `make .init-coolify-user`

## Tool-scoped validation

- Canonical gate command: `make .test-coolify-k3s`
