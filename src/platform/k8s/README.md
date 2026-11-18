# Platform Kubernetes

Shared Kubernetes manifests belong here — the parts every app needs, as opposed
to app-scoped resources.

Nothing lives here yet. Note that **`make apply` only walks `src/apps/*/k8s`**:
a manifest dropped in this folder is applied by nothing, so a resource that has
to exist for every app still belongs in the app that owns the edge, or needs a
target of its own.
