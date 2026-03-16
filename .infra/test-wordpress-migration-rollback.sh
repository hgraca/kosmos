#!/usr/bin/env bash
set -euo pipefail

source .env
K3D_IMAGE="ghcr.io/k3d-io/k3d@sha256:1b65ac8f10952b43643f795a13a41be8222f465d1b7108e2594c57bdd514c09b"
KUBECONFIG_PATH="${STORAGE_PATH}/k3s/kubeconfig/config.yaml"
WP_POD="$(docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig get pod -n wordpress -l app=wordpress -o jsonpath='{.items[0].metadata.name}')"
compose_cmd=(docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig exec -n wordpress "${WP_POD}" --)
traefik_alias_file=".infra/traefik/zz-migration-www-nextcloud-alias.yml"

cleanup() {
  rm -f "${traefik_alias_file}"
}
trap cleanup EXIT

assert_redirects_to_authentik() {
  local label="$1"
  local url="$2"
  local final_url

  final_url="$(curl --silent --show-error --insecure --location --output /dev/null --write-out "%{url_effective}" --connect-timeout 5 --max-time 15 "${url}")"
  if [[ "${final_url}" != https://authentik.kosmos.local/* ]]; then
    echo "ERROR: ${label} failed: expected redirect to Authentik."
    echo "Final URL: ${final_url}"
    exit 1
  fi
}

wait_for_alias_state() {
  local expected_state="$1"
  local attempt
  local final_url

  for attempt in $(seq 1 20); do
    final_url="$(curl --silent --show-error --insecure --location --output /dev/null --write-out "%{url_effective}" --connect-timeout 5 --max-time 15 "https://www.kosmos.local/" || true)"
    if [ "${expected_state}" = "enabled" ] && [[ "${final_url}" == https://nextcloud.kosmos.local/* || "${final_url}" == https://authentik.kosmos.local/* ]]; then
      return 0
    fi
    if [ "${expected_state}" = "disabled" ] && [[ "${final_url}" != https://authentik.kosmos.local/* ]]; then
      return 0
    fi
    sleep 1
  done

  echo "ERROR: Timed out waiting for alias state '${expected_state}'."
  exit 1
}

enable_www_nextcloud_alias() {
  cat > "${traefik_alias_file}" <<'EOF'
http:
  routers:
    migration-www-nextcloud-alias:
      entryPoints:
        - websecure
      rule: Host(`www.kosmos.local`)
      priority: 350
      tls: {}
      middlewares:
        - migration-www-to-nextcloud@file
      service: noop@internal
  middlewares:
    migration-www-to-nextcloud:
      redirectRegex:
        regex: ^https://www\.kosmos\.local/(.*)
        replacement: https://nextcloud.kosmos.local/$1
        permanent: false
EOF
  wait_for_alias_state enabled
}

disable_www_nextcloud_alias() {
  rm -f "${traefik_alias_file}"
  wait_for_alias_state disabled
}

r02_before="$(${compose_cmd[@]} php -r 'require "/var/www/html/wp-load.php"; $page=get_page_by_path("home", OBJECT, "page"); if (!$page) { exit(1);} echo get_option("kosmos_bootstrap_version")."|".$page->ID;' || true)"
if [ -z "${r02_before}" ]; then
  echo "ERROR: R-02 setup failed: could not read WordPress baseline data before rollback simulation."
  exit 1
fi

# M-01: dual-route pre-cutover simulation (both domains -> Nextcloud + Authentik redirect)
enable_www_nextcloud_alias
assert_redirects_to_authentik "M-01 (www.kosmos.local)" "https://www.kosmos.local/"
assert_redirects_to_authentik "M-01 (nextcloud.kosmos.local)" "https://nextcloud.kosmos.local/"

# M-02: cutover state (www public WordPress, nextcloud protected)
disable_www_nextcloud_alias
m02_www_code="$(curl --silent --show-error --insecure --output /dev/null --write-out "%{http_code}" --connect-timeout 5 --max-time 15 "https://www.kosmos.local/")"
if [ "${m02_www_code}" -ne 200 ]; then
  echo "ERROR: M-02 failed: www.kosmos.local must serve public WordPress content."
  echo "HTTP code: ${m02_www_code}"
  exit 1
fi
assert_redirects_to_authentik "M-02 (nextcloud.kosmos.local)" "https://nextcloud.kosmos.local/"

# M-03: admin protection
m03_admin_headers="$(curl --silent --show-error --insecure --head "https://www.kosmos.local/wp-admin/" | tr -d '\r')"
m03_admin_location="$(printf '%s\n' "${m03_admin_headers}" | awk 'tolower($1)=="location:"{print $2; exit}')"
m03_admin_authentik_header="$(printf '%s\n' "${m03_admin_headers}" | awk 'tolower($1)=="x-authentik-id:"{print $2; exit}')"
if [[ "${m03_admin_location}" != https://authentik.kosmos.local/* ]] && [ -z "${m03_admin_authentik_header}" ]; then
  echo "ERROR: M-03 failed: /wp-admin must redirect unauthenticated users to Authentik."
  exit 1
fi

m03_login_headers="$(curl --silent --show-error --insecure --head "https://www.kosmos.local/wp-login.php" | tr -d '\r')"
m03_login_location="$(printf '%s\n' "${m03_login_headers}" | awk 'tolower($1)=="location:"{print $2; exit}')"
m03_login_authentik_header="$(printf '%s\n' "${m03_login_headers}" | awk 'tolower($1)=="x-authentik-id:"{print $2; exit}')"
if [[ "${m03_login_location}" != https://authentik.kosmos.local/* ]] && [ -z "${m03_login_authentik_header}" ]; then
  echo "ERROR: M-03 failed: /wp-login.php must redirect unauthenticated users to Authentik."
  exit 1
fi

# R-01: routing rollback simulation (restore www -> Nextcloud behavior)
enable_www_nextcloud_alias
assert_redirects_to_authentik "R-01" "https://www.kosmos.local/"

# R-02: rollback preserves data, and data remains when routers are re-enabled
disable_www_nextcloud_alias
r02_after="$(${compose_cmd[@]} php -r 'require "/var/www/html/wp-load.php"; $page=get_page_by_path("home", OBJECT, "page"); if (!$page) { exit(1);} echo get_option("kosmos_bootstrap_version")."|".$page->ID;' || true)"
if [ "${r02_before}" != "${r02_after}" ]; then
  echo "ERROR: R-02 failed: WordPress baseline data changed across rollback simulation."
  echo "Before: ${r02_before}"
  echo "After: ${r02_after}"
  exit 1
fi

r02_www_code="$(curl --silent --show-error --insecure --output /dev/null --write-out "%{http_code}" --connect-timeout 5 --max-time 15 "https://www.kosmos.local/")"
if [ "${r02_www_code}" -ne 200 ]; then
  echo "ERROR: R-02 failed: WordPress content is not available after routers are re-enabled."
  exit 1
fi

# R-03: alias cleanup rollback path (temporary alias can restore both domains -> Nextcloud)
enable_www_nextcloud_alias
assert_redirects_to_authentik "R-03 (www.kosmos.local)" "https://www.kosmos.local/"
assert_redirects_to_authentik "R-03 (nextcloud.kosmos.local)" "https://nextcloud.kosmos.local/"
disable_www_nextcloud_alias

echo "OK: Migration and rollback checks passed (M-01..M-03, R-01..R-03)."
