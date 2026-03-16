#!/usr/bin/env bash
set -euo pipefail

source .env

K3D_IMAGE="ghcr.io/k3d-io/k3d@sha256:1b65ac8f10952b43643f795a13a41be8222f465d1b7108e2594c57bdd514c09b"
KUBECONFIG_PATH="${STORAGE_PATH}/k3s/kubeconfig/config.yaml"
WP_POD="$(docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig get pod -n wordpress -l app=wordpress -o jsonpath='{.items[0].metadata.name}')"

compose_cmd=(docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" kubectl --kubeconfig /kubeconfig exec -n wordpress "${WP_POD}" --)

capture_wordpress_state() {
  "${compose_cmd[@]}" php -r '
    require "/var/www/html/wp-load.php";
    $required = ["home", "sample-page", "platform", "pricing", "security", "contact", "profile", "register"];
    $ids = [];
    foreach ($required as $slug) {
      $items = get_posts(["name" => $slug, "post_type" => "page", "post_status" => ["publish", "draft", "pending", "private"], "numberposts" => 50]);
      if (count($items) !== 1) {
        fwrite(STDERR, "page count mismatch: $slug\n");
        exit(1);
      }
      $ids[$slug] = (int) $items[0]->ID;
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

    if (get_option("kosmos_bootstrap_version") !== "4") {
      fwrite(STDERR, "sentinel mismatch\n");
      exit(1);
    }
    if (wp_get_theme()->get_stylesheet() !== "saas-software-technology") {
      fwrite(STDERR, "active theme mismatch\n");
      exit(1);
    }
    $theme = wp_get_theme("saas-software-technology");
    if (!$theme->exists() || $theme->get("Version") !== "0.8.8") {
      fwrite(STDERR, "managed theme mismatch\n");
      exit(1);
    }
    if (wp_get_theme("unibiz")->exists()) {
      fwrite(STDERR, "unibiz theme still installed\n");
      exit(1);
    }

    $nav_menus = wp_get_nav_menus();
    if (!is_array($nav_menus) || count($nav_menus) === 0) {
      fwrite(STDERR, "default navigation menu missing\n");
      exit(1);
    }

    $menu = wp_get_nav_menu_object("Primary Navigation");
    if (!$menu || (int) ($menu->term_id ?? 0) <= 0) {
      fwrite(STDERR, "primary navigation menu missing\n");
      exit(1);
    }

    $locations = get_theme_mod("nav_menu_locations");
    $primary_menu_id = (int) (is_array($locations) ? ($locations["primary"] ?? 0) : 0);
    if ($primary_menu_id !== (int) $menu->term_id) {
      fwrite(STDERR, "primary navigation location assignment mismatch\n");
      exit(1);
    }

    $all_menu_items = get_posts([
      "post_type" => "nav_menu_item",
      "post_status" => "publish",
      "numberposts" => 50,
      "orderby" => "menu_order",
      "order" => "ASC",
      "tax_query" => [[
        "taxonomy" => "nav_menu",
        "field" => "term_id",
        "terms" => [(int) $menu->term_id],
      ]],
    ]);
    if (!is_array($all_menu_items)) {
      $all_menu_items = [];
    }
    $top_level_menu_items = array_values(array_filter($all_menu_items, static function ($item) {
      return (int) get_post_meta((int) ($item->ID ?? 0), "_menu_item_menu_item_parent", true) === 0;
    }));

    $expected_top_level_menu = [
      ["title" => "Sample Page", "type" => "post_type", "object" => "page", "object_id" => (int) $ids["sample-page"]],
      ["title" => "Platform", "type" => "post_type", "object" => "page", "object_id" => (int) $ids["platform"]],
      ["title" => "Pricing", "type" => "post_type", "object" => "page", "object_id" => (int) $ids["pricing"]],
      ["title" => "Security", "type" => "post_type", "object" => "page", "object_id" => (int) $ids["security"]],
      ["title" => "Contact", "type" => "post_type", "object" => "page", "object_id" => (int) $ids["contact"]],
      ["title" => "Account", "type" => "custom", "url" => "#kosmos-account#"],
    ];

    if (count($top_level_menu_items) !== count($expected_top_level_menu)) {
      fwrite(STDERR, "primary navigation item count mismatch\n");
      exit(1);
    }

    foreach ($expected_top_level_menu as $index => $expected) {
      $item = $top_level_menu_items[$index] ?? null;
      if (!$item) {
        fwrite(STDERR, "primary navigation item missing\n");
        exit(1);
      }

      $item_id = (int) ($item->ID ?? 0);
      $item_type = (string) get_post_meta($item_id, "_menu_item_type", true);
      if ($item_type !== (string) $expected["type"]) {
        fwrite(STDERR, "primary navigation item order/title/type mismatch\n");
        exit(1);
      }

      if ($expected["type"] === "post_type") {
        $item_object = (string) get_post_meta($item_id, "_menu_item_object", true);
        $item_object_id = (int) get_post_meta($item_id, "_menu_item_object_id", true);
        $resolved_title = (string) get_the_title($item_object_id);
        if ($item_object !== (string) ($expected["object"] ?? "") || $item_object_id !== (int) ($expected["object_id"] ?? 0) || $resolved_title !== (string) $expected["title"]) {
          fwrite(STDERR, "primary navigation page item mismatch\n");
          exit(1);
        }
      } else {
        $item_title = (string) ($item->post_title ?? "");
        $item_url = (string) get_post_meta($item_id, "_menu_item_url", true);
        if ($item_title !== (string) $expected["title"] || $item_url !== (string) ($expected["url"] ?? "")) {
          fwrite(STDERR, "primary navigation custom item mismatch\n");
          exit(1);
        }
      }
    }

    $account_item = $top_level_menu_items[count($top_level_menu_items) - 1] ?? null;
    $account_item_id = (int) ($account_item->ID ?? 0);
    if ($account_item_id <= 0) {
      fwrite(STDERR, "account menu item missing\n");
      exit(1);
    }

    $account_children = array_values(array_filter($all_menu_items, static function ($item) use ($account_item_id) {
      return (int) get_post_meta((int) ($item->ID ?? 0), "_menu_item_menu_item_parent", true) === $account_item_id;
    }));

    $expected_account_children = [
      ["title" => "User", "type" => "custom", "url" => "#loginpress-username#"],
      ["title" => "Dashboard", "type" => "custom", "url" => "#loginpress-profile#"],
      ["title" => "Login | Logout", "type" => "custom", "url" => "#kosmos-login-logout#"],
      ["title" => "Register", "type" => "custom", "url" => "#loginpress-register#"],
    ];

    if (count($account_children) !== count($expected_account_children)) {
      fwrite(STDERR, "account submenu item count mismatch\n");
      exit(1);
    }

    foreach ($expected_account_children as $index => $expected) {
      $item = $account_children[$index] ?? null;
      if (!$item) {
        fwrite(STDERR, "account submenu item missing\n");
        exit(1);
      }
      $item_id = (int) ($item->ID ?? 0);
      $item_type = (string) get_post_meta($item_id, "_menu_item_type", true);
      if ($item_type !== (string) $expected["type"]) {
        fwrite(STDERR, "account submenu item mismatch\n");
        exit(1);
      }

      if ($item_type === "post_type") {
        $item_object = (string) get_post_meta($item_id, "_menu_item_object", true);
        $item_object_id = (int) get_post_meta($item_id, "_menu_item_object_id", true);
        $resolved_title = (string) get_the_title($item_object_id);
        if ($resolved_title !== (string) ($expected["title"] ?? "") || $item_object !== (string) ($expected["object"] ?? "") || $item_object_id !== (int) ($expected["object_id"] ?? 0)) {
          fwrite(STDERR, "account submenu page item mismatch\n");
          exit(1);
        }
      } else {
        $item_title = (string) ($item->post_title ?? "");
        $item_url = (string) get_post_meta($item_id, "_menu_item_url", true);
        if ($item_title !== (string) ($expected["title"] ?? "") || $item_url !== (string) ($expected["url"] ?? "")) {
          fwrite(STDERR, "account submenu custom url mismatch\n");
          exit(1);
        }
      }
    }

    ksort($ids);
    echo json_encode([
      "sentinel" => get_option("kosmos_bootstrap_version"),
      "active_theme" => wp_get_theme()->get_stylesheet(),
      "managed_theme_version" => $theme->get("Version"),
      "nav_menu_count" => count($nav_menus),
      "primary_navigation_location_id" => $primary_menu_id,
      "primary_navigation_menu" => array_map(static function ($item) {
        $item_id = (int) ($item->ID ?? 0);
        return [
          "title" => (string) ($item->post_title ?? ""),
          "type" => (string) get_post_meta($item_id, "_menu_item_type", true),
          "object" => (string) get_post_meta($item_id, "_menu_item_object", true),
          "object_id" => (int) get_post_meta($item_id, "_menu_item_object_id", true),
          "url" => (string) get_post_meta($item_id, "_menu_item_url", true),
          "order" => (int) ($item->menu_order ?? 0),
        ];
      }, $top_level_menu_items),
      "primary_navigation_account_children" => array_map(static function ($item) {
        $item_id = (int) ($item->ID ?? 0);
        return [
          "title" => (string) ($item->post_title ?? ""),
          "type" => (string) get_post_meta($item_id, "_menu_item_type", true),
          "url" => (string) get_post_meta($item_id, "_menu_item_url", true),
          "order" => (int) ($item->menu_order ?? 0),
        ];
      }, $account_children),
      "pages" => $ids,
      "active_plugins" => $active,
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

login_action_headers="$(curl --silent --show-error --insecure --head "https://www.kosmos.local/?kosmos_authentik_action=login&redirect_to=https://example.invalid/" | tr -d '\r')"
login_action_location="$(printf '%s\n' "${login_action_headers}" | awk 'tolower($1)=="location:"{print $2; exit}')"
if [[ "${login_action_location}" != https://www.kosmos.local/wp-admin/admin-ajax.php* ]]; then
  echo "ERROR: E02-T20 failed (login action did not route through WordPress OIDC authorize bridge)."
  exit 1
fi
if [[ "${login_action_location}" != *"redirect_to=https%3A%2F%2Fauthentik.kosmos.local%2Fif%2Fuser%2F%23%2F"* ]]; then
  echo "ERROR: E02-T20 failed (login action redirect target is not fixed to Authentik dashboard)."
  exit 1
fi
if [[ "${login_action_location}" == *"example.invalid"* ]]; then
  echo "ERROR: E02-T20 failed (login action accepted arbitrary redirect override)."
  exit 1
fi

home_html="$(curl --silent --show-error --insecure "https://www.kosmos.local/")"
if printf '%s' "${home_html}" | grep -q 'kosmos-menu-login-widget'; then
  echo "ERROR: E02-T14 failed (legacy hardcoded login widget markup still rendered on frontpage)."
  exit 1
fi
if printf '%s' "${home_html}" | grep -q 'kosmos_menu_login=1'; then
  echo "ERROR: E02-T14 failed (legacy hardcoded login endpoint still referenced on frontpage)."
  exit 1
fi
if ! "${compose_cmd[@]}" sh -lc 'test ! -f /var/www/html/wp-content/mu-plugins/kosmos-menu-login-widget.php'; then
  echo "ERROR: E02-T15 failed (legacy hardcoded login/menu MU plugin is still present)."
  exit 1
fi

if ! "${compose_cmd[@]}" php -r "exit(strpos(file_get_contents('/var/www/html/wp-content/mu-plugins/kosmos-authentik-sso.php'), \"wp_validate_auth_cookie('', 'logged_in')\") !== false ? 0 : 1);"; then
  echo "ERROR: E02-T15 failed (admin SSO bridge must not rotate auth cookies on every admin request)."
  exit 1
fi

if ! "${compose_cmd[@]}" php <<'PHP'
<?php
require '/var/www/html/wp-load.php';

function kosmos_test_menu_link_by_text(DOMXPath $xpath, string $label): ?DOMElement {
    $query = sprintf("//a[normalize-space(text())='%s']", $label);
    $nodes = $xpath->query($query);
    if (!$nodes || $nodes->length < 1) {
        return null;
    }
    $node = $nodes->item(0);
    return ($node instanceof DOMElement) ? $node : null;
}

function kosmos_test_render_menu_state(bool $loggedIn): ?array {
    if ($loggedIn) {
        $admin_login = (string) (getenv('KOSMOS_SSO_USER') ?: '');
        $admin_user = $admin_login !== '' ? get_user_by('login', $admin_login) : false;
        if (!$admin_user) {
            fwrite(STDERR, "missing menu test user\n");
            return null;
        }
        wp_set_current_user((int) $admin_user->ID);
        wp_set_auth_cookie((int) $admin_user->ID, true, is_ssl());
    } else {
        wp_clear_auth_cookie();
        wp_set_current_user(0);
    }

    $menu_html = wp_nav_menu([
        'theme_location' => 'primary',
        'echo' => false,
        'fallback_cb' => false,
    ]);
    if (!is_string($menu_html) || $menu_html === '') {
        fwrite(STDERR, "menu html unavailable\n");
        return null;
    }

    libxml_use_internal_errors(true);
    $doc = new DOMDocument();
    $doc->loadHTML('<?xml encoding="utf-8" ?>' . $menu_html);
    libxml_clear_errors();
    $xpath = new DOMXPath($doc);

    $account = kosmos_test_menu_link_by_text($xpath, 'Account');
    if (!$account) {
        fwrite(STDERR, "account menu link missing\n");
        return null;
    }

    $dashboard = kosmos_test_menu_link_by_text($xpath, 'Dashboard');
    $register = kosmos_test_menu_link_by_text($xpath, 'Register');
    $user_url = esc_url_raw((string) (get_option('kosmos_menu_placeholder_url_map', [])['#loginpress-username#'] ?? ''));
    $user = null;
    if ($user_url !== '') {
        $user_nodes = $xpath->query(sprintf("//a[@href='%s']", $user_url));
        if ($user_nodes && $user_nodes->length > 0) {
            $candidate = $user_nodes->item(0);
            if ($candidate instanceof DOMElement) {
                $user = $candidate;
            }
        }
    }

    return [
        'account_has_href' => $account->hasAttribute('href') && trim((string) $account->getAttribute('href')) !== '',
        'user_href' => $user ? (string) $user->getAttribute('href') : '',
        'dashboard_href' => $dashboard ? (string) $dashboard->getAttribute('href') : '',
        'register_href' => $register ? (string) $register->getAttribute('href') : '',
        'login_href' => ($login = kosmos_test_menu_link_by_text($xpath, 'Login')) ? (string) $login->getAttribute('href') : '',
        'logout_href' => ($logout = kosmos_test_menu_link_by_text($xpath, 'Logout')) ? (string) $logout->getAttribute('href') : '',
    ];
}

function kosmos_test_assert_menu_state(bool $loggedIn, string $expectedUserUrl, string $expectedDashboardUrl, string $expectedRegisterUrl): bool {
    $state = kosmos_test_render_menu_state($loggedIn);
    if (!is_array($state)) {
        return false;
    }

    if (!empty($state['account_has_href'])) {
        fwrite(STDERR, "account menu item must be non-clickable\n");
        return false;
    }

    if ($loggedIn) {
        if ((string) ($state['user_href'] ?? '') !== $expectedUserUrl) {
            fwrite(STDERR, "logged-in user menu link mismatch\n");
            return false;
        }
        if ((string) ($state['dashboard_href'] ?? '') !== $expectedDashboardUrl) {
            fwrite(STDERR, "logged-in dashboard menu link mismatch\n");
            return false;
        }
        if ((string) ($state['register_href'] ?? '') !== '') {
            fwrite(STDERR, "logged-in register menu item should be hidden\n");
            return false;
        }
        if ((string) ($state['login_href'] ?? '') !== '') {
            fwrite(STDERR, "logged-in login menu item should be hidden\n");
            return false;
        }
        $logout_href = (string) ($state['logout_href'] ?? '');
        if (strpos($logout_href, 'https://www.kosmos.local/?kosmos_authentik_action=logout') !== 0 || strpos($logout_href, '_wpnonce=') === false) {
            fwrite(STDERR, "logout menu target mismatch\n");
            return false;
        }
        return true;
    }

    if ((string) ($state['user_href'] ?? '') !== '') {
        fwrite(STDERR, "logged-out user menu item should be hidden\n");
        return false;
    }
    if ((string) ($state['dashboard_href'] ?? '') !== '') {
        fwrite(STDERR, "logged-out dashboard menu item should be hidden\n");
        return false;
    }
    if ((string) ($state['register_href'] ?? '') !== $expectedRegisterUrl) {
        fwrite(STDERR, "logged-out register menu link mismatch\n");
        return false;
    }
    if ((string) ($state['logout_href'] ?? '') !== '') {
        fwrite(STDERR, "logged-out logout menu item should be hidden\n");
        return false;
    }
    if ((string) ($state['login_href'] ?? '') !== 'https://www.kosmos.local/?kosmos_authentik_action=login') {
        fwrite(STDERR, "login menu target mismatch\n");
        return false;
    }

    return true;
}

$stored_map = get_option('kosmos_menu_placeholder_url_map', []);
if (!is_array($stored_map)) {
    $stored_map = [];
}
$initial_user_url = esc_url_raw((string) ($stored_map['#loginpress-username#'] ?? ''));
$initial_profile_url = esc_url_raw((string) ($stored_map['#loginpress-profile#'] ?? ''));
$initial_register_url = esc_url_raw((string) ($stored_map['#loginpress-register#'] ?? ''));
if ($initial_user_url === '' || $initial_profile_url === '' || $initial_register_url === '') {
    fwrite(STDERR, "menu placeholder url map missing\n");
    exit(1);
}
$register_page = get_page_by_path('register', OBJECT, 'page');
$expected_register_url = $register_page ? esc_url_raw((string) get_permalink((int) $register_page->ID)) : '';
if ($expected_register_url === '' || $initial_register_url !== $expected_register_url) {
    fwrite(STDERR, "default register entrypoint mismatch\n");
    exit(1);
}

if (!kosmos_test_assert_menu_state(false, $initial_user_url, $initial_profile_url, $initial_register_url) || !kosmos_test_assert_menu_state(true, $initial_user_url, $initial_profile_url, $initial_register_url)) {
    exit(1);
}

$expected_login_redirect = 'https://www.kosmos.local/wp-admin/admin-ajax.php?action=openid-connect-authorize&redirect_to=https%3A%2F%2Fauthentik.kosmos.local%2Fif%2Fuser%2F%23%2F';
if ((string) kosmos_authentik_login_redirect_url() !== $expected_login_redirect) {
    fwrite(STDERR, "login redirect contract mismatch\n");
    exit(1);
}

$expected_logout_redirect = 'https://authentik.kosmos.local/application/o/kosmos-wordpress/end-session/?next=https%3A%2F%2Fwww.kosmos.local';
if ((string) kosmos_authentik_logout_redirect_url() !== $expected_logout_redirect) {
    fwrite(STDERR, "logout redirect contract mismatch\n");
    exit(1);
}

$override_user_url = home_url('/profile/?menu-placeholder=user-override');
$override_profile_url = home_url('/profile/?menu-placeholder=override');
$override_register_url = 'https://authentik.kosmos.local/if/flow/default-enrollment-flow/?menu-placeholder=override';
$updated_map = $stored_map;
$updated_map['#loginpress-username#'] = $override_user_url;
$updated_map['#loginpress-profile#'] = $override_profile_url;
$updated_map['#loginpress-register#'] = $override_register_url;
update_option('kosmos_menu_placeholder_url_map', $updated_map, false);

$effective_map = get_option('kosmos_menu_placeholder_url_map', []);
if (!is_array($effective_map)
    || esc_url_raw((string) ($effective_map['#loginpress-username#'] ?? '')) !== $override_user_url
    || esc_url_raw((string) ($effective_map['#loginpress-profile#'] ?? '')) !== $override_profile_url
    || esc_url_raw((string) ($effective_map['#loginpress-register#'] ?? '')) !== $override_register_url) {
    fwrite(STDERR, "menu placeholder url map override failed\n");
    exit(1);
}

if (!kosmos_test_assert_menu_state(false, $override_user_url, $override_profile_url, $override_register_url) || !kosmos_test_assert_menu_state(true, $override_user_url, $override_profile_url, $override_register_url)) {
    update_option('kosmos_menu_placeholder_url_map', $stored_map, false);
    exit(1);
}

update_option('kosmos_menu_placeholder_url_map', $stored_map, false);
PHP
then
  echo "ERROR: E02-T18 failed (menu action rendering does not match Authentik/OIDC behavior)."
  exit 1
fi

profile_effective_url="$(curl --silent --show-error --insecure --location --output /dev/null --write-out "%{url_effective}" --connect-timeout 5 --max-time 15 "https://www.kosmos.local/profile/")"
if [[ "${profile_effective_url}" != https://authentik.kosmos.local/* ]]; then
  echo "ERROR: E02-T19 failed (logged-out profile page should redirect to Authentik login)."
  exit 1
fi

logged_in_cookie="$("${compose_cmd[@]}" php -r 'require "/var/www/html/wp-load.php"; $login=(string)(getenv("KOSMOS_SSO_USER")?:""); $user=$login!==""?get_user_by("login",$login):false; if(!$user){fwrite(STDERR,"missing sso user\n"); exit(1);} echo "wordpress_logged_in_" . COOKIEHASH . "=" . wp_generate_auth_cookie((int)$user->ID, time()+600, "logged_in");')" || {
  echo "ERROR: E02-T19 failed (unable to create logged-in cookie for profile assertions)."
  exit 1
}

profile_html="$(curl --silent --show-error --insecure --cookie "${logged_in_cookie}" "https://www.kosmos.local/profile/")"
if ! printf '%s' "${profile_html}" | grep -q 'name="kosmos_profile_nonce"'; then
  echo "ERROR: E02-T19 failed (profile form nonce missing)."
  exit 1
fi
if ! printf '%s' "${profile_html}" | grep -q 'name="user_email"'; then
  echo "ERROR: E02-T19 failed (profile form fields missing)."
  exit 1
fi
if ! printf '%s' "${profile_html}" | grep -q '<label for="profile_email">Email</label>'; then
  echo "ERROR: E02-T19 failed (profile form email label missing for keyboard/screen-reader navigation)."
  exit 1
fi
if ! printf '%s' "${profile_html}" | grep -q '<label for="profile_display_name">Display name</label>'; then
  echo "ERROR: E02-T19 failed (profile form display name label missing for keyboard/screen-reader navigation)."
  exit 1
fi
if ! printf '%s' "${profile_html}" | grep -q 'id="kosmos-authentik-frontend-styles"'; then
  echo "ERROR: E02-T19 failed (profile UX style bundle missing)."
  exit 1
fi
if ! printf '%s' "${profile_html}" | grep -q 'class="kosmos-profile-card"'; then
  echo "ERROR: E02-T19 failed (profile card container missing)."
  exit 1
fi
if ! printf '%s' "${profile_html}" | grep -q '\.kosmos-profile-form input:focus-visible'; then
  echo "ERROR: E02-T19 failed (deterministic keyboard focus styling missing)."
  exit 1
fi

register_page_url="$(${compose_cmd[@]} php -r 'require "/var/www/html/wp-load.php"; $map=get_option("kosmos_menu_placeholder_url_map", []); echo esc_url_raw((string) ($map["#loginpress-register#"] ?? ""));')"
if [ -z "${register_page_url}" ]; then
  echo "ERROR: E02-T22 failed (registration page URL missing from placeholder map)."
  exit 1
fi
register_html="$(curl --silent --show-error --insecure "${register_page_url}")"
if ! printf '%s' "${register_html}" | grep -q 'name="kosmos_registration_nonce"'; then
  echo "ERROR: E02-T22 failed (registration form nonce missing)."
  exit 1
fi
if ! printf '%s' "${register_html}" | grep -q 'name="username"'; then
  echo "ERROR: E02-T22 failed (registration form username field missing)."
  exit 1
fi
if ! printf '%s' "${register_html}" | grep -q 'name="password_confirm"'; then
  echo "ERROR: E02-T22 failed (registration form confirmation field missing)."
  exit 1
fi
if ! printf '%s' "${register_html}" | grep -q '<label for="register_username">Username</label>'; then
  echo "ERROR: E02-T22 failed (registration form username label missing for keyboard/screen-reader navigation)."
  exit 1
fi
if ! printf '%s' "${register_html}" | grep -q '<label for="register_password_confirm">Confirm password</label>'; then
  echo "ERROR: E02-T22 failed (registration form confirm-password label missing for keyboard/screen-reader navigation)."
  exit 1
fi
if ! printf '%s' "${register_html}" | grep -q 'id="kosmos-authentik-frontend-styles"'; then
  echo "ERROR: E02-T22 failed (registration page missing shared frontend style bundle)."
  exit 1
fi

profile_update_nonce="$(printf '%s' "${profile_html}" | sed -n 's/.*name="kosmos_profile_nonce" value="\([^"]*\)".*/\1/p')"
if [ -z "${profile_update_nonce}" ]; then
  echo "ERROR: E02-T24 failed (profile update nonce extraction failed for non-JS submission test)."
  exit 1
fi
profile_non_js_html="$(curl --silent --show-error --insecure --cookie "${logged_in_cookie}" --data-urlencode "kosmos_profile_action=update_profile" --data-urlencode "kosmos_profile_nonce=${profile_update_nonce}" --data-urlencode "user_email=invalid-email" --data-urlencode "display_name=Menu Contract User" --data-urlencode "nickname=Menu Contract User" --data-urlencode "first_name=Menu" --data-urlencode "last_name=Contract" --data-urlencode "password=" --data-urlencode "password_confirm=" "https://www.kosmos.local/profile/")"
if ! printf '%s' "${profile_non_js_html}" | grep -q 'Please review the highlighted fields.'; then
  echo "ERROR: E02-T24 failed (profile non-JS submit did not render deterministic validation summary)."
  exit 1
fi
if ! printf '%s' "${profile_non_js_html}" | grep -q 'Email must be valid.'; then
  echo "ERROR: E02-T24 failed (profile non-JS submit did not report deterministic email validation)."
  exit 1
fi
if ! printf '%s' "${profile_non_js_html}" | grep -q 'aria-describedby="kosmos-profile-form-errors"'; then
  echo "ERROR: E02-T24 failed (profile non-JS submit did not keep field-error associations)."
  exit 1
fi

registration_nonce="$(printf '%s' "${register_html}" | sed -n 's/.*name="kosmos_registration_nonce" value="\([^"]*\)".*/\1/p')"
if [ -z "${registration_nonce}" ]; then
  echo "ERROR: E02-T24 failed (registration nonce extraction failed for non-JS submission test)."
  exit 1
fi
register_non_js_html="$(curl --silent --show-error --insecure --data-urlencode "kosmos_registration_action=register" --data-urlencode "kosmos_registration_nonce=${registration_nonce}" --data-urlencode "username=ab" --data-urlencode "email=invalid-email" --data-urlencode "first_name=NonJs" --data-urlencode "last_name=Validation" --data-urlencode "password=short" --data-urlencode "password_confirm=shorter" "${register_page_url}")"
if ! printf '%s' "${register_non_js_html}" | grep -q 'Please provide a valid username.'; then
  echo "ERROR: E02-T24 failed (registration non-JS submit missing username validation)."
  exit 1
fi
if ! printf '%s' "${register_non_js_html}" | grep -q 'Please provide a valid email address.'; then
  echo "ERROR: E02-T24 failed (registration non-JS submit missing email validation)."
  exit 1
fi
if ! printf '%s' "${register_non_js_html}" | grep -q 'Please provide a password with at least 12 characters.'; then
  echo "ERROR: E02-T24 failed (registration non-JS submit missing password length validation)."
  exit 1
fi
if ! printf '%s' "${register_non_js_html}" | grep -q 'Password and confirmation must match.'; then
  echo "ERROR: E02-T24 failed (registration non-JS submit missing password match validation)."
  exit 1
fi
if ! printf '%s' "${register_non_js_html}" | grep -q 'aria-describedby="kosmos-register-form-errors"'; then
  echo "ERROR: E02-T24 failed (registration non-JS submit did not keep field-error associations)."
  exit 1
fi

logout_failure_cookie_jar="$(mktemp)"
logout_failure_html="$(curl --silent --show-error --insecure --location --cookie-jar "${logout_failure_cookie_jar}" "https://www.kosmos.local/?kosmos_authentik_action=logout&_wpnonce=invalid")"
rm -f "${logout_failure_cookie_jar}"
if ! printf '%s' "${logout_failure_html}" | grep -q 'We could not complete authentication'; then
  echo "ERROR: E02-T21 failed (missing deterministic recovery messaging for logout failure)."
  exit 1
fi

logout_notice_html="$(curl --silent --show-error --insecure --cookie "kosmos_authentik_notice=logged-out" "https://www.kosmos.local/")"
if ! printf '%s' "${logout_notice_html}" | grep -q 'signed out of WordPress and connected apps'; then
  echo "ERROR: E02-T21 failed (missing deterministic signed-out confirmation notice)."
  exit 1
fi
if ! printf '%s' "${logout_notice_html}" | grep -q 'id="kosmos-authentik-frontend-styles"'; then
  echo "ERROR: E02-T21 failed (notice styling bundle missing)."
  exit 1
fi
if ! printf '%s' "${logout_notice_html}" | grep -q '\.kosmos-auth-notice p'; then
  echo "ERROR: E02-T21 failed (notice readability styling missing)."
  exit 1
fi

logout_nonce="$(${compose_cmd[@]} php -r 'require "/var/www/html/wp-load.php"; echo wp_create_nonce("kosmos_authentik_logout");')"
logout_override_headers="$(curl --silent --show-error --insecure --head "https://www.kosmos.local/?kosmos_authentik_action=logout&_wpnonce=${logout_nonce}&next=https://example.invalid" | tr -d '\r')"
logout_override_location="$(printf '%s\n' "${logout_override_headers}" | awk 'tolower($1)=="location:"{print $2; exit}')"
if [[ "${logout_override_location}" != https://authentik.kosmos.local/application/o/kosmos-wordpress/end-session/* ]]; then
  echo "ERROR: E02-T20 failed (logout action did not route through Authentik end-session endpoint)."
  exit 1
fi
if [[ "${logout_override_location}" != *"next=https%3A%2F%2Fwww.kosmos.local"* ]]; then
  echo "ERROR: E02-T20 failed (logout action post-logout target is not fixed to the WordPress frontpage)."
  exit 1
fi
if [[ "${logout_override_location}" == *"example.invalid"* ]]; then
  echo "ERROR: E02-T20 failed (logout action accepted arbitrary redirect override)."
  exit 1
fi

if ! "${compose_cmd[@]}" php <<'PHP'
<?php
require '/var/www/html/wp-load.php';
require_once ABSPATH . 'wp-admin/includes/plugin-install.php';
require_once ABSPATH . 'wp-admin/includes/theme.php';
require_once ABSPATH . 'wp-admin/includes/class-wp-upgrader.php';
require_once ABSPATH . 'wp-admin/includes/file.php';
require_once ABSPATH . 'wp-admin/includes/misc.php';
require_once ABSPATH . 'wp-admin/includes/class-plugin-upgrader.php';
require_once ABSPATH . 'wp-admin/includes/class-theme-upgrader.php';
require_once ABSPATH . 'wp-admin/includes/plugin.php';

$admin_login = (string) (getenv('KOSMOS_SSO_USER') ?: '');
$admin_user = $admin_login !== '' ? get_user_by('login', $admin_login) : false;
if (!$admin_user) {
    fwrite(STDERR, "missing admin user\n");
    exit(1);
}
wp_set_current_user((int) $admin_user->ID);

$plugin_slug = 'classic-editor';
$plugin_api = plugins_api('plugin_information', [
    'slug' => $plugin_slug,
    'fields' => ['sections' => false],
]);
if (is_wp_error($plugin_api)) {
    fwrite(STDERR, "plugin metadata unavailable\n");
    exit(1);
}
$plugin_upgrader = new Plugin_Upgrader(new Automatic_Upgrader_Skin());
$plugin_install_result = $plugin_upgrader->install((string) $plugin_api->download_link);
if (is_wp_error($plugin_install_result) || $plugin_install_result !== true) {
    fwrite(STDERR, "plugin install failed\n");
    exit(1);
}
if (!file_exists(WP_PLUGIN_DIR . '/classic-editor/classic-editor.php')) {
    fwrite(STDERR, "plugin payload missing after install\n");
    exit(1);
}
delete_plugins(['classic-editor/classic-editor.php']);

$theme_slug = 'twentysixteen';
$theme_api = themes_api('theme_information', ['slug' => $theme_slug]);
if (is_wp_error($theme_api)) {
    fwrite(STDERR, "theme metadata unavailable\n");
    exit(1);
}
$theme_upgrader = new Theme_Upgrader(new Automatic_Upgrader_Skin());
$theme_install_result = $theme_upgrader->install((string) $theme_api->download_link);
if (is_wp_error($theme_install_result) || $theme_install_result !== true) {
    fwrite(STDERR, "theme install failed\n");
    exit(1);
}
if (!wp_get_theme($theme_slug)->exists()) {
    fwrite(STDERR, "theme payload missing after install\n");
    exit(1);
}
delete_theme($theme_slug);

if (wp_get_theme()->get_stylesheet() !== 'saas-software-technology') {
    fwrite(STDERR, "active theme changed during installer validation\n");
    exit(1);
}
PHP
then
  echo "ERROR: E02-T16 failed (wp-admin plugin/theme installer regression detected)."
  exit 1
fi

if ! "${compose_cmd[@]}" php <<'PHP'
<?php
$upload = (string) ini_get('upload_max_filesize');
$post = (string) ini_get('post_max_size');
if ($upload !== '64M' || $post !== '64M') {
    fwrite(STDERR, "php upload/post limits not configured\n");
    exit(1);
}
PHP
then
  echo "ERROR: E02-T17 failed (php upload limits for wp-admin installers are not applied)."
  exit 1
fi

if ! "${compose_cmd[@]}" php <<'PHP'
<?php
require '/var/www/html/wp-load.php';

if (!function_exists('kosmos_frontend_registration_shortcode') || !function_exists('kosmos_authentik_provision_registration') || !function_exists('kosmos_authentik_registration_auto_login_redirect')) {
    fwrite(STDERR, "registration runtime missing\n");
    exit(1);
}

$captured_payload = null;
add_filter('kosmos_authentik_registration_provision_result', static function ($result, $payload) use (&$captured_payload) {
    $captured_payload = $payload;
    return ['status' => 'success'];
}, 10, 2);

$success_result = kosmos_authentik_provision_registration([
    'username' => 'registration-contract-user',
    'email' => 'registration-contract-user@users.kosmos.local',
    'first_name' => 'Registration',
    'last_name' => 'Contract',
    'password' => 'ExamplePassword123!',
    'entitlement_group_slug' => 'kosmos-users',
]);

if (($success_result['status'] ?? '') !== 'success') {
    fwrite(STDERR, "registration success provisioning contract mismatch\n");
    exit(1);
}
if (!is_array($captured_payload) || (string) ($captured_payload['entitlement_group_slug'] ?? '') !== 'kosmos-users') {
    fwrite(STDERR, "registration entitlement payload mismatch\n");
    exit(1);
}
remove_all_filters('kosmos_authentik_registration_provision_result');

$auto_login_username = sprintf('registration-auto-%s', strtolower(wp_generate_password(10, false, false)));
$auto_login_email = sprintf('%s@users.kosmos.local', $auto_login_username);
$expected_login_redirect = 'https://www.kosmos.local/wp-admin/admin-ajax.php?action=openid-connect-authorize&redirect_to=https%3A%2F%2Fauthentik.kosmos.local%2Fif%2Fuser%2F%23%2F';
$auto_login_redirect = kosmos_authentik_registration_auto_login_redirect([
    'username' => $auto_login_username,
    'email' => $auto_login_email,
    'first_name' => 'Auto',
    'last_name' => 'Login',
]);
if ((string) $auto_login_redirect !== $expected_login_redirect) {
    fwrite(STDERR, "registration auto-login redirect mismatch\n");
    exit(1);
}
$auto_login_wp_user = get_user_by('login', $auto_login_username);
if (!$auto_login_wp_user || (int) get_current_user_id() !== (int) $auto_login_wp_user->ID || !is_user_logged_in()) {
    fwrite(STDERR, "registration auto-login wordpress session mismatch\n");
    exit(1);
}
wp_set_current_user(0);
wp_clear_auth_cookie();

$_SERVER['REQUEST_METHOD'] = 'POST';
$_POST = [
    'kosmos_registration_action' => 'register',
    'kosmos_registration_nonce' => wp_create_nonce('kosmos_registration_submit'),
    'username' => 'duplicate-user',
    'email' => 'duplicate-user@users.kosmos.local',
    'first_name' => 'Duplicate',
    'last_name' => 'User',
    'password' => 'ExamplePassword123!',
    'password_confirm' => 'ExamplePassword123!',
];
add_filter('kosmos_authentik_registration_provision_result', static function ($result, $payload = []) {
    return ['status' => 'duplicate'];
}, 10, 2);
$duplicate_html = kosmos_frontend_registration_shortcode();
if (strpos($duplicate_html, 'If you already have an account, use Login from the Account menu.') === false) {
    fwrite(STDERR, "registration duplicate recovery message mismatch\n");
    exit(1);
}
if (strpos($duplicate_html, 'value="duplicate-user"') === false) {
    fwrite(STDERR, "registration duplicate form retention mismatch\n");
    exit(1);
}
if (strpos($duplicate_html, 'ExamplePassword123!') !== false) {
    fwrite(STDERR, "registration form leaked sensitive value\n");
    exit(1);
}
remove_all_filters('kosmos_authentik_registration_provision_result');

$_SERVER['REQUEST_METHOD'] = 'POST';
$_POST = [
    'kosmos_registration_action' => 'register',
    'kosmos_registration_nonce' => wp_create_nonce('kosmos_registration_submit'),
    'username' => 'temporary-user',
    'email' => 'temporary-user@users.kosmos.local',
    'first_name' => 'Temporary',
    'last_name' => 'Failure',
    'password' => 'ExamplePassword123!',
    'password_confirm' => 'ExamplePassword123!',
];
add_filter('kosmos_authentik_registration_provision_result', static function ($result, $payload = []) {
    return ['status' => 'temporary_failure'];
}, 10, 2);
$temporary_html = kosmos_frontend_registration_shortcode();
if (strpos($temporary_html, 'Registration is temporarily unavailable. Please retry in a few minutes.') === false) {
    fwrite(STDERR, "registration temporary failure message mismatch\n");
    exit(1);
}
remove_all_filters('kosmos_authentik_registration_provision_result');

$_SERVER['REQUEST_METHOD'] = 'POST';
$_POST = [
    'kosmos_registration_action' => 'register',
    'kosmos_registration_nonce' => 'invalid',
    'username' => 'nonce-user',
    'email' => 'nonce-user@users.kosmos.local',
    'first_name' => 'Nonce',
    'last_name' => 'Failure',
    'password' => 'ExamplePassword123!',
    'password_confirm' => 'ExamplePassword123!',
];
$nonce_html = kosmos_frontend_registration_shortcode();
if (strpos($nonce_html, 'Security check failed. Please retry.') === false) {
    fwrite(STDERR, "registration nonce validation mismatch\n");
    exit(1);
}

$_POST = [];
$_SERVER['REQUEST_METHOD'] = 'GET';
PHP
then
  echo "ERROR: E02-T23 failed (registration provisioning contract checks failed)."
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

if ! grep -q '^THEME_VERSION=0.8.8$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^THEME_SOURCE_URL=https://downloads.wordpress.org/theme/saas-software-technology.0.8.8.zip$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^THEME_ZIP_SHA256=c8bca5b243a4e462f8c49ddcb2897256a2896d9e607824ee6ad2506d8b859b00$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^THEME_LICENSE_SPDX=GPL-3.0-or-later$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^DECLARED_PLUGINS=openid-connect-generic,login-logout-menu$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_OPENID_CONNECT_GENERIC_VERSION=3.11.3$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_OPENID_CONNECT_GENERIC_SOURCE_URL=https://downloads.wordpress.org/plugin/daggerhart-openid-connect-generic.3.11.3.zip$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_OPENID_CONNECT_GENERIC_ZIP_SHA256=81c009fe8f8f1504b329656d5a41176b5de09febfca4574393889c46387f8a97$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_OPENID_CONNECT_GENERIC_LICENSE_SPDX=GPL-2.0-or-later$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_LOGIN_LOGOUT_MENU_VERSION=1.5.2$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_LOGIN_LOGOUT_MENU_SOURCE_URL=https://downloads.wordpress.org/plugin/login-logout-menu.1.5.2.zip$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_LOGIN_LOGOUT_MENU_ZIP_SHA256=614d8851519999e03263678b9fe088ff5a49c0f7f8b835486b1d45a86953b17b$' .infra/wordpress/vendor/unibiz/manifest.env || ! grep -q '^PLUGIN_LOGIN_LOGOUT_MENU_LICENSE_SPDX=GPL-2.0-or-later$' .infra/wordpress/vendor/unibiz/manifest.env; then
  echo "ERROR: E02-T06a failed (manifest metadata missing)."
  exit 1
fi
if ! grep -q '^saas-software-technology,0.8.8,GPL-3.0-or-later,https://downloads.wordpress.org/theme/saas-software-technology.0.8.8.zip,' .infra/wordpress/vendor/licenses/unibiz-and-plugins.csv || ! grep -q '^openid-connect-generic,3.11.3,GPL-2.0-or-later,https://downloads.wordpress.org/plugin/daggerhart-openid-connect-generic.3.11.3.zip,' .infra/wordpress/vendor/licenses/unibiz-and-plugins.csv || ! grep -q '^login-logout-menu,1.5.2,GPL-2.0-or-later,https://downloads.wordpress.org/plugin/login-logout-menu.1.5.2.zip,' .infra/wordpress/vendor/licenses/unibiz-and-plugins.csv; then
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

if ! grep -qi 'compliance' README.md || ! grep -qi 'backup' README.md || ! grep -qi 'recovery' README.md || ! grep -qi 'saas software technology' README.md || ! grep -qi 'login-logout-menu' README.md || ! grep -q '.infra/wordpress/vendor/unibiz/manifest.env' README.md || ! grep -q '.infra/wordpress/vendor/licenses/unibiz-and-plugins.csv' README.md || ! grep -qi 'plugin version bump workflow' README.md; then
  echo "ERROR: E02-T13 failed (README runbook missing)."
  exit 1
fi

echo "OK: WordPress Epic 02 checks passed (E02-T01..T10b, E02-T13..T19)."
