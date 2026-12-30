#!/usr/bin/env bash
# Argo CD access: admin-only through Keycloak OIDC and RBAC, with the same
# client declared for every environment.

set -euo pipefail

fail() {
  echo "ARGOCD OIDC/RBAC TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating Argo CD's admin-only OIDC and RBAC"

REALM="src/apps/keycloak/config/realm.json"
RENDER="src/apps/keycloak/scripts/render-realm.sh"

echo "      - checking the argocd client is declared in the realm template"
jq -e '.clients[] | select(.clientId == "argocd")' "$REALM" >/dev/null ||
  fail "the realm template must declare the argocd client"
client="$(jq -c '.clients[] | select(.clientId == "argocd")' "$REALM")"
jq -e '.publicClient == false' <<<"$client" >/dev/null ||
  fail "the argocd client must be confidential"
jq -e '.secret == "__ARGOCD_OIDC_CLIENT_SECRET__"' <<<"$client" >/dev/null ||
  fail "the argocd client secret must be a render placeholder"
jq -e '.redirectUris | index("https://argocd.__DOMAIN__/auth/callback")' <<<"$client" >/dev/null ||
  fail "the argocd client must allow https://argocd.<domain>/auth/callback"
jq -e '.defaultClientScopes | index("groups")' <<<"$client" >/dev/null ||
  fail "the argocd client must carry the groups scope for RBAC"
grep -Fq 'ARGOCD_OIDC_CLIENT_SECRET' "$RENDER" ||
  fail "render-realm.sh must require ARGOCD_OIDC_CLIENT_SECRET"
grep -Fq 'clientId == "argocd"' "$RENDER" ||
  fail "render-realm.sh must inject the argocd client secret"

echo "      - checking every overlay enables OIDC, denies by default and grants admins only"
for env in demo local; do
  values="gitops/$env/manifests/argocd/argocd/helmchart-values.yaml"
  [ -f "$values" ] || fail "missing $env argocd helmchart-values.yaml"
  domain="$(bash src/scripts/env-domain.sh "$env")"
  grep -Fq "issuer: https://auth.$domain/realms/talos-cloud" "$values" ||
    fail "$env: Argo CD must trust the environment's issuer"
  grep -Fq 'clientID: argocd' "$values" ||
    fail "$env: Argo CD must use the argocd client"
  grep -Fq 'clientSecret: $argocd-oidc:clientSecret' "$values" ||
    fail "$env: the client secret must stay in a Secret, never the ConfigMap"
  grep -Fq 'policy.default: ""' "$values" ||
    fail "$env: Argo CD RBAC must deny by default"
  grep -Fq 'g, talos-cloud-admins, role:admin' "$values" ||
    fail "$env: only talos-cloud-admins may map to role:admin"

  overlay="gitops/$env/manifests/argocd/argocd"
  grep -Eq 'kind: Secret' "$overlay/argocd-oidc.sops.yaml" &&
    grep -Fq 'ENC[AES256_GCM,' "$overlay/argocd-oidc.sops.yaml" ||
    fail "$env: the argocd OIDC client secret must be a SOPS-encrypted Secret"
  grep -Fq 'app.kubernetes.io/part-of: argocd' "$overlay/kustomization.yaml" ||
    fail "$env: the argocd OIDC Secret must carry the label Argo CD reads"
  keycloak_overlay="gitops/$env/manifests/talos-cloud/keycloak"
  grep -Fq 'provision-argocd-job.yaml' "$keycloak_overlay/kustomization.yaml" ||
    fail "$env: the keycloak overlay must provision the argocd client into an existing realm"
  grep -Fq 'argocd' "$keycloak_overlay/provision-argocd-job.yaml" ||
    fail "$env: the provisioning Job must provision the argocd client"
  grep -Fq 'PostSync' "$keycloak_overlay/provision-argocd-job.yaml" ||
    fail "$env: client provisioning must run after the sync (PostSync)"
done

echo "      - checking the theme proxy fronts the server and pins its image"
for f in src/apps/argocd/k8s/theme-proxy.yaml src/apps/argocd/k8s/ingress.yaml; do
  [ -f "$f" ] || fail "missing $f"
done
grep -Fq "sub_filter '</head>'" src/apps/argocd/k8s/theme-proxy.yaml ||
  fail "the theme proxy must inject the pre-paint script into index.html"
grep -Fq 'proxy_pass http://argo-cd-server.argocd.svc.cluster.local:80' src/apps/argocd/k8s/theme-proxy.yaml ||
  fail "the theme proxy must forward to the Argo CD server service"
grep -Eq 'image: nginxinc/nginx-unprivileged:[^ ]+@sha256:[0-9a-f]{64}' src/apps/argocd/k8s/theme-proxy.yaml ||
  fail "the theme proxy image must be pinned by digest"
grep -Fq 'name: argocd-theme-proxy' src/apps/argocd/k8s/ingress.yaml ||
  fail "the Ingress must route to the theme proxy"
grep -Fq 'host: argocd.${PLATFORM_DOMAIN}' src/apps/argocd/k8s/ingress.yaml ||
  fail "the Ingress must serve argocd.<domain>"
grep -Fq 'router.middlewares: argocd-security-headers@kubernetescrd' src/apps/argocd/k8s/ingress.yaml ||
  fail "the Ingress middleware reference must name the argocd namespace"
for env in demo local; do
  grep -Fq 'src/apps/argocd/k8s/theme-proxy.yaml' "gitops/$env/manifests/argocd/argocd/kustomization.yaml" ||
    fail "$env: the argocd overlay must deploy the theme proxy"
done

echo "    - Argo CD's admin-only OIDC and RBAC are valid"
