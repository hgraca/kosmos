# OpenBao SSO Launcher App Module

Runtime authority for openbao-sso-launcher in k3s (Task 6 - k3s-migration-2).

Provides /sso-login and /sso-callback bridge for OpenBao OIDC flow.
The callback involves complex JS token injection — cannot be replaced by a static Traefik rule.

- `k8s/`: Kubernetes manifests (namespace, configmap, deployment, service).
- `tofu/`: App-scoped OpenTofu assets (none required).
- `migration/`: Continuity notes.
