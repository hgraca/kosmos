#!/usr/bin/env bash
# requires-cluster: reads the seeded instance's app list through occ
# The seed disables the first-run wizard; this asks the running instance whether
# it landed.

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG_PATH:-.kube/config}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")

fail() {
  echo "NEXTCLOUD FIRST-RUN WIZARD RUNTIME TEST FAILED: $1" >&2
  exit 1
}

echo "    - probing the first-run wizard on the seeded instance"

apps="$("${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE:-talos-cloud}" exec -i -c nextcloud deployment/nextcloud -- \
  runuser -u www-data -- php /var/www/html/occ app:list --output=json 2>/dev/null)" ||
  fail "could not read the instance's app list"

jq -e '.enabled | has("firstrunwizard") | not' <<<"$apps" >/dev/null ||
  fail "the first-run wizard must not be enabled on the instance"
jq -e '.disabled | has("firstrunwizard")' <<<"$apps" >/dev/null ||
  fail "the shipped first-run wizard must be listed as a disabled app"

echo "    - the first-run wizard is disabled"
