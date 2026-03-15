# Forgejo Continuity Plan (Task 10)

## Runtime substitution

- Compose `forgejo` service is retired.
- Runtime authority moves to `.k3s/apps/forgejo/k8s/`.

## State location

- Forgejo data: `${STORAGE_PATH}/forgejo/data` → k3d hostPath `/storage/forgejo/data`.
- Forgejo app.ini: `${STORAGE_PATH}/forgejo/app_ini` → k3d hostPath `/storage/forgejo/app_ini`.
- Forgejo config: `${STORAGE_PATH}/forgejo/config` → k3d hostPath `/storage/forgejo/config`.
- PostgreSQL remains in compose.

## Backup and restore

- Backup: `make backup-forgejo`.
- Restore: `make restore-forgejo`.
- Restore validation: `https://forgejo.kosmos.local` returns 200.

## Schema/bootstrap applicability

- Forgejo DB is initialized via `make .init-forgejo-db`.
- OIDC source is configured automatically via bootstrap.

## Contract checks

- `forgejo.kosmos.local` remains Traefik entrypoint.
- Forgejo login redirects to Authentik OIDC.
