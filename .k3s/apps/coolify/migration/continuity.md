# Coolify Continuity Plan (Task 11)

## Runtime substitution

- Compose `coolify` and `coolify-realtime` services are retired.
- Runtime authority moves to `.k3s/apps/coolify/k8s/`.

## State location

- Coolify SSH: `${STORAGE_PATH}/coolify/ssh` → k3d hostPath `/storage/coolify/ssh`.
- Coolify applications/databases/services/backups: `${STORAGE_PATH}/coolify/*` → k3d hostPath `/storage/coolify/*`.
- PostgreSQL and Redis remain in compose.

## Backup and restore

- Backup: `make backup-coolify`.
- Restore: `make restore-coolify`.
- Restore validation: `https://coolify.kosmos.local/api/health` returns 200.

## Schema/bootstrap applicability

- Coolify DB is initialized on first boot.
- Root user is bootstrapped via `make .init-coolify-user`.

## Contract checks

- `coolify.kosmos.local` remains Traefik entrypoint with Authentik forward-auth.
