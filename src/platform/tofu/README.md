# Platform OpenTofu

Shared platform OpenTofu modules belong here — the wiring every app needs, as
opposed to app-scoped configuration.

Nothing lives here yet, and **nothing applies it**: there is no `make` target for
this folder. The cluster is created by `make up` (k3d) and populated by
`make apply` (plain Kubernetes manifests and `HelmChart` custom resources).
App-specific resources stay in `src/apps/<app>/`; they must not move here to look
shared.
