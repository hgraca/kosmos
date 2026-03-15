# Vector Migration Evidence (Task 4)

## Scope

- Runtime authority moved from compose `vector` service to `.k3s/apps/vector/k8s/` manifests.
- Compose-era `vector` service and `vector_config` volume were removed from `.infra/docker-compose.yml`.

## Deployment workflow used

1. `make .init-k8s`
2. `make k3s-app-k8s-apply K3S_APP=vector`

## Validation

- Tool-scoped check: `make .test-vector-k3s`
- Contract assertion included in tool-scoped check:
  - k3d bootstrap mounts host Docker socket and `${STORAGE_PATH}/logs` into k3s nodes.
  - Vector reads compose `traefik` Docker logs from `/var/run/docker.sock`.
  - Vector writes `traefik.*.log` files to `${STORAGE_PATH}/logs`.
  - CrowdSec can read `/logs/traefik.*.log` according to `.infra/crowdsec/acquis.yml`.
- Result recorded during implementation run.
