# Traefik App Module

Traefik is the platform's only ingress controller. k3s bundles Traefik 2.x, so the cluster is
created with `--k3s-arg "--disable=traefik@server:0"` and this module owns the install.

## Files

- `k8s/helmchart.yaml` — the `HelmChart` CR that installs the upstream Traefik chart into
  `kube-system`. Applied as-is (no envsubst — it contains no `${VAR}` references). The filename
  matches the `helmchart*` glob the Makefile applies directly.
- `k8s/middleware.yaml` — the `traefik-dashboard-auth` basic-auth middleware, in `kube-system`
  because Traefik resolves a middleware only inside its route's namespace.
- `certs/` — local mkcert-generated certificate for the dashboard TLS secret.
- `tofu/` — app-scoped OpenTofu assets (none required for Traefik).

## Version

The chart version and the image tag are pinned separately: the chart's `appVersion` lags the
release, so `image.tag` names the Traefik build actually run. Both are asserted by
`tests/Integration/src/apps/traefik/helmchart-test.sh`.

## Dashboard

`https://traefik.kosmos.local/dashboard/` on the `websecure` entrypoint, behind bcrypt basic auth
(`traefik-dashboard-basic-auth`, written by `scripts/set-secrets.sh`) and served with the
`traefik-dashboard-tls` certificate.

## Cluster wiring

`make up` applies this chart and waits for the deployment before anything else runs, so a fresh
cluster has an ingress without a separate `make apply`. Do not re-create a cluster without the
`--k3s-arg` flag: k3s would install its own 2.x chart alongside this one.
