# CoreDNS

## Overview

CoreDNS is a k3s-bundled component — k3s manages it internally in the `kube-system` namespace. It is not a standalone Helm chart deployed by the project; k3s ships its own CoreDNS deployment and keeps it in sync.

## Approach: `coredns-custom` ConfigMap (no HelmChartConfig)

No `HelmChartConfig` CRD is needed for CoreDNS. The k3s-documented approach for customising CoreDNS is the `coredns-custom` ConfigMap in `kube-system`, which k3s CoreDNS automatically imports.

### Why not HelmChartConfig?

`HelmChartConfig` is appropriate for **static** CoreDNS configuration changes (e.g., custom upstream resolvers, different cache TTLs). Our customisation is **dynamic**: every time a new Ingress resource is added or removed, the set of `*.talos-cloud.local` hostnames that must resolve to Traefik's ClusterIP changes.

A static `HelmChartConfig` cannot handle this dynamism. The `set-coredns-hosts.sh` script is the correct tool: it discovers all Ingress hostnames and rebuilds the `coredns-custom` ConfigMap. In the local GitOps tree it runs in-cluster from the `coredns-hosts` CronJob (`gitops/local/manifests/kube-system/coredns/`), resting CoreDNS only when the hosts block changed.

### When to reconsider

If **static** CoreDNS configuration changes are needed — for example:

- Custom upstream resolvers (replacing the default `1.1.1.1` / `8.8.8.8`)
- Different cache TTLs
- Disabling or replacing built-in CoreDNS plugins

…then create `src/apps/coredns/k8s/helmchartconfig.yaml` at that time. The `coredns-custom` ConfigMap approach and a `HelmChartConfig` CRD can coexist — they address different concerns.

## `set-coredns-hosts.sh`

Located at `scripts/set-coredns-hosts.sh`. In GitOps the local overlay runs it every minute as the `coredns-hosts` CronJob (`gitops/local/manifests/kube-system/coredns/`); the QA scripts also call it directly.

What the script does:

1. Discovers the Traefik ClusterIP from the `kube-system` namespace.
2. Discovers all Ingress hostnames across all namespaces.
3. Builds a CoreDNS `*.server` server block with a `hosts` plugin mapping every hostname to the Traefik ClusterIP.
4. Creates or updates the `coredns-custom` ConfigMap in `kube-system`.
5. Restarts CoreDNS to pick up the new configuration.

The script is idempotent — safe to run multiple times.

## No `k8s/` directory

There are no Kubernetes manifests for CoreDNS in this project. CoreDNS itself is managed by k3s. The `coredns-custom` ConfigMap is created dynamically by `set-coredns-hosts.sh`, not by a static manifest. Therefore, this app folder has no `k8s/` directory; its GitOps overlay lives in `gitops/local/manifests/kube-system/coredns/`.

## Why there is no `k8s/` manifest

Every other app deploys from manifests under `k8s/`, and this one has none — on
purpose (reviewed 2026-11-29). The `coredns-custom` ConfigMap is **derived** from
the Ingresses and IngressRoutes that exist at apply time: a hostname reaches
in-cluster DNS because something routes it, and stops reaching it when that route
goes. A committed manifest would have to list those hosts by hand, so it would be
wrong the moment an account signs up, a branch instance boots, or a route is
removed — and wrong in the direction of resolving a name to nothing.

`src/apps/coredns/scripts/set-coredns-hosts.sh` is therefore the source, and
`tests/Integration/platform/coredns-custom-hosts-test.sh` is its test: it asserts
the script discovers both Ingress and IngressRoute hosts, de-duplicates them, and
writes a `*.server` block rather than an `.override` (which would collide with the
main server block's own `hosts` plugin). That is the same protection a manifest
test would give, aimed at the thing that actually ships.
