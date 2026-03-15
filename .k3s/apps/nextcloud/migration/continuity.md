# Nextcloud Continuity Plan (Task 9)

## Runtime substitution

- Compose `app`, `web`, and `scheduler` services are retired.
- Runtime authority moves to `.k3s/apps/nextcloud/k8s/`.

## State location

- Nextcloud HTML: `${STORAGE_PATH}/nextcloud/html` → k3d hostPath `/storage/nextcloud/html`.
- Nextcloud apps: `${STORAGE_PATH}/nextcloud/apps` → k3d hostPath `/storage/nextcloud/apps`.
- Nextcloud config: `${STORAGE_PATH}/nextcloud/config` → k3d hostPath `/storage/nextcloud/config`.
- Nextcloud data: `${STORAGE_PATH}/nextcloud/data` → k3d hostPath `/storage/nextcloud/data`.
- PostgreSQL remains in compose (shared with Forgejo, Coolify).
- Redis cache remains in compose.

## Backup and restore

- Backup: `make backup-nextcloud`.
- Restore: `make restore-nextcloud`.
- Restore validation: `https://nextcloud.kosmos.local/status.php` returns `{"installed":true}`.

## Schema/bootstrap applicability

- Nextcloud schema is initialized by the app container on first boot.
- SSO bootstrap is run via `make .init-sso-nextcloud`.

## Contract checks

- `nextcloud.kosmos.local` remains Traefik entrypoint.
- Nextcloud login redirects to Authentik OIDC.
- MinIO S3 object storage remains accessible via k3s MinIO NodePort.
