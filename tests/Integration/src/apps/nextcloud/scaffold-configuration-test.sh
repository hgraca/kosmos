#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "NEXTCLOUD SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the nextcloud module layout"

for dir in src/apps/nextcloud/k8s; do
  [ -d "$dir" ] || fail "missing $dir"
done

for file in README.md Dockerfile; do
  [ -f "src/apps/nextcloud/$file" ] || fail "missing src/apps/nextcloud/$file"
done

for script in set-secrets.sh bootstrap.sh seed.sh build-image.sh; do
  [ -x "src/apps/nextcloud/scripts/$script" ] || fail "src/apps/nextcloud/scripts/$script must be executable"
done

echo "      - checking the envsubst placeholder the storage PV needs"
grep -Fq '${TALOS_CLOUD_PROJECT_ROOT}' src/apps/nextcloud/k8s/storage.yaml ||
  fail "the hostPath PV must derive its path from TALOS_CLOUD_PROJECT_ROOT, the only placeholder the apply loop expands"

echo "      - checking a HelmChart carries no placeholder"
# `helmchart*.yaml` is applied as-is; a `${…}` there would reach the cluster as
# literal text.
if grep -qE '\$\{[A-Z_]+\}' src/apps/nextcloud/k8s/helmchart.yaml; then
  fail "helmchart.yaml is applied untouched, so it must carry no \${…} placeholder"
fi

echo "      - checking the module ships no compose-era placeholders"
for dir in tofu migration; do
  [ ! -e "src/apps/nextcloud/$dir" ] || fail "$dir is a compose-era placeholder nothing reads"
done

echo "      - checking the instance installs itself when it is new"
grep -Fq 'maintenance:install' src/apps/nextcloud/scripts/bootstrap.sh ||
  fail "the image's own install runs only while the volume looks brand new; the module installs explicitly"
grep -Fq 'occ status --output=json' src/apps/nextcloud/scripts/bootstrap.sh ||
  fail "an installed instance must be left alone"

echo "      - checking the status query is not guessed at"
grep -Fq 'could not read the instance status' src/apps/nextcloud/scripts/bootstrap.sh ||
  fail "a failed status query must fail the bootstrap, not re-install"
# `false)` is the only arm that installs; a malformed answer must not reach it.
grep -Fq '    false)' src/apps/nextcloud/scripts/bootstrap.sh ||
  fail "only an answered false may install"
grep -Fq 'unexpected instance status' src/apps/nextcloud/scripts/bootstrap.sh ||
  fail "an answer that is neither true nor false must fail"
grep -Fq 'NEXTCLOUD_VALKEY_PASSWORD' src/apps/nextcloud/scripts/set-secrets.sh ||
  fail "the chart reads the cache Secret, so its password is required"
# The template's value is public; it must never become an account's password.
grep -Fq 'CHANGE_ME_*)' src/apps/nextcloud/scripts/set-secrets.sh ||
  fail "the admin password must refuse the template placeholder"
grep -Fq 'still holds the template value' src/apps/nextcloud/scripts/set-secrets.sh ||
  fail "a shared instance must refuse the placeholder outright"
# One rule, one place: the install reads the password set-secrets wrote, so the
# instance and `make creds` cannot disagree.
grep -Fq 'nextcloud-password}' src/apps/nextcloud/scripts/bootstrap.sh ||
  fail "the install must take the admin password from the Secret"

echo "      - checking the bootstrap waits in an order a fresh boot survives"
BOOTSTRAP="src/apps/nextcloud/scripts/bootstrap.sh"
line_of() { grep -nF -- "$1" "$BOOTSTRAP" | head -1 | cut -d: -f1 || true; }
deployment_wait="$(line_of 'wait_for_workload "$TALOS_CLOUD_NAMESPACE" deployment nextcloud')"
server_wait="$(line_of 'pgrep -x apache2')"
status_query="$(line_of 'occ status --output=json')"
install="$(line_of 'occ maintenance:install')"
rollout="$(line_of 'rollout status deployment/nextcloud')"
for named in "deployment_wait:$deployment_wait" "server_wait:$server_wait" \
  "status_query:$status_query" "install:$install" "rollout:$rollout"; do
  [ -n "${named#*:}" ] || fail "the bootstrap is missing ${named%%:*}; the fresh-boot waits and install must stay"
done
[ "$deployment_wait" -lt "$rollout" ] ||
  fail "the bootstrap must wait for the Deployment to exist before its rollout status"
[ "$server_wait" -lt "$status_query" ] ||
  fail "the bootstrap must let the entrypoint finish initialising before reading the status"
[ "$install" -lt "$rollout" ] ||
  fail "the bootstrap must install the instance before waiting for it to become ready"
if grep -Fq -- '--admin-pass "$NEXTCLOUD_ADMIN_PASSWORD"' src/apps/nextcloud/scripts/bootstrap.sh; then
  fail "the install must not read the password from .env, which holds a placeholder"
fi

echo "      - checking a changed configuration rolls the pod"
grep -Fq 'talos-cloud-config-hash' src/apps/nextcloud/scripts/seed.sh ||
  fail "a mounted ConfigMap reaches a running pod minutes late; the hash annotation rolls it"

echo "    - nextcloud module layout is valid"
