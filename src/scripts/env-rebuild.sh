#!/usr/bin/env bash
# Wipes a remote environment's server and rebuilds it, keeping its data: the
# storage volume (staging and prod) and the reserved primary IP stay, so DNS
# records and the data directories survive while k3s, Argo CD and the images
# are installed from scratch. The demo has no volume; its rebuild starts clean.
set -euo pipefail

# shellcheck source=src/scripts/env-common.sh
. "$(dirname "${BASH_SOURCE[0]}")/env-common.sh"

env_require_env
env_require_confirmation rebuild || exit 1
env_require_token HCLOUD_TOKEN "${HCLOUD_TOKEN:-}" || exit 1
dns_var="$(env_var_name DNS_TOKEN)"
env_require_token "$dns_var" "$(env_var DNS_TOKEN)" || exit 1
env_require_token ARGOCD_REPO_TOKEN "${ARGOCD_REPO_TOKEN:-}" || exit 1
ssh_pub_var="$(env_var_name SSH_PUBLIC_KEY_FILE)"
ssh_key_var="$(env_var_name SSH_PRIVATE_KEY_FILE)"
: "${!ssh_pub_var:?${ssh_pub_var} is required (see .env.dist)}"
: "${!ssh_key_var:?${ssh_key_var} is required (see .env.dist)}"
operator_cidrs_hcl="$(env_operator_cidrs_hcl)" || exit 1
# staging and prod also need their S3 key pair before the server is replaced:
# a missing key would leave a fresh, unbootstrapped server behind.
if env_has_s3; then
  env_require_s3_credentials || exit 1
fi

command -v tofu >/dev/null 2>&1 || {
  printf 'ERROR: tofu is not installed\n' >&2
  exit 1
}

INFRA="$env_tofu_dir/infra"
env_refuse_legacy_state infra || exit 1
if [ ! -f "$INFRA/terraform.tfstate.d/$env_name/terraform.tfstate" ]; then
  printf '%s has no provisioned server in the %s workspace to rebuild; run make up-%s first\n' \
    "$env_name" "$env_name" "$env_name" >&2
  exit 1
fi

ssh_public_key_file="$(env_expand_path "$(env_var SSH_PUBLIC_KEY_FILE)")"
ssh_private_key_file="$(env_expand_path "$(env_var SSH_PRIVATE_KEY_FILE)")"
for f in "$ssh_public_key_file" "$ssh_private_key_file"; do
  [ -r "$f" ] || {
    printf 'ERROR: cannot read %s\n' "$f" >&2
    exit 1
  }
done

env_tofu_init infra
# A protected server refuses its own replacement: lift the protection first,
# scoped to the server and volume so no other resource is touched.
if env_has_protection; then
  printf '\n==> Lifting delete protection before the rebuild\n'
  if ! TF_VAR_environment="$env_name" \
    TF_VAR_platform_name="${PLATFORM_NAME:-talos-cloud}" \
    TF_VAR_domain="$env_zone" \
    TF_VAR_public_domain="$env_domain" \
    TF_VAR_delete_protection=false \
    TF_VAR_operator_cidrs="[${operator_cidrs_hcl}]" \
    TF_VAR_ssh_public_key="$(cat "$ssh_public_key_file")" \
    TF_VAR_ssh_private_key_path="$ssh_private_key_file" \
    TF_VAR_kubeconfig_path="$env_kubeconfig" \
    env_tofu infra apply -input=false -auto-approve \
    -target=hcloud_server.this -target=hcloud_volume.storage >/dev/null; then
    printf 'ERROR: could not lift delete protection on %s; the rebuild would be refused\n' "$env_name" >&2
    exit 1
  fi
fi

# The rebuilt server keeps the reserved primary IP with a fresh host key, so
# the old key recorded for that address must go — accept-new refuses a changed
# key and the kubeconfig fetch would time out.
rm -f "${env_kubeconfig}.known_hosts"

# Keep protection off for the replacement apply too: its default is true, so a
# plan would try to re-protect the server it is replacing and Hetzner can refuse
# that destroy. The apply that follows (env-up) re-asserts the profile's
# protection on the new server.
printf '\n==> Rebuilding the %s server (keeping its primary IP, DNS and volume)\n' "$env_name"
TF_VAR_environment="$env_name" \
  TF_VAR_platform_name="${PLATFORM_NAME:-talos-cloud}" \
  TF_VAR_domain="$env_zone" \
  TF_VAR_public_domain="$env_domain" \
  TF_VAR_delete_protection=false \
  TF_VAR_operator_cidrs="[${operator_cidrs_hcl}]" \
  TF_VAR_ssh_public_key="$(cat "$ssh_public_key_file")" \
  TF_VAR_ssh_private_key_path="$ssh_private_key_file" \
  TF_VAR_kubeconfig_path="$env_kubeconfig" \
  env_tofu infra apply -input=false -auto-approve -replace=hcloud_server.this

# A rebuilt server has neither the images nor a running Argo CD; up installs
# them and waits for the GitOps Applications, with the volume re-attached.
TALOS_CLOUD_ENV="$env_name" "$env_repo_root/src/scripts/env-up.sh"
