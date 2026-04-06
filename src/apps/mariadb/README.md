# MariaDB App Module

This module provides the shared MariaDB instance for product services.

- `k8s/helmchart.yaml`: HelmChart CRD deploying MariaDB via the Bitnami chart with the official `mariadb:12.2.2` Docker image. Credentials are injected via `extraEnvVars` from K8s Secrets (`mariadb-root-credentials`, `wordpress-db-credentials`). The Bitnami chart entrypoint is overridden with `primary.command` to run the official MariaDB binary directly. Existing PVC data is preserved via `persistence.existingClaim`.
- `k8s/network-policy.yaml`: Deny-by-default NetworkPolicy for the MariaDB pod, with an explicit allow-ingress rule permitting only WordPress pods to connect on port 3306.
- `k8s/storage.yaml`: PersistentVolume and PersistentVolumeClaim for MariaDB data (`mariadb-data-pvc`). Unchanged during Helm migration; referenced via `existingClaim` in the HelmChart values.
- `tofu/`: reserved for app-scoped OpenTofu assets.
- `migration/`: reserved for migration and rollback notes.
