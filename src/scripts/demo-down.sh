#!/usr/bin/env bash
# Tears down the ephemeral demo: the Argo CD bootstrap first, then the server
# and its DNS records.
set -euo pipefail
# The ACME state holds account and certificate private keys: new files are
# owner-only from the moment they are created.
umask 077

# shellcheck source=src/scripts/demo-common.sh
. "$(dirname "${BASH_SOURCE[0]}")/demo-common.sh"

demo_require_demo_env

demo_require_token HCLOUD_TOKEN "${HCLOUD_TOKEN:-}" || exit 1

command -v tofu >/dev/null 2>&1 || {
  printf 'ERROR: tofu is not installed\n' >&2
  exit 1
}

# Save Traefik's ACME state before the server goes; the next demo-up restores
# it, so the certificates are reused instead of re-issued. A missing SSH key
# or an unreachable server only warns: teardown must still remove the stack.
acme_key_file="${TALOS_CLOUD_DEMO_SSH_PRIVATE_KEY_FILE:-}"
if [ -n "$acme_key_file" ]; then
  acme_key_file="$(demo_expand_path "$acme_key_file")"
fi
if [ -n "$acme_key_file" ] && [ -r "$acme_key_file" ] &&
  [ -f "$demo_tofu_dir/infra/terraform.tfstate" ] &&
  [ -s "${demo_kubeconfig}.known_hosts" ] && command -v scp >/dev/null 2>&1; then
  server_ip="$(tofu -chdir="$demo_tofu_dir/infra" output -raw server_ipv4 2>/dev/null || true)"
  if [ -n "$server_ip" ]; then
    printf '\n==> Saving the ACME state from the demo server\n'
    if scp -q -o StrictHostKeyChecking=yes \
      -o UserKnownHostsFile="${demo_kubeconfig}.known_hosts" \
      -i "$acme_key_file" \
      "root@${server_ip}:/var/lib/talos-cloud/storage/traefik/acme.json" \
      "${demo_acme_file}.tmp" 2>/dev/null; then
      if demo_acme_valid "${demo_acme_file}.tmp"; then
        # An empty capture is Traefik mid-rewrite or a fresh store; never let
        # it replace a saved state that still holds certificates.
        if [ ! -s "${demo_acme_file}.tmp" ] && [ -s "$demo_acme_file" ] &&
          demo_acme_valid "$demo_acme_file"; then
          rm -f "${demo_acme_file}.tmp"
          printf 'WARN: the downloaded ACME state is empty; keeping the saved one\n' >&2
        else
          chmod 600 "${demo_acme_file}.tmp"
          mv "${demo_acme_file}.tmp" "$demo_acme_file"
          printf 'Saved %s\n' "$demo_acme_file"
        fi
      else
        rm -f "${demo_acme_file}.tmp"
        printf 'WARN: the downloaded ACME state is not valid JSON; keeping the previous one\n' >&2
      fi
    else
      rm -f "${demo_acme_file}.tmp"
      printf 'WARN: could not save the ACME state; the next run re-issues certificates\n' >&2
    fi
  fi
else
  printf 'WARN: SSH key, host key, infra state or scp missing; the ACME state is not saved\n' >&2
fi

infra_destroyed=0

# Remove the cluster-side bootstrap while the server still answers, then the
# cloud infrastructure. A failed argocd destroy must not stop the infra destroy.
if [ -f "$demo_tofu_dir/argocd/terraform.tfstate" ]; then
  printf '\n==> Removing the Argo CD bootstrap (OpenTofu argocd)\n'
  # The root has no default for repo_url: the destroy refuses without it.
  repo_url="$(demo_repo_url || true)"
  if [ -z "$repo_url" ]; then
    printf 'WARN: cannot read the repository URL from git remote origin; skipping the argocd destroy\n' >&2
  elif TF_VAR_kubeconfig_path="$demo_kubeconfig" \
    TF_VAR_hetzner_dns_token="${TALOS_CLOUD_DEMO_DNS_TOKEN:-}" \
    TF_VAR_repo_url="$repo_url" \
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
