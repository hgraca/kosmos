#!/usr/bin/env bash
# One lifecycle for every environment: up/down/purge/reset/rebuild, bare for
# local and with -<env> for demo, staging and prod. down stops, purge wipes
# including data, rebuild wipes keeping data, reset is purge + up, and a
# destructive prod target needs CONFIRM=prod.

set -euo pipefail

fail() {
  echo "ENVIRONMENT LIFECYCLE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the environment lifecycle targets"

MAKEFILE="Makefile"
for s in env-common.sh env-up.sh env-down.sh env-purge.sh env-rebuild.sh env-images.sh; do
  [ -x "src/scripts/$s" ] || fail "src/scripts/$s must exist and be executable"
done

echo "      - checking the local verbs"
grep -Eq '^reset: purge up' "$MAKEFILE" || fail "reset must be purge + up"
grep -Fq 'rebuild: down' "$MAKEFILE" || fail "rebuild must start from down"
# The local rebuild must keep storage/: only purge runs the wipe.
rebuild_body="$(awk '/^rebuild: down/ { in_t = 1; next } in_t && /^[[:alnum:]_.-]+:/ { exit } in_t { print }' "$MAKEFILE")"
if grep -Fq 'rm -rf /storage' <<<"$rebuild_body"; then
  fail "the local rebuild must keep storage/ data"
fi
grep -Fq 'k3d cluster delete' <<<"$rebuild_body" ||
  fail "the local rebuild must delete the cluster"
grep -Fq '$(MAKE) up' <<<"$rebuild_body" ||
  fail "the local rebuild must bring the cluster back up"
purge_body="$(awk '/^purge:/ { in_t = 1; next } in_t && /^[[:alnum:]_.-]+:/ { exit } in_t { print }' "$MAKEFILE")"
grep -Fq 'rm -rf /storage' <<<"$purge_body" ||
  fail "the local purge must wipe storage/ data"

echo "      - checking the remote verbs are one table"
for verb in up down purge rebuild images; do
  for env in demo staging prod; do
    printed="$(make -n "$verb-$env" 2>/dev/null | head -1)"
    [ "$printed" = "TALOS_CLOUD_ENV=$env src/scripts/env-$verb.sh" ] ||
      fail "$verb-$env must run src/scripts/env-$verb.sh for $env (got: $printed)"
  done
done
grep -Fq 'reset-$(1): ; $(MAKE) purge-$(1) && $(MAKE) up-$(1)' "$MAKEFILE" ||
  fail "reset-<env> must be purge-<env> followed by up-<env>"

echo "      - checking what down, purge and rebuild each do"
grep -Fq 'env_hcloud_server_action "$server_id" poweroff' src/scripts/env-down.sh &&
  grep -Fq '/servers/${1}/actions/${2}' src/scripts/env-common.sh ||
  fail "down-<env> must power the server off through the Hetzner API"
if grep -Eq 'tofu .*destroy' src/scripts/env-down.sh; then
  fail "down-<env> must only stop; purge-<env> destroys"
fi
grep -Fq 'env_tofu infra destroy' src/scripts/env-purge.sh ||
  fail "purge-<env> must destroy the infrastructure (server, volume, DNS)"
grep -Fq 'TF_VAR_delete_protection=false' src/scripts/env-purge.sh ||
  fail "purge-<env> must lift delete protection before destroying"
# The lift apply is scoped to the protected resources: with the placeholder
# inputs an unscoped apply would replace the SSH key and the server.
grep -Fq -- '-target=hcloud_server.this -target=hcloud_volume.storage' src/scripts/env-purge.sh ||
  fail "purge-<env> must scope its protection-lifting apply to the server and volume"
grep -Fq 'if env_has_protection; then' src/scripts/env-purge.sh ||
  fail "purge-<env> must skip the protection lift on the unprotected demo"
grep -Fq -- '-replace=hcloud_server.this' src/scripts/env-rebuild.sh ||
  fail "rebuild-<env> must replace the server"
if grep -Eq 'tofu .*destroy' src/scripts/env-rebuild.sh; then
  fail "rebuild-<env> must keep the volume and DNS, not destroy them"
fi
grep -Fq 'src/scripts/env-up.sh' src/scripts/env-rebuild.sh ||
  fail "rebuild-<env> must bring the environment back up"
# The ordering that makes rebuild work: unprotect (scoped) -> forget the old
# host key (the IP is kept, the key is new) -> replace -> up.
lift_line="$(grep -n 'Lifting delete protection before the rebuild' src/scripts/env-rebuild.sh | head -1 | cut -d: -f1)"
host_line="$(grep -n 'rm -f "${env_kubeconfig}.known_hosts"' src/scripts/env-rebuild.sh | head -1 | cut -d: -f1)"
replace_line="$(grep -n -- '-replace=hcloud_server.this' src/scripts/env-rebuild.sh | head -1 | cut -d: -f1)"
up_line="$(grep -n 'src/scripts/env-up.sh' src/scripts/env-rebuild.sh | head -1 | cut -d: -f1)"
[ "${lift_line:-0}" -gt 0 ] && [ "$lift_line" -lt "$host_line" ] && [ "$host_line" -lt "$replace_line" ] &&
  [ "$replace_line" -lt "$up_line" ] ||
  fail "rebuild-<env> must lift protection, forget the old host key, replace, then up"
grep -Fq -- '-target=hcloud_server.this -target=hcloud_volume.storage' src/scripts/env-rebuild.sh ||
  fail "rebuild-<env> must scope its protection-lifting apply"
# The replacement apply keeps protection off too; env-up re-asserts it after.
[ "$(grep -c 'TF_VAR_delete_protection=false' src/scripts/env-rebuild.sh)" -ge 2 ] ||
  fail "rebuild-<env> must keep TF_VAR_delete_protection=false on the replacement apply"

echo "      - checking legacy default-workspace state is refused, not misread"
grep -Fq 'env_refuse_legacy_state() {' src/scripts/env-common.sh ||
  fail "env-common must refuse a pre-workspace terraform.tfstate"
grep -Fq 'env_refuse_legacy_state "$1" || return 1' src/scripts/env-common.sh ||
  fail "env_tofu_init must refuse a legacy state before selecting a workspace"
for s in env-purge.sh env-rebuild.sh env-down.sh; do
  grep -Fq 'env_refuse_legacy_state infra || exit 1' "src/scripts/$s" ||
    fail "$s must refuse a legacy default-workspace state"
  if grep -Eq '\|\|[[:space:]]*\[ -f "\$INFRA/terraform\.tfstate" \]' "src/scripts/$s"; then
    fail "$s must accept only the environment workspace state, not terraform.tfstate"
  fi
done
purge_legacy_infra="$(grep -n 'env_refuse_legacy_state infra || exit 1' src/scripts/env-purge.sh | head -1 | cut -d: -f1)"
purge_argocd_destroy="$(grep -n 'env_tofu argocd destroy' src/scripts/env-purge.sh | head -1 | cut -d: -f1)"
for root in infra argocd s3; do
  purge_legacy="$(grep -n "env_refuse_legacy_state ${root} || exit 1" src/scripts/env-purge.sh | head -1 | cut -d: -f1)"
  [ "${purge_legacy:-0}" -gt 0 ] && [ "$purge_legacy" -lt "$purge_argocd_destroy" ] ||
    fail "purge-<env> must refuse a legacy ${root} state before destroying anything"
done
grep -Fq 'refusing the purge so the buckets cannot be orphaned' src/scripts/env-purge.sh ||
  fail "purge-<env> must refuse to purge an S3 environment without its bucket state"

echo "      - checking the purge lift apply passes the real provisioning inputs"
if grep -Fq 'TF_VAR_ssh_public_key=""' src/scripts/env-purge.sh; then
  fail "purge-<env>'s protection lift must not pass an empty SSH public key"
fi
grep -Fq 'ssh_public_key_value="$(cat "$ssh_public_key_file")"' src/scripts/env-purge.sh ||
  fail "purge-<env> must read the real SSH public key for the lift apply"
grep -Fq 'TF_VAR_ssh_public_key="$ssh_public_key_value"' src/scripts/env-purge.sh ||
  fail "purge-<env> must pass the real SSH public key to the infra calls"

echo "      - checking OpenTofu runs in the environment's own workspace"
grep -Fq 'TF_WORKSPACE="$env_name" tofu' src/scripts/env-common.sh ||
  fail "every tofu call must carry TF_WORKSPACE for its own environment"
grep -Fq 'TF_WORKSPACE="$env_name" tofu -chdir="$env_tofu_dir/$1" output -raw "$2"' src/scripts/env-common.sh ||
  fail "env_tofu_output must read the environment's own workspace"
if grep -nE '(^|[^_])tofu -chdir="\$(INFRA|ARGOCD)"' src/scripts/env-up.sh src/scripts/env-purge.sh src/scripts/env-rebuild.sh >/dev/null; then
  fail "the env scripts must run tofu through env_tofu (TF_WORKSPACE), not a bare chdir call"
fi

echo "      - checking the Hetzner API token never lands on curl's argv"
if grep -Fq -- '-H "Authorization: Bearer' src/scripts/env-common.sh; then
  fail "the Hetzner token must not be passed as a curl argument"
fi
grep -Fq -- 'curl -fsS -K "$config"' src/scripts/env-common.sh ||
  fail "the Hetzner token must travel in a private curl config file"
grep -Fq 'chmod 600 "$config"' src/scripts/env-common.sh ||
  fail "the curl config file holding the token must be owner-only"
grep -Fq 'env_require_token HCLOUD_TOKEN' src/scripts/env-common.sh ||
  fail "the Hetzner API calls must refuse placeholder tokens"
grep -Fq 'env_var DNS_TOKEN' src/scripts/env-purge.sh ||
  fail "purge-<env> must pass the environment's own DNS token"
if grep -Fq 'TALOS_CLOUD_DNS_TOKEN' src/scripts/env-purge.sh; then
  fail "purge-<env> must not read an environment-agnostic DNS token"
fi

echo "      - checking the prod confirmation gate"
gate() { # <env> <confirm>
  TALOS_CLOUD_ENV="$2" CONFIRM="$3" bash -c '. src/scripts/env-common.sh; env_require_confirmation purge'
}
TALOS_CLOUD_ENV=prod bash -c '. src/scripts/env-common.sh; env_require_confirmation purge' >/dev/null 2>&1 &&
  fail "purge-prod must refuse without CONFIRM=prod"
TALOS_CLOUD_ENV=demo bash -c '. src/scripts/env-common.sh; env_require_confirmation purge' >/dev/null 2>&1 ||
  fail "purge-demo must not need a confirmation"
TALOS_CLOUD_ENV=staging bash -c '. src/scripts/env-common.sh; env_require_confirmation purge' >/dev/null 2>&1 ||
  fail "purge-staging must not need a confirmation"
TALOS_CLOUD_ENV=prod CONFIRM=prod bash -c '. src/scripts/env-common.sh; env_require_confirmation purge' ||
  fail "purge-prod must accept CONFIRM=prod"
TALOS_CLOUD_ENV=prod bash -c '. src/scripts/env-common.sh; env_require_confirmation rebuild' >/dev/null 2>&1 &&
  fail "rebuild-prod must refuse without CONFIRM=prod"
message="$(TALOS_CLOUD_ENV=prod bash -c '. src/scripts/env-common.sh; env_require_confirmation purge' 2>&1 || true)"
grep -Fq 'CONFIRM=prod' <<<"$message" ||
  fail "the prod gate must name the CONFIRM=prod command"
rebuild_message="$(TALOS_CLOUD_ENV=prod bash -c '. src/scripts/env-common.sh; env_require_confirmation rebuild' 2>&1 || true)"
grep -Fq 'replaces the production server' <<<"$rebuild_message" ||
  fail "the rebuild gate must say it replaces the server, not that it destroys data"
grep -Fq 'env_has_protection() {' src/scripts/env-common.sh ||
  fail "env-common must define env_has_protection"
if TALOS_CLOUD_ENV=local bash -c '. src/scripts/env-common.sh' >/dev/null 2>&1; then
  fail "the remote scripts must refuse TALOS_CLOUD_ENV=local"
fi

echo "      - checking the upgrade note forgets the old DNS rrsets"
grep -Fq 'state rm' src/platform/tofu/env/README.md &&
  grep -Fq 'hcloud_zone_rrset.apex hcloud_zone_rrset.wildcard' src/platform/tofu/env/README.md ||
  fail "the upgrade note must remove the old apex/wildcard rrsets from state"

echo "      - checking the shared tofu root keeps the data volume"
grep -Fq 'resource "hcloud_volume" "storage"' src/platform/tofu/env/infra/main.tf ||
  fail "staging and prod must keep their data on an hcloud volume"
grep -Fq 'resource "hcloud_volume_attachment" "storage"' src/platform/tofu/env/infra/main.tf ||
  fail "the volume must be attached to the server"
grep -Fq 'delete_protection = local.protect' src/platform/tofu/env/infra/main.tf ||
  fail "server and volume protection must follow the profile and the purge override"
grep -Fq 'variable "delete_protection"' src/platform/tofu/env/infra/variables.tf ||
  fail "the delete_protection variable must exist for the purge to lift"

echo "      - checking S3 credentials are checked before any provisioning or teardown"
up_s3_line="$(grep -n 'env_require_s3_credentials || exit 1' src/scripts/env-up.sh | head -1 | cut -d: -f1)"
up_infra_line="$(grep -n 'env_tofu infra apply' src/scripts/env-up.sh | head -1 | cut -d: -f1)"
[ "${up_s3_line:-0}" -gt 0 ] && [ "$up_s3_line" -lt "$up_infra_line" ] ||
  fail "up-<env> must validate the S3 credentials before provisioning infrastructure"
rebuild_s3_line="$(grep -n 'env_require_s3_credentials || exit 1' src/scripts/env-rebuild.sh | head -1 | cut -d: -f1)"
rebuild_replace_line="$(grep -n -- '-replace=hcloud_server.this' src/scripts/env-rebuild.sh | head -1 | cut -d: -f1)"
[ "${rebuild_s3_line:-0}" -gt 0 ] && [ "$rebuild_s3_line" -lt "$rebuild_replace_line" ] ||
  fail "rebuild-<env> must validate the S3 credentials before replacing the server"
purge_s3_line="$(grep -n 'env_require_s3_credentials || exit 1' src/scripts/env-purge.sh | head -1 | cut -d: -f1)"
purge_argocd_line="$purge_argocd_destroy"
[ "${purge_s3_line:-0}" -gt 0 ] && [ "$purge_s3_line" -lt "$purge_argocd_line" ] ||
  fail "purge-<env> must validate the S3 credentials before destroying anything"

echo "      - checking the staging and prod S3 buckets are wiped by the purge"
[ -f src/platform/tofu/env/s3/main.tf ] || fail "the s3 root must exist"
grep -Fq 'source  = "aminueza/minio"' src/platform/tofu/env/s3/versions.tf ||
  fail "Hetzner Object Storage has no hcloud API: buckets come from the MinIO provider"
grep -Fq 'force_destroy = true' src/platform/tofu/env/s3/main.tf ||
  fail "every platform bucket must be force_destroy so purge wipes its objects"
grep -Fq 'inbuxa-blobs = "${local.prefix}-inbuxa-blobs"' src/platform/tofu/env/s3/main.tf ||
  fail "inbuxa's blobs live in a dedicated bucket"
grep -Fq 'contains(["staging", "prod"], var.environment)' src/platform/tofu/env/s3/variables.tf ||
  fail "only staging and prod keep platform buckets on Hetzner Object Storage"
grep -Fq 'env_has_s3() {' src/scripts/env-common.sh ||
  fail "env-common must know which environments have S3 buckets"
grep -Fq 'env_s3_tofu apply' src/scripts/env-up.sh ||
  fail "up-<env> must create the environment's S3 buckets"
grep -Fq 'env_s3_tofu destroy' src/scripts/env-purge.sh ||
  fail "purge-<env> must wipe the environment's S3 buckets"
grep -Fq 'is kept so the run can be retried' src/scripts/env-purge.sh ||
  fail "a failed bucket wipe must keep the server so the purge can be retried"

echo "      - checking .env.dist declares the per-environment block"
for name in HCLOUD_TOKEN ARGOCD_REPO_TOKEN TALOS_CLOUD_DEMO_DNS_TOKEN \
  TALOS_CLOUD_DEMO_OPERATOR_CIDRS TALOS_CLOUD_DEMO_SSH_PUBLIC_KEY_FILE \
  TALOS_CLOUD_DEMO_SSH_PRIVATE_KEY_FILE TALOS_CLOUD_DEMO_SOPS_AGE_KEY_FILE; do
  grep -Eq "^${name}=" .env.dist || fail ".env.dist must declare ${name}"
done
for env in STAGING PROD; do
  for suffix in DNS_TOKEN OPERATOR_CIDRS SSH_PUBLIC_KEY_FILE SSH_PRIVATE_KEY_FILE SOPS_AGE_KEY_FILE \
    S3_ACCESS_KEY S3_SECRET_KEY S3_ENDPOINT S3_REGION; do
    grep -Fq "TALOS_CLOUD_${env}_${suffix}" .env.dist ||
      fail ".env.dist must document TALOS_CLOUD_${env}_${suffix}"
  done
done

echo "    environment lifecycle is valid"
