# Authentik App Module

This module scaffolds the Authentik identity provider as an app-scoped service.

- `k8s/`: Authentik workload, internal service, and app-local network policies.
- `scripts/`: app hooks used by `make apply`.
- `artifacts/`: reserved for app-scoped downloaded artifacts.
- `migration/`: reserved for migration and rollback notes.
- `tofu/`: reserved for app-scoped OpenTofu assets.

Apply behavior:

- Creates Authentik Kubernetes secrets via `scripts/set-secrets.sh`.
- Applies manifests from `src/apps/authentik/k8s/` through `make apply APP=authentik`.

Required environment variables:

- `AUTHENTIK_SECRET_KEY`: Authentik Django secret key.
- `AUTHENTIK_BOOTSTRAP_TOKEN`: Bootstrap API token for initial setup.

Lifecycle commands use the project-standard flow:

- `make up`
- `make down`
