# PostgreSQL Continuity Plan (Task 2 - k3s-migration-2)

## Runtime substitution

- Compose `postgresql` service is retired.
- Runtime authority moves to `.k3s/apps/postgresql/k8s/`.

## Data continuity

- Data path: `${STORAGE_PATH}/postgres` → k3d hostPath `/storage/postgres`.
- The StatefulSet mounts `/storage/postgres` directly — existing data is preserved.

## DNS

- All dependent services use `postgresql.postgresql.svc.cluster.local:5432`.
- Authentik, Nextcloud, Forgejo, Coolify, OpenBao secrets updated accordingly.

## DB init scripts

- All `init-*-db.sh` scripts updated to use `kubectl exec` on the k3s postgresql pod.
