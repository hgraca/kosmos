# Authentik App Module

This module scaffolds the Authentik identity provider as an app-scoped admin service.

- `k8s/`: Authentik server and worker are managed via a Helm chart (k3s HelmChart CRD in `helmchart.yaml`). App-local PostgreSQL backend + storage remain as raw manifests (`postgresql.yml`, `storage.yaml`). Ingress and network policies are also raw manifests.
- `scripts/`: app hooks used by `make apply`.
- `artifacts/`: reserved for app-scoped downloaded artifacts.
- `migration/`: reserved for migration and rollback notes.
- `tofu/`: reserved for app-scoped OpenTofu assets.

Apply behavior:

- Creates Authentik Kubernetes secrets via `scripts/set-secrets.sh`.
- Applies the HelmChart CRD (`k8s/helmchart.yaml`) via `kubectl apply -f` — k3s HelmController reconciles the Authentik server and worker Deployments automatically.
- Applies raw manifests (PostgreSQL, storage, ingress, network policies) via envsubst pipeline.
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

Helm chart details:

- **Chart**: Official Authentik Helm chart (`authentik/authentik`) version `2025.8.0`
- **Source**: `https://github.com/goauthentik/helm/releases/download/authentik-2025.8.0/authentik-2025.8.0.tgz`
- **Image**: `ghcr.io/goauthentik/server:2025.8.0` (pinned, applied to both server and worker via `global.image`)
- **Disabled subcharts**: `postgresql.enabled: false`, `redis.enabled: false`, `serviceAccount.create: false`
- **External services**: PostgreSQL via `authentik-postgresql` (raw manifest), Valkey via `valkey` service
- **PostgreSQL**: Remains as a raw manifest (`postgresql.yml`) — not migrated to Helm (single-consumer, no migration needed)

Operational checks:

- `kubectl -n kosmos get deploy authentik-server authentik-worker` should show `AVAILABLE` replicas after `make apply APP=authentik`.
- `kubectl -n kosmos get ingress authentik` should list host `authentik.kosmos.local`.
- `kubectl -n kosmos get svc authentik -o yaml` should confirm `type: ClusterIP`.
- `kubectl -n kosmos get pods -l app.kubernetes.io/name=authentik` should report both server and worker pods as `Ready` with no restarts.

Credentials reporting note:

- `make creds` reports Authentik `Bootstrap` credentials from `authentik-bootstrap-credentials` (secret-first, env fallback only when the secret is absent).
- Placeholder values (`CHANGE_ME*`) are non-operational and must be rotated before recovery.

Deterministic admin-login recovery:

- Run `make recover-authentik-login` to deterministically reset Authentik admin login to the `authentik-bootstrap-credentials` values.
- Equivalent direct script command: `src/apps/authentik/scripts/recover-admin-login.sh`.
- Recovery applies immediately against the running Authentik runtime (no rollout restart required).
- Source-of-truth order is strict:
  1. Use Kubernetes secret `authentik-bootstrap-credentials` keys `email` and `password` when present.
  2. Only if the secret is missing, fallback to `AUTHENTIK_BOOTSTRAP_EMAIL` / `AUTHENTIK_BOOTSTRAP_PASSWORD` and persist those values back into the secret.
- Recovery fails fast when required values are missing or still using placeholders (`CHANGE_ME*`).

Admin service classification:

- Authentik is part of the administration stack and is exposed publicly via Traefik without an additional auth layer in front.
- The runtime service remains internal-only (`Service` type `ClusterIP`) and external access is ingress-only.

Least-privilege compatibility notes:

- Implemented via `containerSecurityContext` in HelmChart CRD values: dropped Linux capabilities (`ALL`), `allowPrivilegeEscalation: false`, and pod `seccompProfile: RuntimeDefault`.
- `runAsNonRoot` and `readOnlyRootFilesystem` are not forced yet due upstream image compatibility uncertainty: the official compose definition for the same image mounts writable paths (`/data`, `/templates`, `/certs`) and runs the `worker` service as `user: root` (`https://docs.goauthentik.io/compose.yml`).
- Before enforcing additional controls in this module, validate runtime behavior against these upstream expectations and document the reproducible result.
