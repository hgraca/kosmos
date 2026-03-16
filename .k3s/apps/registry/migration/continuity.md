# Registry Continuity Plan (Task 7 - k3s-migration-2)

## Runtime substitution

- Compose `registry` service is retired.
- Runtime authority moves to `.k3s/apps/registry/k8s/`.

## Bootstrap sequence

1. Bootstrap starts a temporary standalone Docker registry container on kosmos_app_net.
2. Images are seeded into the temporary registry.
3. k3d cluster is created with registries.yaml pointing to the temporary registry.
4. k3s registry Deployment is applied (pulls from the temporary registry via the existing data).
5. registries.yaml is updated to point to the k3s registry NodePort (k3d-kosmos-local-server-0:31500).
6. The temporary registry container is stopped.

## Data continuity

- Data path: ${STORAGE_PATH}/registry → k3d hostPath /storage/registry.
- Both the temporary registry and k3s registry use the same hostPath, so data is shared.

## NodePort

- k3s registry NodePort: 31500 (accessible at k3d-kosmos-local-server-0:31500 from within kosmos_app_net).
