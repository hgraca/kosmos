#!/usr/bin/env bash
# Tears a remote environment down and wipes its data: the Argo CD bootstrap
# first, then the server, its volume and its DNS records. The demo's ACME state
# is saved before the root disk goes, so a fresh demo reuses its certificates.
set -euo pipefail
# The ACME state holds account and certificate private keys: new files are
# owner-only from the moment they are created.
umask 077

# shellcheck source=src/scripts/env-common.sh
. "$(dirname "${BASH_SOURCE[0]}")/env-common.sh"

env_require_env
env_require_confirmation purge || exit 1
env_require_token HCLOUD_TOKEN "${HCLOUD_TOKEN:-}" || exit 1

command -v tofu >/dev/null 2>&1 || {
  printf 'ERROR: tofu is not installed\n' >&2
  exit 1
}

# The demo keeps its data, including acme.json, on the root disk the purge
# destroys, so the certificates are saved first and restored by `env-up`; an
# environment with a volume keeps acme.json on it until the volume goes too.
if [ "$env_name" = "demo" ]; then
  acme_key_file="$(env_var SSH_PRIVATE_KEY_FILE)"
  if [ -n "$acme_key_file" ]; then
    acme_key_file="$(env_expand_path "$acme_key_file")"
  fi
  if [ -n "$acme_key_file" ] && [ -r "$acme_key_file" ] &&
    [ -s "${env_kubeconfig}.known_hosts" ] && command -v scp >/dev/null 2>&1; then
    server_ip="$(env_tofu_output infra server_ipv4)"
    if [ -n "$server_ip" ]; then
      printf '\n==> Saving the ACME state from the demo server\n'
      if scp -q -o StrictHostKeyChecking=yes \
        -o UserKnownHostsFile="${env_kubeconfig}.known_hosts" \
        -i "$acme_key_file" \
        "root@${server_ip}:/var/lib/talos-cloud/storage/traefik/acme.json" \
        "${env_acme_file}.tmp" 2>/dev/null; then
        if env_acme_valid "${env_acme_file}.tmp"; then
          # An empty capture is Traefik mid-rewrite or a fresh store; never let
          # it replace a saved state that still holds certificates.
          if [ ! -s "${env_acme_file}.tmp" ] && [ -s "$env_acme_file" ] &&
            env_acme_valid "$env_acme_file"; then
            rm -f "${env_acme_file}.tmp"
            printf 'WARN: the downloaded ACME state is empty; keeping the saved one\n' >&2
          else
            chmod 600 "${env_acme_file}.tmp"
            mv "${env_acme_file}.tmp" "$env_acme_file"
            printf 'Saved %s\n' "$env_acme_file"
          fi
        else
          rm -f "${env_acme_file}.tmp"
          printf 'WARN: the downloaded ACME state is not valid JSON; keeping the previous one\n' >&2
        fi
      else
        rm -f "${env_acme_file}.tmp"
        printf 'WARN: could not save the ACME state; the next run re-issues certificates\n' >&2
      fi
    fi
  else
    printf 'WARN: SSH key, host key, or scp missing; the ACME state is not saved\n' >&2
  fi
fi

INFRA="$env_tofu_dir/infra"
ARGOCD="$env_tofu_dir/argocd"
infra_destroyed=0

# Remove the cluster-side bootstrap while the server still answers, then the
# cloud infrastructure. A failed argocd destroy must not stop the infra destroy.
if [ -f "$ARGOCD/terraform.tfstate.d/$env_name/terraform.tfstate" ] ||
  [ -f "$ARGOCD/terraform.tfstate" ]; then
  printf '\n==> Removing the Argo CD bootstrap (OpenTofu argocd)\n'
  env_tofu_init argocd
  # The root has no default for repo_url: the destroy refuses without it.
  repo_url="$(env_repo_url || true)"
  if [ -z "$repo_url" ]; then
    printf 'WARN: cannot read the repository URL from git remote origin; skipping the argocd destroy\n' >&2
  elif TF_VAR_environment="$env_name" \
    TF_VAR_kubeconfig_path="$env_kubeconfig" \
    TF_VAR_hetzner_dns_token="$(env_var DNS_TOKEN)" \
    TF_VAR_repo_url="$repo_url" \
    TF_VAR_repo_token="${ARGOCD_REPO_TOKEN:-}" \
    TF_VAR_revision="${TALOS_CLOUD_ENV_REVISION:-main}" \
    env_tofu argocd destroy -input=false -auto-approve; then
    :
  else
    printf 'WARN: argocd destroy failed; continuing with the server teardown\n' >&2
  fi
else
  printf 'WARN: no OpenTofu state for argocd at %s; skipped\n' "$ARGOCD" >&2
fi

if [ -f "$INFRA/terraform.tfstate.d/$env_name/terraform.tfstate" ] ||
  [ -f "$INFRA/terraform.tfstate" ]; then
  env_tofu_init infra
  # A protected server or volume refuses its own delete; clear the protection
  # first. The apply is scoped to those two resources so the placeholder
  # variables below (no key, loopback CIDR) are never planned against the SSH
  # key, the firewall or the server's user data.
  if env_has_protection; then
    printf '\n==> Lifting delete protection before teardown\n'
    if ! TF_VAR_environment="$env_name" \
      TF_VAR_platform_name="${PLATFORM_NAME:-talos-cloud}" \
      TF_VAR_domain="$env_zone" \
      TF_VAR_public_domain="$env_domain" \
      TF_VAR_delete_protection=false \
      TF_VAR_operator_cidrs='["127.0.0.1/32"]' \
      TF_VAR_ssh_public_key="" \
      TF_VAR_ssh_private_key_path="" \
      TF_VAR_kubeconfig_path="$env_kubeconfig" \
      env_tofu infra apply -input=false -auto-approve \
      -target=hcloud_server.this -target=hcloud_volume.storage >/dev/null; then
      printf 'ERROR: could not lift delete protection on %s; the destroy would be refused\n' "$env_name" >&2
      exit 1
    fi
  fi
  printf '\n==> Verifying the DNS records belong to %s before teardown\n' "$env_name"
  if ! TF_VAR_environment="$env_name" \
    TF_VAR_platform_name="${PLATFORM_NAME:-talos-cloud}" \
    TF_VAR_domain="$env_zone" \
    TF_VAR_public_domain="$env_domain" \
    TF_VAR_delete_protection=false \
    TF_VAR_operator_cidrs='["127.0.0.1/32"]' \
    TF_VAR_ssh_public_key="" \
    TF_VAR_ssh_private_key_path="" \
    TF_VAR_kubeconfig_path="$env_kubeconfig" \
    env_tofu infra plan -input=false -lock=false >/dev/null; then
    printf 'ERROR: refusing to delete records or resources this stack does not own: the plan failed. Inspect it with:\n  tofu -chdir=%s plan\n' "$INFRA" >&2
    exit 1
  fi
  printf '\n==> Destroying the %s server and its data (OpenTofu infra)\n' "$env_name"
  # Destroy needs none of the provisioning inputs: a placeholder CIDR satisfies
  # the variable check and the SSH values are only read when the server is born.
  if TF_VAR_environment="$env_name" \
    TF_VAR_platform_name="${PLATFORM_NAME:-talos-cloud}" \
    TF_VAR_domain="$env_zone" \
    TF_VAR_public_domain="$env_domain" \
    TF_VAR_delete_protection=false \
    TF_VAR_operator_cidrs='["127.0.0.1/32"]' \
    TF_VAR_ssh_public_key="" \
    TF_VAR_ssh_private_key_path="" \
    TF_VAR_kubeconfig_path="$env_kubeconfig" \
    env_tofu infra destroy -input=false -auto-approve; then
    infra_destroyed=1
  else
    printf 'ERROR: infra destroy failed; the server may still be running\n' >&2
    exit 1
  fi
else
  printf 'ERROR: no OpenTofu state for infra at %s; cannot confirm the server is gone\n' "$INFRA" >&2
  exit 1
fi

rm -f "$env_kubeconfig" "${env_kubeconfig}.known_hosts"

if [ "$infra_destroyed" -eq 1 ]; then
  printf '%s server, volume and DNS records destroyed for %s\n' "$env_name" "$env_domain"
else
  printf 'ERROR: infrastructure teardown incomplete; check the Hetzner console for leftovers\n' >&2
  exit 1
fi
