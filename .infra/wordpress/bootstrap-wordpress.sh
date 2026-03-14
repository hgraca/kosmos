#!/usr/bin/env bash
set -euo pipefail

MAX_GATE_ATTEMPTS=30
GATE_INTERVAL_SECONDS=5
REQUIRED_CONSECUTIVE_SUCCESSES=2
GLOBAL_TIMEOUT_SECONDS=600
BOOTSTRAP_VERSION="${WORDPRESS_BOOTSTRAP_VERSION:-4}"
WP_CLI_VERSION="${WORDPRESS_WP_CLI_VERSION:-2.11.0}"
WP_CLI_BIN="${WORDPRESS_WP_CLI_BIN:-/tmp/wp-${WP_CLI_VERSION}.phar}"
WP_CLI_URL="https://github.com/wp-cli/wp-cli/releases/download/v${WP_CLI_VERSION}/wp-cli-${WP_CLI_VERSION}.phar"
WP_CLI_SHA256="${WORDPRESS_WP_CLI_SHA256:-a39021ac809530ea607580dbf93afbc46ba02f86b6cffd03de4b126ca53079f6}"
SCRIPT_START_EPOCH="$(date +%s)"
BOOTSTRAP_ROOT="${WORDPRESS_BOOTSTRAP_ROOT:-/bootstrap}"
VENDOR_MANIFEST_PATH="${BOOTSTRAP_ROOT}/vendor/unibiz/manifest.env"
VENDOR_LICENSE_LEDGER_PATH="${BOOTSTRAP_ROOT}/vendor/licenses/unibiz-and-plugins.csv"
MANAGED_THEME_SLUG="${WORDPRESS_THEME_SLUG:-saas-software-technology}"
THEME_ARTIFACT_PATH="/tmp/managed-theme.zip"
SEED_CONTENT_DIR="${BOOTSTRAP_ROOT}/bootstrap/seed-content"
MANAGED_PAGE_SLUGS="home,platform,pricing,security,contact"
AUTHENTIK_BASE_URL="${AUTHENTIK_BASE_URL:-https://authentik.kosmos.local}"
AUTHENTIK_DASHBOARD_URL="${AUTHENTIK_DASHBOARD_URL:-${AUTHENTIK_BASE_URL}/if/user/#/}"
AUTHENTIK_WORDPRESS_APP_SLUG="${AUTHENTIK_WORDPRESS_APP_SLUG:-kosmos-wordpress}"
AUTHENTIK_REGISTRATION_URL="${AUTHENTIK_REGISTRATION_URL:-${AUTHENTIK_BASE_URL}/if/flow/default-enrollment-flow/}"
PROFILE_PAGE_SLUG="${WORDPRESS_PROFILE_PAGE_SLUG:-profile}"
REGISTER_PAGE_SLUG="${WORDPRESS_REGISTER_PAGE_SLUG:-register}"
WORDPRESS_MENU_PROFILE_URL="${WORDPRESS_MENU_PROFILE_URL:-}"
WORDPRESS_MENU_REGISTER_URL="${WORDPRESS_MENU_REGISTER_URL:-}"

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

is_allowed_spdx() {
  local spdx="$1"
  case "${spdx}" in
    GPL-2.0-or-later|GPL-3.0-or-later|MIT|BSD-2-Clause|BSD-3-Clause|Apache-2.0)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

require_manifest_field() {
  local key="$1"
  local value="${!key:-}"
  if [ -z "${value}" ]; then
    fail "missing_manifest_field_${key}"
  fi
}

validate_component_record() {
  local component="$1"
  local version="$2"
  local spdx="$3"
  local source_url="$4"

  if ! is_allowed_spdx "${spdx}"; then
    fail "forbidden_spdx_${component}"
  fi

  if [[ "${source_url}" != https://* ]]; then
    fail "invalid_source_url_${component}"
  fi

  if ! awk -F, -v component="${component}" -v version="${version}" -v spdx="${spdx}" -v source_url="${source_url}" '
    NR == 1 { next }
    {
      gsub(/\r/, "", $0)
      if ($1 == component && $2 == version && $3 == spdx && $4 == source_url) {
        found=1
      }
    }
    END { exit found ? 0 : 1 }
  ' "${VENDOR_LICENSE_LEDGER_PATH}"; then
    fail "missing_license_evidence_${component}"
  fi
}

verify_checksum() {
  local file_path="$1"
  local expected_sha256="$2"
  local actual_sha256

  actual_sha256="$(sha256sum "${file_path}" | awk '{print $1}')"
  if [ "${actual_sha256}" != "${expected_sha256}" ]; then
    fail "checksum_mismatch"
  fi
}

verify_foss_compliance() {
  if [ ! -f "${VENDOR_MANIFEST_PATH}" ]; then
    fail "missing_manifest"
  fi
  if [ ! -f "${VENDOR_LICENSE_LEDGER_PATH}" ]; then
    fail "missing_license_ledger"
  fi

  set -a
  # shellcheck disable=SC1090
  . "${VENDOR_MANIFEST_PATH}"
  set +a

  require_manifest_field THEME_VERSION
  require_manifest_field THEME_SOURCE_URL
  require_manifest_field THEME_ZIP_SHA256
  require_manifest_field THEME_LICENSE_SPDX

  validate_component_record "${MANAGED_THEME_SLUG}" "${THEME_VERSION}" "${THEME_LICENSE_SPDX}" "${THEME_SOURCE_URL}"

  if ! curl -fsSL "${THEME_SOURCE_URL}" -o "${THEME_ARTIFACT_PATH}"; then
    fail "managed_theme_download_failed"
  fi
  verify_checksum "${THEME_ARTIFACT_PATH}" "${THEME_ZIP_SHA256}"

  local declared_plugins
  declared_plugins="${DECLARED_PLUGINS:-}"
  if [ -n "${declared_plugins}" ]; then
    local slug token
    IFS=',' read -r -a token <<< "${declared_plugins}"
    for slug in "${token[@]}"; do
      slug="$(printf '%s' "${slug}" | xargs)"
      [ -z "${slug}" ] && continue
      local key_prefix upper
      upper="$(printf '%s' "${slug}" | tr '[:lower:]-' '[:upper:]_')"
      key_prefix="PLUGIN_${upper}"
      local version_var source_var checksum_var license_var
      version_var="${key_prefix}_VERSION"
      source_var="${key_prefix}_SOURCE_URL"
      checksum_var="${key_prefix}_ZIP_SHA256"
      license_var="${key_prefix}_LICENSE_SPDX"
      require_manifest_field "${version_var}"
      require_manifest_field "${source_var}"
      require_manifest_field "${checksum_var}"
      require_manifest_field "${license_var}"
      validate_component_record "${slug}" "${!version_var}" "${!license_var}" "${!source_var}"
    done
  fi
}

ensure_managed_theme() {
  retry_step managed_theme_install run_wp theme install "${THEME_ARTIFACT_PATH}" --force

  local installed_version
  installed_version="$(run_wp theme get "${MANAGED_THEME_SLUG}" --field=version)"
  if [ "${installed_version}" != "${THEME_VERSION}" ]; then
    fail "managed_theme_version_mismatch"
  fi
}

ensure_default_navigation_menu() {
  run_wp eval '
    $menus = wp_get_nav_menus();
    if (!is_array($menus) || count($menus) === 0) {
      $created_menu_id = wp_create_nav_menu("Primary Navigation");
      if (is_wp_error($created_menu_id) || (int) $created_menu_id <= 0) {
        fwrite(STDERR, "default_nav_menu_create_failed\n");
        exit(1);
      }
      $menus = wp_get_nav_menus();
    }

    if (!is_array($menus) || count($menus) === 0) {
      fwrite(STDERR, "default_nav_menu_missing\n");
      exit(1);
    }
  '
}

ensure_managed_navigation_menu_items() {
  if [ -z "${sample_page_id:-}" ] || [ -z "${platform_id:-}" ] || [ -z "${pricing_id:-}" ] || [ -z "${security_id:-}" ] || [ -z "${contact_id:-}" ] || [ -z "${profile_page_id:-}" ]; then
    fail "missing_menu_page_ids"
  fi

  KOSMOS_SAMPLE_PAGE_ID="${sample_page_id}" KOSMOS_PLATFORM_PAGE_ID="${platform_id}" KOSMOS_PRICING_PAGE_ID="${pricing_id}" KOSMOS_SECURITY_PAGE_ID="${security_id}" KOSMOS_CONTACT_PAGE_ID="${contact_id}" KOSMOS_PROFILE_PAGE_ID="${profile_page_id}" run_wp eval '
    $menu_name = "Primary Navigation";
    $menu = wp_get_nav_menu_object($menu_name);
    if (!$menu) {
      $menu_id = wp_create_nav_menu($menu_name);
      if (is_wp_error($menu_id) || (int) $menu_id <= 0) {
        fwrite(STDERR, "managed_nav_menu_create_failed\n");
        exit(1);
      }
      $menu = wp_get_nav_menu_object((int) $menu_id);
    }

    if (!$menu || (int) ($menu->term_id ?? 0) <= 0) {
      fwrite(STDERR, "managed_nav_menu_missing\n");
      exit(1);
    }

    $menu_id = (int) $menu->term_id;
    $desired_items = [
      [
        "key" => "sample_page",
        "kind" => "page",
        "title" => "Sample Page",
        "object_id" => (int) getenv("KOSMOS_SAMPLE_PAGE_ID"),
      ],
      [
        "key" => "platform",
        "kind" => "page",
        "title" => "Platform",
        "object_id" => (int) getenv("KOSMOS_PLATFORM_PAGE_ID"),
      ],
      [
        "key" => "pricing",
        "kind" => "page",
        "title" => "Pricing",
        "object_id" => (int) getenv("KOSMOS_PRICING_PAGE_ID"),
      ],
      [
        "key" => "security",
        "kind" => "page",
        "title" => "Security",
        "object_id" => (int) getenv("KOSMOS_SECURITY_PAGE_ID"),
      ],
      [
        "key" => "contact",
        "kind" => "page",
        "title" => "Contact",
        "object_id" => (int) getenv("KOSMOS_CONTACT_PAGE_ID"),
      ],
      [
        "key" => "account",
        "kind" => "custom",
        "title" => "Account",
        "url" => "#kosmos-account#",
      ],
      [
        "key" => "user",
        "parent_key" => "account",
        "kind" => "custom",
        "title" => "User",
        "url" => "#loginpress-username#",
      ],
      [
        "key" => "profile",
        "parent_key" => "account",
        "kind" => "custom",
        "title" => "Dashboard",
        "url" => "#loginpress-profile#",
      ],
      [
        "key" => "login_logout",
        "parent_key" => "account",
        "kind" => "custom",
        "title" => "Login | Logout",
        "url" => "#kosmos-login-logout#",
      ],
      [
        "key" => "register",
        "parent_key" => "account",
        "kind" => "custom",
        "title" => "Register",
        "url" => "#loginpress-register#",
      ],
    ];

    $existing_items = get_posts([
      "post_type" => "nav_menu_item",
      "post_status" => "publish",
      "numberposts" => 100,
      "tax_query" => [[
        "taxonomy" => "nav_menu",
        "field" => "term_id",
        "terms" => [$menu_id],
      ]],
    ]);
    if (!is_array($existing_items)) {
      $existing_items = [];
    }

    $by_page = [];
    $by_custom = [];
    foreach ($existing_items as $item) {
      $item_id = (int) ($item->ID ?? 0);
      if ($item_id <= 0) {
        continue;
      }
      $item_type = (string) get_post_meta($item_id, "_menu_item_type", true);
      $item_object = (string) get_post_meta($item_id, "_menu_item_object", true);
      if ($item_type === "post_type" && $item_object === "page") {
        $by_page[(int) get_post_meta($item_id, "_menu_item_object_id", true)] = $item;
        continue;
      }
      if ($item_type === "custom") {
        $item_url = (string) get_post_meta($item_id, "_menu_item_url", true);
        if ($item_url !== "") {
          $by_custom[$item_url] = $item;
        }
      }
    }

    $keep_ids = [];
    $menu_item_ids_by_key = [];
    $position = 1;
    foreach ($desired_items as $item_spec) {
      $parent_id = 0;
      $parent_key = (string) ($item_spec["parent_key"] ?? "");
      if ($parent_key !== "") {
        $parent_id = (int) ($menu_item_ids_by_key[$parent_key] ?? 0);
        if ($parent_id <= 0) {
          fwrite(STDERR, "managed_nav_menu_parent_missing\n");
          exit(1);
        }
      }

      if (($item_spec["kind"] ?? "") === "page") {
        $object_id = (int) ($item_spec["object_id"] ?? 0);
        if ($object_id <= 0) {
          fwrite(STDERR, "managed_nav_menu_invalid_page_id\n");
          exit(1);
        }
        $existing = $by_page[$object_id] ?? null;
        $existing_id = (int) ($existing->ID ?? 0);
        $menu_item_id = wp_update_nav_menu_item($menu_id, $existing_id, [
          "menu-item-object-id" => $object_id,
          "menu-item-object" => "page",
          "menu-item-type" => "post_type",
          "menu-item-status" => "publish",
          "menu-item-title" => (string) $item_spec["title"],
          "menu-item-position" => $position,
          "menu-item-parent-id" => $parent_id,
        ]);
      } else {
        $title = (string) ($item_spec["title"] ?? "");
        $url = (string) ($item_spec["url"] ?? "");
        if ($title === "" || $url === "") {
          fwrite(STDERR, "managed_nav_menu_invalid_custom_item\n");
          exit(1);
        }
        $existing = $by_custom[$url] ?? null;
        $existing_id = (int) ($existing->ID ?? 0);
        $menu_item_id = wp_update_nav_menu_item($menu_id, $existing_id, [
          "menu-item-title" => $title,
          "menu-item-url" => $url,
          "menu-item-type" => "custom",
          "menu-item-status" => "publish",
          "menu-item-position" => $position,
          "menu-item-parent-id" => $parent_id,
        ]);
      }

      if (is_wp_error($menu_item_id) || (int) $menu_item_id <= 0) {
        fwrite(STDERR, "managed_nav_menu_item_update_failed\n");
        exit(1);
      }
      $keep_ids[(int) $menu_item_id] = true;
      $item_key = (string) ($item_spec["key"] ?? "");
      if ($item_key !== "") {
        $menu_item_ids_by_key[$item_key] = (int) $menu_item_id;
      }
      $position++;
    }

    $locations = get_theme_mod("nav_menu_locations");
    if (!is_array($locations)) {
      $locations = [];
    }
    $locations["primary"] = $menu_id;
    set_theme_mod("nav_menu_locations", $locations);

    foreach ($existing_items as $item) {
      $item_id = (int) ($item->ID ?? 0);
      if ($item_id > 0 && !isset($keep_ids[$item_id])) {
        wp_delete_post($item_id, true);
      }
    }
  '
}

configure_menu_placeholder_url_map() {
  if [ -z "${profile_page_id:-}" ] || [ -z "${register_page_id:-}" ]; then
    fail "missing_menu_page_ids"
  fi

  KOSMOS_PROFILE_PAGE_ID="${profile_page_id}" KOSMOS_REGISTER_PAGE_ID="${register_page_id}" KOSMOS_WORDPRESS_MENU_PROFILE_URL="${WORDPRESS_MENU_PROFILE_URL}" KOSMOS_WORDPRESS_MENU_REGISTER_URL="${WORDPRESS_MENU_REGISTER_URL}" KOSMOS_AUTHENTIK_REGISTRATION_URL="${AUTHENTIK_REGISTRATION_URL}" KOSMOS_AUTHENTIK_DASHBOARD_URL="${AUTHENTIK_DASHBOARD_URL}" run_wp eval '
    $profile_page_id = (int) getenv("KOSMOS_PROFILE_PAGE_ID");
    $fallback_user_url = $profile_page_id > 0 ? (string) get_permalink($profile_page_id) : home_url("/profile/");
    $register_page_id = (int) getenv("KOSMOS_REGISTER_PAGE_ID");
    $fallback_register_url = $register_page_id > 0 ? (string) get_permalink($register_page_id) : home_url("/register/");

    $configured_dashboard_url = trim((string) getenv("KOSMOS_AUTHENTIK_DASHBOARD_URL"));
    $fallback_profile_url = $configured_dashboard_url !== "" ? $configured_dashboard_url : home_url("/");

    $configured_profile_url = trim((string) getenv("KOSMOS_WORDPRESS_MENU_PROFILE_URL"));
    if ($configured_profile_url === "") {
      $configured_profile_url = $fallback_profile_url;
    }
    $profile_url = esc_url_raw($configured_profile_url);
    if ($profile_url === "") {
      fwrite(STDERR, "invalid_menu_profile_url\n");
      exit(1);
    }

    $configured_register_url = trim((string) getenv("KOSMOS_WORDPRESS_MENU_REGISTER_URL"));
    $legacy_registration_url = trim((string) getenv("KOSMOS_AUTHENTIK_REGISTRATION_URL"));
    if ($configured_register_url !== "" && $legacy_registration_url !== "" && trailingslashit($configured_register_url) === trailingslashit($legacy_registration_url)) {
      $configured_register_url = "";
    }
    if ($configured_register_url === "") {
      $configured_register_url = $fallback_register_url;
    }
    $register_url = esc_url_raw($configured_register_url);
    if ($register_url === "") {
      fwrite(STDERR, "invalid_menu_register_url\n");
      exit(1);
    }

    update_option("kosmos_menu_placeholder_url_map", [
      "#loginpress-username#" => esc_url_raw($fallback_user_url),
      "#loginpress-profile#" => $profile_url,
      "#loginpress-register#" => $register_url,
    ], false);
  '
}

ensure_required_plugins() {
  local declared_plugins
  local managed_plugin_files=()
  declared_plugins="${DECLARED_PLUGINS:-}"
  if [ -n "${declared_plugins}" ]; then
    local slug
    local token
    IFS=',' read -r -a token <<< "${declared_plugins}"
    for slug in "${token[@]}"; do
      slug="$(printf '%s' "${slug}" | xargs)"
      [ -z "${slug}" ] && continue

      local upper key_prefix
      upper="$(printf '%s' "${slug}" | tr '[:lower:]-' '[:upper:]_')"
      key_prefix="PLUGIN_${upper}"

      local version_var source_var checksum_var
      version_var="${key_prefix}_VERSION"
      source_var="${key_prefix}_SOURCE_URL"
      checksum_var="${key_prefix}_ZIP_SHA256"

      local plugin_artifact_path plugin_file installed_version
      plugin_artifact_path="/tmp/plugin-${slug}.zip"
      curl -fsSL "${!source_var}" -o "${plugin_artifact_path}" || fail "plugin_download_failed_${slug}"
      verify_checksum "${plugin_artifact_path}" "${!checksum_var}"

      retry_step "plugin_install_${slug}" run_wp plugin install "${plugin_artifact_path}" --force

      if [ "${slug}" = "openid-connect-generic" ]; then
        plugin_file="$(run_wp eval '
          require_once ABSPATH . "wp-admin/includes/plugin.php";
          foreach (get_plugins() as $plugin_file => $plugin_meta) {
            if (basename($plugin_file) === "openid-connect-generic.php") {
              echo $plugin_file;
              exit(0);
            }
          }
          exit(1);
        ')" || fail "plugin_not_discovered_${slug}"
      else
        plugin_file="$(KOSMOS_PLUGIN_SLUG="${slug}" run_wp eval '
          require_once ABSPATH . "wp-admin/includes/plugin.php";
          $slug = (string) getenv("KOSMOS_PLUGIN_SLUG");
          foreach (get_plugins() as $plugin_file => $plugin_meta) {
            if (str_starts_with($plugin_file, $slug . "/")) {
              echo $plugin_file;
              exit(0);
            }
          }
          exit(1);
        ')" || fail "plugin_not_discovered_${slug}"
      fi

      retry_step "plugin_activate_${slug}" run_wp plugin activate "${plugin_file}"

      installed_version="$(KOSMOS_PLUGIN_FILE="${plugin_file}" run_wp eval '
        require_once ABSPATH . "wp-admin/includes/plugin.php";
        $plugin_file = (string) getenv("KOSMOS_PLUGIN_FILE");
        $plugins = get_plugins();
        if (!isset($plugins[$plugin_file])) {
          exit(1);
        }
        echo (string) ($plugins[$plugin_file]["Version"] ?? "");
      ')" || fail "plugin_version_unavailable_${slug}"

      if [ "${installed_version}" != "${!version_var}" ]; then
        fail "plugin_version_mismatch_${slug}"
      fi

      managed_plugin_files+=("${plugin_file}")

      if [ "${slug}" = "openid-connect-generic" ]; then
        configure_openid_connect_generic_plugin
      fi
    done
  fi

  run_wp plugin deactivate akismet hello --quiet >/dev/null 2>&1 || true

  local managed_plugin_files_csv
  managed_plugin_files_csv="$(IFS=,; printf '%s' "${managed_plugin_files[*]:-}")"
  KOSMOS_MANAGED_PLUGIN_FILES="${managed_plugin_files_csv}" run_wp eval '
    require_once ABSPATH . "wp-admin/includes/plugin.php";

    $active_plugins = get_option("active_plugins", []);
    if (!is_array($active_plugins)) {
      $active_plugins = [];
    }

    $managed = array_values(array_filter(array_map("trim", explode(",", (string) getenv("KOSMOS_MANAGED_PLUGIN_FILES")))));
    $managed_lookup = array_fill_keys($managed, true);

    foreach ($active_plugins as $plugin_file) {
      if (!isset($managed_lookup[$plugin_file])) {
        fwrite(STDERR, "unexpected active plugin: " . $plugin_file . "\n");
        exit(1);
      }
    }

    foreach ($managed as $plugin_file) {
      if (!is_plugin_active($plugin_file)) {
        fwrite(STDERR, "managed plugin must be active: " . $plugin_file . "\n");
        exit(1);
      }
    }

    foreach (["akismet/akismet.php", "hello.php"] as $bundled_plugin) {
      if (is_plugin_active($bundled_plugin)) {
        fwrite(STDERR, "bundled plugin must be inactive: " . $bundled_plugin . "\n");
        exit(1);
      }
    }
  '
}

configure_openid_connect_generic_plugin() {
  require_env AUTHENTIK_WORDPRESS_CLIENT_ID
  require_env AUTHENTIK_WORDPRESS_CLIENT_SECRET

  KOSMOS_AUTHENTIK_BASE_URL="${AUTHENTIK_BASE_URL}" KOSMOS_AUTHENTIK_WORDPRESS_APP_SLUG="${AUTHENTIK_WORDPRESS_APP_SLUG}" run_wp eval '
    $authentik_base_url = rtrim((string) getenv("KOSMOS_AUTHENTIK_BASE_URL"), "/");
    $wordpress_app_slug = trim((string) getenv("KOSMOS_AUTHENTIK_WORDPRESS_APP_SLUG"));
    if ($authentik_base_url === "" || $wordpress_app_slug === "") {
      fwrite(STDERR, "openid_connect_generic_invalid_authentik_configuration\n");
      exit(1);
    }

    $settings = get_option("openid_connect_generic_settings", []);
    if (!is_array($settings)) {
      $settings = [];
    }

    $settings["login_type"] = "button";
    $settings["client_id"] = (string) getenv("AUTHENTIK_WORDPRESS_CLIENT_ID");
    $settings["client_secret"] = (string) getenv("AUTHENTIK_WORDPRESS_CLIENT_SECRET");
    $settings["scope"] = "openid profile email";
    $settings["endpoint_login"] = $authentik_base_url . "/application/o/authorize/";
    $settings["endpoint_userinfo"] = $authentik_base_url . "/application/o/userinfo/";
    $settings["endpoint_token"] = $authentik_base_url . "/application/o/token/";
    $settings["endpoint_end_session"] = $authentik_base_url . "/application/o/" . $wordpress_app_slug . "/end-session/";
    $settings["endpoint_jwks"] = $authentik_base_url . "/application/o/" . $wordpress_app_slug . "/jwks/";
    $settings["issuer"] = $authentik_base_url . "/application/o/" . $wordpress_app_slug . "/";
    $settings["identity_key"] = "preferred_username";
    $settings["nickname_key"] = "preferred_username";
    $settings["email_format"] = "{email}";
    $settings["enforce_privacy"] = 0;
    $settings["alternate_redirect_uri"] = 0;
    $settings["create_if_does_not_exist"] = 1;
    $settings["link_existing_users"] = 1;
    $settings["redirect_on_logout"] = 1;
    $settings["redirect_user_back"] = 0;

    update_option("openid_connect_generic_settings", $settings, false);
  '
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

read_template_field() {
  local template_file="$1"
  local field_name="$2"
  php -r '
    $file = $argv[1] ?? "";
    $field = $argv[2] ?? "";
    $decoded = json_decode((string) @file_get_contents($file), true);
    if (!is_array($decoded) || !array_key_exists($field, $decoded)) {
      exit(1);
    }
    $value = $decoded[$field];
    if (!is_string($value)) {
      exit(1);
    }
    echo $value;
  ' "${template_file}" "${field_name}"
}

ensure_page_from_template() {
  local slug="$1"
  local template_file="$2"
  local title
  local content

  if [ ! -f "${template_file}" ]; then
    fail "missing_template_${slug}"
  fi

  title="$(read_template_field "${template_file}" title)" || fail "invalid_template_title_${slug}"
  content="$(read_template_field "${template_file}" content)" || fail "invalid_template_content_${slug}"

  ensure_page "${slug}" "${title}" "${content}"
}

ensure_authentik_mu_plugin() {
  local mu_plugins_dir="/var/www/html/wp-content/mu-plugins"
  local plugin_path="${mu_plugins_dir}/kosmos-authentik-sso.php"

  mkdir -p "${mu_plugins_dir}"
  cat >"${plugin_path}" <<'PHP'
<?php
if (!defined('ABSPATH')) {
    exit;
}

function kosmos_authentik_get_header_value($name) {
    $normalized = strtoupper(str_replace('-', '_', $name));
    $candidates = [
        'HTTP_' . $normalized,
        $normalized,
        'REDIRECT_HTTP_' . $normalized,
        'REDIRECT_' . $normalized,
    ];

    foreach ($candidates as $candidate) {
        $value = $_SERVER[$candidate] ?? '';
        if (is_string($value) && trim($value) !== '') {
            return trim($value);
        }
    }

    if (function_exists('getallheaders')) {
        foreach (getallheaders() as $header_name => $header_value) {
            if (strcasecmp($header_name, $name) === 0 && is_string($header_value) && trim($header_value) !== '') {
                return trim($header_value);
            }
        }
    }

    return '';
}

function kosmos_authentik_is_admin_request() {
    if (defined('WP_CLI') && WP_CLI) {
        return false;
    }
    $request_uri = $_SERVER['REQUEST_URI'] ?? '';
    return str_starts_with($request_uri, '/wp-admin') || str_starts_with($request_uri, '/wp-login.php');
}

function kosmos_authentik_resolve_user_id() {
    if (!kosmos_authentik_is_admin_request()) {
        return 0;
    }

    $header_username = sanitize_user((string) kosmos_authentik_get_header_value('X-Authentik-Username'), true);
    $header_email = sanitize_email((string) kosmos_authentik_get_header_value('X-Authentik-Email'));
    $header_uid = sanitize_user((string) kosmos_authentik_get_header_value('X-Authentik-Uid'), true);
    $header_remote_user = sanitize_user((string) ($_SERVER['REMOTE_USER'] ?? $_SERVER['REDIRECT_REMOTE_USER'] ?? ''), true);
    $auth_marker = strtolower((string) kosmos_authentik_get_header_value('X-Kosmos-Authentik-Authenticated'));
    $is_trusted_authentik_request = in_array($auth_marker, ['1', 'true', 'yes'], true);

    if (!$is_trusted_authentik_request && $header_username === '' && $header_email === '' && $header_uid === '' && $header_remote_user === '') {
        return 0;
    }

    $login = $header_username;
    if ($login === '' && $header_remote_user !== '') {
        $login = $header_remote_user;
    }
    if ($login === '' && $header_uid !== '') {
        $login = $header_uid;
    }
    if ($login === '' && $header_email !== '') {
      $email_login = strstr($header_email, '@', true);
      $login = sanitize_user((string) $email_login, true);
    }
    if ($login === '' && $is_trusted_authentik_request) {
        $fallback_username = sanitize_user((string) (getenv('KOSMOS_SSO_USER') ?: ''), true);
        $fallback_email = sanitize_email((string) (getenv('KOSMOS_SSO_EMAIL') ?: ''));
        if ($fallback_username !== '') {
            $login = $fallback_username;
        } elseif ($fallback_email !== '') {
            $email_login = strstr($fallback_email, '@', true);
            $login = sanitize_user((string) $email_login, true);
            if ($header_email === '') {
                $header_email = $fallback_email;
            }
        }
    }
    if ($login === '') {
        return 0;
    }

    $wp_user = get_user_by('login', $login);
    if (!$wp_user && $header_email !== '') {
        $wp_user = get_user_by('email', $header_email);
    }

    if (!$wp_user) {
        $generated_email = $header_email !== '' ? $header_email : sprintf('%s@users.kosmos.local', $login);
        $created_user_id = wp_create_user($login, wp_generate_password(64, true, true), $generated_email);
        if (is_wp_error($created_user_id)) {
            return 0;
        }
        $wp_user = get_user_by('id', (int) $created_user_id);
        if (!$wp_user) {
            return 0;
        }
        $wp_user->set_role('subscriber');
    }

    return (int) $wp_user->ID;
}

add_action('init', static function () {
  $resolved_user_id = kosmos_authentik_resolve_user_id();
  if ($resolved_user_id <= 0) {
      return;
  }

  if ((int) get_current_user_id() !== $resolved_user_id) {
      wp_set_current_user($resolved_user_id);
  }

  $logged_in_cookie_user_id = (int) wp_validate_auth_cookie('', 'logged_in');
  if ($logged_in_cookie_user_id !== $resolved_user_id) {
      wp_set_auth_cookie($resolved_user_id, true, is_ssl());
  }
}, 0);

add_action('login_init', static function () {
    $resolved_user_id = kosmos_authentik_resolve_user_id();
    if ($resolved_user_id <= 0) {
        return;
    }

    wp_set_current_user($resolved_user_id);
    wp_set_auth_cookie($resolved_user_id, true, is_ssl());

    $redirect_target = admin_url();
    if (isset($_REQUEST['redirect_to'])) {
        $requested_redirect = wp_unslash((string) $_REQUEST['redirect_to']);
        $redirect_target = wp_validate_redirect($requested_redirect, admin_url());
    }

    wp_safe_redirect($redirect_target);
    exit;
}, 0);

add_filter('determine_current_user', static function ($user_id) {
    if (!empty($user_id)) {
        return $user_id;
    }

    $resolved_user_id = kosmos_authentik_resolve_user_id();
    if ($resolved_user_id > 0) {
        return $resolved_user_id;
    }

    return $user_id;
}, 20);

function kosmos_authentik_action_query_key() {
    return 'kosmos_authentik_action';
}

function kosmos_authentik_notice_cookie_key() {
    return 'kosmos_authentik_notice';
}

function kosmos_authentik_is_profile_page_request() {
    return function_exists('is_page') && is_page('profile');
}

function kosmos_authentik_is_register_page_request() {
    return function_exists('is_page') && is_page('register');
}

function kosmos_authentik_profile_url() {
    return home_url('/profile/');
}

function kosmos_authentik_register_url() {
    return home_url('/register/');
}

function kosmos_authentik_frontpage_url() {
    return 'https://www.kosmos.local';
}

function kosmos_authentik_dashboard_url() {
    return 'https://authentik.kosmos.local/if/user/#/';
}

function kosmos_authentik_notice_messages() {
    return [
        'logged-out' => 'You have been signed out of WordPress and connected apps.',
        'auth-recovery' => 'We could not complete authentication. Please try again from the Account menu.',
    ];
}

function kosmos_authentik_set_notice_cookie($notice_key) {
    $messages = kosmos_authentik_notice_messages();
    if (!is_string($notice_key) || !isset($messages[$notice_key])) {
        return;
    }

    setcookie(kosmos_authentik_notice_cookie_key(), $notice_key, [
        'expires' => time() + 180,
        'path' => '/',
        'secure' => is_ssl(),
        'httponly' => true,
        'samesite' => 'Lax',
    ]);
    $_COOKIE[kosmos_authentik_notice_cookie_key()] = $notice_key;
}

function kosmos_authentik_clear_notice_cookie() {
    setcookie(kosmos_authentik_notice_cookie_key(), '', [
        'expires' => time() - 3600,
        'path' => '/',
        'secure' => is_ssl(),
        'httponly' => true,
        'samesite' => 'Lax',
    ]);
    unset($_COOKIE[kosmos_authentik_notice_cookie_key()]);
}

function kosmos_authentik_notice_from_cookie() {
    $raw_notice = sanitize_key((string) ($_COOKIE[kosmos_authentik_notice_cookie_key()] ?? ''));
    if ($raw_notice === '') {
        return '';
    }

    $messages = kosmos_authentik_notice_messages();
    if (!isset($messages[$raw_notice])) {
        return '';
    }

    return $raw_notice;
}

function kosmos_authentik_menu_placeholder_url_map() {
    $defaults = [
        '#loginpress-username#' => kosmos_authentik_profile_url(),
        '#loginpress-profile#' => kosmos_authentik_dashboard_url(),
        '#loginpress-register#' => kosmos_authentik_register_url(),
    ];

    $stored = get_option('kosmos_menu_placeholder_url_map', []);
    if (!is_array($stored)) {
        $stored = [];
    }

    foreach ($defaults as $placeholder => $fallback) {
        $candidate = trim((string) ($stored[$placeholder] ?? ''));
        $sanitized = $candidate !== '' ? esc_url_raw($candidate) : '';
        if ($sanitized === '' && $fallback !== '') {
            $sanitized = esc_url_raw($fallback);
        }
        $stored[$placeholder] = $sanitized;
    }

    return $stored;
}

function kosmos_authentik_login_action_url() {
    return add_query_arg([kosmos_authentik_action_query_key() => 'login'], home_url('/'));
}

function kosmos_authentik_logout_action_url() {
    return add_query_arg([kosmos_authentik_action_query_key() => 'logout'], home_url('/'));
}

function kosmos_authentik_login_redirect_url() {
    $target = esc_url_raw(kosmos_authentik_dashboard_url());
    if ($target === '') {
        return '';
    }

    return admin_url('admin-ajax.php?action=openid-connect-authorize') . '&redirect_to=' . rawurlencode($target);
}

function kosmos_authentik_logout_redirect_url() {
    $settings = get_option('openid_connect_generic_settings', []);
    if (!is_array($settings)) {
        $settings = [];
    }
    $end_session_url = (string) ($settings['endpoint_end_session'] ?? '');
    if ($end_session_url === '') {
        return '';
    }

    $separator = str_contains($end_session_url, '?') ? '&' : '?';
    return $end_session_url . $separator . 'next=' . rawurlencode(kosmos_authentik_frontpage_url());
}

function kosmos_authentik_render_notice() {
    if (defined('WP_CLI') && WP_CLI) {
        return;
    }

    $notice_key = kosmos_authentik_notice_from_cookie();
    if ($notice_key === '') {
        return;
    }

    $messages = kosmos_authentik_notice_messages();
    $message = (string) ($messages[$notice_key] ?? '');
    kosmos_authentik_clear_notice_cookie();
    if ($message === '') {
        return;
    }

    echo '<div class="kosmos-auth-notice" role="status" aria-live="polite"><p>' . esc_html($message) . '</p></div>';
}

function kosmos_authentik_render_frontend_styles() {
    if (defined('WP_CLI') && WP_CLI) {
        return;
    }

    if (!is_front_page() && !kosmos_authentik_is_profile_page_request() && !kosmos_authentik_is_register_page_request()) {
        return;
    }

    echo '<style id="kosmos-authentik-frontend-styles">'
      . '.kosmos-auth-notice,.kosmos-profile-page{max-width:780px;margin:1.5rem auto;padding:0 1rem;}'
      . '.kosmos-auth-notice p{margin:0;padding:.875rem 1rem;border:1px solid #85a4c3;border-radius:6px;background:#eaf3fb;color:#143a59;font-size:1rem;line-height:1.5;}'
      . '.kosmos-profile-card{padding:1.5rem;border:1px solid #d7e4f0;border-radius:8px;background:#fff;box-shadow:0 8px 24px rgba(15,32,54,.08);}'
      . '.kosmos-profile-title{margin:0 0 1rem;font-size:1.9rem;line-height:1.2;color:#0f2136;}'
      . '.kosmos-profile-intro{margin:0 0 1.25rem;color:#3e4e5e;line-height:1.6;}'
      . '.kosmos-form-notice{margin:0 0 1rem;padding:.75rem .9rem;border-radius:6px;border:1px solid transparent;font-size:1rem;line-height:1.5;}'
      . '.kosmos-form-notice--success{border-color:#93d6ae;background:#edf9f2;color:#14522f;}'
      . '.kosmos-form-notice--error{border-color:#e7a3a8;background:#fdf1f2;color:#7b1e28;}'
      . '.kosmos-form-notice ul{margin:.25rem 0 0 1.2rem;}'
      . '.kosmos-profile-form{display:grid;gap:.9rem;}'
      . '.kosmos-profile-form-row{margin:0;}'
      . '.kosmos-profile-form label{display:block;margin:0 0 .3rem;font-weight:600;color:#1b2734;}'
      . '.kosmos-profile-form input{display:block;width:100%;padding:.6rem .7rem;border:1px solid #b8cbdf;border-radius:6px;background:#fff;color:#1b2734;line-height:1.4;}'
      . '.kosmos-profile-form input[readonly]{background:#f6f9fc;color:#5b6c7d;}'
      . '.kosmos-profile-form input:disabled{background:#eef3f8;color:#6d7f91;cursor:not-allowed;}'
      . '.kosmos-profile-form input:focus-visible,.kosmos-profile-form button:focus-visible{outline:3px solid #0f6cbf;outline-offset:2px;border-color:#0f6cbf;}'
      . '.kosmos-profile-form input[aria-invalid="true"]{border-color:#ca3b4a;background:#fff7f8;}'
      . '.kosmos-profile-form__actions{margin:0;}'
      . '.kosmos-profile-form button{display:inline-flex;align-items:center;justify-content:center;padding:.65rem 1.2rem;border:1px solid #0f6cbf;border-radius:6px;background:#0f6cbf;color:#fff;font-weight:600;line-height:1.2;cursor:pointer;}'
      . '.kosmos-profile-form button:hover{background:#0d5ca3;border-color:#0d5ca3;}'
      . '.kosmos-profile-form button:disabled{background:#9cb8d2;border-color:#9cb8d2;cursor:not-allowed;}'
      . '@media (max-width: 640px){.kosmos-auth-notice,.kosmos-profile-page{padding:0 .85rem;}.kosmos-profile-card{padding:1rem;}.kosmos-profile-title{font-size:1.6rem;}}'
      . '</style>';
}

add_action('init', static function () {
    if (defined('WP_CLI') && WP_CLI) {
        return;
    }

    $action = isset($_GET[kosmos_authentik_action_query_key()]) ? sanitize_key(wp_unslash((string) $_GET[kosmos_authentik_action_query_key()])) : '';
    if ($action === '') {
        return;
    }

    if ($action === 'login') {
        $redirect_target = kosmos_authentik_login_redirect_url();
        if ($redirect_target === '') {
            kosmos_authentik_set_notice_cookie('auth-recovery');
            wp_safe_redirect(kosmos_authentik_frontpage_url());
            exit;
        }

        wp_safe_redirect($redirect_target);
        exit;
    }

    if ($action === 'logout') {
        $nonce = isset($_GET['_wpnonce']) ? sanitize_text_field(wp_unslash((string) $_GET['_wpnonce'])) : '';
        if (!wp_verify_nonce($nonce, 'kosmos_authentik_logout')) {
            kosmos_authentik_set_notice_cookie('auth-recovery');
            wp_safe_redirect(kosmos_authentik_frontpage_url());
            exit;
        }

        if (is_user_logged_in()) {
            wp_logout();
        }

        $logout_target = kosmos_authentik_logout_redirect_url();
        if ($logout_target === '') {
            kosmos_authentik_set_notice_cookie('auth-recovery');
            wp_safe_redirect(kosmos_authentik_frontpage_url());
            exit;
        }

        kosmos_authentik_set_notice_cookie('logged-out');
        wp_redirect($logout_target);
        exit;
    }
}, 1);

add_action('wp_body_open', 'kosmos_authentik_render_notice', 5);
add_action('wp_head', 'kosmos_authentik_render_frontend_styles', 20);

add_action('template_redirect', static function () {
    if (!kosmos_authentik_is_profile_page_request() || is_user_logged_in()) {
        return;
    }

    wp_safe_redirect(kosmos_authentik_login_action_url());
    exit;
}, 1);

add_filter('wp_nav_menu_objects', static function ($items) {
    if (!is_array($items)) {
        return $items;
    }

    $login_url = kosmos_authentik_login_action_url();
    $logout_url = wp_nonce_url(kosmos_authentik_logout_action_url(), 'kosmos_authentik_logout');
    $placeholder_url_map = kosmos_authentik_menu_placeholder_url_map();

    foreach ($items as $item) {
        if (!is_object($item)) {
            continue;
        }
        $item_url = (string) ($item->url ?? '');
        $item_id = (int) ($item->ID ?? 0);
        $stored_item_url = $item_id > 0 ? (string) get_post_meta($item_id, '_menu_item_url', true) : '';
        if ($item_url === '#kosmos-login-logout#') {
            if (is_user_logged_in()) {
                $item->title = 'Logout';
                $item->url = $logout_url;
            } else {
                $item->title = 'Login';
                $item->url = $login_url;
            }
            continue;
        }
        $placeholder_key = '';
        if (isset($placeholder_url_map[$item_url])) {
            $placeholder_key = $item_url;
        } elseif (isset($placeholder_url_map[$stored_item_url])) {
            $placeholder_key = $stored_item_url;
        }
        if ($placeholder_key !== '') {
            $resolved_url = (string) ($placeholder_url_map[$placeholder_key] ?? '');
            if ($resolved_url !== '') {
                $item->url = $resolved_url;
            }
        }
    }

    return $items;
}, 999);

add_filter('nav_menu_link_attributes', static function ($atts, $item) {
    if (!is_object($item)) {
        return $atts;
    }

    if (((string) ($item->url ?? '')) !== '#kosmos-account#') {
        return $atts;
    }

    unset($atts['href']);
    $atts['aria-disabled'] = 'true';
    $atts['tabindex'] = '-1';

    return $atts;
}, 20, 2);

function kosmos_frontend_profile_shortcode() {
    if (!is_user_logged_in()) {
        return '';
    }

    $current_user_id = (int) get_current_user_id();
    $user = get_userdata($current_user_id);
    if (!$user) {
        return '<p>Unable to load your profile.</p>';
    }

    $errors = [];
    $success_message = '';

    if ($_SERVER['REQUEST_METHOD'] === 'POST' && isset($_POST['kosmos_profile_action']) && wp_unslash((string) $_POST['kosmos_profile_action']) === 'update_profile') {
        if (!current_user_can('read')) {
            $errors[] = 'You are not allowed to update this profile.';
        }

        $nonce = isset($_POST['kosmos_profile_nonce']) ? sanitize_text_field(wp_unslash((string) $_POST['kosmos_profile_nonce'])) : '';
        if (!wp_verify_nonce($nonce, 'kosmos_profile_update')) {
            $errors[] = 'Security check failed. Please retry.';
        }

        if (empty($errors)) {
            $first_name = sanitize_text_field(wp_unslash((string) ($_POST['first_name'] ?? '')));
            $last_name = sanitize_text_field(wp_unslash((string) ($_POST['last_name'] ?? '')));
            $nickname = sanitize_text_field(wp_unslash((string) ($_POST['nickname'] ?? '')));
            $display_name = sanitize_text_field(wp_unslash((string) ($_POST['display_name'] ?? '')));
            $user_email = sanitize_email(wp_unslash((string) ($_POST['user_email'] ?? '')));
            $password = (string) wp_unslash((string) ($_POST['password'] ?? ''));
            $password_confirm = (string) wp_unslash((string) ($_POST['password_confirm'] ?? ''));

            if ($display_name === '') {
                $errors[] = 'Display name is required.';
            }
            if ($nickname === '') {
                $errors[] = 'Nickname is required.';
            }
            if (!is_email($user_email)) {
                $errors[] = 'Email must be valid.';
            } else {
                $email_owner = email_exists($user_email);
                if ($email_owner && (int) $email_owner !== $current_user_id) {
                    $errors[] = 'Email is already in use.';
                }
            }
            if ($password !== '' || $password_confirm !== '') {
                if ($password !== $password_confirm) {
                    $errors[] = 'New password and confirmation do not match.';
                }
            }

            if (empty($errors)) {
                $update_payload = [
                    'ID' => $current_user_id,
                    'first_name' => $first_name,
                    'last_name' => $last_name,
                    'nickname' => $nickname,
                    'display_name' => $display_name,
                    'user_email' => $user_email,
                ];
                if ($password !== '') {
                    $update_payload['user_pass'] = $password;
                }

                $updated = wp_update_user($update_payload);
                if (is_wp_error($updated)) {
                    foreach ($updated->get_error_messages() as $message) {
                        $errors[] = $message;
                    }
                } else {
                    $success_message = 'Profile updated successfully.';
                    wp_set_auth_cookie($current_user_id, true, is_ssl());
                    $user = get_userdata($current_user_id);
                }
            }
        }
    }

    ob_start();
    ?>
    <section class="kosmos-profile-page" aria-labelledby="kosmos-profile-title">
      <div class="kosmos-profile-card">
      <h2 id="kosmos-profile-title" class="kosmos-profile-title">Profile</h2>
      <p class="kosmos-profile-intro">Update your account details and save your changes securely.</p>
      <?php if ($success_message !== '') : ?>
        <p class="kosmos-form-notice kosmos-form-notice--success" role="status"><?php echo esc_html($success_message); ?></p>
      <?php endif; ?>
      <?php if (!empty($errors)) : ?>
        <div id="kosmos-profile-form-errors" class="kosmos-form-notice kosmos-form-notice--error" role="alert">
          <strong>Please review the highlighted fields.</strong>
          <ul>
            <?php foreach ($errors as $error) : ?>
              <li><?php echo esc_html($error); ?></li>
            <?php endforeach; ?>
          </ul>
        </div>
      <?php endif; ?>
      <form class="kosmos-profile-form" method="post" action="<?php echo esc_url(kosmos_authentik_profile_url()); ?>">
        <?php echo wp_nonce_field('kosmos_profile_update', 'kosmos_profile_nonce', true, false); ?>
        <input type="hidden" name="kosmos_profile_action" value="update_profile" />
        <p class="kosmos-profile-form-row"><label for="profile_username">Username</label><input id="profile_username" type="text" value="<?php echo esc_attr((string) $user->user_login); ?>" readonly /></p>
        <p class="kosmos-profile-form-row"><label for="profile_email">Email</label><input id="profile_email" name="user_email" type="email" value="<?php echo esc_attr((string) $user->user_email); ?>" required <?php echo !empty($errors) ? 'aria-invalid="true" aria-describedby="kosmos-profile-form-errors"' : ''; ?> /></p>
        <p class="kosmos-profile-form-row"><label for="profile_display_name">Display name</label><input id="profile_display_name" name="display_name" type="text" value="<?php echo esc_attr((string) $user->display_name); ?>" required <?php echo !empty($errors) ? 'aria-invalid="true" aria-describedby="kosmos-profile-form-errors"' : ''; ?> /></p>
        <p class="kosmos-profile-form-row"><label for="profile_nickname">Nickname</label><input id="profile_nickname" name="nickname" type="text" value="<?php echo esc_attr((string) $user->nickname); ?>" required <?php echo !empty($errors) ? 'aria-invalid="true" aria-describedby="kosmos-profile-form-errors"' : ''; ?> /></p>
        <p class="kosmos-profile-form-row"><label for="profile_first_name">First name</label><input id="profile_first_name" name="first_name" type="text" value="<?php echo esc_attr((string) get_user_meta($current_user_id, 'first_name', true)); ?>" /></p>
        <p class="kosmos-profile-form-row"><label for="profile_last_name">Last name</label><input id="profile_last_name" name="last_name" type="text" value="<?php echo esc_attr((string) get_user_meta($current_user_id, 'last_name', true)); ?>" /></p>
        <p class="kosmos-profile-form-row"><label for="profile_password">New password</label><input id="profile_password" name="password" type="password" autocomplete="new-password" <?php echo !empty($errors) ? 'aria-describedby="kosmos-profile-form-errors"' : ''; ?> /></p>
        <p class="kosmos-profile-form-row"><label for="profile_password_confirm">Confirm new password</label><input id="profile_password_confirm" name="password_confirm" type="password" autocomplete="new-password" <?php echo !empty($errors) ? 'aria-describedby="kosmos-profile-form-errors"' : ''; ?> /></p>
        <p class="kosmos-profile-form__actions"><button type="submit">Save profile</button></p>
      </form>
      </div>
    </section>
    <?php
    return (string) ob_get_clean();
}

function kosmos_authentik_registration_result_query_key() {
    return 'kosmos_registration';
}

function kosmos_authentik_registration_notice_messages() {
    return [
        'created' => 'Your account has been created. Continue with Login from the Account menu.',
        'pending' => 'Your account was created. Access setup is still pending. Please try Login shortly.',
    ];
}

function kosmos_authentik_registration_notice_from_query() {
    $query_key = kosmos_authentik_registration_result_query_key();
    $notice_key = isset($_GET[$query_key]) ? sanitize_key(wp_unslash((string) $_GET[$query_key])) : '';
    $messages = kosmos_authentik_registration_notice_messages();
    if ($notice_key === '' || !isset($messages[$notice_key])) {
        return '';
    }

    return $notice_key;
}

function kosmos_authentik_registration_api_base_url() {
    $configured = trim((string) (getenv('AUTHENTIK_REGISTRATION_API_BASE_URL') ?: 'https://authentik.kosmos.local'));
    $sanitized = rtrim(esc_url_raw($configured), '/');
    if ($sanitized === '') {
        return '';
    }

    return $sanitized;
}

function kosmos_authentik_registration_api_token() {
    return trim((string) (getenv('AUTHENTIK_REGISTRATION_API_TOKEN') ?: ''));
}

function kosmos_authentik_registration_group_slug() {
    $slug = sanitize_key((string) (getenv('AUTHENTIK_REGISTRATION_GROUP_SLUG') ?: 'kosmos-users'));
    if ($slug === '') {
        return 'kosmos-users';
    }

    return $slug;
}

function kosmos_authentik_registration_request($method, $path, $payload = null, $attempt = 0) {
    $base_url = kosmos_authentik_registration_api_base_url();
    $token = kosmos_authentik_registration_api_token();
    if ($base_url === '' || $token === '') {
        return [
            'ok' => false,
            'status' => 0,
            'body' => [],
        ];
    }

    $request_args = [
        'method' => strtoupper((string) $method),
        'timeout' => 8,
        'headers' => [
            'Accept' => 'application/json',
            'Authorization' => 'Bearer ' . $token,
            'Content-Type' => 'application/json',
        ],
    ];
    if (is_array($payload)) {
        $request_args['body'] = wp_json_encode($payload);
    }

    $response = wp_remote_request($base_url . $path, $request_args);
    if (is_wp_error($response)) {
        if ($attempt < 1) {
            return kosmos_authentik_registration_request($method, $path, $payload, $attempt + 1);
        }
        return [
            'ok' => false,
            'status' => 0,
            'body' => [],
        ];
    }

    $status = (int) wp_remote_retrieve_response_code($response);
    if ($status >= 500 && $attempt < 1) {
        return kosmos_authentik_registration_request($method, $path, $payload, $attempt + 1);
    }

    $body = json_decode((string) wp_remote_retrieve_body($response), true);
    if (!is_array($body)) {
        $body = [];
    }

    return [
        'ok' => $status >= 200 && $status < 300,
        'status' => $status,
        'body' => $body,
    ];
}

function kosmos_authentik_registration_pick_id(array $body) {
    foreach (['pk', 'id', 'uuid'] as $key) {
        $candidate = isset($body[$key]) ? trim((string) $body[$key]) : '';
        if ($candidate !== '') {
            return $candidate;
        }
    }

    return '';
}

function kosmos_authentik_registration_pick_group_id(array $body) {
    $results = $body['results'] ?? null;
    if (!is_array($results) || !isset($results[0]) || !is_array($results[0])) {
        return '';
    }

    return kosmos_authentik_registration_pick_id($results[0]);
}

function kosmos_authentik_provision_registration(array $registration_payload) {
    $hooked = apply_filters('kosmos_authentik_registration_provision_result', null, $registration_payload);
    if (is_array($hooked) && isset($hooked['status'])) {
        return $hooked;
    }

    $create_response = kosmos_authentik_registration_request('POST', '/api/v3/core/users/', [
        'username' => (string) ($registration_payload['username'] ?? ''),
        'name' => trim((string) (($registration_payload['first_name'] ?? '') . ' ' . ($registration_payload['last_name'] ?? ''))),
        'email' => (string) ($registration_payload['email'] ?? ''),
        'is_active' => true,
        'password' => (string) ($registration_payload['password'] ?? ''),
    ]);
    if (($create_response['status'] ?? 0) === 0 || (int) ($create_response['status'] ?? 0) >= 500) {
        return ['status' => 'temporary_failure'];
    }
    if (in_array((int) ($create_response['status'] ?? 0), [400, 409], true)) {
        return ['status' => 'duplicate'];
    }
    if (empty($create_response['ok'])) {
        return ['status' => 'validation_failure'];
    }

    $user_id = kosmos_authentik_registration_pick_id((array) ($create_response['body'] ?? []));
    if ($user_id === '') {
        return ['status' => 'temporary_failure'];
    }

    $group_slug = kosmos_authentik_registration_group_slug();
    $group_response = kosmos_authentik_registration_request('GET', '/api/v3/core/groups/?search=' . rawurlencode($group_slug) . '&page_size=1');
    if (empty($group_response['ok'])) {
        return ['status' => 'entitlement_pending'];
    }

    $group_id = kosmos_authentik_registration_pick_group_id((array) ($group_response['body'] ?? []));
    if ($group_id === '') {
        return ['status' => 'entitlement_pending'];
    }

    $assign_response = kosmos_authentik_registration_request('POST', '/api/v3/core/groups/' . rawurlencode($group_id) . '/add_user/', [
        'pk' => $user_id,
    ]);
    if (!empty($assign_response['ok'])) {
        return ['status' => 'success'];
    }

    return ['status' => 'entitlement_pending'];
}

function kosmos_authentik_registration_sync_wordpress_user(array $registration_payload) {
    $username = sanitize_user((string) ($registration_payload['username'] ?? ''), true);
    $email = sanitize_email((string) ($registration_payload['email'] ?? ''));
    if ($username === '' || !is_email($email)) {
        return 0;
    }

    $wp_user = get_user_by('login', $username);
    if (!$wp_user) {
        $wp_user = get_user_by('email', $email);
    }

    if (!$wp_user) {
        $created_user_id = wp_create_user($username, wp_generate_password(64, true, true), $email);
        if (is_wp_error($created_user_id) || (int) $created_user_id <= 0) {
            return 0;
        }
        $wp_user = get_user_by('id', (int) $created_user_id);
    }

    if (!$wp_user) {
        return 0;
    }

    $display_name = trim((string) (($registration_payload['first_name'] ?? '') . ' ' . ($registration_payload['last_name'] ?? '')));
    $update_payload = [
        'ID' => (int) $wp_user->ID,
        'user_email' => $email,
    ];
    if ($display_name !== '') {
        $update_payload['display_name'] = sanitize_text_field($display_name);
    }
    wp_update_user($update_payload);

    $roles = is_array($wp_user->roles ?? null) ? $wp_user->roles : [];
    if (empty($roles)) {
        $wp_user->set_role('subscriber');
    }

    return (int) $wp_user->ID;
}

function kosmos_authentik_registration_auto_login_redirect(array $registration_payload) {
    $wp_user_id = kosmos_authentik_registration_sync_wordpress_user($registration_payload);
    if ($wp_user_id > 0) {
        wp_set_current_user($wp_user_id);
        wp_set_auth_cookie($wp_user_id, true, is_ssl());
    }

    $redirect_target = kosmos_authentik_login_redirect_url();
    if ($redirect_target !== '') {
        return $redirect_target;
    }

    return kosmos_authentik_dashboard_url();
}

function kosmos_frontend_registration_shortcode() {
    if (is_user_logged_in()) {
        return '<section class="kosmos-profile-page"><div class="kosmos-profile-card"><h2 class="kosmos-profile-title">Register</h2><p class="kosmos-profile-intro">You are already signed in.</p></div></section>';
    }

    $errors = [];
    $field_values = [
        'username' => '',
        'email' => '',
        'first_name' => '',
        'last_name' => '',
    ];

    if ($_SERVER['REQUEST_METHOD'] === 'POST' && isset($_POST['kosmos_registration_action']) && wp_unslash((string) $_POST['kosmos_registration_action']) === 'register') {
        $field_values['username'] = sanitize_user(wp_unslash((string) ($_POST['username'] ?? '')), true);
        $field_values['email'] = sanitize_email(wp_unslash((string) ($_POST['email'] ?? '')));
        $field_values['first_name'] = sanitize_text_field(wp_unslash((string) ($_POST['first_name'] ?? '')));
        $field_values['last_name'] = sanitize_text_field(wp_unslash((string) ($_POST['last_name'] ?? '')));
        $password = (string) wp_unslash((string) ($_POST['password'] ?? ''));
        $password_confirm = (string) wp_unslash((string) ($_POST['password_confirm'] ?? ''));

        $nonce = isset($_POST['kosmos_registration_nonce']) ? sanitize_text_field(wp_unslash((string) $_POST['kosmos_registration_nonce'])) : '';
        if (!wp_verify_nonce($nonce, 'kosmos_registration_submit')) {
            $errors[] = 'Security check failed. Please retry.';
        }

        if ($field_values['username'] === '' || strlen($field_values['username']) < 3) {
            $errors[] = 'Please provide a valid username.';
        }
        if (!is_email($field_values['email'])) {
            $errors[] = 'Please provide a valid email address.';
        }
        if ($password === '' || strlen($password) < 12) {
            $errors[] = 'Please provide a password with at least 12 characters.';
        }
        if ($password !== $password_confirm) {
            $errors[] = 'Password and confirmation must match.';
        }

        if (empty($errors)) {
            $provision_result = kosmos_authentik_provision_registration([
                'username' => $field_values['username'],
                'email' => $field_values['email'],
                'first_name' => $field_values['first_name'],
                'last_name' => $field_values['last_name'],
                'password' => $password,
                'entitlement_group_slug' => kosmos_authentik_registration_group_slug(),
            ]);

            $status = sanitize_key((string) ($provision_result['status'] ?? 'temporary_failure'));
            if ($status === 'success') {
                $redirect_url = kosmos_authentik_registration_auto_login_redirect([
                    'username' => $field_values['username'],
                    'email' => $field_values['email'],
                    'first_name' => $field_values['first_name'],
                    'last_name' => $field_values['last_name'],
                ]);
                wp_safe_redirect($redirect_url);
                exit;
            }

            if ($status === 'entitlement_pending') {
                $redirect_url = add_query_arg([
                    kosmos_authentik_registration_result_query_key() => 'pending',
                ], kosmos_authentik_register_url());
                wp_safe_redirect($redirect_url);
                exit;
            }

            if ($status === 'duplicate') {
                $errors[] = 'We could not complete registration. If you already have an account, use Login from the Account menu.';
            } elseif ($status === 'temporary_failure') {
                $errors[] = 'Registration is temporarily unavailable. Please retry in a few minutes.';
            } else {
                $errors[] = 'We could not complete registration with the submitted details. Please review your information and try again.';
            }
        }
    }

    $notice_key = kosmos_authentik_registration_notice_from_query();
    $notice_messages = kosmos_authentik_registration_notice_messages();

    ob_start();
    ?>
    <section class="kosmos-profile-page" aria-labelledby="kosmos-register-title">
      <div class="kosmos-profile-card">
      <h2 id="kosmos-register-title" class="kosmos-profile-title">Register</h2>
      <p class="kosmos-profile-intro">Create your account and get started with the Kosmos workspace.</p>
      <?php if ($notice_key !== '') : ?>
        <p class="kosmos-form-notice kosmos-form-notice--success" role="status"><?php echo esc_html((string) $notice_messages[$notice_key]); ?></p>
      <?php endif; ?>
      <?php if (!empty($errors)) : ?>
        <div id="kosmos-register-form-errors" class="kosmos-form-notice kosmos-form-notice--error" role="alert">
          <strong>Please review the highlighted fields.</strong>
          <ul>
            <?php foreach ($errors as $error) : ?>
              <li><?php echo esc_html($error); ?></li>
            <?php endforeach; ?>
          </ul>
        </div>
      <?php endif; ?>
      <form class="kosmos-profile-form" method="post" action="<?php echo esc_url(kosmos_authentik_register_url()); ?>">
        <?php echo wp_nonce_field('kosmos_registration_submit', 'kosmos_registration_nonce', true, false); ?>
        <input type="hidden" name="kosmos_registration_action" value="register" />
        <p class="kosmos-profile-form-row"><label for="register_username">Username</label><input id="register_username" name="username" type="text" value="<?php echo esc_attr($field_values['username']); ?>" required <?php echo !empty($errors) ? 'aria-invalid="true" aria-describedby="kosmos-register-form-errors"' : ''; ?> /></p>
        <p class="kosmos-profile-form-row"><label for="register_email">Email</label><input id="register_email" name="email" type="email" value="<?php echo esc_attr($field_values['email']); ?>" required <?php echo !empty($errors) ? 'aria-invalid="true" aria-describedby="kosmos-register-form-errors"' : ''; ?> /></p>
        <p class="kosmos-profile-form-row"><label for="register_first_name">First name</label><input id="register_first_name" name="first_name" type="text" value="<?php echo esc_attr($field_values['first_name']); ?>" /></p>
        <p class="kosmos-profile-form-row"><label for="register_last_name">Last name</label><input id="register_last_name" name="last_name" type="text" value="<?php echo esc_attr($field_values['last_name']); ?>" /></p>
        <p class="kosmos-profile-form-row"><label for="register_password">Password</label><input id="register_password" name="password" type="password" autocomplete="new-password" required <?php echo !empty($errors) ? 'aria-describedby="kosmos-register-form-errors"' : ''; ?> /></p>
        <p class="kosmos-profile-form-row"><label for="register_password_confirm">Confirm password</label><input id="register_password_confirm" name="password_confirm" type="password" autocomplete="new-password" required <?php echo !empty($errors) ? 'aria-describedby="kosmos-register-form-errors"' : ''; ?> /></p>
        <p class="kosmos-profile-form__actions"><button type="submit">Create account</button></p>
      </form>
      </div>
    </section>
    <?php
    return (string) ob_get_clean();
}

add_shortcode('kosmos_profile_form', 'kosmos_frontend_profile_shortcode');
add_shortcode('kosmos_registration_form', 'kosmos_frontend_registration_shortcode');
PHP
  chmod 0644 "${plugin_path}"
}

remove_legacy_menu_login_mu_plugin() {
  local legacy_plugin_path="/var/www/html/wp-content/mu-plugins/kosmos-menu-login-widget.php"
  rm -f "${legacy_plugin_path}"
}

ensure_sso_admin_user() {
  run_wp eval '
    $sso_username = sanitize_user((string) (getenv("KOSMOS_SSO_USER") ?: ""), true);
    $sso_email = sanitize_email((string) (getenv("KOSMOS_SSO_EMAIL") ?: ""));
    if ($sso_username === "" && $sso_email === "") {
      return;
    }

    $login = $sso_username;
    if ($login === "" && $sso_email !== "") {
      $email_login = strstr($sso_email, "@", true);
      $login = sanitize_user((string) $email_login, true);
    }
    if ($login === "") {
      fwrite(STDERR, "invalid_sso_login\n");
      exit(1);
    }

    $email = $sso_email !== "" ? $sso_email : sprintf("%s@users.kosmos.local", $login);
    $wp_user = get_user_by("login", $login);
    if (!$wp_user && $sso_email !== "") {
      $wp_user = get_user_by("email", $sso_email);
    }

    if (!$wp_user) {
      $created_user_id = wp_create_user($login, wp_generate_password(64, true, true), $email);
      if (is_wp_error($created_user_id)) {
        fwrite(STDERR, $created_user_id->get_error_message() . "\n");
        exit(1);
      }
      $wp_user = get_user_by("id", (int) $created_user_id);
    }

    if (!$wp_user) {
      fwrite(STDERR, "missing_sso_user\n");
      exit(1);
    }

    $wp_user->set_role("administrator");
  '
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

  verify_foss_compliance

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

  ensure_managed_theme
  retry_step managed_theme_activate run_wp theme activate "${MANAGED_THEME_SLUG}"
  if [ "${MANAGED_THEME_SLUG}" != "unibiz" ]; then
    run_wp theme delete unibiz --quiet >/dev/null 2>&1 || true
  fi
  ensure_required_plugins

  retry_step install_mu_plugin ensure_authentik_mu_plugin
  retry_step remove_legacy_menu_login_mu_plugin remove_legacy_menu_login_mu_plugin
  retry_step sso_admin_user ensure_sso_admin_user

  home_id="$(ensure_page_from_template "home" "${SEED_CONTENT_DIR}/home.json")"
  sample_page_id="$(ensure_page "sample-page" "Sample Page" "This is a sample page used by the primary navigation menu.")"
  platform_id="$(ensure_page_from_template "platform" "${SEED_CONTENT_DIR}/platform.json")"
  pricing_id="$(ensure_page_from_template "pricing" "${SEED_CONTENT_DIR}/pricing.json")"
  security_id="$(ensure_page_from_template "security" "${SEED_CONTENT_DIR}/security.json")"
  contact_id="$(ensure_page_from_template "contact" "${SEED_CONTENT_DIR}/contact.json")"
  profile_page_id="$(ensure_page "${PROFILE_PAGE_SLUG}" "Profile" "[kosmos_profile_form]")"
  register_page_id="$(ensure_page "${REGISTER_PAGE_SLUG}" "Register" "[kosmos_registration_form]")"

  retry_step permalink_structure run_wp option update permalink_structure '/%postname%/'
  retry_step permalink_flush run_wp rewrite flush --hard
  retry_step menu_placeholder_url_map configure_menu_placeholder_url_map

  retry_step front_page run_wp option update show_on_front page
  retry_step front_page_id run_wp option update page_on_front "${home_id}"
  retry_step default_navigation_menu ensure_default_navigation_menu
  retry_step managed_navigation_menu ensure_managed_navigation_menu_items

  retry_step sentinel run_wp option update kosmos_bootstrap_version "${BOOTSTRAP_VERSION}"

  echo "BOOTSTRAP_STATUS=OK version=${BOOTSTRAP_VERSION}"
}

main "$@"
