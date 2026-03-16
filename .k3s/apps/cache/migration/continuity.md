# Redis Continuity Plan (Task 3 - k3s-migration-2)

## Runtime substitution

- Compose `cache` service is retired.
- Runtime authority moves to `.k3s/apps/cache/k8s/`.

## Data continuity

- Data path: `${STORAGE_PATH}/redis` → k3d hostPath `/storage/redis`.
- The StatefulSet mounts `/storage/redis` directly — existing data is preserved.

## DNS

- All dependent services use `cache.cache.svc.cluster.local:6379`.
- Authentik, Nextcloud, Coolify secrets updated accordingly.
