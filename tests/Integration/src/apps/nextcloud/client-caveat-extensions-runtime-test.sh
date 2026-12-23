#!/usr/bin/env bash
# requires-cluster: reads the seeded instance's app config through occ
# The seed sets the extensions' settings; this asks the running instance whether
# they actually landed.

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG_PATH:-.kube/config}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")

fail() {
  echo "NEXTCLOUD CLIENT CAVEAT EXTENSIONS RUNTIME TEST FAILED: $1" >&2
  exit 1
}

echo "    - probing the seeded Maps and Diagramming configuration"

occ() {
  "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE:-talos-cloud}" exec -i -c nextcloud deployment/nextcloud -- \
    runuser -u www-data -- php /var/www/html/occ "$@"
}

enabled="$(occ app:list --output=json 2>/dev/null)" ||
  fail "could not read the instance's app list"
for app in maps drawio; do
  jq -e --arg a "$app" '.enabled | has($a)' <<<"$enabled" >/dev/null ||
    fail "${app} must be enabled on the instance"
done

app_config() { # <app> <key>
  occ config:app:get "$1" "$2" 2>/dev/null | tr -d '\r'
}

for key in osrmCarURL osrmBikeURL osrmFootURL; do
  value="$(app_config maps "$key")"
  [ "$value" = "https://routing.talos-cloud.local/route/v1" ] ||
    fail "maps ${key} must point at the self-hosted routing base, got: ${value}"
done
[ "$(app_config maps osrmDEMO)" = "0" ] ||
  fail "maps osrmDEMO must be disabled"
[ "$(app_config maps maplibreStreetStyleURL)" = "" ] ||
  fail "maps maplibreStreetStyleURL must stay empty"
[ "$(app_config drawio DrawioUrl)" = "https://drawio.talos-cloud.local" ] ||
  fail "drawio DrawioUrl must point at the self-hosted editor"
[ "$(app_config drawio DrawioOffline)" = "yes" ] ||
  fail "drawio DrawioOffline must be pinned on"

echo "      - checking the pinned apps read the keys the seed writes"
app_file_has() { # <path under apps/> <literal>
  "${KUBECTL[@]}" -n "${TALOS_CLOUD_NAMESPACE:-talos-cloud}" exec -c nextcloud deployment/nextcloud -- \
    grep -Fq "$2" "/var/www/html/apps/$1"
}
for key in osrmCarURL osrmBikeURL osrmFootURL osrmDEMO maplibreStreetStyleURL; do
  app_file_has maps/lib/Settings/AdminSettings.php "'${key}'" ||
    fail "the pinned Maps app no longer reads ${key}"
done
for key in DrawioUrl DrawioOffline; do
  app_file_has drawio/lib/AppConfig.php "\"${key}\"" ||
    fail "the pinned Diagramming app no longer reads ${key}"
done

echo "    - Maps and Diagramming are seeded and configured"
