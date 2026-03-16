# Traefik Migration Evidence (Task 1 - k3s-migration-2)

## Scope

- Traefik runtime moved to `.k3s/apps/traefik/k8s/`.
- Compose `traefik` service removed.
- All routing rules migrated to IngressRoute CRDs.
- k3d cluster port mapping: `127.0.0.2:80:30080` and `127.0.0.2:443:30443`.

## Deployment workflow

1. `make .init-k8s` (recreates k3d cluster with new port mappings, applies Traefik manifests)

## Tool-scoped validation

- Canonical gate command: `make .test-traefik-k3s`
