#!/usr/bin/env bash
# The local pipeline is a bootstrap: up prepares the cluster inputs (images,
# certificates), bootstrap installs Argo CD and hands the cluster to GitOps, and
# `make apply` is that bootstrap.

set -euo pipefail

fail() {
  echo "APPLY ORDER TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the local GitOps bootstrap order"

MAKEFILE_PATH="Makefile"
[ -f "$MAKEFILE_PATH" ] || fail "Missing Makefile"

target_body() {
  local target="$1"
  awk -v target="$target" '
    BEGIN { in_target = 0 }
    $0 ~ "^" target ":" { in_target = 1; next }
    in_target == 1 && /^[[:alnum:]_.-]+:/ { exit }
    in_target == 1 { print }
  ' "$MAKEFILE_PATH"
}

echo "      - checking make apply is the bootstrap, with no per-app apply loop"
apply_rule="$(grep -E '^apply:' "$MAKEFILE_PATH" | head -1)"
grep -Fq 'bootstrap' <<<"$apply_rule" ||
  fail "apply must delegate to the bootstrap target (apply: bootstrap)"
apply_body="$(target_body apply)"
if grep -Fq 'for app_k8s_dir' <<<"$apply_body"; then
  fail "apply must not carry a per-app loop: the local cluster is GitOps-managed"
fi
if grep -Fq 'src/apps/$(APP)/k8s' "$MAKEFILE_PATH"; then
  fail "the Makefile must not apply an app's manifests from a per-app target"
fi
[ -f src/scripts/local-bootstrap.sh ] || fail "the local bootstrap script is missing"

echo "      - checking bootstrap installs certificates, builds routing data, then starts Argo CD"
bootstrap_body="$(target_body bootstrap)"
[ -n "$bootstrap_body" ] || fail "Missing bootstrap target"
cert_line="$(grep -n 'set-certificates-secret' <<<"$bootstrap_body" | cut -d: -f1 | head -1 || true)"
data_line="$(grep -n 'build-data.sh' <<<"$bootstrap_body" | cut -d: -f1 | head -1 || true)"
argocd_line="$(grep -n 'local-bootstrap.sh' <<<"$bootstrap_body" | cut -d: -f1 | head -1 || true)"
[ -n "$cert_line" ] || fail "bootstrap must install the mkcert certificates secret"
[ -n "$data_line" ] || fail "bootstrap must build the routing graphs before Argo syncs the engines"
[ -n "$argocd_line" ] || fail "bootstrap must run src/scripts/local-bootstrap.sh"
[ "$cert_line" -lt "$argocd_line" ] || fail "certificates must exist before Argo CD and its ingress start"
[ "$data_line" -lt "$argocd_line" ] || fail "routing data must exist before Argo syncs the routing engines"

echo "      - checking the bootstrap script hands the cluster over to Argo CD"
BOOTSTRAP="src/scripts/local-bootstrap.sh"
grep -Fq 'src/platform/k8s/namespace.yaml' "$BOOTSTRAP" ||
  fail "the bootstrap must apply the shared namespace baseline"
grep -Fq 'src/apps/argocd/k8s/helmchart.yaml' "$BOOTSTRAP" ||
  fail "the bootstrap must install Argo CD from the app module's HelmChart CR"
grep -Fq 'sops-age' "$BOOTSTRAP" ||
  fail "the bootstrap must write the SOPS age key secret KSOPS decrypts with"
grep -Fq 'argocd.argoproj.io/secret-type: repository' "$BOOTSTRAP" ||
  fail "the bootstrap must create Argo CD's repository secret"
grep -Fq 'kind: Application' "$BOOTSTRAP" ||
  fail "the bootstrap must create the app-of-apps root Application"
grep -Fq 'kind: ApplicationSet' "$BOOTSTRAP" ||
  fail "the bootstrap must create the manifests ApplicationSet"
grep -Fq 'gitops/local/apps' "$BOOTSTRAP" ||
  fail "the root Application must point at gitops/local/apps"
grep -Fq 'gitops/local/manifests/*/*' "$BOOTSTRAP" ||
  fail "the ApplicationSet must discover gitops/local/manifests/<namespace>/<app>"
grep -Fq 'CreateNamespace=false' "$BOOTSTRAP" ||
  fail "Argo CD must not create namespaces the namespace baseline owns"
if grep -Fq 'kubectl --kubeconfig' Makefile | grep -Fq 'apply -f src/apps/*/k8s'; then
  fail "up/apply must not apply app manifests directly"
fi

echo "    - the local GitOps bootstrap order is valid"
