#!/usr/bin/env bash
# Every remote environment has its own GitOps tree, rendered from the demo
# template with the environment's domain; secrets are not rendered and each
# environment lists the ones its operator must create.

set -euo pipefail

fail() {
  echo "GITOPS ENVIRONMENTS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the rendered GitOps trees"

[ -x src/scripts/gitops-env-render.sh ] || fail "src/scripts/gitops-env-render.sh must exist"

for env in staging prod; do
  [ -d "gitops/$env" ] || fail "gitops/$env must exist"
  src/scripts/gitops-env-render.sh --check "$env" >/dev/null ||
    fail "gitops/$env is out of date with the gitops/demo template"
done

echo "      - checking the per-environment cutover flag survives a render"
cutover_env=staging
cutover_patch="gitops/$cutover_env/manifests/talos-cloud/inbuxa-admin/inbuxa-admin-env-patch.yaml"
cutover_secrets="gitops/$cutover_env/SECRETS.md"
cutover_backup="$(mktemp -d)"
cp "$cutover_patch" "$cutover_backup/patch.yaml"
cp "$cutover_secrets" "$cutover_backup/SECRETS.md"
restore_cutover() {
  cp "$cutover_backup/patch.yaml" "$cutover_patch"
  cp "$cutover_backup/SECRETS.md" "$cutover_secrets"
  rm -rf "$cutover_backup"
}
trap restore_cutover EXIT
sed -i 's/^\([[:space:]]*value:\) inbuxa$/\1 keycloak/' "$cutover_patch"
src/scripts/gitops-env-render.sh --check "$cutover_env" >/dev/null ||
  fail "the renderer must accept a cut-over environment's keycloak auth mode"
src/scripts/gitops-env-render.sh "$cutover_env" >/dev/null ||
  fail "re-rendering a cut-over environment must succeed"
grep -Fq 'value: keycloak' "$cutover_patch" ||
  fail "re-rendering must preserve the environment's keycloak auth mode"
sed -i 's/^\([[:space:]]*value:\) keycloak$/\1 broken/' "$cutover_patch"
if src/scripts/gitops-env-render.sh --check "$cutover_env" >/dev/null 2>&1; then
  fail "the renderer must refuse an invalid INBUXA_ADMIN_AUTH_MODE"
fi
restore_cutover
trap - EXIT

grep -Fq 'value: argocd.stg.talos-cloud.eu' gitops/staging/manifests/argocd/argocd/kustomization.yaml ||
  fail "staging must publish Argo CD on argocd.stg.talos-cloud.eu"
grep -Fq 'value: argocd.talos-cloud.eu' gitops/prod/manifests/argocd/argocd/kustomization.yaml ||
  fail "prod must publish Argo CD on argocd.talos-cloud.eu"
grep -Fq 'auth.stg.talos-cloud.eu' gitops/staging/manifests/talos-cloud/keycloak/issuer-env.yaml ||
  fail "staging's issuer must use stg.talos-cloud.eu"
grep -Fq 'auth.talos-cloud.eu' gitops/prod/manifests/talos-cloud/keycloak/issuer-env.yaml ||
  fail "prod's issuer must use the apex domain"

for env in staging prod; do
  if grep -rn "demo.talos-cloud.eu" "gitops/$env" --include='*.yaml' --include='*.ftl' >/dev/null; then
    fail "gitops/$env still carries a demo hostname"
  fi
  # The environment name must move too, not only the domain.
  if grep -rn -A1 "name: TALOS_CLOUD_ENV" "gitops/$env" --include='*.yaml' | grep -q "value: demo"; then
    fail "gitops/$env still declares TALOS_CLOUD_ENV: demo"
  fi
  if grep -rln "demo-manifests\|talos-cloud-demo-root\|TALOS_CLOUD_DEMO_REVISION\|images-demo" "gitops/$env" >/dev/null; then
    fail "gitops/$env still names demo objects or the retired revision variable"
  fi
  # Operator-created secrets are committed encrypted to the environment's own
  # age key (SECRETS.md says so; Argo CD renders from the remote repository),
  # so any that exist here must be SOPS-encrypted — never plaintext.
  while IFS= read -r found; do
    [ -n "$found" ] || continue
    grep -q '^sops:' "$found" && grep -Fq 'ENC[AES256_GCM,' "$found" ||
      fail "gitops/$env carries $found, which is not SOPS-encrypted"
  done <<<"$(find "gitops/$env" -name '*.sops.yaml')"
  [ -f "gitops/$env/SECRETS.md" ] || fail "gitops/$env/SECRETS.md must list the secrets to create"
  grep -Fq 'demo-sops.sh' "gitops/$env/SECRETS.md" ||
    fail "gitops/$env/SECRETS.md must say how to create the secrets"
  grep -Fq "creation_rules\` entry for \`^gitops/$env/" "gitops/$env/SECRETS.md" ||
    fail "gitops/$env/SECRETS.md must name the per-environment SOPS creation rule"
  grep -Fq "TALOS_CLOUD_ENV=$env src/scripts/demo-keycloak-realm.sh" "gitops/$env/SECRETS.md" ||
    fail "gitops/$env/SECRETS.md must pass the environment to the render scripts"
  grep -Fq '**Commit and push** the created' "gitops/$env/SECRETS.md" ||
    fail "gitops/$env/SECRETS.md must say the secrets must be committed and pushed"
  # The import-finished notice carries the environment's address, not the
  # literal envsubst placeholder the base manifest has.
  env_domain="$(bash src/scripts/env-domain.sh "$env")"
  grep -Fq "no-reply@$env_domain" "gitops/$env/manifests/talos-cloud/sites/importer-env.yaml" ||
    fail "gitops/$env must patch the sites-importer's MAIL_FROM to its domain"
  # The remote-only template renders the overlays staging and prod run and the
  # demo does not (inbuxa).
  [ -f "gitops/$env/manifests/talos-cloud/inbuxa/kustomization.yaml" ] ||
    fail "gitops/$env must carry the remote-only inbuxa overlay"
  [ -f "gitops/$env/NOTES.md" ] ||
    fail "gitops/$env/NOTES.md must describe the remote-only overlays"
  grep -Fq "inbuxa-credentials" "gitops/$env/SECRETS.md" &&
    grep -Fq "inbuxa-seed" "gitops/$env/SECRETS.md" ||
    fail "gitops/$env/SECRETS.md must list the inbuxa secrets"
  # ENVIRONMENTS gates the app overlays: Garage stays local/demo, the gateway
  # fronts every remote environment.
  [ ! -d "gitops/$env/manifests/talos-cloud/garage" ] ||
    fail "gitops/$env must not carry the local/demo Garage overlay"
  [ -d "gitops/$env/manifests/talos-cloud/s3-gateway" ] ||
    fail "gitops/$env must deploy the S3 gateway"
  grep -Fq 's3-gateway-hetzner' "gitops/$env/SECRETS.md" ||
    fail "gitops/$env/SECRETS.md must list the Hetzner S3 gateway secret"
  if grep -Fq 'garage-credentials' "gitops/$env/SECRETS.md"; then
    fail "gitops/$env/SECRETS.md must not list Garage secrets"
  fi
  grep -Fq "value: $env" "gitops/$env/manifests/talos-cloud/s3-gateway/env-patch.yaml" ||
    fail "gitops/$env must switch the gateway backend with TALOS_CLOUD_ENV"
  [ -f "gitops/$env/manifests/talos-cloud/s3-gateway-hetzner/network-policy.yaml" ] ||
    fail "gitops/$env must allow the gateway egress to Hetzner Object Storage"
done
[ ! -e gitops/demo/manifests/talos-cloud/s3-gateway-hetzner ] ||
  fail "the demo must not get the Hetzner gateway egress allowance"
# The demo template renders the common overlays only: inbuxa is remote-only.
if [ -e gitops/demo/manifests/talos-cloud/inbuxa ]; then
  fail "gitops/demo must not deploy inbuxa, which runs only in staging and prod"
fi
[ -d gitops/remote-template/manifests/talos-cloud/inbuxa ] ||
  fail "the remote-only template must hold the inbuxa overlay"
[ -d gitops/demo/manifests/talos-cloud/garage ] ||
  fail "the demo keeps its Garage backend overlay"
grep -qw 'demo' src/apps/garage/ENVIRONMENTS ||
  fail "Garage's ENVIRONMENTS must allow demo"
if grep -qw 'staging' src/apps/garage/ENVIRONMENTS || grep -qw 'prod' src/apps/garage/ENVIRONMENTS; then
  fail "Garage's ENVIRONMENTS must not allow staging or prod"
fi

echo "      - checking the forgejo sign-in redirect matches its own host"
for env in demo staging prod; do
  domain="$(bash src/scripts/env-domain.sh "$env")"
  file="gitops/$env/manifests/talos-cloud/forgejo/login-redirect.yaml"
  escaped="$(printf '%s' "$domain" | sed 's/\./\\./g')"
  grep -Fq "regex: '^https://git\.$escaped/user/login/?(\?.*)?\$'" "$file" ||
    fail "$file must match git.$domain on its sign-in route"
  grep -Fq "replacement: \"https://git.$domain/user/oauth2/TalosCloud\$1\"" "$file" ||
    fail "$file must redirect to the OIDC source on git.$domain"
done
grep -Fq 'creation_rules' .sops.yaml && grep -Fq '^gitops/staging/' .sops.yaml ||
  fail "the staging SOPS rule placeholder must be documented in .sops.yaml"

# The demo template keeps its encrypted secrets and its own domain.
[ -f gitops/demo/manifests/talos-cloud/postgresql/postgresql-credentials.sops.yaml ] ||
  fail "the demo template must keep its SOPS-encrypted secrets"
if src/scripts/gitops-env-render.sh demo >/dev/null 2>&1; then
  fail "the renderer must refuse the demo (it is the template)"
fi

echo "    gitops environments are valid"
