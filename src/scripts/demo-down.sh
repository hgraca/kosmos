#!/usr/bin/env bash
# Tears down the ephemeral demo: the Argo CD bootstrap first, then the server
# and its DNS records.
set -euo pipefail

# shellcheck source=src/scripts/demo-common.sh
. "$(dirname "${BASH_SOURCE[0]}")/demo-common.sh"

demo_require_demo_env

demo_require_token HCLOUD_TOKEN "${HCLOUD_TOKEN:-}" || exit 1

command -v tofu >/dev/null 2>&1 || {
  printf 'ERROR: tofu is not installed\n' >&2
  exit 1
}

infra_destroyed=0

# Remove the cluster-side bootstrap while the server still answers, then the
# cloud infrastructure. A failed argocd destroy must not stop the infra destroy.
if [ -f "$demo_tofu_dir/argocd/terraform.tfstate" ]; then
  printf '\n==> Removing the Argo CD bootstrap (OpenTofu argocd)\n'
  if TF_VAR_kubeconfig_path="$demo_kubeconfig" \
    TF_VAR_hetzner_dns_token="${TALOS_CLOUD_DEMO_DNS_TOKEN:-}" \
    TF_VAR_repo_token="${ARGOCD_REPO_TOKEN:-}" \
    TF_VAR_revision="${TALOS_CLOUD_DEMO_REVISION:-main}" \
    tofu -chdir="$demo_tofu_dir/argocd" destroy -input=false -auto-approve; then
    :
  else
    printf 'WARN: argocd destroy failed; continuing with the server teardown\n' >&2
  fi
else
  printf 'WARN: no OpenTofu state for argocd at %s; skipped\n' \
    "$demo_tofu_dir/argocd/terraform.tfstate" >&2
fi

if [ -f "$demo_tofu_dir/infra/terraform.tfstate" ]; then
  # The rrsets are whole sets: a plan refreshes them and the resource guard
  # refuses if @ or * hold any A record other than this demo's address.
  printf '\n==> Verifying the DNS records belong to this demo before teardown\n'
  if ! TF_VAR_domain="$demo_domain" \
    TF_VAR_operator_cidrs='["127.0.0.1/32"]' \
    TF_VAR_ssh_public_key="" \
    TF_VAR_ssh_private_key_path="" \
    TF_VAR_kubeconfig_path="$demo_kubeconfig" \
    tofu -chdir="$demo_tofu_dir/infra" plan -input=false -lock=false >/dev/null; then
    printf 'ERROR: refusing to delete records this stack does not own: the zone changed or another A record exists on @ or *. Inspect the plan with:\n  tofu -chdir=%s plan\n' "$demo_tofu_dir/infra" >&2
    exit 1
  fi
  printf '\n==> Destroying the demo server (OpenTofu infra)\n'
  # Destroy needs none of the provisioning inputs: a placeholder CIDR satisfies
  # the variable check and the SSH values are only read when the server is born.
  if TF_VAR_domain="$demo_domain" \
    TF_VAR_operator_cidrs='["127.0.0.1/32"]' \
    TF_VAR_ssh_public_key="" \
    TF_VAR_ssh_private_key_path="" \
    TF_VAR_kubeconfig_path="$demo_kubeconfig" \
    tofu -chdir="$demo_tofu_dir/infra" destroy -input=false -auto-approve; then
    infra_destroyed=1
  else
    printf 'ERROR: infra destroy failed; the server may still be running\n' >&2
    exit 1
  fi
else
  printf 'ERROR: no OpenTofu state for infra at %s; cannot confirm the server is gone\n' \
    "$demo_tofu_dir/infra/terraform.tfstate" >&2
fi

rm -f "$demo_kubeconfig" "${demo_kubeconfig}.known_hosts"

if [ "$infra_destroyed" -eq 1 ]; then
  printf 'Demo server and DNS destroyed for %s\n' "$demo_domain"
else
  printf 'ERROR: infrastructure teardown incomplete; check the Hetzner console for leftovers\n' >&2
  exit 1
fi
