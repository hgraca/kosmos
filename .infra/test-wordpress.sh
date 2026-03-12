#!/usr/bin/env bash
set -euo pipefail

compose_cmd=(docker compose --env-file .env -f .infra/docker-compose.yml)

capture_wordpress_state() {
  "${compose_cmd[@]}" exec -T wordpress php -r '
    require "/var/www/html/wp-load.php";
    $required = ["home", "platform", "pricing", "security", "contact"];
    $ids = [];
    foreach ($required as $slug) {
      $items = get_posts(["name" => $slug, "post_type" => "page", "post_status" => ["publish", "draft", "pending", "private"], "numberposts" => 50]);
      if (count($items) !== 1) {
        fwrite(STDERR, "page count mismatch: $slug\n");
        exit(1);
      }
      $ids[$slug] = (int) $items[0]->ID;
    }

    $menu = wp_get_nav_menu_object("Kosmos Primary");
    if (!$menu) {
      fwrite(STDERR, "missing menu\n");
      exit(1);
    }

    $items = wp_get_nav_menu_items($menu->term_id) ?: [];
    $counts = ["home" => 0, "platform" => 0, "pricing" => 0, "security" => 0, "contact" => 0];
    $order = [];
    foreach ($items as $item) {
      foreach ($ids as $slug => $id) {
        if ((int) ($item->object_id ?? 0) === $id) {
          $counts[$slug]++;
          $order[] = $slug;
        }
      }
    }

    foreach ($counts as $slug => $count) {
      if ($count !== 1) {
        fwrite(STDERR, "menu duplicates for $slug: $count\n");
        exit(1);
      }
    }

    if ($order !== ["home", "platform", "pricing", "security", "contact"]) {
      fwrite(STDERR, "menu order mismatch\n");
      exit(1);
    }

    $about = get_page_by_path("about", OBJECT, "page");
    $about_in_menu = false;
    if ($about) {
      foreach ($items as $item) {
        if ((int) ($item->object_id ?? 0) === (int) $about->ID) {
          $about_in_menu = true;
          break;
        }
      }
    }
    if ($about_in_menu) {
      fwrite(STDERR, "legacy about still in menu\n");
      exit(1);
    }

    if (!file_exists(WP_PLUGIN_DIR . "/login-logout-menu/login-logout-menu.php")) {
      fwrite(STDERR, "login-logout-menu plugin missing\n");
      exit(1);
    }

    $active = get_option("active_plugins", []);
    sort($active);
    $expected_active = [
      "daggerhart-openid-connect-generic/openid-connect-generic.php",
      "login-logout-menu/login-logout-menu.php",
    ];
    sort($expected_active);
    if (!is_array($active) || $active !== $expected_active) {
      fwrite(STDERR, "active plugin policy mismatch\n");
      exit(1);
    }

    $oidc = get_option("openid_connect_generic_settings", []);
    if (!is_array($oidc) || ($oidc["endpoint_login"] ?? "") !== "https://authentik.kosmos.local/application/o/authorize/") {
      fwrite(STDERR, "openid plugin config mismatch\n");
      exit(1);
    }

    if (get_option("kosmos_bootstrap_version") !== "2") {
      fwrite(STDERR, "sentinel mismatch\n");
      exit(1);
    }
    if (wp_get_theme()->get_stylesheet() !== "unibiz") {
      fwrite(STDERR, "active theme mismatch\n");
      exit(1);
    }
    $theme = wp_get_theme("unibiz");
    if (!$theme->exists() || $theme->get("Version") !== "1.0.6") {
      fwrite(STDERR, "unibiz theme mismatch\n");
      exit(1);
    }

    ksort($ids);
    echo json_encode([
      "sentinel" => get_option("kosmos_bootstrap_version"),
      "active_theme" => wp_get_theme()->get_stylesheet(),
      "unibiz_version" => $theme->get("Version"),
      "pages" => $ids,
      "menu_order" => $order,
      "active_plugins" => $active,
      "about_in_menu" => $about_in_menu,
    ], JSON_UNESCAPED_SLASHES);
  '
}

public_code="$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --connect-timeout 5 --max-time 15 "https://www.kosmos.local/")"
if [ "${public_code}" -ne 200 ]; then
  echo "ERROR: E02-T01 failed (www.kosmos.local not public)."
  exit 1
fi

root_alias_headers="$(curl --silent --show-error --insecure --head "https://kosmos.local/" | tr -d '\r')"
root_alias_status="$(printf '%s\n' "${root_alias_headers}" | awk 'tolower($1) ~ /^http\// {print $2; exit}')"
root_alias_location="$(printf '%s\n' "${root_alias_headers}" | awk 'tolower($1)=="location:"{print $2; exit}')"
if [ "${root_alias_status}" != "301" ] && [ "${root_alias_status}" != "308" ]; then
  echo "ERROR: E02-T02 failed (unexpected root alias status: ${root_alias_status})."
  exit 1
fi
if [[ "${root_alias_location}" != https://www.kosmos.local/* ]]; then
  echo "ERROR: E02-T02 failed (root alias location mismatch)."
  exit 1
fi

wp_admin_headers="$(curl --silent --show-error --insecure --head "https://www.kosmos.local/wp-admin/" | tr -d '\r')"
wp_admin_location="$(printf '%s\n' "${wp_admin_headers}" | awk 'tolower($1)=="location:"{print $2; exit}')"
wp_admin_authentik_header="$(printf '%s\n' "${wp_admin_headers}" | awk 'tolower($1)=="x-authentik-id:"{print $2; exit}')"
if [[ "${wp_admin_location}" != https://authentik.kosmos.local/* ]] && [ -z "${wp_admin_authentik_header}" ]; then
  echo "ERROR: E02-T03 failed (/wp-admin not protected)."
  exit 1
fi

wp_login_headers="$(curl --silent --show-error --insecure --head "https://www.kosmos.local/wp-login.php" | tr -d '\r')"
wp_login_location="$(printf '%s\n' "${wp_login_headers}" | awk 'tolower($1)=="location:"{print $2; exit}')"
wp_login_authentik_header="$(printf '%s\n' "${wp_login_headers}" | awk 'tolower($1)=="x-authentik-id:"{print $2; exit}')"
if [[ "${wp_login_location}" != https://authentik.kosmos.local/* ]] && [ -z "${wp_login_authentik_header}" ]; then
  echo "ERROR: E02-T04 failed (/wp-login.php not protected)."
  exit 1
fi

home_html="$(curl --silent --show-error --insecure "https://www.kosmos.local/")"
if ! printf '%s' "${home_html}" | grep -q 'name="log"'; then
  echo "ERROR: E02-T14 failed (username/email input missing from frontpage login widget)."
  exit 1
fi
if ! printf '%s' "${home_html}" | grep -q 'name="pwd"'; then
  echo "ERROR: E02-T14 failed (password input missing from frontpage login widget)."
  exit 1
fi
if ! printf '%s' "${home_html}" | grep -qi 'method="post"'; then
  echo "ERROR: E02-T14 failed (login widget must submit via POST)."
  exit 1
fi
if ! printf '%s' "${home_html}" | grep -q 'action="https://www.kosmos.local/?kosmos_menu_login=1"'; then
  echo "ERROR: E02-T14 failed (deterministic login endpoint mismatch)."
  exit 1
fi
if ! printf '%s' "${home_html}" | grep -q 'name="_kosmos_menu_login_nonce"'; then
  echo "ERROR: E02-T14 failed (CSRF nonce missing from login widget)."
  exit 1
fi
if ! printf '%s' "${home_html}" | grep -q 'href="https://authentik.kosmos.local/if/flow/default-authentication-flow/?next=%2Fif%2Fuser%2F%23%2F"'; then
  echo "ERROR: E02-T14 failed (registration link target mismatch)."
  exit 1
fi

nonce_value="$(printf '%s' "${home_html}" | tr '>' '\n' | grep 'name="_kosmos_menu_login_nonce"' | awk -F'value="' '{print $2}' | awk -F'"' 'NR==1 {print $1}')"
if [ -z "${nonce_value}" ]; then
  echo "ERROR: E02-T15 failed (unable to parse login widget nonce)."
  exit 1
fi

menu_login_get_status="$(curl --silent --show-error --insecure --output /dev/null --write-out "%{http_code}" "https://www.kosmos.local/?kosmos_menu_login=1")"
if [ "${menu_login_get_status}" -ne 405 ]; then
  echo "ERROR: E02-T15 failed (login endpoint must reject non-POST methods)."
  exit 1
fi

invalid_login_headers="$(curl --silent --show-error --insecure --request POST --data 'log=invalid-user@example.com&pwd=invalid-pass' --dump-header - --output /dev/null "https://www.kosmos.local/?kosmos_menu_login=1" | tr -d '\r')"
invalid_login_location="$(printf '%s\n' "${invalid_login_headers}" | awk 'tolower($1)=="location:"{print $2; exit}')"
if [[ "${invalid_login_location}" != https://www.kosmos.local/?kosmos_login_error=1* ]]; then
  echo "ERROR: E02-T15 failed (invalid login must redirect to generic failure state)."
  exit 1
fi
if [[ "${invalid_login_location}" != *kosmos_login_user=invalid-user%40example.com* ]] && [[ "${invalid_login_location}" != *kosmos_login_user=invalid-user@example.com* ]]; then
  echo "ERROR: E02-T15 failed (failed login must preserve username/email only)."
  exit 1
fi
if [[ "${invalid_login_location}" == *log=* ]] || [[ "${invalid_login_location}" == *pwd=* ]]; then
  echo "ERROR: E02-T15 failed (credentials leaked in invalid login redirect)."
  exit 1
fi

failed_login_page="$(curl --silent --show-error --insecure "${invalid_login_location}")"
if ! printf '%s' "${failed_login_page}" | grep -q 'Login failed. Check your credentials and try again.'; then
  echo "ERROR: E02-T15 failed (canonical generic failure text missing)."
  exit 1
fi
if ! printf '%s' "${failed_login_page}" | grep -q 'name="log" type="text" autocomplete="username" value="invalid-user@example.com"'; then
  echo "ERROR: E02-T15 failed (failed login must preserve username/email field value)."
  exit 1
fi
if printf '%s' "${failed_login_page}" | grep -q 'name="pwd" type="password"[^>]*value='; then
  echo "ERROR: E02-T15 failed (failed login must not repopulate password field)."
  exit 1
fi

valid_login_headers="$(curl --silent --show-error --insecure --request POST --data-urlencode "_kosmos_menu_login_nonce=${nonce_value}" --data-urlencode 'log=invalid-user@example.com' --data-urlencode 'pwd=invalid-pass' --data-urlencode 'redirect_to=https://www.kosmos.local/' --dump-header - --output /dev/null "https://www.kosmos.local/?kosmos_menu_login=1" | tr -d '\r')"
valid_login_location="$(printf '%s\n' "${valid_login_headers}" | awk 'tolower($1)=="location:"{print $2; exit}')"
if [[ "${valid_login_location}" != https://www.kosmos.local/wp-login.php*action=openid-connect-authorize* ]]; then
  echo "ERROR: E02-T15 failed (login endpoint does not delegate to WordPress OIDC flow)."
  exit 1
fi
if [[ "${valid_login_location}" == *log=* ]] || [[ "${valid_login_location}" == *pwd=* ]]; then
  echo "ERROR: E02-T15 failed (credentials leaked in OIDC delegation redirect)."
  exit 1
fi

nextcloud_effective_url="$(curl --silent --show-error --insecure --location --output /dev/null --write-out "%{url_effective}" --connect-timeout 5 --max-time 15 "https://nextcloud.kosmos.local/")"
if [[ "${nextcloud_effective_url}" != https://authentik.kosmos.local/* ]]; then
  echo "ERROR: E02-T05 failed (nextcloud auth policy regressed)."
  exit 1
fi

before_rerun_state="$(capture_wordpress_state)" || {
  echo "ERROR: E02-T06..T10b validation failed."
  exit 1
}

if ! grep -q '^UNIBIZ_VERSION=1.0.6$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^UNIBIZ_SOURCE_URL=https://downloads.wordpress.org/theme/unibiz.1.0.6.zip$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^UNIBIZ_ZIP_SHA256=caebdc5d67b84089d9ce6a46caf8e80bd0919e194895926d009349667fdd46b0$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^UNIBIZ_LICENSE_SPDX=GPL-2.0-or-later$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^DECLARED_PLUGINS=openid-connect-generic,login-logout-menu$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_OPENID_CONNECT_GENERIC_VERSION=3.11.3$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_OPENID_CONNECT_GENERIC_SOURCE_URL=https://downloads.wordpress.org/plugin/daggerhart-openid-connect-generic.3.11.3.zip$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_OPENID_CONNECT_GENERIC_ZIP_SHA256=81c009fe8f8f1504b329656d5a41176b5de09febfca4574393889c46387f8a97$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_OPENID_CONNECT_GENERIC_LICENSE_SPDX=GPL-2.0-or-later$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_LOGIN_LOGOUT_MENU_VERSION=1.5.2$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_LOGIN_LOGOUT_MENU_SOURCE_URL=https://downloads.wordpress.org/plugin/login-logout-menu.1.5.2.zip$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_LOGIN_LOGOUT_MENU_ZIP_SHA256=614d8851519999e03263678b9fe088ff5a49c0f7f8b835486b1d45a86953b17b$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_LOGIN_LOGOUT_MENU_LICENSE_SPDX=GPL-2.0-or-later$' .infra/wordpress/vendor/unibiz/manifest.env; then
  echo "ERROR: E02-T06a failed (manifest metadata missing)."
  exit 1
fi
if ! grep -q '^unibiz,1.0.6,GPL-2.0-or-later,https://downloads.wordpress.org/theme/unibiz.1.0.6.zip,' .infra/wordpress/vendor/licenses/unibiz-and-plugins.csv || ! grep -q '^openid-connect-generic,3.11.3,GPL-2.0-or-later,https://downloads.wordpress.org/plugin/daggerhart-openid-connect-generic.3.11.3.zip,' .infra/wordpress/vendor/licenses/unibiz-and-plugins.csv || ! grep -q '^login-logout-menu,1.5.2,GPL-2.0-or-later,https://downloads.wordpress.org/plugin/login-logout-menu.1.5.2.zip,' .infra/wordpress/vendor/licenses/unibiz-and-plugins.csv; then
  echo "ERROR: E02-T06a failed (license ledger evidence missing)."
  exit 1
fi

bootstrap_exit_code="$(docker inspect --format='{{.State.ExitCode}}' wordpress-bootstrap 2>/dev/null || true)"
if [ "${bootstrap_exit_code}" != "0" ]; then
  echo "ERROR: wordpress-bootstrap did not complete successfully (exit=${bootstrap_exit_code})."
  exit 1
fi

if ! "${compose_cmd[@]}" up --no-deps wordpress-bootstrap >/tmp/wordpress-bootstrap-rerun.log 2>&1; then
  echo "ERROR: E02-T10 failed (bootstrap rerun failed)."
  sed -n '$p' /tmp/wordpress-bootstrap-rerun.log
  exit 1
fi

after_rerun_state="$(capture_wordpress_state)" || {
  echo "ERROR: E02-T10 failed (post-rerun deterministic assertions failed)."
  exit 1
}

if [ "${before_rerun_state}" != "${after_rerun_state}" ]; then
  echo "ERROR: E02-T10 failed (post-rerun state drift detected)."
  exit 1
fi

if ! grep -qi 'compliance' README.md || ! grep -qi 'backup' README.md || ! grep -qi 'recovery' README.md || ! grep -qi 'unibiz' README.md || ! grep -qi 'login-logout-menu' README.md || ! grep -q '.infra/wordpress/vendor/unibiz/manifest.env' README.md || ! grep -q '.infra/wordpress/vendor/licenses/unibiz-and-plugins.csv' README.md || ! grep -qi 'plugin version bump workflow' README.md; then
  echo "ERROR: E02-T13 failed (README runbook missing)."
  exit 1
fi

echo "OK: WordPress Epic 02 checks passed (E02-T01..T10b, E02-T13..T15)."
