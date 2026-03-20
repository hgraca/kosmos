# App Module Template

Copy this folder to `.k3s/apps/<app>/` when starting a migration.

Required subfolders:

- `artifacts/`: any files, downloads, plugins etc, that are commited to git so they are reused in the app lifecycle.
- `bootstrap/`: scripts that run when applying the app manifests.
- `k8s/`: app-scoped Kubernetes manifests.
- `migration/`: continuity, rollback, and checkpoint notes.
- `tofu/`: app-scoped OpenTofu modules.
