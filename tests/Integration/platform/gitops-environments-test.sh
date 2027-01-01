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

sops_rule_recipient() { # <env>
  awk -v pat="^gitops/$1/" '
    /^[[:space:]]*#/ { next }
    /path_regex:/ { active = index($0, pat) > 0; next }
    active && /age:/ {
      sub(/.*age:[[:space:]]*/, "")
      gsub(/["'\''[:space:]]/, "")
      print
      exit
    }
  ' .sops.yaml
}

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

echo "      - checking the forgejo config hash survives a render"
hash_env=staging
hash_file="gitops/$hash_env/manifests/talos-cloud/forgejo/config-hash.yaml"
hash_secrets="gitops/$hash_env/SECRETS.md"
hash_template="gitops/demo/manifests/talos-cloud/forgejo/config-hash.yaml"
auth_patch="gitops/remote-template/manifests/talos-cloud/inbuxa-admin/inbuxa-admin-env-patch.yaml"
hash_backup="$(mktemp -d)"
cp "$hash_file" "$hash_backup/config-hash.yaml"
cp "$hash_secrets" "$hash_backup/SECRETS.md"
cp "$hash_template" "$hash_backup/demo-config-hash.yaml"
cp "$auth_patch" "$hash_backup/inbuxa-admin-env-patch.yaml"
cp "$cutover_patch" "$hash_backup/staging-auth-patch.yaml"
restore_hash() {
  cp "$hash_backup/config-hash.yaml" "$hash_file"
  cp "$hash_backup/SECRETS.md" "$hash_secrets"
  cp "$hash_backup/demo-config-hash.yaml" "$hash_template"
  cp "$hash_backup/inbuxa-admin-env-patch.yaml" "$auth_patch"
  rm -rf "$hash_backup"
}
trap restore_hash EXIT
sed -i 's/talos-cloud-config-hash: "[0-9a-f]\{16\}"/talos-cloud-config-hash: "0123456789abcdef"/' "$hash_file"
src/scripts/gitops-env-render.sh --check "$hash_env" >/dev/null ||
  fail "the renderer must accept an environment whose forgejo config hash differs from the template"
src/scripts/gitops-env-render.sh "$hash_env" >/dev/null ||
  fail "re-rendering an environment with its own forgejo config hash must succeed"
grep -Fq 'talos-cloud-config-hash: "0123456789abcdef"' "$hash_file" ||
  fail "re-rendering must preserve the environment's forgejo config hash"
sed -i 's/talos-cloud-config-hash: "[^"]*"/talos-cloud-config-hash: "not-a-hash"/' "$hash_file"
if src/scripts/gitops-env-render.sh --check "$hash_env" >/dev/null 2>&1; then
  fail "the renderer must refuse a malformed forgejo config hash"
fi
cp "$hash_backup/config-hash.yaml" "$hash_file"
sed -i 's/talos-cloud-config-hash: "\([0-9a-f]\{16\}\)"/talos-cloud-config-hash: \1/' "$hash_template"
if hash_out="$(src/scripts/gitops-env-render.sh "$hash_env" 2>&1)"; then
  fail "the renderer must fail when the template line cannot carry the environment's hash"
fi
grep -Fq 'does not carry a replaceable talos-cloud-config-hash' <<<"$hash_out" ||
  fail "the renderer must name the unmatched config-hash line (got: $hash_out)"
cmp -s "$hash_backup/config-hash.yaml" "$hash_file" ||
  fail "a refused render must leave the environment's config hash untouched"
cp "$hash_backup/demo-config-hash.yaml" "$hash_template"
sed -i 's/- name: INBUXA_ADMIN_AUTH_MODE$/- name: INBUXA_ADMIN_AUTH_MODE_OLD/' "$auth_patch"
if auth_out="$(src/scripts/gitops-env-render.sh "$hash_env" 2>&1)"; then
  fail "the renderer must fail when the template line cannot carry the auth mode"
fi
grep -Fq 'does not carry a replaceable INBUXA_ADMIN_AUTH_MODE' <<<"$auth_out" ||
  fail "the renderer must name the unmatched auth-mode line (got: $auth_out)"
cmp -s "$hash_backup/staging-auth-patch.yaml" "$cutover_patch" ||
  fail "a refused render must leave the environment's auth mode untouched"
restore_hash
trap - EXIT

echo "      - checking a missing environment SOPS rule stops the render"
probe="$(mktemp -d)"
trap 'rm -rf "$probe"' EXIT
mkdir -p "$probe/src/scripts" "$probe/gitops"
cp src/scripts/gitops-env-render.sh src/scripts/env-domain.sh "$probe/src/scripts/"
ln -s "$PWD/gitops/demo" "$probe/gitops/demo"
ln -s "$PWD/gitops/remote-template" "$probe/gitops/remote-template"
ln -s "$PWD/gitops/staging" "$probe/gitops/staging"
awk '
  /^  - path_regex: \^gitops\/staging\// { skip = 1; next }
  skip && /^  - path_regex:/ { skip = 0 }
  !skip { print }
' .sops.yaml > "$probe/.sops.yaml"
if probe_out="$(bash "$probe/src/scripts/gitops-env-render.sh" --check staging 2>&1)"; then
  fail "the renderer must refuse an environment with no SOPS creation rule"
fi
grep -Fq 'ERROR: .sops.yaml has no creation rule for ^gitops/staging/' <<<"$probe_out" ||
  fail "the renderer must name the missing environment SOPS creation rule"
rm -rf "$probe"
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
  env_recipient="$(sops_rule_recipient "$env")"
  grep -Eq '^age1[0-9a-z]{20,}$' <<<"$env_recipient" ||
    fail ".sops.yaml must carry an uncommented creation rule for ^gitops/$env/ with an age recipient"
  env_rule_line="$(grep -nF "  - path_regex: ^gitops/$env/" .sops.yaml | head -1 | cut -d: -f1)"
  demo_rule_line="$(grep -nF '  - path_regex: \.sops\.ya?ml$' .sops.yaml | head -1 | cut -d: -f1)"
  [ -n "$env_rule_line" ] && [ -n "$demo_rule_line" ] &&
    [ "$env_rule_line" -lt "$demo_rule_line" ] ||
    fail ".sops.yaml's ^gitops/$env/ rule must precede the generic demo rule"
  grep -Fq "\`^gitops/$env/\` creation rule in \`.sops.yaml\` encrypts them to" "gitops/$env/SECRETS.md" ||
    fail "gitops/$env/SECRETS.md must name the per-environment SOPS creation rule"
  grep -Fq "$env_recipient" "gitops/$env/SECRETS.md" ||
    fail "gitops/$env/SECRETS.md must print the environment's age recipient"
  while IFS= read -r sops_file; do
    [ -n "$sops_file" ] || continue
    grep -Fq "recipient: $env_recipient" "$sops_file" ||
      fail "$sops_file must be encrypted to the $env recipient in .sops.yaml"
  done <<<"$(find "gitops/$env" -name '*.sops.yaml')"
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
  grep -Fq "TALOS_CLOUD_$(printf '%s' "$env" | tr '[:lower:]' '[:upper:]')_SOPS_AGE_KEY_FILE" "gitops/$env/README.md" ||
    fail "gitops/$env/README.md must name the environment's SOPS age key variable"
  if grep -Eq 'TALOS_CLOUD_DEMO_|(^|[^a-z-])(up|down|purge|rebuild|reset)-demo([^a-z-]|$)' "gitops/$env/README.md"; then
    fail "gitops/$env/README.md must name the environment's own lifecycle commands and key"
  fi
  if grep -Eq '^# Demo GitOps|demo cluster|demo kubeconfig|rendered from this tree|this demo template renders|In the demo|The demo box|username as password|<!-- /?demo-only -->' "gitops/$env/README.md"; then
    fail "gitops/$env/README.md must not carry demo-only guidance or markers"
  fi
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
# The generic rule is the demo template's recipient, and every environment's
# secrets are encrypted to its own key: demo's files to the generic rule,
# distinct from local, staging and prod recipients.
demo_recipient="$(awk '
  /^[[:space:]]*#/ { next }
  /path_regex:/ { active = index($0, "\\.sops\\.ya?ml$") > 0; next }
  active && /age:/ {
    sub(/.*age:[[:space:]]*/, "")
    gsub(/["'\''[:space:]]/, "")
    print
    exit
  }
' .sops.yaml)"
grep -Eq '^age1[0-9a-z]{20,}$' <<<"$demo_recipient" ||
  fail ".sops.yaml must carry a generic (demo) creation rule with an age recipient"
for other in local staging prod; do
  [ "$demo_recipient" != "$(sops_rule_recipient "$other")" ] ||
    fail ".sops.yaml's demo rule must not share the $other recipient"
done
while IFS= read -r sops_file; do
  [ -n "$sops_file" ] || continue
  recipients="$(sed -n -E 's/^[[:space:]]*(-[[:space:]]+)?recipient:[[:space:]]*//p' "$sops_file" |
    tr -d "\"'" | sed 's/[[:space:]]*$//' | sort -u)"
  [ -n "$recipients" ] || fail "$sops_file must carry the demo recipient in .sops.yaml"
  while IFS= read -r recipient; do
    [ -n "$recipient" ] || continue
    [ "$recipient" = "$demo_recipient" ] ||
      fail "$sops_file is encrypted to $recipient, not the demo recipient"
  done <<<"$recipients"
done <<<"$(find gitops/demo -name '*.sops.yaml')"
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
if grep -Eq 'age1<(staging|prod) recipient>' .sops.yaml; then
  fail ".sops.yaml must not carry a placeholder recipient"
fi

grep -Fq 'make up-demo' gitops/demo/README.md &&
  grep -Fq 'TALOS_CLOUD_DEMO_SOPS_AGE_KEY_FILE' gitops/demo/README.md ||
  fail "gitops/demo/README.md must keep the demo lifecycle target and SOPS key variable"

# The demo template keeps its encrypted secrets and its own domain.
[ -f gitops/demo/manifests/talos-cloud/postgresql/postgresql-credentials.sops.yaml ] ||
  fail "the demo template must keep its SOPS-encrypted secrets"
if src/scripts/gitops-env-render.sh demo >/dev/null 2>&1; then
  fail "the renderer must refuse the demo (it is the template)"
fi

echo "      - checking each environment's forgejo config hash matches its app.ini"
# staging carries the template's hash as a placeholder until its operator
# creates forgejo-config.sops.yaml, which demo-forgejo-config.sh hashes.
for env in demo staging prod; do
  cfg="gitops/$env/manifests/talos-cloud/forgejo/forgejo-config.sops.yaml"
  hash_file="gitops/$env/manifests/talos-cloud/forgejo/config-hash.yaml"
  key_var="TALOS_CLOUD_$(printf '%s' "$env" | tr '[:lower:]' '[:upper:]')_SOPS_AGE_KEY_FILE"
  key="${!key_var:-}"
  [ -f "$cfg" ] || continue
  [ -n "$key" ] && [ -r "$key" ] && command -v sops >/dev/null 2>&1 || continue
  expected="$(SOPS_AGE_KEY_FILE="$key" sops -d --output-type json "$cfg" |
    jq -j '.data["app.ini"]' | sha256sum | cut -c1-16)" ||
    fail "could not decrypt gitops/$env's forgejo config with $key_var"
  grep -Fq "talos-cloud-config-hash: \"$expected\"" "$hash_file" ||
    fail "gitops/$env's forgejo config hash does not match its app.ini; re-run TALOS_CLOUD_ENV=$env src/scripts/demo-forgejo-config.sh gitops/$env/manifests/talos-cloud/forgejo"
done

echo "    gitops environments are valid"
