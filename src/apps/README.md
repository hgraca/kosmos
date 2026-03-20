# App Modules

Each migrated service must be self-contained in one folder:

- `.k3s/apps/<app>/README.md`
- `.k3s/apps/<app>/tofu/`
- `.k3s/apps/<app>/k8s/`
- `.k3s/apps/<app>/migration/`

## Conventions

- Keep one app per folder so rollback and decommission are app-scoped.
- Keep only app-specific artifacts in app folders.
- Add rollback and continuity notes under `migration/`.
- Compose assets remain active for non-migrated services.

## Makefile workflow

- OpenTofu (app): `make k3s-app-tofu-init K3S_APP=<app>` then `plan/apply/destroy`
- Kubernetes (app): `make k3s-app-k8s-apply K3S_APP=<app>` and `k3s-app-k8s-delete`

See `_template/` for baseline structure.
