#!/usr/bin/env bash
set -euo pipefail

MAX_GATE_ATTEMPTS=30
GATE_INTERVAL_SECONDS=5
REQUIRED_CONSECUTIVE_SUCCESSES=2
GLOBAL_TIMEOUT_SECONDS=600
BOOTSTRAP_VERSION="${WORDPRESS_BOOTSTRAP_VERSION:-1}"
WP_CLI_VERSION="${WORDPRESS_WP_CLI_VERSION:-2.11.0}"
WP_CLI_BIN="${WORDPRESS_WP_CLI_BIN:-/tmp/wp-${WP_CLI_VERSION}.phar}"
WP_CLI_URL="https://github.com/wp-cli/wp-cli/releases/download/v${WP_CLI_VERSION}/wp-cli-${WP_CLI_VERSION}.phar"
WP_CLI_SHA256="${WORDPRESS_WP_CLI_SHA256:-a39021ac809530ea607580dbf93afbc46ba02f86b6cffd03de4b126ca53079f6}"
SCRIPT_START_EPOCH="$(date +%s)"

fail() {
  local reason="$1"
  echo "BOOTSTRAP_STATUS=FAILED reason=${reason}" >&2
  exit 1
}

require_env() {
  local key="$1"
  if [ -z "${!key:-}" ]; then
    fail "missing_env_${key}"
  fi
}

retry_step() {
  local label="$1"
  local attempt
  shift
  for attempt in 1 2 3; do
    check_global_timeout || fail "global_timeout"
    if "$@"; then
      return 0
    fi
    sleep $((2 ** attempt))
  done
  fail "step_failed_${label}"
}

check_global_timeout() {
  local now elapsed
  now="$(date +%s)"
  elapsed="$((now - SCRIPT_START_EPOCH))"
  if [ "${elapsed}" -ge "${GLOBAL_TIMEOUT_SECONDS}" ]; then
    return 1
  fi
  return 0
}

install_wp_cli() {
  if command -v wp >/dev/null 2>&1; then
    WP_CLI_BIN="$(command -v wp)"
    return 0
  fi

  if [ -x "${WP_CLI_BIN}" ]; then
    local current_checksum
    current_checksum="$(sha256sum "${WP_CLI_BIN}" | awk '{print $1}')"
    if [ "${current_checksum}" = "${WP_CLI_SHA256}" ]; then
      return 0
    fi
    rm -f "${WP_CLI_BIN}"
  fi

  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "${WP_CLI_URL}" -o "${WP_CLI_BIN}" || return 1
  else
    php -r "if (!copy('${WP_CLI_URL}', '${WP_CLI_BIN}')) { exit(1); }"
  fi

  if [ "$(sha256sum "${WP_CLI_BIN}" | awk '{print $1}')" != "${WP_CLI_SHA256}" ]; then
    rm -f "${WP_CLI_BIN}"
    return 1
  fi

  chmod 0755 "${WP_CLI_BIN}" || return 1
}

run_wp() {
  php "${WP_CLI_BIN}" --path=/var/www/html --url="${WORDPRESS_SITE_URL}" "$@"
}

wait_for_db() {
  local i
  local consecutive_successes=0
  for i in $(seq 1 "${MAX_GATE_ATTEMPTS}"); do
    check_global_timeout || return 1
    if php -r 'mysqli_report(MYSQLI_REPORT_OFF); $c=@new mysqli(getenv("WORDPRESS_DB_HOST"), getenv("WORDPRESS_DB_USER"), getenv("WORDPRESS_DB_PASSWORD"), getenv("WORDPRESS_DB_NAME")); if ($c && !$c->connect_errno) { $c->close(); exit(0);} exit(1);'; then
      consecutive_successes="$((consecutive_successes + 1))"
      if [ "${consecutive_successes}" -ge "${REQUIRED_CONSECUTIVE_SUCCESSES}" ]; then
        return 0
      fi
    else
      consecutive_successes=0
    fi
    sleep "${GATE_INTERVAL_SECONDS}"
  done
  return 1
}

wait_for_app() {
  local i code
  local consecutive_successes=0
  for i in $(seq 1 "${MAX_GATE_ATTEMPTS}"); do
    check_global_timeout || return 1
    code="$(curl --silent --output /dev/null --write-out "%{http_code}" --connect-timeout 5 --max-time 15 "http://wordpress/wp-login.php" || true)"
    if [ "${code}" = "200" ] || [ "${code}" = "302" ]; then
      consecutive_successes="$((consecutive_successes + 1))"
      if [ "${consecutive_successes}" -ge "${REQUIRED_CONSECUTIVE_SUCCESSES}" ]; then
        return 0
      fi
    else
      consecutive_successes=0
    fi
    sleep "${GATE_INTERVAL_SECONDS}"
  done
  return 1
}

ensure_page() {
  local slug="$1"
  local title="$2"
  local content="$3"
  local page_id

  page_id="$(run_wp post list --post_type=page --name="${slug}" --post_status=publish,draft,pending,private --orderby=ID --order=ASC --field=ID --format=ids | awk '{print $1}')"
  if [ -z "${page_id}" ]; then
    page_id="$(run_wp post create --post_type=page --post_status=publish --post_name="${slug}" --post_title="${title}" --post_content="${content}" --porcelain)"
  else
    run_wp post update "${page_id}" --post_title="${title}" --post_content="${content}" --post_status=publish >/dev/null
  fi

  run_wp post list --post_type=page --name="${slug}" --post_status=publish,draft,pending,private --orderby=ID --order=ASC --field=ID --format=ids |
    tr ' ' '\n' |
    awk 'NF' |
    awk -v keep_id="${page_id}" '$1 != keep_id {print $1}' |
    while read -r duplicate_id; do
      run_wp post delete "${duplicate_id}" --force >/dev/null
    done

  printf '%s' "${page_id}"
}

ensure_menu_item() {
  local menu_ref="$1"
  local page_id="$2"
  local item_ids
  local primary_id

  item_ids="$(run_wp menu item list "${menu_ref}" --fields=db_id,object,object_id --format=csv |
    awk -F, -v page_id="${page_id}" 'NR > 1 {gsub(/\r|"/, "", $0); if ($2 == "page" && $3 == page_id) print $1}')"

  if [ -z "${item_ids}" ]; then
    run_wp menu item add-post "${menu_ref}" "${page_id}" >/dev/null
    return 0
  fi

  primary_id="$(printf '%s\n' "${item_ids}" | awk 'NF {print; exit}')"
  if [ -n "${primary_id}" ]; then
    printf '%s\n' "${item_ids}" | awk 'NF' | awk -v keep_id="${primary_id}" '$1 != keep_id {print $1}' | while read -r duplicate_item_id; do
      run_wp post delete "${duplicate_item_id}" --force >/dev/null
    done
  fi
}

ensure_menu() {
  local menu_name="$1"
  local menu_id

  menu_id="$(run_wp menu list --format=csv --fields=term_id,name |
    awk -F, -v menu_name="${menu_name}" 'NR > 1 {gsub(/\r|"/, "", $0); if ($2 == menu_name) {print $1; exit}}')"
  if [ -z "${menu_id}" ]; then
    menu_id="$(run_wp menu create "${menu_name}" --porcelain)"
  fi

  printf '%s' "${menu_id}"
}

main() {
  check_global_timeout || fail "global_timeout"

  require_env WORDPRESS_DB_HOST
  require_env WORDPRESS_DB_NAME
  require_env WORDPRESS_DB_USER
  require_env WORDPRESS_DB_PASSWORD
  require_env WORDPRESS_SITE_URL
  require_env WORDPRESS_SITE_TITLE
  require_env WORDPRESS_ADMIN_USER
  require_env WORDPRESS_ADMIN_PASSWORD
  require_env WORDPRESS_ADMIN_EMAIL

  retry_step wp_cli install_wp_cli
  retry_step db_gate wait_for_db
  retry_step app_gate wait_for_app

  if ! run_wp core is-installed >/dev/null 2>&1; then
    retry_step install run_wp core install \
      --url="${WORDPRESS_SITE_URL}" \
      --title="${WORDPRESS_SITE_TITLE}" \
      --admin_user="${WORDPRESS_ADMIN_USER}" \
      --admin_password="${WORDPRESS_ADMIN_PASSWORD}" \
      --admin_email="${WORDPRESS_ADMIN_EMAIL}" \
      --skip-email
  fi

  if run_wp theme is-installed twentytwentyfour >/dev/null 2>&1; then
    retry_step activate_theme run_wp theme activate twentytwentyfour
  fi

  home_id="$(ensure_page "home" "Freedom in Your Hands" "Kosmos is your sovereign, open source cloud workplace.")"
  platform_id="$(ensure_page "platform" "Platform" "Kosmos combines collaboration, files, identity, and operations in one self-hosted platform.")"
  about_id="$(ensure_page "about" "About" "Built in Europe for teams that value openness, control, and digital resilience.")"

  retry_step front_page run_wp option update show_on_front page
  retry_step front_page_id run_wp option update page_on_front "${home_id}"

  menu_name="Kosmos Primary"
  menu_id="$(retry_step create_menu ensure_menu "${menu_name}")"

  menu_location="$(run_wp eval '$locations = get_registered_nav_menus(); if (isset($locations["primary"])) { echo "primary"; } elseif (!empty($locations)) { $keys = array_keys($locations); echo $keys[0]; }')"
  if [ -n "${menu_location}" ]; then
    retry_step menu_location run_wp menu location assign "${menu_id}" "${menu_location}"
  fi
  retry_step menu_item_home ensure_menu_item "${menu_id}" "${home_id}"
  retry_step menu_item_platform ensure_menu_item "${menu_id}" "${platform_id}"
  retry_step menu_item_about ensure_menu_item "${menu_id}" "${about_id}"

  retry_step sentinel run_wp option update kosmos_bootstrap_version "${BOOTSTRAP_VERSION}"

  echo "BOOTSTRAP_STATUS=OK version=${BOOTSTRAP_VERSION}"
}

main "$@"
