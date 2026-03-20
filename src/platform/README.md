# Platform Module

Shared k3s/OpenTofu assets used by multiple applications belong here.

- `tofu/`: shared OpenTofu state for platform-level primitives.
- `k8s/`: shared Kubernetes manifests (for example namespaces, policies, ingress primitives).

Do not place app-specific resources in this folder.
