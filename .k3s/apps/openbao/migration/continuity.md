# OpenBao Continuity Plan (Task 5)

## Runtime substitution

- Compose `openbao` service is retired.
- Runtime authority moves to `.k3s/apps/openbao/k8s/`.

## State location

- OpenBao storage path remains `${STORAGE_PATH}/openbao/data`.
- k3d mounts `${STORAGE_PATH}` to `/storage` on cluster nodes.
- OpenBao deployment mounts host path `/storage/openbao/data` into `/openbao/data`.

## Bootstrap and restore behavior

- Existing bootstrap artifacts stay in `${STORAGE_PATH}/openbao/`:
  - `root-token`
  - `unseal-key`
  - `compose.runtime.env`
- Bootstrap/sync scripts interact with k3s OpenBao pod via `kubectl exec`.

## Backup source and restore validation

- Backup source artifact: `backups/<timestamp>/openbao.gz` produced by `make backup-openbao`.
- Backup source payload: `${STORAGE_PATH}/openbao/` (including `/data` and bootstrap files) archived by the Makefile backup target.
- Restore command: `make restore-openbao BACKUP_DIR=backups/<timestamp>`.
- Restore validation steps:
  1. Verify OpenBao pod is running: `kubectl -n openbao get deployment openbao`.
  2. Verify OpenBao health endpoint returns success through ingress: `https://openbao.kosmos.local/v1/sys/health`.
  3. Verify secrets sync still works: run `.infra/openbao/sync-compose-secrets.sh` and confirm `${STORAGE_PATH}/openbao/compose.runtime.env` is regenerated.

## Contract checks

- Pre-cutover checks:
  - `make backup-openbao` succeeds and creates non-empty `backups/<timestamp>/openbao.gz`.
  - OpenBao health and SSO entrypoint checks pass in current runtime.
- Endpoint health: `https://openbao.kosmos.local/v1/sys/health` returns 200.
- SSO launcher redirects through Authentik and callback exchange succeeds.
- Secret sync script can still read/write OpenBao data and regenerate runtime env file.
- Post-restore checks:
  - `make restore-openbao BACKUP_DIR=backups/<timestamp>` succeeds without artifact validation errors.
  - Endpoint health + SSO checks pass again.
  - `compose.runtime.env` contains expected `KOSMOS_SECRET_*` entries sourced from OpenBao.
