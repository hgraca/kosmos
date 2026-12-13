# Valkey App Module

This module provides the shared Valkey cache service for product applications.

## Deployment

Valkey is deployed via a k3s HelmChart CRD using the Bitnami Valkey chart v5.4.9 with the official
`valkey/valkey:8.0.1` image (not the Bitnami variant, to preserve existing data directory layout and
avoid a simultaneous image and version upgrade during migration).

## Directory Layout

- `k8s/helmchart.yaml` — HelmChart CRD (Bitnami `valkey-5.4.9.tgz`, deployed to the `kosmos` namespace)
- `k8s/network-policy.yaml` — Deny-by-default NetworkPolicy; no consumer is admitted while the app is disabled
- `k8s/storage.yaml` — PersistentVolume and PersistentVolumeClaim (raw manifest, unchanged during Helm migration)
- `tofu/` — reserved for app-scoped OpenTofu assets
- `migration/` — reserved for migration and rollback notes

## Configuration

### Helm Values Highlights

| Setting                             | Value                                                                                                    | Reason                                                                                             |
| ----------------------------------- | -------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------- |
| `fullnameOverride`                  | `valkey`                                                                                                 | Preserves the Service DNS name clients will use                                                    |
| `architecture`                      | `standalone`                                                                                             | Single-instance; no replication needed                                                             |
| `auth.enabled`                      | `false`                                                                                                  | Bitnami single-password auth disabled; ACL-based multi-user auth used instead                      |
| `primary.command`                   | `valkey-server --port 6379 --bind 0.0.0.0 --protected-mode yes --appendonly yes --dir /data --aclfile …` | Bypasses Bitnami wrapper scripts absent in the official image; passes all config directives inline |
| `primary.persistence.existingClaim` | `valkey-data-pvc`                                                                                        | Reuses the pre-existing PVC to preserve data across Helm migration                                 |
| `primary.persistence.mountPath`     | `/data`                                                                                                  | Official image data directory (Bitnami uses `/bitnami/valkey/data`)                                |
| `networkPolicy.enabled`             | `false`                                                                                                  | Disabled; raw `network-policy.yaml` manifest is used instead                                       |
| `serviceAccount.create`             | `false`                                                                                                  | No dedicated service account needed                                                                |

### ACL File Mounting

The ACL file (`users.acl`) is sourced from the `valkey-acl` Kubernetes Secret and mounted read-only
at `/etc/valkey/acl/users.acl` via `primary.extraVolumes` / `primary.extraVolumeMounts`. ACL changes
are applied by updating the Secret and restarting the pod (managed by `set-secrets.sh`).

### Admin Credentials

Admin credentials (`VALKEY_ADMIN_USERNAME`, `VALKEY_ADMIN_PASSWORD`) are injected via
`primary.extraEnvVars` from the `valkey-admin-credentials` Kubernetes Secret. These are used by the
health probes (`valkey-cli --user … --pass … ping`) and are NOT the same as the app-scoped
per-application credentials (`<APP>_VALKEY_USERNAME`, `<APP>_VALKEY_PASSWORD`).

### Health Probes

All three probes (startup, readiness, liveness) use:

```
valkey-cli --user "$VALKEY_ADMIN_USERNAME" --pass "$VALKEY_ADMIN_PASSWORD" ping | grep -q PONG
```

The startup probe allows up to 30 failures (300 s) to accommodate cold-start scenarios.

## Network Policy

`k8s/network-policy.yaml` applies **`valkey-default-deny`**: all Ingress and Egress denied
for Valkey pods. The app is disabled (see `DISABLED`), so nothing may reach it yet; add an
`allow-ingress` rule for each consumer when it is enabled.

## Storage

Storage is declared in `k8s/storage.yaml` as raw Kubernetes manifests (PersistentVolume +
PersistentVolumeClaim). Data persists under `storage/databases/valkey/` in the project root.
The PVC (`valkey-data-pvc`) is referenced via `primary.persistence.existingClaim` in the HelmChart
CRD to preserve existing data without migration.

## Rollback

If the Helm-deployed workload fails after deployment:

1. Delete the HelmChart CRD: `kubectl delete helmchart valkey -n kube-system`
2. Restore the old raw manifest from git: `git checkout -- src/apps/valkey/k8s/valkey.yaml`
3. Delete `src/apps/valkey/DISABLED` if the app is still parked, then re-run
   `make apply APP=valkey` to redeploy from the raw manifest

The PVC and its data are unaffected by either path.
