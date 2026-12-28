# Platform OpenTofu

Shared platform OpenTofu modules belong here — the wiring every app needs, as
opposed to app-scoped configuration.

- `env/` — the shared root for the remote environments (`demo`, `staging`,
  `prod`): provisions the Hetzner server, its volume and DNS records (k3s) and
  bootstraps Argo CD; applied by `make up-<env>` / `purge-<env>` and friends
  (see [`env/README.md`](env/README.md)).

The local cluster is still created by `make up` (k3d) and populated by
`make apply` (plain Kubernetes manifests and `HelmChart` custom resources).
App-specific resources stay in `src/apps/<app>/`; they must not move here to
look shared.
