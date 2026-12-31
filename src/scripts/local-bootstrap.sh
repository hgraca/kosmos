#!/usr/bin/env bash
# Bootstraps the local k3d cluster into GitOps: installs Argo CD once from the
# app module's HelmChart CR, hands it the repository and the SOPS age key, and
# creates the root Application and the manifests ApplicationSet. Everything
# else - every app, its config and the seed - is reconciled by Argo CD from
# gitops/local.
#
# Idempotent: re-running on a bootstrapped cluster only updates the repo
# secret, the root Application and the ApplicationSet; the HelmChart CR is
# applied only when it does not exist yet (the GitOps overlay owns it after).
#
# Usage: src/scripts/local-bootstrap.sh [revision]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
KUBECONFIG_PATH="${KUBECONFIG_PATH:-$ROOT/.kube/config}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")
TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
REVISION="${1:-${TALOS_CLOUD_LOCAL_REVISION:-main}}"

fail() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

[ -f "$KUBECONFIG_PATH" ] || fail "no kubeconfig at $KUBECONFIG_PATH; run make up first"
command -v kubectl >/dev/null 2>&1 || fail "kubectl is required"
command -v envsubst >/dev/null 2>&1 || fail "envsubst is required"

# The repository Argo CD reconciles from, taken from the checkout's origin URL
# the same way env-common.sh derives it for the remote environments.
repo_url="$(git -C "$ROOT" remote get-url origin 2>/dev/null || true)"
[ -n "$repo_url" ] || fail "cannot read the repository URL from git remote origin"
case "$repo_url" in
    git@*:*)
        host="${repo_url#git@}"
        host="${host%%:*}"
        path="${repo_url#*:}"
        repo_url="https://${host}/${path}"
        ;;
    ssh://*)
        host="${repo_url#ssh://}"
        host="${host%%/*}"
        host="${host#*@}"
        path="${repo_url#ssh://*/}"
        repo_url="https://${host}/${path}"
        ;;
esac

[ -n "${ARGOCD_REPO_TOKEN:-}" ] || fail "ARGOCD_REPO_TOKEN must be set in .env"
case "$ARGOCD_REPO_TOKEN" in
    CHANGE_ME*) fail "ARGOCD_REPO_TOKEN still holds its template value" ;;
esac
age_key="${TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE:-}"
[ -n "$age_key" ] || fail "TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE must be set in .env"
[ -r "$age_key" ] || fail "cannot read the local SOPS age key: $age_key"
command -v sops >/dev/null 2>&1 || fail "sops is required to verify the local age key"
# Prove the key can decrypt the committed local tree before writing it into
# the cluster: a wrong key otherwise surfaces minutes later as KSOPS failures
# across every Application.
SOPS_AGE_KEY_FILE="$age_key" sops -d \
    "$ROOT/gitops/local/manifests/argocd/argocd/argocd-oidc.sops.yaml" >/dev/null 2>&1 ||
    fail "the key at $age_key cannot decrypt gitops/local; adopt this key's recipient in .sops.yaml (see gitops/local/README.md) and re-run src/scripts/local-secrets.sh"

printf '==> Applying the platform namespace baseline\n'
TALOS_CLOUD_NAMESPACE="$TALOS_CLOUD_NAMESPACE" envsubst '$TALOS_CLOUD_NAMESPACE' \
    < "$ROOT/src/platform/k8s/namespace.yaml" |
    "${KUBECTL[@]}" apply -f - >/dev/null

printf '==> Installing Argo CD from src/apps/argocd/k8s/helmchart.yaml\n'
"${KUBECTL[@]}" create namespace argocd --dry-run=client -o yaml |
    "${KUBECTL[@]}" apply -f - >/dev/null

# The fence goes in after the chart values carry its dnsConfig/proxy and
# before any credential the repo-server reads.
if ! "${KUBECTL[@]}" -n kube-system get helmchart.helm.cattle.io argo-cd >/dev/null 2>&1; then
    "${KUBECTL[@]}" apply -f "$ROOT/src/apps/argocd/k8s/helmchart.yaml" >/dev/null
fi

printf '==> Applying the argocd egress fence\n'
KUBECONFIG_PATH="$KUBECONFIG_PATH" \
    "$ROOT/src/apps/argocd/scripts/apply-bootstrap-fence.sh"

# The local Argo CD server trusts the mkcert CA for the OIDC issuer; the CA
# ConfigMap the bootstrap already writes in the platform namespace must exist
# in argocd too, or the overlay's volume mount leaves the server unschedulable.
mkcert_root="$(mkcert -CAROOT 2>/dev/null || true)"
[ -n "$mkcert_root" ] && [ -r "$mkcert_root/rootCA.pem" ] ||
    fail "mkcert CA not found; run make certificates first"
"${KUBECTL[@]}" -n argocd create configmap mkcert-ca \
    --from-file=rootCA.pem="$mkcert_root/rootCA.pem" --dry-run=client -o yaml |
    "${KUBECTL[@]}" apply -f - >/dev/null

# KSOPS in the repo-server reads the age private key from this Secret. It is
# written here, not stored in the overlay: the private key never reaches git.
"${KUBECTL[@]}" -n argocd create secret generic sops-age \
    --from-file=keys.txt="$age_key" --dry-run=client -o yaml |
    "${KUBECTL[@]}" apply -f - >/dev/null

# The repository credential, labelled as Argo CD's repository secret.
printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: repo-talos-cloud\n  namespace: argocd\n  labels:\n    argocd.argoproj.io/secret-type: repository\ntype: Opaque\nstringData:\n  type: git\n  url: %s\n  username: x-access-token\n  password: %s\n' \
    "$repo_url" "$ARGOCD_REPO_TOKEN" | "${KUBECTL[@]}" apply -f - >/dev/null

printf '==> Waiting for Argo CD to answer\n'
for _ in $(seq 1 150); do
    "${KUBECTL[@]}" get crd applications.argoproj.io >/dev/null 2>&1 && break
    sleep 2
done
"${KUBECTL[@]}" get crd applications.argoproj.io >/dev/null 2>&1 ||
    fail "the Argo CD CRDs did not appear"
"${KUBECTL[@]}" -n argocd rollout status deployment/argo-cd-server --timeout=300s >/dev/null ||
    fail "the Argo CD server did not become ready"

printf '==> Applying the root Application and the manifests ApplicationSet\n'
# The app-of-apps root: gitops/local/apps holds the chart Applications
# (traefik); the ApplicationSet turns every manifests/<namespace>/<app>
# directory into an Application, prefixed with its namespace.
"${KUBECTL[@]}" apply -f - >/dev/null <<EOF
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: talos-cloud-local-root
  namespace: argocd
spec:
  project: default
  source:
    repoURL: ${repo_url}
    targetRevision: ${REVISION}
    path: gitops/local/apps
    directory:
      recurse: false
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=false
---
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: local-manifests
  namespace: argocd
spec:
  goTemplate: true
  goTemplateOptions:
    - missingkey=error
  generators:
    - git:
        repoURL: ${repo_url}
        revision: ${REVISION}
        directories:
          - path: gitops/local/manifests/*/*
  template:
    metadata:
      name: '{{index .path.segments 3}}-{{index .path.segments 4}}'
    spec:
      project: default
      source:
        repoURL: ${repo_url}
        targetRevision: ${REVISION}
        path: '{{.path.path}}'
      destination:
        server: https://kubernetes.default.svc
        namespace: '{{index .path.segments 3}}'
      # Runtime rollers annotate Deployment templates (keycloak theme hash,
      # sites core-db hash, maps-routing graph version, seeder hashes).
      ignoreDifferences:
        - group: apps
          kind: Deployment
          jsonPointers:
            - /spec/template/metadata/annotations/talos-cloud-theme-hash
            - /spec/template/metadata/annotations/talos-cloud-sites-core-db-hash
            - /spec/template/metadata/annotations/talos-cloud-graph-version
            - /spec/template/metadata/annotations/talos-cloud-gateway-token-hash
            - /spec/template/metadata/annotations/talos-cloud-sessions-hash
            - /spec/template/metadata/annotations/talos-cloud-signup-hash
            - /spec/template/metadata/annotations/talos-cloud-storage-hash
        - group: apps
          kind: Deployment
          name: nextcloud
          jsonPointers:
            - /spec/template/metadata/annotations/talos-cloud-config-hash
      syncPolicy:
        automated:
          prune: true
          selfHeal: true
        syncOptions:
          - CreateNamespace=false
          - RespectIgnoreDifferences=true
EOF

printf 'Argo CD is bootstrapped and reconciles %s at revision %s\n' "$repo_url" "$REVISION"
