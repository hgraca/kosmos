# MinIO SSO Launcher App Module

Runtime authority for minio-sso-launcher in k3s (Task 4 - k3s-migration-2).

Provides the /sso-login redirect bridge for MinIO OIDC flow.
The redirect URL is fetched dynamically from MinIO's API — cannot be replaced by a static Traefik rule.

- `k8s/`: Kubernetes manifests (namespace, configmap, deployment, service).
- `tofu/`: App-scoped OpenTofu assets (none required).
- `migration/`: Continuity notes.
