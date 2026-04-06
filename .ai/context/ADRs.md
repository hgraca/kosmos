# Architecture decision records

## 2026-03-20

- Valkey client credentials are app-scoped and must use `<APP>_VALKEY_*` naming (for example `WORDPRESS_VALKEY_USERNAME` and `WORDPRESS_VALKEY_PASSWORD`).

## 2026-04-06

- HelmChart CRD files are named `helmchart.yaml`; HelmChartConfig files use `helmchartconfig*.yaml`. Both patterns are applied via `kubectl apply -f` WITHOUT envsubst processing. All other `*.yaml`/`*.yml` files continue through the envsubst pipeline.
- HelmChart/HelmChartConfig CRDs are applied BEFORE raw manifests within each app's apply cycle.
- k3s-bundled components (Traefik, CoreDNS) use `HelmChartConfig` CRDs; non-bundled components use `HelmChart` CRDs.
- All HelmChart CRDs MUST use `metadata.namespace: kube-system` (k3s HelmController requirement) with `spec.targetNamespace: kosmos` to deploy resources to the application namespace.
