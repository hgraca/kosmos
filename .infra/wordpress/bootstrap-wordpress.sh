#!/usr/bin/env bash
set -euo pipefail

MAX_GATE_ATTEMPTS=30
GATE_INTERVAL_SECONDS=5
REQUIRED_CONSECUTIVE_SUCCESSES=2
GLOBAL_TIMEOUT_SECONDS=600
BOOTSTRAP_VERSION="${WORDPRESS_BOOTSTRAP_VERSION:-2}"
WP_CLI_VERSION="${WORDPRESS_WP_CLI_VERSION:-2.11.0}"
WP_CLI_BIN="${WORDPRESS_WP_CLI_BIN:-/tmp/wp-${WP_CLI_VERSION}.phar}"
WP_CLI_URL="https://github.com/wp-cli/wp-cli/releases/download/v${WP_CLI_VERSION}/wp-cli-${WP_CLI_VERSION}.phar"
WP_CLI_SHA256="${WORDPRESS_WP_CLI_SHA256:-a39021ac809530ea607580dbf93afbc46ba02f86b6cffd03de4b126ca53079f6}"
SCRIPT_START_EPOCH="$(date +%s)"
BOOTSTRAP_ROOT="${WORDPRESS_BOOTSTRAP_ROOT:-/bootstrap}"
VENDOR_MANIFEST_PATH="${BOOTSTRAP_ROOT}/vendor/unibiz/manifest.env"
VENDOR_LICENSE_LEDGER_PATH="${BOOTSTRAP_ROOT}/vendor/licenses/unibiz-and-plugins.csv"
UNIBIZ_ARTIFACT_PATH="/tmp/unibiz.zip"
SEED_CONTENT_DIR="${BOOTSTRAP_ROOT}/bootstrap/seed-content"
MANAGED_PAGE_SLUGS="home,platform,pricing,security,contact"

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

  require_manifest_field UNIBIZ_VERSION
  require_manifest_field UNIBIZ_SOURCE_URL
  require_manifest_field UNIBIZ_ZIP_SHA256
  require_manifest_field UNIBIZ_LICENSE_SPDX

  validate_component_record "unibiz" "${UNIBIZ_VERSION}" "${UNIBIZ_LICENSE_SPDX}" "${UNIBIZ_SOURCE_URL}"

  if ! curl -fsSL "${UNIBIZ_SOURCE_URL}" -o "${UNIBIZ_ARTIFACT_PATH}"; then
    fail "unibiz_download_failed"
  fi
  verify_checksum "${UNIBIZ_ARTIFACT_PATH}" "${UNIBIZ_ZIP_SHA256}"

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

ensure_unibiz_theme() {
  retry_step unibiz_install run_wp theme install "${UNIBIZ_ARTIFACT_PATH}" --force

  local installed_version
  installed_version="$(run_wp theme get unibiz --field=version)"
  if [ "${installed_version}" != "${UNIBIZ_VERSION}" ]; then
    fail "unibiz_version_mismatch"
  fi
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

  run_wp eval '
    $settings = get_option("openid_connect_generic_settings", []);
    if (!is_array($settings)) {
      $settings = [];
    }

    $settings["login_type"] = "button";
    $settings["client_id"] = (string) getenv("AUTHENTIK_WORDPRESS_CLIENT_ID");
    $settings["client_secret"] = (string) getenv("AUTHENTIK_WORDPRESS_CLIENT_SECRET");
    $settings["scope"] = "openid profile email";
    $settings["endpoint_login"] = "https://authentik.kosmos.local/application/o/authorize/";
    $settings["endpoint_userinfo"] = "https://authentik.kosmos.local/application/o/userinfo/";
    $settings["endpoint_token"] = "https://authentik.kosmos.local/application/o/token/";
    $settings["endpoint_end_session"] = "https://authentik.kosmos.local/application/o/kosmos-wordpress/end-session/";
    $settings["endpoint_jwks"] = "https://authentik.kosmos.local/application/o/kosmos-wordpress/jwks/";
    $settings["issuer"] = "https://authentik.kosmos.local/application/o/kosmos-wordpress/";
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

sync_managed_menu_items() {
  local menu_id="$1"
  local home_id="$2"
  local platform_id="$3"
  local pricing_id="$4"
  local security_id="$5"
  local contact_id="$6"
  local item_ids

  item_ids="$(run_wp menu item list "${menu_id}" --format=ids 2>/dev/null || true)"
  if [ -n "${item_ids}" ]; then
    printf '%s\n' "${item_ids}" | tr ' ' '\n' | awk 'NF' | while read -r item_id; do
      run_wp post delete "${item_id}" --force >/dev/null
    done
  fi

  run_wp menu item add-post "${menu_id}" "${home_id}" >/dev/null
  run_wp menu item add-post "${menu_id}" "${platform_id}" >/dev/null
  run_wp menu item add-post "${menu_id}" "${pricing_id}" >/dev/null
  run_wp menu item add-post "${menu_id}" "${security_id}" >/dev/null
  run_wp menu item add-post "${menu_id}" "${contact_id}" >/dev/null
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
PHP
  chmod 0644 "${plugin_path}"
}

ensure_menu_login_mu_plugin() {
  local mu_plugins_dir="/var/www/html/wp-content/mu-plugins"
  local plugin_path="${mu_plugins_dir}/kosmos-menu-login-widget.php"

  mkdir -p "${mu_plugins_dir}"
  cat >"${plugin_path}" <<'PHP'
<?php
if (!defined('ABSPATH')) {
    exit;
}

const KOSMOS_MENU_LOGIN_REGISTRATION_URL = 'https://authentik.kosmos.local/if/flow/default-authentication-flow/?next=%2Fif%2Fuser%2F%23%2F';
const KOSMOS_MENU_LOGIN_FAILURE_TEXT = 'Login failed. Check your credentials and try again.';
const KOSMOS_MENU_LOGIN_REGISTRATION_UNAVAILABLE_TEXT = 'Registration is currently unavailable. Please try again later.';
const KOSMOS_MENU_LOGIN_SUCCESS_REDIRECT_URL = 'https://authentik.kosmos.local/if/user/#/';

function kosmos_menu_login_widget_endpoint_url() {
    return home_url('/?kosmos_menu_login=1');
}

function kosmos_menu_login_widget_is_target_menu($args) {
    $theme_location = (string) ($args->theme_location ?? '');
    if ($theme_location === 'primary') {
        return true;
    }

    $menu_name = '';
    if (isset($args->menu) && is_object($args->menu) && isset($args->menu->name)) {
        $menu_name = (string) $args->menu->name;
    }

    return $menu_name === 'Kosmos Primary';
}

add_filter('query_vars', static function ($vars) {
    $vars[] = 'kosmos_menu_login';
    $vars[] = 'kosmos_menu_logout';
    $vars[] = 'kosmos_login_error';
    $vars[] = 'kosmos_login_user';
    return $vars;
});

add_filter('login_logout_menu_register', static function () {
    return KOSMOS_MENU_LOGIN_REGISTRATION_URL;
});

add_action('template_redirect', static function () {
    if ((string) get_query_var('kosmos_menu_logout') === '1') {
        if (strtoupper((string) ($_SERVER['REQUEST_METHOD'] ?? 'GET')) !== 'POST') {
            status_header(405);
            header('Allow: POST');
            nocache_headers();
            exit;
        }

        $logout_nonce = isset($_POST['_kosmos_menu_logout_nonce'])
            ? sanitize_text_field(wp_unslash((string) $_POST['_kosmos_menu_logout_nonce']))
            : '';
        if (wp_verify_nonce($logout_nonce, 'kosmos_menu_logout_submit')) {
            wp_logout();
        }

        wp_safe_redirect(home_url('/'), 303);
        exit;
    }

    if ((string) get_query_var('kosmos_menu_login') !== '1') {
        return;
    }

    if (strtoupper((string) ($_SERVER['REQUEST_METHOD'] ?? 'GET')) !== 'POST') {
        status_header(405);
        header('Allow: POST');
        nocache_headers();
        exit;
    }

    $nonce = isset($_POST['_kosmos_menu_login_nonce'])
        ? sanitize_text_field(wp_unslash((string) $_POST['_kosmos_menu_login_nonce']))
        : '';
    $username = isset($_POST['log'])
        ? sanitize_text_field(wp_unslash((string) $_POST['log']))
        : '';
    $password = isset($_POST['pwd'])
        ? (string) wp_unslash($_POST['pwd'])
        : '';

    if (!wp_verify_nonce($nonce, 'kosmos_menu_login_submit') || $username === '' || $password === '') {
        $failure_query = ['kosmos_login_error' => '1'];
        if ($username !== '') {
            $failure_query['kosmos_login_user'] = $username;
        }
        $failure_url = add_query_arg($failure_query, home_url('/'));
        wp_safe_redirect($failure_url, 303);
        exit;
    }

    $oidc_login_url = wp_login_url(KOSMOS_MENU_LOGIN_SUCCESS_REDIRECT_URL);
    $oidc_login_url = add_query_arg('action', 'openid-connect-authorize', $oidc_login_url);
    wp_safe_redirect($oidc_login_url, 303);
    exit;
}, 0);

function kosmos_menu_login_widget_markup() {
    $endpoint_url = kosmos_menu_login_widget_endpoint_url();
    $logout_endpoint_url = home_url('/?kosmos_menu_logout=1');
    $registration_url = KOSMOS_MENU_LOGIN_REGISTRATION_URL;
    $is_registration_available = wp_http_validate_url($registration_url);

    $message_html = '';
    $query_login_error = isset($_GET['kosmos_login_error'])
        ? sanitize_text_field(wp_unslash((string) $_GET['kosmos_login_error']))
        : '';
    $query_login_user = isset($_GET['kosmos_login_user'])
        ? sanitize_text_field(wp_unslash((string) $_GET['kosmos_login_user']))
        : '';
    $username_value = (string) get_query_var('kosmos_login_user');
    if ($username_value === '') {
        $username_value = $query_login_user;
    }

    if ((string) get_query_var('kosmos_login_error') === '1' || $query_login_error === '1') {
        $message_html = sprintf(
            '<p class="kosmos-menu-login-message" role="alert" aria-live="polite">%s</p>',
            esc_html(KOSMOS_MENU_LOGIN_FAILURE_TEXT)
        );
    }

    if (!$is_registration_available) {
        $message_html .= sprintf(
            '<p class="kosmos-menu-login-message" role="alert" aria-live="polite">%s</p>',
            esc_html(KOSMOS_MENU_LOGIN_REGISTRATION_UNAVAILABLE_TEXT)
        );
    }

    $registration_markup = $is_registration_available
        ? sprintf(
            '<a class="kosmos-menu-login-register" href="%s">%s</a>',
            esc_url($registration_url),
            esc_html__('Registration', 'login-logout-menu')
        )
        : '<span class="kosmos-menu-login-register-unavailable">Registration</span>';

    if (is_user_logged_in()) {
        $current_user = wp_get_current_user();
        $display_name = trim((string) ($current_user->display_name ?? ''));
        if ($display_name === '') {
            $display_name = trim((string) ($current_user->user_login ?? ''));
        }
        if ($display_name === '') {
            $display_name = esc_html__('Authenticated user', 'login-logout-menu');
        }

        $identity_secondary = trim((string) ($current_user->user_email ?? ''));

        $markup = '<div class="menu-item-kosmos-login-widget">';
        $markup .= '<div class="kosmos-menu-login-authenticated" aria-live="polite">';
        $markup .= '<p class="kosmos-menu-login-identity-label">Signed in as</p>';
        $markup .= '<p class="kosmos-menu-login-identity-name">' . esc_html($display_name) . '</p>';
        if ($identity_secondary !== '') {
            $markup .= '<p class="kosmos-menu-login-identity-secondary">' . esc_html($identity_secondary) . '</p>';
        }
        $markup .= '<a class="kosmos-menu-login-dashboard" href="' . esc_url(KOSMOS_MENU_LOGIN_SUCCESS_REDIRECT_URL) . '">Open dashboard</a>';
        $markup .= '<form class="kosmos-menu-logout-form" method="post" action="' . esc_url($logout_endpoint_url) . '">';
        $markup .= wp_nonce_field('kosmos_menu_logout_submit', '_kosmos_menu_logout_nonce', true, false);
        $markup .= '<button type="submit">Logout</button>';
        $markup .= '</form>';
        $markup .= '</div>';
        $markup .= '</div>';

        return $markup;
    }

    $markup = '<div class="menu-item-kosmos-login-widget">';
    $markup .= '<form class="kosmos-menu-login-form" method="post" action="' . esc_url($endpoint_url) . '">';
    $markup .= '<label for="kosmos-menu-login-username">Username or email</label>';
    $markup .= '<input id="kosmos-menu-login-username" name="log" type="text" autocomplete="username" value="' . esc_attr($username_value) . '" required />';
    $markup .= '<label for="kosmos-menu-login-password">Password</label>';
    $markup .= '<input id="kosmos-menu-login-password" name="pwd" type="password" autocomplete="current-password" required />';
    $markup .= wp_nonce_field('kosmos_menu_login_submit', '_kosmos_menu_login_nonce', true, false);
    $markup .= '<input type="hidden" name="redirect_to" value="' . esc_url(KOSMOS_MENU_LOGIN_SUCCESS_REDIRECT_URL) . '" />';
    $markup .= '<button type="submit">Login</button>';
    $markup .= $registration_markup;
    $markup .= $message_html;
    $markup .= '</form>';
    $markup .= '</div>';

    return $markup;
}

add_action('template_redirect', static function () {
    if (
        is_admin()
        || (string) get_query_var('kosmos_menu_login') === '1'
        || (string) get_query_var('kosmos_menu_logout') === '1'
    ) {
        return;
    }

    ob_start(static function ($html) {
        $widget_markup = kosmos_menu_login_widget_markup();
        if ($widget_markup === '') {
            return $html;
        }

        $nav_close_pos = stripos($html, '</nav>');
        if ($nav_close_pos !== false) {
            return substr_replace($html, $widget_markup . '</nav>', $nav_close_pos, 6);
        }

        $header_close_pos = stripos($html, '</header>');
        if ($header_close_pos !== false) {
            return substr_replace($html, $widget_markup . '</header>', $header_close_pos, 9);
        }

        return $widget_markup . $html;
    });
}, 1);

add_action('wp_head', static function () {
    if (is_admin()) {
        return;
    }

    echo '<style id="kosmos-menu-login-widget-css">';
    echo '.menu-item-kosmos-login-widget{display:block;width:100%;}';
    echo '.kosmos-menu-login-form,.kosmos-menu-login-authenticated{display:grid;gap:0.4rem;max-width:17rem;min-height:13.5rem;align-content:start;}';
    echo '.kosmos-menu-login-authenticated p{margin:0;}';
    echo '.kosmos-menu-login-identity-label{font-size:0.875rem;opacity:0.85;}';
    echo '.kosmos-menu-login-identity-name{font-weight:600;word-break:break-word;}';
    echo '.kosmos-menu-login-identity-secondary{font-size:0.875rem;word-break:break-word;}';
    echo '.kosmos-menu-login-form input,.kosmos-menu-login-form button,.kosmos-menu-login-register,.kosmos-menu-login-dashboard,.kosmos-menu-logout-form button{font:inherit;}';
    echo '.kosmos-menu-login-form input,.kosmos-menu-login-form button,.kosmos-menu-logout-form button{padding:0.45rem 0.6rem;}';
    echo '.kosmos-menu-login-dashboard{display:inline-block;padding:0.45rem 0.6rem;text-decoration:none;border:1px solid currentColor;}';
    echo '.kosmos-menu-logout-form{margin:0;}';
    echo '.kosmos-menu-login-form :focus-visible{outline:2px solid currentColor;outline-offset:2px;}';
    echo '.kosmos-menu-login-authenticated :focus-visible{outline:2px solid currentColor;outline-offset:2px;}';
    echo '.kosmos-menu-login-message{margin:0.2rem 0 0;}';
    echo '</style>';
});
PHP
  chmod 0644 "${plugin_path}"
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

  ensure_unibiz_theme
  retry_step unibiz_activate run_wp theme activate unibiz
  ensure_required_plugins

  retry_step install_mu_plugin ensure_authentik_mu_plugin
  retry_step menu_login_mu_plugin ensure_menu_login_mu_plugin
  retry_step sso_admin_user ensure_sso_admin_user

  home_id="$(ensure_page_from_template "home" "${SEED_CONTENT_DIR}/home.json")"
  platform_id="$(ensure_page_from_template "platform" "${SEED_CONTENT_DIR}/platform.json")"
  pricing_id="$(ensure_page_from_template "pricing" "${SEED_CONTENT_DIR}/pricing.json")"
  security_id="$(ensure_page_from_template "security" "${SEED_CONTENT_DIR}/security.json")"
  contact_id="$(ensure_page_from_template "contact" "${SEED_CONTENT_DIR}/contact.json")"

  retry_step front_page run_wp option update show_on_front page
  retry_step front_page_id run_wp option update page_on_front "${home_id}"

  menu_name="Kosmos Primary"
  menu_id="$(retry_step create_menu ensure_menu "${menu_name}")"

  menu_location="$(run_wp eval '$locations = get_registered_nav_menus(); if (isset($locations["primary"])) { echo "primary"; } elseif (!empty($locations)) { $keys = array_keys($locations); echo $keys[0]; }')"
  if [ -n "${menu_location}" ]; then
    retry_step menu_location run_wp menu location assign "${menu_id}" "${menu_location}"
  fi
  retry_step menu_sync sync_managed_menu_items "${menu_id}" "${home_id}" "${platform_id}" "${pricing_id}" "${security_id}" "${contact_id}"

  retry_step sentinel run_wp option update kosmos_bootstrap_version "${BOOTSTRAP_VERSION}"

  echo "BOOTSTRAP_STATUS=OK version=${BOOTSTRAP_VERSION}"
}

main "$@"
