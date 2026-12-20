# Platform OpenTofu

Shared platform OpenTofu modules belong here — the wiring every app needs, as
opposed to app-scoped configuration.

- `demo/` — provisions the ephemeral Hetzner demo server (k3s) and bootstraps
  Argo CD; applied by `make demo-up` / `make demo-down` (see
  [`demo/README.md`](demo/README.md)).

The local cluster is still created by `make up` (k3d) and populated by
`make apply` (plain Kubernetes manifests and `HelmChart` custom resources).
App-specific resources stay in `src/apps/<app>/`; they must not move here to
look shared.
