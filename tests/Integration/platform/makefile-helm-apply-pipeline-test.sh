#!/usr/bin/env bash
# The local GitOps pipeline: every local overlay builds from the app module's
# base manifests under src/apps and carries the SOPS-encrypted secrets and
# generated ConfigMaps the apps read. HelmChart CRs are applied as-is, so they
# must carry no envsubst placeholder.

set -euo pipefail

fail() {
  echo "GITOPS LOCAL PIPELINE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the local GitOps overlay pipeline"

LOCAL_MANIFESTS="gitops/local/manifests"

echo "      - checking every HelmChart CR is free of envsubst placeholders"
while IFS= read -r chart; do
  [ -n "$chart" ] || continue
  if grep -Eq '\$\{[A-Z_]+\}' "$chart"; then
    fail "$chart carries a placeholder, but HelmChart CRs are applied as-is"
  fi
done <<<"$(find src/apps -path '*/k8s/helmchart*.yaml' -type f | sort)"

echo "      - checking every local overlay references base manifests that exist"
while IFS= read -r kustomization; do
  [ -n "$kustomization" ] || continue
  dir="$(dirname "$kustomization")"
  while IFS= read -r resource; do
    [ -n "$resource" ] || continue
    case "$resource" in
      ../../../../../src/apps/*)
        path="${resource#../../../../../}"
        [ -f "$path" ] || fail "$kustomization references a missing base file: $path"
        ;;
    esac
  done < <(grep -oE '^  - \.\./\.\./\.\./\.\./\.\./src/apps/[^ ]+$' "$kustomization" | sed 's/^  - //')
done <<<"$(find "$LOCAL_MANIFESTS" -name kustomization.yaml | sort)"

echo "      - checking local overlays resolve every envsubst placeholder they inherit"
# Runtime shell variables survive envsubst by design; anything else must have
# been resolved by the overlay patch to the fixed local value.
runtime_placeholders='GARAGE_ADMIN_TOKEN|GARAGE_METRICS_TOKEN|GARAGE_RPC_SECRET|INTERNAL_SECRET|TURN_SECRET|TRAEFIK_CLUSTER_IP'
placeholder_value() { # <name>
  case "$1" in
    TALOS_CLOUD_PROJECT_ROOT) printf '%s' '/var/lib/talos-cloud' ;;
    TALOS_CLOUD_CLUSTER_CIDR) printf '%s' '10.42.0.0/16' ;;
    TALOS_CLOUD_SERVICE_CIDR) printf '%s' '10.43.0.0/16' ;;
    TALOS_CLOUD_API_CIDR) printf '%s' '10.43.0.1/32' ;;
    TALOS_CLOUD_NODE_CIDR) printf '%s' '172.31.0.0/16' ;;
    TALOS_CLOUD_EDGE_CIDR) printf '%s' '198.18.0.0/15' ;;
    TALOS_CLOUD_DNS_FILTER_IP) printf '%s' '10.43.254.53' ;;
    TALOS_CLOUD_TRAEFIK_NAMESPACE) printf '%s' 'kube-system' ;;
    K3D_API_HOST) printf '%s' '127.0.0.2' ;;
    TALOS_CLOUD_ISSUER) printf '%s' 'https://auth.talos-cloud.local/realms/talos-cloud' ;;
    TALOS_CLOUD_ISSUER_REALM) printf '%s' 'talos-cloud' ;;
    TALOS_CLOUD_ISSUER_ORIGIN) printf '%s' 'https://auth.talos-cloud.local' ;;
    TALOS_CLOUD_ISSUER_HOST) printf '%s' 'auth.talos-cloud.local' ;;
    TALOS_CLOUD_ISSUER_PREFIX) printf '%s' 'realms/talos-cloud' ;;
    TALOS_CLOUD_ISSUER_HTTP_PATH) printf '%s' '/' ;;
    PLATFORM_NAME) printf '%s' 'talos-cloud' ;;
    PLATFORM_DOMAIN) printf '%s' 'talos-cloud.local' ;;
    PLATFORM_DOMAIN_RE) printf '%s' 'talos-cloud' ;;
    TALOS_CLOUD_NAMESPACE) printf '%s' 'talos-cloud' ;;
    FORGEJO_IDENTITY_NAME) printf '%s' 'TalosCloud' ;;
    PUBLIC_CONTROLLER_CONTACT) printf '%s' 'hallo@talos-cloud.eu' ;;
    PUBLIC_PRIVACY_CONTACT) printf '%s' 'privacy@talos-cloud.eu' ;;
    TALOS_CLOUD_ENV) printf '%s' 'local' ;;
    KEYCLOAK_REALM_ADMIN_USERNAME) printf '%s' 'talos-cloud-admin@talos-cloud.local' ;;
    *) printf '' ;;
  esac
}
while IFS= read -r kustomization; do
  [ -n "$kustomization" ] || continue
  dir="$(dirname "$kustomization")"
  while IFS= read -r resource; do
    [ -n "$resource" ] || continue
    case "$resource" in
      ../../../../../src/apps/*) ;;
      *) continue ;;
    esac
    base="${resource#../../../../../}"
    [ -f "$base" ] || continue
    manifest_name="$(basename "$base")"
    case "$manifest_name" in helmchart*) continue ;; esac
    for placeholder in $(grep -oE '\$\{[A-Z_]+\}' "$base" | sort -u); do
      name="${placeholder#\$\{}"
      name="${name%\}}"
      if printf '%s' "$name" | grep -Eqx "$runtime_placeholders"; then
        continue
      fi
      value="$(placeholder_value "$name")"
      [ -n "$value" ] || fail "$base uses an unknown placeholder: $placeholder"
      grep -Fq "$value" "$kustomization" ||
        fail "$kustomization does not resolve $placeholder from $resource ($value missing)"
    done
  done < <(grep -oE '^  - \.\./\.\./\.\./\.\./\.\./src/apps/[^ ]+$' "$kustomization" | sed 's/^  - //')
done <<<"$(find "$LOCAL_MANIFESTS" -name kustomization.yaml | sort)"

echo "      - checking every SOPS file the local overlays reference is encrypted"
while IFS= read -r sops; do
  [ -n "$sops" ] || continue
  grep -Fq 'ENC[AES256_GCM,' "$sops" || fail "$sops is not SOPS-encrypted"
done <<<"$(find "$LOCAL_MANIFESTS" -name '*.sops.yaml' | sort)"

echo "      - checking every KSOPS generator lists existing encrypted files"
while IFS= read -r gen; do
  [ -n "$gen" ] || continue
  dir="$(dirname "$gen")"
  while IFS= read -r file; do
    file="${file//[[:space:]]/}"
    [ -n "$file" ] || continue
    [ -f "$dir/$file" ] || fail "$gen lists a missing secret file: $dir/$file"
  done < <(grep -E '^  - .*\.sops\.yaml$' "$gen" | sed 's/^  - //')
done <<<"$(find "$LOCAL_MANIFESTS" -name secret-generator.yaml | sort)"

echo "      - checking the local tree carries the argocd app module and its theme"
for f in \
  src/apps/argocd/k8s/helmchart.yaml \
  src/apps/argocd/k8s/ingress.yaml \
  src/apps/argocd/k8s/security-headers.yaml \
  src/apps/argocd/k8s/theme-proxy.yaml \
  src/apps/argocd/theme/talos-cloud.css \
  src/apps/argocd/theme/talos-cloud-theme.js \
  src/apps/argocd/scripts/render-theme.sh \
  gitops/local/manifests/argocd/argocd/kustomization.yaml \
  gitops/local/manifests/argocd/argocd/theme/tokens.css; do
  [ -f "$f" ] || fail "missing $f"
done
grep -Fq 'viaductoss/ksops' gitops/local/manifests/argocd/argocd/helmchart-values.yaml ||
  fail "the local argocd overlay must mount KSOPS into the repo-server"
grep -Fq 'argocd.talos-cloud.local' gitops/local/manifests/argocd/argocd/helmchart-values.yaml ||
  fail "the local argocd overlay must set the local domain"

echo "    - the local GitOps overlay pipeline is valid"
