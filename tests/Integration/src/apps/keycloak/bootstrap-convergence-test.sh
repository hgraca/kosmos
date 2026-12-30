#!/usr/bin/env bash
# The realm import runs once for a realm that does not exist yet; every
# environment runs the bootstrap PostSync Job so an existing realm converges
# after a realm template change.

set -euo pipefail

fail() {
  echo "KEYCLOAK BOOTSTRAP CONVERGENCE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating Keycloak bootstrap convergence in every environment"

env_overlays=(gitops/*/manifests/talos-cloud/keycloak)
[ "${#env_overlays[@]}" -eq 4 ] ||
  fail "expected 4 keycloak env overlays, found ${#env_overlays[@]}"

for dir in "${env_overlays[@]}"; do
  env_dir="${dir%/manifests/talos-cloud/keycloak}"
  env="${env_dir#gitops/}"
  [ -f "$dir/bootstrap-job.yaml" ] || fail "missing $dir/bootstrap-job.yaml"
  grep -Fq 'bootstrap-job.yaml' "$dir/kustomization.yaml" ||
    fail "$env keycloak overlay must run the bootstrap Job"
  grep -Fq 'argocd.argoproj.io/hook: PostSync' "$dir/bootstrap-job.yaml" ||
    fail "$env bootstrap Job must run after the sync (PostSync)"
  grep -Fq 'src/apps/keycloak/scripts/bootstrap.sh' "$dir/bootstrap-job.yaml" ||
    fail "$env bootstrap Job must run the module's bootstrap script"

  template_block="$(awk '/^  template:/{f=1} f' "$dir/bootstrap-job.yaml")"
  [ -n "$template_block" ] || fail "$env bootstrap Job has no pod template"
  if grep -Eq '^[[:space:]]+app\.kubernetes\.io/name: keycloak[[:space:]]*$' <<<"$template_block"; then
    fail "$env bootstrap Job pod must not carry the label the default-deny selects"
  fi
  grep -Fq 'app.kubernetes.io/component: keycloak-bootstrap' <<<"$template_block" ||
    fail "$env bootstrap Job pod must carry the component label the egress fence selects"

  [ -f "$dir/bootstrap-rbac.yaml" ] || fail "missing $dir/bootstrap-rbac.yaml"
  grep -Fq 'bootstrap-rbac.yaml' "$dir/kustomization.yaml" ||
    fail "$env keycloak overlay must carry the bootstrap RBAC"
  sa="$(sed -n 's/^      serviceAccountName: //p' "$dir/bootstrap-job.yaml")"
  [ "$sa" = keycloak-bootstrap ] ||
    fail "$env bootstrap Job must use its own ServiceAccount"
  grep -Fq "name: ${sa}" "$dir/bootstrap-rbac.yaml" ||
    fail "$env bootstrap Job must use the ServiceAccount its RBAC declares"

  grep -Fq 'keycloak-theme' "$dir/bootstrap-rbac.yaml" ||
    fail "$env bootstrap RBAC must read the keycloak-theme ConfigMap"
  if grep -Fq 'keycloak-realm' "$dir/bootstrap-rbac.yaml"; then
    fail "$env bootstrap RBAC must not read the realm ConfigMap"
  fi
  patch_line="$(grep -n '\["patch"\]' "$dir/bootstrap-rbac.yaml" | cut -d: -f1 | head -1)"
  [ -n "$patch_line" ] || fail "$env bootstrap RBAC must grant the keycloak Deployment patch"
  patch_rule="$(sed -n "$((patch_line - 5)),${patch_line}p" "$dir/bootstrap-rbac.yaml")"
  grep -Fq 'deployments' <<<"$patch_rule" &&
    grep -Fq 'resourceNames' <<<"$patch_rule" &&
    grep -Fq 'keycloak' <<<"$patch_rule" ||
    fail "$env patch grant must be scoped to the keycloak Deployment"

  grep -Fq 'keycloak-realm' "$dir/provision-argocd-rbac.yaml" ||
    fail "$env provisioning RBAC must read the keycloak-realm ConfigMap"
  if grep -Fq 'keycloak-theme' "$dir/provision-argocd-rbac.yaml" ||
    grep -Fq '["patch"]' "$dir/provision-argocd-rbac.yaml"; then
    fail "$env provisioning RBAC must not carry the bootstrap theme or patch grant"
  fi
  grep -Fq 'keycloak-bootstrap-egress' "$dir/kustomization.yaml" ||
    fail "$env overlay must patch the bootstrap egress CIDRs"
done

echo "      - checking the bootstrap pods are fenced to DNS and the API"
POLICY="src/apps/keycloak/k8s/network-policy.yaml"
awk '/^kind: NetworkPolicy/{doc=""} {doc=doc $0 "\n"} /name: keycloak-bootstrap-egress/{print doc; exit}' "$POLICY" |
  grep -Fq 'keycloak-bootstrap' ||
  fail "the keycloak policies must fence the bootstrap and provisioning Jobs"
for component in keycloak-bootstrap provision-argocd; do
  grep -Fq "$component" "$POLICY" ||
    fail "the bootstrap egress fence must select $component"
done
grep -Fq 'cidr: ${TALOS_CLOUD_API_CIDR}' "$POLICY" ||
  fail "the bootstrap egress fence must allow only the API Service address"
if grep -Fq 'TALOS_CLOUD_SERVICE_CIDR' <(awk '/name: keycloak-bootstrap-egress/{f=1} f' "$POLICY"); then
  fail "the bootstrap egress fence must not allow the whole service CIDR"
fi
grep -Fq 'TALOS_CLOUD_NODE_CIDR' "$POLICY" &&
  grep -Fq 'TALOS_CLOUD_EDGE_CIDR' "$POLICY" ||
  fail "the bootstrap egress fence must name the node API path"
grep -Fq '10.43.0.1/32' gitops/local/manifests/talos-cloud/keycloak/kustomization.yaml &&
  grep -Fq '172.31.0.0/16' gitops/local/manifests/talos-cloud/keycloak/kustomization.yaml &&
  grep -Fq '198.18.0.0/15' gitops/local/manifests/talos-cloud/keycloak/kustomization.yaml ||
  fail "the local keycloak overlay must resolve the bootstrap egress CIDRs"
grep -Fq '10.43.0.1/32' gitops/demo/manifests/talos-cloud/keycloak/kustomization.yaml &&
  grep -Fq '10.200.0.12/32' gitops/demo/manifests/talos-cloud/keycloak/kustomization.yaml ||
  fail "the demo keycloak overlay must resolve the bootstrap API addresses"

echo "      - checking Argo CD ignores the runtime theme hash"
grep -Fq 'talos-cloud-theme-hash' src/scripts/local-bootstrap.sh &&
  grep -Fq 'RespectIgnoreDifferences=true' src/scripts/local-bootstrap.sh ||
  fail "the local ApplicationSet must ignore the runtime theme hash"
grep -Fq 'talos-cloud-theme-hash' src/platform/tofu/env/argocd/main.tf &&
  grep -Fq 'RespectIgnoreDifferences=true' src/platform/tofu/env/argocd/main.tf ||
  fail "the remote ApplicationSet must ignore the runtime theme hash"

echo "      - checking the remote overlays pass their environment to the Job"
grep -Fq 'value: demo' gitops/demo/manifests/talos-cloud/keycloak/bootstrap-job.yaml ||
  fail "the demo template must run the bootstrap Job with TALOS_CLOUD_ENV=demo"
grep -Fq 'value: demo.talos-cloud.eu' gitops/demo/manifests/talos-cloud/keycloak/bootstrap-job.yaml ||
  fail "the demo template must pass the demo domain to the bootstrap"
grep -Fq 'value: staging' gitops/staging/manifests/talos-cloud/keycloak/bootstrap-job.yaml ||
  fail "staging must render TALOS_CLOUD_ENV=staging"
grep -Fq 'value: stg.talos-cloud.eu' gitops/staging/manifests/talos-cloud/keycloak/bootstrap-job.yaml ||
  fail "staging must render its own domain"
grep -Fq 'value: prod' gitops/prod/manifests/talos-cloud/keycloak/bootstrap-job.yaml ||
  fail "prod must render TALOS_CLOUD_ENV=prod"
grep -Fq 'value: talos-cloud.eu' gitops/prod/manifests/talos-cloud/keycloak/bootstrap-job.yaml ||
  fail "prod must render the apex domain"
grep -Fq '10.200.0.12/32' gitops/staging/manifests/talos-cloud/keycloak/kustomization.yaml &&
  grep -Fq '10.200.0.12/32' gitops/prod/manifests/talos-cloud/keycloak/kustomization.yaml ||
  fail "staging and prod must render the bootstrap API node address"
[ -x src/apps/keycloak/scripts/bootstrap.sh ] ||
  fail "src/apps/keycloak/scripts/bootstrap.sh must be executable"

echo "      - checking the seeder image carries the bootstrap and its helpers"
for file in \
  src/apps/keycloak/scripts/bootstrap.sh \
  src/apps/keycloak/scripts/realm-attributes.sh \
  src/scripts/wait-for-workload.sh \
  src/scripts/app-applies.sh; do
  grep -Fq "$file" src/apps/seeder/Dockerfile ||
    fail "the seeder image must copy $file for the in-cluster bootstrap"
done
grep -Fq 'src/apps/smtp4dev' src/apps/seeder/Dockerfile &&
  grep -Fq 'src/apps/inbuxa' src/apps/seeder/Dockerfile ||
  fail "the seeder image must carry the ENVIRONMENTS markers realm-attributes reads"

echo "    - Keycloak bootstrap convergence is valid in every environment"
