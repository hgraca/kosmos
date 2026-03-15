# MinIO Continuity Plan (Task 6)

## Runtime substitution

- Compose `minio` service is retired.
- Runtime authority moves to `.k3s/apps/minio/k8s/`.

## State location

- MinIO data path remains `${STORAGE_PATH}/minio`.
- k3d mounts `${STORAGE_PATH}` to `/storage` on cluster nodes.
- MinIO deployment mounts host path `/storage/minio` into `/data`.

## Backup and restore continuity

- Backup source remains `${STORAGE_PATH}/minio`.
- Existing Make targets remain the continuity contract:
  - `make backup-minio`
  - `make restore-minio BACKUP_DIR=backups/<timestamp>`
- Restore validation should assert:
  - `https://minio-api.kosmos.local/minio/health/live` is healthy.
  - `https://minio.kosmos.local/api/v1/login` exposes redirect strategy.

## Contract checks

- `minio.kosmos.local` and `minio-api.kosmos.local` remain Traefik entrypoints.
- Authentik OIDC endpoints remain the identity source for MinIO SSO.
- MinIO launcher endpoint `/sso-login` remains served by `minio-sso-launcher`.

## Schema/bootstrap applicability

- Schema migration is not applicable for MinIO object storage in this cutover.
- Bootstrap sequencing remains applicable for runtime wiring only: deploy k3s MinIO, apply `minio-env` secret, then validate SSO and health endpoints.
