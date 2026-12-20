#!/usr/bin/env bash
# Brings up the ephemeral Hetzner demo: provisions the server with OpenTofu,
# bootstraps Argo CD, then waits for the GitOps root application to sync.
set -euo pipefail

# shellcheck source=src/scripts/demo-common.sh
. "$(dirname "${BASH_SOURCE[0]}")/demo-common.sh"

demo_require_demo_env

demo_require_token HCLOUD_TOKEN "${HCLOUD_TOKEN:-}" || exit 1
demo_require_token KOSMOS_DEMO_DNS_TOKEN "${KOSMOS_DEMO_DNS_TOKEN:-}" || exit 1
demo_require_token ARGOCD_REPO_TOKEN "${ARGOCD_REPO_TOKEN:-}" || exit 1
: "${KOSMOS_DEMO_SSH_PUBLIC_KEY_FILE:?KOSMOS_DEMO_SSH_PUBLIC_KEY_FILE is required (see .env.dist)}"
: "${KOSMOS_DEMO_SSH_PRIVATE_KEY_FILE:?KOSMOS_DEMO_SSH_PRIVATE_KEY_FILE is required (see .env.dist)}"
operator_cidrs_hcl="$(demo_operator_cidrs_hcl)" || exit 1

for tool in tofu kubectl scp; do
  command -v "$tool" >/dev/null 2>&1 || {
    printf 'ERROR: %s is not installed\n' "$tool" >&2
    exit 1
  }
done

ssh_public_key_file="$(demo_expand_path "$KOSMOS_DEMO_SSH_PUBLIC_KEY_FILE")"
ssh_private_key_file="$(demo_expand_path "$KOSMOS_DEMO_SSH_PRIVATE_KEY_FILE")"
[ -r "$ssh_public_key_file" ] || {
  printf 'ERROR: cannot read the SSH public key at %s\n' "$ssh_public_key_file" >&2
  exit 1
}
[ -r "$ssh_private_key_file" ] || {
  printf 'ERROR: cannot read the SSH private key at %s\n' "$ssh_private_key_file" >&2
  exit 1
}

printf '\n==> Provisioning the demo server (OpenTofu infra)\n'
tofu -chdir="$demo_tofu_dir/infra" init -input=false
TF_VAR_domain="$demo_domain" \
  TF_VAR_operator_cidrs="[${operator_cidrs_hcl}]" \
  TF_VAR_ssh_public_key="$(cat "$ssh_public_key_file")" \
  TF_VAR_ssh_private_key_path="$ssh_private_key_file" \
  TF_VAR_kubeconfig_path="$demo_kubeconfig" \
  tofu -chdir="$demo_tofu_dir/infra" apply -input=false -auto-approve

printf '\n==> Bootstrapping Argo CD (OpenTofu argocd)\n'
mkdir -p "$(dirname "$demo_kubeconfig")"
tofu -chdir="$demo_tofu_dir/argocd" init -input=false
TF_VAR_kubeconfig_path="$demo_kubeconfig" \
  TF_VAR_hetzner_dns_token="$KOSMOS_DEMO_DNS_TOKEN" \
  TF_VAR_repo_token="$ARGOCD_REPO_TOKEN" \
  TF_VAR_revision="${KOSMOS_DEMO_REVISION:-main}" \
  tofu -chdir="$demo_tofu_dir/argocd" apply -input=false -auto-approve

printf '\n==> Waiting for the GitOps root application to sync\n'
for _ in $(seq 1 60); do
  sync_status="$(kubectl --kubeconfig "$demo_kubeconfig" -n argocd get application kosmos-demo-root -o jsonpath='{.status.sync.status}' 2>/dev/null || true)"
  health_status="$(kubectl --kubeconfig "$demo_kubeconfig" -n argocd get application kosmos-demo-root -o jsonpath='{.status.health.status}' 2>/dev/null || true)"
  if [ "$sync_status" = "Synced" ] && [ "$health_status" = "Healthy" ]; then
    printf 'Argo CD root application is Synced and Healthy on %s\n' "$demo_domain"
    exit 0
  fi
  sleep 5
done

printf 'ERROR: root application did not report Synced/Healthy in time; inspect with:\n  kubectl --kubeconfig %s -n argocd get applications\n' "$demo_kubeconfig" >&2
exit 1
