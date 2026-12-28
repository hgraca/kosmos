#!/usr/bin/env bash
# Stops a remote environment: powers its server off and keeps everything —
# address, DNS records, disk (and the data volume) — for the next `up-<env>`.
# `purge-<env>` is the one that destroys; this one only stops paying for compute.
set -euo pipefail

# shellcheck source=src/scripts/env-common.sh
. "$(dirname "${BASH_SOURCE[0]}")/env-common.sh"

env_require_env
env_require_token HCLOUD_TOKEN "${HCLOUD_TOKEN:-}" || exit 1

command -v tofu >/dev/null 2>&1 || {
  printf 'ERROR: tofu is not installed\n' >&2
  exit 1
}

if [ ! -f "$env_tofu_dir/infra/terraform.tfstate.d/$env_name/terraform.tfstate" ] &&
  [ ! -f "$env_tofu_dir/infra/terraform.tfstate" ]; then
  printf '%s has no provisioned server in the infra state; nothing to stop\n' "$env_name"
  exit 0
fi

env_tofu_init infra
server_id="$(env_tofu_output infra server_id)"
if [ -z "$server_id" ]; then
  printf '%s has no provisioned server in the infra state; nothing to stop\n' "$env_name"
  exit 0
fi

status="$(env_hcloud_server_status "$server_id" || true)"
if [ "$status" = "off" ]; then
  printf '%s server %s is already stopped\n' "$env_name" "$server_id"
  exit 0
fi

printf '\n==> Stopping the %s server (%s)\n' "$env_name" "$server_id"
env_hcloud_server_action "$server_id" poweroff ||
  { printf 'ERROR: could not stop server %s\n' "$server_id" >&2; exit 1; }
env_hcloud_wait_status "$server_id" off 120 ||
  { printf 'ERROR: server %s did not stop\n' "$server_id" >&2; exit 1; }
printf '%s server %s is stopped; state and data are kept for the next "make up-%s"\n' \
  "$env_name" "$server_id" "$env_name"
