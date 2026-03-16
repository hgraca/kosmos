# Traefik App Module

This module is the k3s/OpenTofu runtime authority for Traefik in Task 1 of k3s-migration-2.

- `tofu/`: app-scoped OpenTofu assets (none required for Task 1).
- `k8s/`: Kubernetes manifests for Traefik runtime, CRDs, RBAC, middlewares, and IngressRoutes.
- `migration/`: continuity notes and validation evidence.
