# Authentik App Module

This module scaffolds the Authentik identity provider as an app-scoped admin service.

- `k8s/`: Authentik workload, app-local PostgreSQL backend + storage, internal ClusterIP services, ingress, and app-local network policies.
- `scripts/`: app hooks used by `make apply`.
- `artifacts/`: reserved for app-scoped downloaded artifacts.
- `migration/`: reserved for migration and rollback notes.
- `tofu/`: reserved for app-scoped OpenTofu assets.

Apply behavior:

- Creates Authentik Kubernetes secrets via `scripts/set-secrets.sh`.
- Applies manifests from `src/apps/authentik/k8s/` through `make apply APP=authentik`.
- Routes public admin access through Traefik ingress at `https://authentik.kosmos.local`.

Required environment variables:

- `AUTHENTIK_SECRET_KEY`: Authentik Django secret key.
- `AUTHENTIK_BOOTSTRAP_TOKEN`: Bootstrap API token for initial setup.
- `AUTHENTIK_POSTGRESQL_DATABASE`: Authentik PostgreSQL database name.
- `AUTHENTIK_POSTGRESQL_USERNAME`: Authentik PostgreSQL username.
- `AUTHENTIK_POSTGRESQL_PASSWORD`: Authentik PostgreSQL password.

Lifecycle commands use the project-standard flow:

- `make up`
- `make down`
- `make up` keeps the admin-service endpoint contract intact, including Authentik at `https://authentik.kosmos.local`.

Operational checks:

- `kubectl -n kosmos get deploy authentik authentik-worker` should show `AVAILABLE` replicas after `make apply APP=authentik`.
- `kubectl -n kosmos get ingress authentik` should list host `authentik.kosmos.local`.
- `kubectl -n kosmos get svc authentik -o yaml` should confirm `type: ClusterIP`.
- `kubectl -n kosmos get pods -l app.kubernetes.io/name=authentik` should report both server and worker pods as `Ready` with no restarts.

Credentials reporting note:

- `make creds` reports Authentik `Bootstrap` credentials as initial/bootstrap-only values, not guaranteed current login credentials after initialization.
- If `authentik-bootstrap-credentials` is not present in the cluster (or fallback values are placeholders like `CHANGE_ME*`), the bootstrap row is intentionally shown as non-operational (`<set in secret>`).

Admin service classification:

- Authentik is part of the administration stack and is exposed publicly via Traefik without an additional auth layer in front.
- The runtime service remains internal-only (`Service` type `ClusterIP`) and external access is ingress-only.

Least-privilege compatibility notes:

- Implemented in manifests: dropped Linux capabilities (`ALL`), `allowPrivilegeEscalation: false`, and pod `seccompProfile: RuntimeDefault`.
- `runAsNonRoot` and `readOnlyRootFilesystem` are not forced yet due upstream image compatibility uncertainty: the official compose definition for the same image mounts writable paths (`/data`, `/templates`, `/certs`) and runs the `worker` service as `user: root` (`https://docs.goauthentik.io/compose.yml`).
- Before enforcing additional controls in this module, validate runtime behavior against these upstream expectations and document the reproducible result.
