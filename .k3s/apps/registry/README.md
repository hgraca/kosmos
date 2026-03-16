# Registry App Module

Runtime authority for the local OCI registry in k3s (Task 7 - k3s-migration-2).

Used by k3d for image pulls. Deployed as a Deployment with a NodePort service.

- `k8s/`: Kubernetes manifests (namespace, deployment, service).
- `tofu/`: App-scoped OpenTofu assets (none required).
- `migration/`: Continuity notes.
