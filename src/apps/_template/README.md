# App Module Template

Copy this folder to `.k3s/apps/<app>/` when starting a migration.

Required subfolders:

- `tofu/`: app-scoped OpenTofu modules.
- `k8s/`: app-scoped Kubernetes manifests.
- `migration/`: continuity, rollback, and checkpoint notes.
