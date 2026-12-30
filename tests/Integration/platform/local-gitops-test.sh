#!/usr/bin/env bash
# The local environment is GitOps-managed after a bootstrap: Argo CD syncs
# gitops/local for every app, its secrets are SOPS-encrypted to the local age
# key, and the old per-app apply hooks are retired.

set -euo pipefail

fail() {
  echo "LOCAL GITOPS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the local GitOps tree and bootstrap"

BOOTSTRAP="src/scripts/local-bootstrap.sh"

echo "      - checking the bootstrap script and Makefile wiring"
[ -f "$BOOTSTRAP" ] || fail "missing $BOOTSTRAP"
[ -x "$BOOTSTRAP" ] || fail "$BOOTSTRAP must be executable"
[ -x src/scripts/local-secrets.sh ] || fail "src/scripts/local-secrets.sh must be executable"
grep -Fq 'src/scripts/local-bootstrap.sh' Makefile ||
  fail "the Makefile bootstrap must run the local bootstrap script"
grep -Fq -- '--volume "$(TALOS_CLOUD_PROJECT_ROOT)/storage:/var/lib/talos-cloud/storage@server:0"' Makefile ||
  fail "k3d must mount storage at the fixed /var/lib/talos-cloud/storage path"
grep -Fq 'gitops/local/apps' "$BOOTSTRAP" || fail "the root Application must point at gitops/local/apps"
grep -Fq 'gitops/local/manifests/*/*' "$BOOTSTRAP" || fail "the ApplicationSet must discover gitops/local/manifests/*/*"
grep -Fq 'talos-cloud-local-root' "$BOOTSTRAP" || fail "the local root Application must be named talos-cloud-local-root"
grep -Fq 'mkcert-ca' "$BOOTSTRAP" ||
  fail "the bootstrap must create the mkcert-ca ConfigMap in the argocd namespace too"
grep -Fq 'sops -d' "$BOOTSTRAP" ||
  fail "the bootstrap must prove the age key decrypts gitops/local before writing it"
grep -Fq 'local-manifests' "$BOOTSTRAP" || fail "the local ApplicationSet must be named local-manifests"
grep -Fq 'TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE' .env.dist ||
  fail ".env.dist must document TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE"
grep -Fq 'ARGOCD_OIDC_CLIENT_SECRET' .env.dist ||
  fail ".env.dist must declare ARGOCD_OIDC_CLIENT_SECRET"

echo "      - checking the SOPS rule encrypts gitops/local to the local key"
local_rule="$(awk '/creation_rules:/{f=1;next} f && /^  - path_regex:/{print NR": "$0; n++} n==2{exit}' .sops.yaml | head -1)"
grep -Eq '^[0-9]+: +- path_regex: \^gitops/local/' <<<"$local_rule" ||
  fail "the first creation rule in .sops.yaml must match ^gitops/local/ before the generic rule"
grep -A3 'path_regex: \^gitops/local/' .sops.yaml | grep -Eq 'age: age1[0-9a-z]{20,}' ||
  fail "the gitops/local rule must carry an age recipient"

echo "      - checking the local overlay tree and its secrets"
[ -d gitops/local/manifests ] || fail "missing gitops/local/manifests"
[ -f gitops/local/apps/traefik.yaml ] || fail "missing the local Traefik chart Application"
[ -f gitops/local/manifests/argocd/argocd/kustomization.yaml ] ||
  fail "missing the local argocd overlay"
[ -f gitops/local/manifests/talos-cloud/keycloak/bootstrap-job.yaml ] ||
  fail "missing the keycloak bootstrap Job (realm attributes, signup policy, theme hash)"
grep -Fq 'bootstrap-job.yaml' gitops/local/manifests/talos-cloud/keycloak/kustomization.yaml ||
  fail "the keycloak overlay must run its bootstrap Job"
grep -Fq 'src/apps/keycloak/scripts/bootstrap.sh' gitops/local/manifests/talos-cloud/keycloak/bootstrap-job.yaml ||
  fail "the keycloak bootstrap Job must run the app module's bootstrap script"
if sed -n '/^  template:/,$p' gitops/local/manifests/talos-cloud/keycloak/bootstrap-job.yaml |
  grep -Eq '^[[:space:]]+app\.kubernetes\.io/name: keycloak[[:space:]]*$'; then
  fail "the keycloak bootstrap Job pod must not carry the app label the server NetworkPolicy selects"
fi
grep -Fq 'realm-attributes.sh' src/apps/seeder/Dockerfile ||
  fail "the seeder image must carry the keycloak bootstrap helper the Job runs"
[ -f gitops/local/manifests/kube-system/coredns/coredns-hosts-cronjob.yaml ] ||
  fail "missing the in-cluster CoreDNS hosts refresh"
[ -f gitops/local/README.md ] || fail "missing gitops/local/README.md"

for secret in \
  talos-cloud/postgresql/postgresql-credentials \
  talos-cloud/keycloak/keycloak-realm \
  talos-cloud/forgejo/forgejo-config \
  talos-cloud/nextcloud/nextcloud-credentials \
  talos-cloud/sites/sites-core-db \
  talos-cloud/oauth2-proxy/oauth2-proxy-secrets \
  talos-cloud/seeder/seeder-env \
  talos-cloud/garage/garage-credentials \
  talos-cloud/valkey/valkey-acl \
  talos-cloud/talk/talk-credentials \
  kube-system/traefik/traefik-dashboard-basic-auth \
  argocd/argocd/argocd-oidc; do
  file="gitops/local/manifests/${secret}.sops.yaml"
  [ -f "$file" ] || fail "missing local SOPS file: $file"
  grep -Fq 'ENC[AES256_GCM,' "$file" || fail "$file must be SOPS-encrypted"
done
if grep -rn 'ENC\[AES256_GCM' gitops/local/manifests >/dev/null; then
  # A demo-encrypted file in the local tree would fail KSOPS in the local
  # repo-server: each environment is encrypted to its own recipient.
  if grep -rl 'recipient: age163dj6e4ef0egr58l2n62lem6v5525jnnexkg292rqrgt5spxzgaqfp97yh' gitops/local >/dev/null 2>&1; then
    fail "gitops/local carries a secret encrypted to the demo key; re-run src/scripts/local-secrets.sh"
  fi
fi

echo "      - checking the committed local realm declares the argocd client when the key is present"
if [ -n "${TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE:-}" ] && [ -r "${TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE:-}" ] && command -v sops >/dev/null 2>&1; then
  for sops_file in \
    gitops/local/manifests/talos-cloud/keycloak/keycloak-realm.sops.yaml \
    gitops/local/manifests/talos-cloud/nextcloud/nextcloud-credentials.sops.yaml \
    gitops/local/manifests/talos-cloud/seeder/seeder-env.sops.yaml; do
    SOPS_AGE_KEY_FILE="$TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE" sops -d "$sops_file" >/dev/null ||
      fail "$sops_file cannot be decrypted with TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE; re-encrypt it"
  done
  SOPS_AGE_KEY_FILE="$TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE" sops -d \
    gitops/local/manifests/talos-cloud/keycloak/keycloak-realm.sops.yaml |
    grep -Fq '"clientId": "argocd"' ||
    fail "gitops/local keycloak-realm.sops.yaml predates the argocd client; re-render it"
fi

echo "      - checking the local overlays carry the environment values"
grep -Fq 'talos-cloud.local' gitops/local/manifests/talos-cloud/sites/kustomization.yaml ||
  fail "the sites overlay must resolve the local domain"
grep -Fq '/var/lib/talos-cloud/storage' gitops/local/manifests/talos-cloud/postgresql/kustomization.yaml ||
  fail "the postgresql overlay must resolve the fixed storage path"
grep -Fq 'local' gitops/local/manifests/talos-cloud/sites/kustomization.yaml ||
  fail "the sites overlay must resolve TALOS_CLOUD_ENV=local"
if find gitops/local/manifests -name '*env-patch*' | grep -q .; then
  fail "the local overlays resolve placeholders with the generated patches, not a second patch layer"
fi

echo "      - checking no per-app apply loop remains in the Makefile"
if grep -Fq 'for app_k8s_dir' Makefile; then
  fail "the Makefile must not carry the old per-app apply loop"
fi
if grep -Fq 'apply APP=' Makefile; then
  fail "the Makefile must not apply a single app imperatively"
fi
grep -Fq 'apply: bootstrap' Makefile || fail "make apply must be the bootstrap target"

echo "      - checking the local render scripts cover every environment"
for script in src/scripts/demo-keycloak-realm.sh src/scripts/demo-forgejo-config.sh; do
  grep -Fq 'local' "$script" || fail "$script must render the local overlay too"
done
grep -Fq 'src/scripts/local-secrets.sh' gitops/local/README.md ||
  fail "gitops/local/README.md must say how the secrets are rendered"

echo "    - the local GitOps tree is valid"
