# Platform Kubernetes

Shared Kubernetes manifests belong here — the parts every app needs, as opposed
to app-scoped resources.

`namespace.yaml` is the shared workload namespace baseline (Pod Security
labels, quota, limits). The bootstrap applies it directly — `make bootstrap`
locally and the `argocd` OpenTofu root remotely — before Argo CD syncs any
Application. Anything else dropped here would need its own apply step: the GitOps
overlays build from `src/apps/<app>/k8s` and this directory is not one of them.
