# Nextcloud Migration Evidence (Task 9)

## Scope

- Nextcloud runtime moved to `.k3s/apps/nextcloud/k8s/`.
- Compose `app`, `web`, `scheduler` runtime paths removed.
- Traefik routes for `nextcloud.kosmos.local` now target k3s Nextcloud NodePort.

## Deployment workflow

1. `make .init-k8s`
2. `make .init-sso-nextcloud`

## Tool-scoped validation

- Canonical gate command: `make .test-nextcloud-k3s`
