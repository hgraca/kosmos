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
  grep -Fq '/actions/${action}' src/scripts/env-common.sh ||
  fail "down-<env> must power the server off through the Hetzner API"
if grep -Eq 'tofu .*destroy' src/scripts/env-down.sh; then
  fail "down-<env> must only stop; purge-<env> destroys"
fi
grep -Fq 'tofu -chdir="$INFRA" destroy' src/scripts/env-purge.sh ||
  fail "purge-<env> must destroy the infrastructure (server, volume, DNS)"
grep -Fq 'TF_VAR_delete_protection=false' src/scripts/env-purge.sh ||
  fail "purge-<env> must lift delete protection before destroying"
grep -Fq -- '-replace=hcloud_server.this' src/scripts/env-rebuild.sh ||
  fail "rebuild-<env> must replace the server"
if grep -Eq 'tofu .*destroy' src/scripts/env-rebuild.sh; then
  fail "rebuild-<env> must keep the volume and DNS, not destroy them"
fi
grep -Fq 'src/scripts/env-up.sh' src/scripts/env-rebuild.sh ||
  fail "rebuild-<env> must bring the environment back up"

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
if TALOS_CLOUD_ENV=local bash -c '. src/scripts/env-common.sh' >/dev/null 2>&1; then
  fail "the remote scripts must refuse TALOS_CLOUD_ENV=local"
fi

echo "      - checking the shared tofu root keeps the data volume"
grep -Fq 'resource "hcloud_volume" "storage"' src/platform/tofu/env/infra/main.tf ||
  fail "staging and prod must keep their data on an hcloud volume"
grep -Fq 'resource "hcloud_volume_attachment" "storage"' src/platform/tofu/env/infra/main.tf ||
  fail "the volume must be attached to the server"
grep -Fq 'delete_protection = local.protect' src/platform/tofu/env/infra/main.tf ||
  fail "server and volume protection must follow the profile and the purge override"
grep -Fq 'variable "delete_protection"' src/platform/tofu/env/infra/variables.tf ||
  fail "the delete_protection variable must exist for the purge to lift"

echo "      - checking .env.dist declares the per-environment block"
for name in HCLOUD_TOKEN ARGOCD_REPO_TOKEN TALOS_CLOUD_DEMO_DNS_TOKEN \
  TALOS_CLOUD_DEMO_OPERATOR_CIDRS TALOS_CLOUD_DEMO_SSH_PUBLIC_KEY_FILE \
  TALOS_CLOUD_DEMO_SSH_PRIVATE_KEY_FILE TALOS_CLOUD_DEMO_SOPS_AGE_KEY_FILE; do
  grep -Eq "^${name}=" .env.dist || fail ".env.dist must declare ${name}"
done
for env in STAGING PROD; do
  for suffix in DNS_TOKEN OPERATOR_CIDRS SSH_PUBLIC_KEY_FILE SSH_PRIVATE_KEY_FILE SOPS_AGE_KEY_FILE; do
    grep -Fq "TALOS_CLOUD_${env}_${suffix}" .env.dist ||
      fail ".env.dist must document TALOS_CLOUD_${env}_${suffix}"
  done
done

echo "    environment lifecycle is valid"
