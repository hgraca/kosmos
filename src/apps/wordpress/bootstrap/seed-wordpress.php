<?php

declare(strict_types=1);

function preflight_repair_partial_wordpress_schema(): void
{
    $dbHostRaw = getenv('WORDPRESS_DB_HOST');
    $dbName = getenv('WORDPRESS_DB_NAME');
    $dbUser = getenv('WORDPRESS_DB_USER');
    $dbPassword = getenv('WORDPRESS_DB_PASSWORD');

    if (!is_string($dbHostRaw) || trim($dbHostRaw) === '' || !is_string($dbName) || trim($dbName) === '' || !is_string($dbUser) || trim($dbUser) === '') {
        return;
    }

    $dbHost = trim($dbHostRaw);
    $dbPort = null;
    if (str_contains($dbHost, ':') && substr_count($dbHost, ':') === 1) {
        [$parsedHost, $parsedPort] = explode(':', $dbHost, 2);
        if ($parsedHost !== '' && ctype_digit($parsedPort)) {
            $dbHost = $parsedHost;
            $dbPort = (int) $parsedPort;
        }
    }

    $mysqli = @new mysqli($dbHost, trim($dbUser), is_string($dbPassword) ? $dbPassword : '', trim($dbName), $dbPort ?? 3306);
    if ($mysqli->connect_errno !== 0) {
        return;
    }

    $tablePrefixRaw = getenv('WORDPRESS_TABLE_PREFIX');
    $tablePrefix = is_string($tablePrefixRaw) && trim($tablePrefixRaw) !== '' ? trim($tablePrefixRaw) : 'wp_';

    $coreSuffixes = [
        'commentmeta',
        'comments',
        'links',
        'options',
        'postmeta',
        'posts',
        'term_relationships',
        'term_taxonomy',
        'termmeta',
        'terms',
        'usermeta',
        'users',
    ];

    $expectedCoreTables = [];
    foreach ($coreSuffixes as $suffix) {
        $expectedCoreTables[] = $tablePrefix . $suffix;
    }

    $like = $mysqli->real_escape_string($tablePrefix) . '%';
    $result = $mysqli->query("SHOW TABLES LIKE '{$like}'");
    if (!$result) {
        $mysqli->close();
        return;
    }

    $existingTables = [];
    while ($row = $result->fetch_row()) {
        if (isset($row[0]) && is_string($row[0])) {
            $existingTables[] = $row[0];
        }
    }
    $result->free();

    $existingCoreCount = 0;
    foreach ($expectedCoreTables as $coreTable) {
        if (in_array($coreTable, $existingTables, true)) {
            $existingCoreCount++;
        }
    }

    $isPartialInstall = $existingCoreCount > 0 && $existingCoreCount < count($expectedCoreTables);

    if (!$isPartialInstall && $existingCoreCount === count($expectedCoreTables)) {
        $optionsTable = $tablePrefix . 'options';
        $optionsTableEscaped = str_replace('`', '``', $optionsTable);
        $siteUrlQuery = $mysqli->query("SELECT option_value FROM `{$optionsTableEscaped}` WHERE option_name='siteurl' LIMIT 1");
        if (!$siteUrlQuery || $siteUrlQuery->num_rows === 0) {
            $isPartialInstall = true;
        }
        if ($siteUrlQuery) {
            $siteUrlQuery->free();
        }
    }

    if ($isPartialInstall) {
        foreach ($existingTables as $tableName) {
            $tableNameEscaped = str_replace('`', '``', $tableName);
            $mysqli->query("DROP TABLE IF EXISTS `{$tableNameEscaped}`");
        }
    }

    $mysqli->close();
}

preflight_repair_partial_wordpress_schema();

if (!defined('ABSPATH')) {
    if (!defined('WP_INSTALLING')) {
        define('WP_INSTALLING', true);
    }
    if (!isset($_SERVER['HTTP_HOST'])) {
        $_SERVER['HTTP_HOST'] = 'www.kosmos.local';
    }
    if (!isset($_SERVER['REQUEST_URI'])) {
        $_SERVER['REQUEST_URI'] = '/';
    }
    if (!isset($_SERVER['SERVER_PROTOCOL'])) {
        $_SERVER['SERVER_PROTOCOL'] = 'HTTP/1.1';
    }
    require '/var/www/html/wp-load.php';
}

require_once ABSPATH . 'wp-admin/includes/upgrade.php';
require_once ABSPATH . 'wp-admin/includes/file.php';
require_once ABSPATH . 'wp-admin/includes/plugin.php';
require_once ABSPATH . 'wp-admin/includes/theme.php';

const MANAGED_THEME_SLUG = 'saas-software-technology';
const MANAGED_THEME_VERSION = '0.8.8';
const MANAGED_THEME_ZIP_FILE = 'saas-software-technology.0.8.8.zip';
const MANAGED_PLUGIN_SLUG = 'login-logout-menu';
const MANAGED_PLUGIN_VERSION = '1.5.2';
const MANAGED_PLUGIN_ZIP_FILE = 'login-logout-menu.1.5.2.zip';
const OIDC_PLUGIN_DIR = 'daggerhart-openid-connect-generic';
const OIDC_PLUGIN_VERSION = '3.11.3';
const OIDC_PLUGIN_ZIP_FILE = 'daggerhart-openid-connect-generic.3.11.3.zip';
const ARTIFACTS_DIR = '/tmp/kosmos-seed/artifacts';

function fail_seed(string $reason): void
{
    fwrite(STDERR, "WORDPRESS_SEED_STATUS=FAILED reason={$reason}\n");
    exit(1);
}

function required_env(string $key): string
{
    $value = getenv($key);
    if ($value === false || trim($value) === '') {
        fail_seed("missing_env_{$key}");
    }

    return trim($value);
}

function remove_path(string $path): void
{
    if (!file_exists($path) && !is_link($path)) {
        return;
    }

    if (is_file($path) || is_link($path)) {
        if (!@unlink($path)) {
            fail_seed('path_delete_failed');
        }

        return;
    }

    $entries = scandir($path);
    if (!is_array($entries)) {
        fail_seed('path_scan_failed');
    }

    foreach ($entries as $entry) {
        if ($entry === '.' || $entry === '..') {
            continue;
        }
        remove_path($path . '/' . $entry);
    }

    if (!@rmdir($path)) {
        fail_seed('path_remove_dir_failed');
    }
}

function copy_tree(string $source, string $target): void
{
    if (!is_dir($source)) {
        fail_seed('copy_source_missing');
    }

    if (!is_dir($target) && !mkdir($target, 0775, true)) {
        fail_seed('copy_target_create_failed');
    }

    $entries = scandir($source);
    if (!is_array($entries)) {
        fail_seed('copy_scan_failed');
    }

    foreach ($entries as $entry) {
        if ($entry === '.' || $entry === '..') {
            continue;
        }

        $sourcePath = $source . '/' . $entry;
        $targetPath = $target . '/' . $entry;

        if (is_dir($sourcePath)) {
            copy_tree($sourcePath, $targetPath);
            continue;
        }

        if (!copy($sourcePath, $targetPath)) {
            fail_seed('copy_file_failed');
        }
    }
}

function install_zip_package_from_artifact(string $zipFileName, string $destinationRoot, string $expectedDirName, string $reasonPrefix): void
{
    $artifactZipPath = ARTIFACTS_DIR . '/' . $zipFileName;
    if (!is_file($artifactZipPath)) {
        fail_seed($reasonPrefix . '_artifact_missing');
    }

    $zipPath = sys_get_temp_dir() . '/kosmos-seed-artifact-' . wp_generate_password(16, false, false) . '.zip';
    if (!copy($artifactZipPath, $zipPath)) {
        fail_seed($reasonPrefix . '_artifact_copy_failed');
    }

    $extractRoot = sys_get_temp_dir() . '/kosmos-seed-' . wp_generate_password(12, false, false);
    if (!mkdir($extractRoot, 0700, true)) {
        @unlink($zipPath);
        fail_seed($reasonPrefix . '_extract_dir_create_failed');
    }

    $zip = new ZipArchive();
    if ($zip->open($zipPath) !== true) {
        @unlink($zipPath);
        remove_path($extractRoot);
        fail_seed($reasonPrefix . '_zip_open_failed');
    }

    if (!$zip->extractTo($extractRoot)) {
        $zip->close();
        @unlink($zipPath);
        remove_path($extractRoot);
        fail_seed($reasonPrefix . '_zip_extract_failed');
    }
    $zip->close();
    @unlink($zipPath);

    $sourceDir = $extractRoot . '/' . $expectedDirName;
    if (!is_dir($sourceDir)) {
        $entries = scandir($extractRoot);
        if (!is_array($entries)) {
            remove_path($extractRoot);
            fail_seed($reasonPrefix . '_extract_scan_failed');
        }

        $dirs = [];
        foreach ($entries as $entry) {
            if ($entry === '.' || $entry === '..') {
                continue;
            }
            if (is_dir($extractRoot . '/' . $entry)) {
                $dirs[] = $entry;
            }
        }

        if (count($dirs) !== 1) {
            remove_path($extractRoot);
            fail_seed($reasonPrefix . '_extract_layout_invalid');
        }

        $sourceDir = $extractRoot . '/' . $dirs[0];
    }

    $targetDir = rtrim($destinationRoot, '/') . '/' . $expectedDirName;
    remove_path($targetDir);

    if (!@rename($sourceDir, $targetDir)) {
        copy_tree($sourceDir, $targetDir);
    }

    remove_path($extractRoot);
}

function ensure_managed_theme(): void
{
    $installedTheme = wp_get_theme(MANAGED_THEME_SLUG);
    $installedVersion = $installedTheme->exists() ? trim((string) $installedTheme->get('Version')) : '';

    if ($installedVersion !== MANAGED_THEME_VERSION) {
        install_zip_package_from_artifact(MANAGED_THEME_ZIP_FILE, WP_CONTENT_DIR . '/themes', MANAGED_THEME_SLUG, 'theme');
    }

    switch_theme(MANAGED_THEME_SLUG);

    $activeTheme = wp_get_theme();
    if ($activeTheme->get_stylesheet() !== MANAGED_THEME_SLUG) {
        fail_seed('theme_activate_failed');
    }

}

function resolve_managed_plugin_file(): string
{
    $plugins = get_plugins();
    foreach ($plugins as $pluginFile => $_pluginMeta) {
        if (!is_string($pluginFile)) {
            continue;
        }
        if (str_starts_with($pluginFile, MANAGED_PLUGIN_SLUG . '/')) {
            return $pluginFile;
        }
    }

    return '';
}

function ensure_managed_plugin(): void
{
    $pluginFile = resolve_managed_plugin_file();
    $plugins = get_plugins();
    $installedVersion = $pluginFile !== '' ? trim((string) ($plugins[$pluginFile]['Version'] ?? '')) : '';

    if ($installedVersion !== MANAGED_PLUGIN_VERSION) {
        if ($pluginFile !== '' && is_plugin_active($pluginFile)) {
            deactivate_plugins($pluginFile, true);
        }

        install_zip_package_from_artifact(MANAGED_PLUGIN_ZIP_FILE, WP_PLUGIN_DIR, MANAGED_PLUGIN_SLUG, 'plugin');
        wp_clean_plugins_cache(true);
    }

    $pluginFile = resolve_managed_plugin_file();
    if ($pluginFile === '') {
        fail_seed('plugin_not_found_after_install');
    }

    $activationResult = activate_plugin($pluginFile);
    if (is_wp_error($activationResult)) {
        fail_seed('plugin_activate_failed');
    }

    if (!is_plugin_active($pluginFile)) {
        fail_seed('plugin_not_active');
    }
}

function resolve_oidc_plugin_file(): string
{
    $plugins = get_plugins();
    foreach ($plugins as $pluginFile => $_pluginMeta) {
        if (!is_string($pluginFile)) {
            continue;
        }
        if (basename($pluginFile) === 'openid-connect-generic.php') {
            return $pluginFile;
        }
    }

    return '';
}

function ensure_oidc_plugin(): void
{
    $pluginFile = resolve_oidc_plugin_file();
    $plugins = get_plugins();
    $installedVersion = $pluginFile !== '' ? trim((string) ($plugins[$pluginFile]['Version'] ?? '')) : '';

    if ($installedVersion !== OIDC_PLUGIN_VERSION) {
        if ($pluginFile !== '' && is_plugin_active($pluginFile)) {
            deactivate_plugins($pluginFile, true);
        }

        install_zip_package_from_artifact(OIDC_PLUGIN_ZIP_FILE, WP_PLUGIN_DIR, OIDC_PLUGIN_DIR, 'oidc_plugin');
        wp_clean_plugins_cache(true);
    }

    $pluginFile = resolve_oidc_plugin_file();
    if ($pluginFile === '') {
        fail_seed('oidc_plugin_not_found_after_install');
    }

    $activationResult = activate_plugin($pluginFile);
    if (is_wp_error($activationResult)) {
        fail_seed('oidc_plugin_activate_failed');
    }

    if (!is_plugin_active($pluginFile)) {
        fail_seed('oidc_plugin_not_active');
    }

    // Enable allow_internal_idp so wp_remote_post() (not wp_safe_remote_post()) is used
    // for the token endpoint — required because the internal hostname `authentik` has no TLD
    // and resolves to a private cluster IP, which wp_safe_remote_post() blocks by default.
    $oidcSettings = (array) get_option('openid_connect_generic_settings', []);
    $oidcSettings['allow_internal_idp'] = 1;
    update_option('openid_connect_generic_settings', $oidcSettings);
}

function wordpress_core_installed(): bool
{
    global $wpdb;
    if (!isset($wpdb) || !($wpdb instanceof wpdb)) {
        return false;
    }

    $optionsTable = $wpdb->options;
    if (!is_string($optionsTable) || $optionsTable === '') {
        return false;
    }

    $tableExists = $wpdb->get_var($wpdb->prepare('SHOW TABLES LIKE %s', $optionsTable));
    if (!is_string($tableExists) || $tableExists === '') {
        return false;
    }

    $siteUrl = $wpdb->get_var("SELECT option_value FROM {$optionsTable} WHERE option_name = 'siteurl' LIMIT 1");
    return is_string($siteUrl) && $siteUrl !== '';
}

function drop_wordpress_tables(): void
{
    global $wpdb;
    if (!isset($wpdb) || !($wpdb instanceof wpdb)) {
        fail_seed('wpdb_unavailable');
    }

    $like = $wpdb->esc_like($wpdb->prefix) . '%';
    $tables = $wpdb->get_col($wpdb->prepare('SHOW TABLES LIKE %s', $like));
    if (!is_array($tables)) {
        return;
    }

    foreach ($tables as $table) {
        if (!is_string($table) || $table === '') {
            continue;
        }
        $wpdb->query("DROP TABLE IF EXISTS `{$table}`");
    }
}

function upsert_page(string $slug, string $title, string $content): int
{
    $existing = get_page_by_path($slug, OBJECT, 'page');
    $postData = [
        'post_type' => 'page',
        'post_name' => $slug,
        'post_title' => $title,
        'post_content' => $content,
        'post_status' => 'publish',
    ];

    if ($existing instanceof WP_Post) {
        $postData['ID'] = $existing->ID;
        $postId = wp_update_post($postData, true);
    } else {
        $postId = wp_insert_post($postData, true);
    }

    if (is_wp_error($postId) || (int) $postId <= 0) {
        fail_seed('page_upsert_failed_' . $slug);
    }

    return (int) $postId;
}

function upsert_seed_page_from_json(string $seedDir, string $slug): int
{
    $seedFile = $seedDir . '/' . $slug . '.json';
    if (!file_exists($seedFile)) {
        fail_seed('missing_seed_file_' . $slug);
    }

    $raw = file_get_contents($seedFile);
    if ($raw === false) {
        fail_seed('seed_read_failed_' . $slug);
    }

    $decoded = json_decode($raw, true);
    if (!is_array($decoded)) {
        fail_seed('seed_invalid_json_' . $slug);
    }

    $title = trim((string) ($decoded['title'] ?? ''));
    $content = (string) ($decoded['content'] ?? '');
    if ($title === '' || $content === '') {
        fail_seed('seed_missing_fields_' . $slug);
    }

    return upsert_page($slug, $title, $content);
}

function ensure_primary_menu(int $samplePageId, int $platformPageId, int $pricingPageId, int $securityPageId, int $contactPageId): void
{
    $menuName = 'Primary Navigation';
    $menu = wp_get_nav_menu_object($menuName);
    if (!$menu) {
        $menuId = wp_create_nav_menu($menuName);
        if (is_wp_error($menuId) || (int) $menuId <= 0) {
            fail_seed('primary_menu_create_failed');
        }
        $menu = wp_get_nav_menu_object((int) $menuId);
    }

    if (!$menu || (int) ($menu->term_id ?? 0) <= 0) {
        fail_seed('primary_menu_missing');
    }

    $menuId = (int) $menu->term_id;
    $existingItems = wp_get_nav_menu_items($menuId, ['post_status' => 'any']);
    if (is_array($existingItems)) {
        foreach ($existingItems as $item) {
            $itemId = (int) ($item->ID ?? 0);
            if ($itemId > 0) {
                wp_delete_post($itemId, true);
            }
        }
    }

    $position = 1;
    $addPageItem = static function (int $pageId, string $title, int $parentId = 0) use ($menuId, &$position): int {
        $itemId = wp_update_nav_menu_item($menuId, 0, [
            'menu-item-object-id' => $pageId,
            'menu-item-object' => 'page',
            'menu-item-type' => 'post_type',
            'menu-item-title' => $title,
            'menu-item-status' => 'publish',
            'menu-item-position' => $position++,
            'menu-item-parent-id' => $parentId,
        ]);
        if (is_wp_error($itemId) || (int) $itemId <= 0) {
            fail_seed('primary_menu_item_create_failed_' . strtolower(str_replace(' ', '_', $title)));
        }

        return (int) $itemId;
    };

    $addCustomItem = static function (string $title, string $url, int $parentId = 0) use ($menuId, &$position): int {
        $itemId = wp_update_nav_menu_item($menuId, 0, [
            'menu-item-title' => $title,
            'menu-item-url' => $url,
            'menu-item-type' => 'custom',
            'menu-item-status' => 'publish',
            'menu-item-position' => $position++,
            'menu-item-parent-id' => $parentId,
        ]);
        if (is_wp_error($itemId) || (int) $itemId <= 0) {
            fail_seed('primary_menu_custom_item_create_failed_' . strtolower(str_replace(' ', '_', $title)));
        }

        return (int) $itemId;
    };

    $addPageItem($samplePageId, 'Sample page');
    $addPageItem($platformPageId, 'Platform');
    $addPageItem($pricingPageId, 'Pricing');
    $addPageItem($securityPageId, 'Security');
    $addPageItem($contactPageId, 'Contact');

    $accountId = $addCustomItem('Account', '#kosmos-account#');
    $addCustomItem('Login/Logout', '#kosmos-login-logout#', $accountId);
    $addCustomItem('Dashboard', '#kosmos-dashboard#', $accountId);
    $addCustomItem('User', '#loginpress-username#', $accountId);
    $addCustomItem('Register', '#loginpress-register#', $accountId);

    $locations = get_theme_mod('nav_menu_locations');
    if (!is_array($locations)) {
        $locations = [];
    }
    $locations['primary'] = $menuId;
    set_theme_mod('nav_menu_locations', $locations);
}

function ensure_kosmos_mu_plugin(): void
{
    $muPluginsDir = WP_CONTENT_DIR . '/mu-plugins';
    if (!is_dir($muPluginsDir) && !wp_mkdir_p($muPluginsDir)) {
        fail_seed('mu_plugins_dir_create_failed');
    }

    foreach (['kosmos-authentik-sso.php', 'kosmos-menu-login-widget.php'] as $legacyMuPlugin) {
        $legacyPath = $muPluginsDir . '/' . $legacyMuPlugin;
        if (file_exists($legacyPath) && !unlink($legacyPath)) {
            fail_seed('legacy_mu_plugin_remove_failed');
        }
    }

    $pluginPath = $muPluginsDir . '/kosmos-front-auth.php';
    $pluginCode = <<<'PHP'
<?php
if (!defined('ABSPATH')) {
    exit;
}

function kosmos_profile_url() {
    $page = get_page_by_path('profile', OBJECT, 'page');
    if ($page instanceof WP_Post) {
        return get_permalink($page);
    }
    return home_url('/profile/');
}

function kosmos_register_url() {
    $page = get_page_by_path('register', OBJECT, 'page');
    if ($page instanceof WP_Post) {
        return get_permalink($page);
    }
    return home_url('/register/');
}

function kosmos_is_front_auth_page() {
    if (is_admin()) {
        return false;
    }

    if (is_page('profile') || is_page('register')) {
        return true;
    }

    return false;
}

function kosmos_front_auth_styles() {
    if (!kosmos_is_front_auth_page()) {
        return;
    }

    echo '<style id="kosmos-front-auth-styles">';
    echo '.kosmos-profile-page.kosmos-page{max-width:920px;margin:0 auto;}';
    echo '.kosmos-profile-shell.kosmos-section{padding-top:0;}';
    echo '.kosmos-profile-card{max-width:760px;}';
    echo '.kosmos-profile-title{margin:0 0 .5rem;font-size:clamp(1.7rem,2.8vw,2.3rem);line-height:1.12;letter-spacing:-.02em;font-weight:700;}';
    echo '.kosmos-profile-intro{margin:0 0 1.2rem;color:rgba(15,23,42,.78);font-size:1.03rem;line-height:1.65;max-width:62ch;}';
    echo '.kosmos-form-notice{border-radius:14px;padding:.95rem 1.1rem;margin:0 0 1rem;font-size:.95rem;line-height:1.5;}';
    echo '.kosmos-form-notice--success{background:#f0fdf4;border:1px solid #86efac;color:#14532d;}';
    echo '.kosmos-form-notice--error{background:#fff1f2;border:1px solid #fda4af;color:#9f1239;}';
    echo '.kosmos-form-notice--error ul{margin:.6rem 0 0 1.1rem;}';
    echo '.kosmos-profile-form{display:block;}';
    echo '.kosmos-profile-form .wp-block-columns{margin:0 0 1rem;gap:1.25rem;}';
    echo '.kosmos-profile-form .wp-block-column{margin:0;}';
    echo '.kosmos-profile-form-row{margin:0;display:flex;flex-direction:column;gap:.45rem;}';
    echo '.kosmos-profile-form-row label{font-weight:600;font-size:.92rem;letter-spacing:.01em;color:rgba(15,23,42,.86);}';
    echo '.kosmos-profile-form-row input{appearance:none;border:1px solid rgba(15,23,42,.18);border-radius:14px;padding:.82rem .98rem;line-height:1.25;background:#fff;}';
    echo '.kosmos-profile-form-row input:focus,.kosmos-profile-form-row input:focus-visible{outline:none;border-color:var(--wp--preset--color--contrast,#0f172a);box-shadow:0 0 0 3px rgba(15,23,42,.18);}';
    echo '.kosmos-profile-form-row input[readonly]{background:#f8fafc;color:#475467;}';
    echo '.kosmos-profile-form__actions{margin:.35rem 0 0;}';
    echo '.kosmos-profile-form__actions .wp-block-button{margin:0;}';
    echo '.kosmos-profile-form__actions .wp-element-button{border:0;border-radius:12px;padding:.78rem 1.25rem;background:var(--wp--preset--color--contrast,#0f172a);color:var(--wp--preset--color--base,#fff);font-weight:600;cursor:pointer;transition:transform .12s ease,opacity .12s ease;}';
    echo '.kosmos-profile-form__actions .wp-element-button:hover{opacity:.92;}';
    echo '.kosmos-profile-form__actions .wp-element-button:active{transform:translateY(1px);}';
    echo '.kosmos-profile-form__actions .wp-element-button:focus,.kosmos-profile-form__actions .wp-element-button:focus-visible{outline:none;box-shadow:0 0 0 3px rgba(15,23,42,.2);}';
    echo '.kosmos-auth-footnote{margin:.9rem 0 0;font-size:.92rem;color:#475467;}';
    echo '.kosmos-auth-footnote a{font-weight:600;text-underline-offset:.18em;}';
    echo '@media (max-width:900px){.kosmos-profile-form .wp-block-columns{display:block;margin:0 0 .7rem;}.kosmos-profile-form .wp-block-column{margin:0 0 .9rem;}}';
    echo '</style>';
}

add_action('wp_head', 'kosmos_front_auth_styles', 100);

function kosmos_profile_form_shortcode() {
    if (!is_user_logged_in()) {
        return '<section class="kosmos-profile-page kosmos-page wp-block-group"><div class="kosmos-profile-shell kosmos-section wp-block-group"><div class="kosmos-profile-card kosmos-contact-panel wp-block-group"><p class="kosmos-profile-intro">Please login to access your profile.</p></div></div></section>';
    }

    $userId = (int) get_current_user_id();
    $user = get_userdata($userId);
    if (!$user) {
        return '<p>Unable to load profile.</p>';
    }

    $errors = [];
    $success = '';
    $requestMethod = isset($_SERVER['REQUEST_METHOD']) ? (string) $_SERVER['REQUEST_METHOD'] : '';
    if ($requestMethod === 'POST' && isset($_POST['kosmos_profile_action']) && wp_unslash((string) $_POST['kosmos_profile_action']) === 'update') {
        $nonce = isset($_POST['kosmos_profile_nonce']) ? sanitize_text_field(wp_unslash((string) $_POST['kosmos_profile_nonce'])) : '';
        if (!wp_verify_nonce($nonce, 'kosmos_profile_update')) {
            $errors[] = 'Security check failed. Please try again.';
        }

        $email = sanitize_email(wp_unslash((string) ($_POST['user_email'] ?? '')));
        $displayName = sanitize_text_field(wp_unslash((string) ($_POST['display_name'] ?? '')));
        $firstName = sanitize_text_field(wp_unslash((string) ($_POST['first_name'] ?? '')));
        $lastName = sanitize_text_field(wp_unslash((string) ($_POST['last_name'] ?? '')));
        $password = (string) wp_unslash((string) ($_POST['password'] ?? ''));
        $passwordConfirm = (string) wp_unslash((string) ($_POST['password_confirm'] ?? ''));

        if (!is_email($email)) {
            $errors[] = 'Email must be valid.';
        } else {
            $owner = email_exists($email);
            if ($owner && (int) $owner !== $userId) {
                $errors[] = 'Email is already in use.';
            }
        }

        if ($displayName === '') {
            $errors[] = 'Display name is required.';
        }

        if ($password !== '' || $passwordConfirm !== '') {
            if ($password !== $passwordConfirm) {
                $errors[] = 'Passwords do not match.';
            } elseif (strlen($password) < 12) {
                $errors[] = 'Password must have at least 12 characters.';
            }
        }

        if (empty($errors)) {
            $payload = [
                'ID' => $userId,
                'user_email' => $email,
                'display_name' => $displayName,
                'first_name' => $firstName,
                'last_name' => $lastName,
            ];
            if ($password !== '') {
                $payload['user_pass'] = $password;
            }
            $updated = wp_update_user($payload);
            if (is_wp_error($updated)) {
                foreach ($updated->get_error_messages() as $message) {
                    $errors[] = (string) $message;
                }
            } else {
                $success = 'Profile updated successfully.';
                $user = get_userdata($userId);
            }
        }
    }

    ob_start();
    $firstNameValue = (string) get_user_meta($userId, 'first_name', true);
    $lastNameValue = (string) get_user_meta($userId, 'last_name', true);
    ?>
    <section class="kosmos-profile-page kosmos-page wp-block-group">
      <div class="kosmos-profile-shell kosmos-section wp-block-group">
      <div class="kosmos-profile-card kosmos-contact-panel wp-block-group">
        <p class="kosmos-profile-intro">Manage your account details from the front page.</p>
        <?php if ($success !== '') : ?>
          <p class="kosmos-form-notice kosmos-form-notice--success" role="status"><?php echo esc_html($success); ?></p>
        <?php endif; ?>
        <?php if (!empty($errors)) : ?>
          <div id="kosmos-profile-form-errors" class="kosmos-form-notice kosmos-form-notice--error" role="alert">
            <strong>Please review the highlighted fields.</strong>
            <ul>
              <?php foreach ($errors as $error) : ?>
                <li><?php echo esc_html((string) $error); ?></li>
              <?php endforeach; ?>
            </ul>
          </div>
        <?php endif; ?>
        <form class="kosmos-profile-form" method="post" action="<?php echo esc_url(kosmos_profile_url()); ?>">
          <?php echo wp_nonce_field('kosmos_profile_update', 'kosmos_profile_nonce', true, false); ?>
          <input type="hidden" name="kosmos_profile_action" value="update" />
          <div class="wp-block-columns">
            <div class="wp-block-column"><p class="kosmos-profile-form-row"><label for="profile_username">Username</label><input id="profile_username" type="text" value="<?php echo esc_attr((string) $user->user_login); ?>" readonly /></p></div>
            <div class="wp-block-column"><p class="kosmos-profile-form-row"><label for="profile_email">Email</label><input id="profile_email" type="email" name="user_email" value="<?php echo esc_attr((string) $user->user_email); ?>" required <?php echo !empty($errors) ? 'aria-invalid="true" aria-describedby="kosmos-profile-form-errors"' : ''; ?> /></p></div>
          </div>
          <div class="wp-block-columns">
            <div class="wp-block-column"><p class="kosmos-profile-form-row"><label for="profile_display_name">Display name</label><input id="profile_display_name" type="text" name="display_name" value="<?php echo esc_attr((string) $user->display_name); ?>" required <?php echo !empty($errors) ? 'aria-invalid="true" aria-describedby="kosmos-profile-form-errors"' : ''; ?> /></p></div>
            <div class="wp-block-column"><p class="kosmos-profile-form-row"><label for="profile_first_name">First name</label><input id="profile_first_name" type="text" name="first_name" value="<?php echo esc_attr($firstNameValue); ?>" /></p></div>
          </div>
          <div class="wp-block-columns">
            <div class="wp-block-column"><p class="kosmos-profile-form-row"><label for="profile_last_name">Last name</label><input id="profile_last_name" type="text" name="last_name" value="<?php echo esc_attr($lastNameValue); ?>" /></p></div>
            <div class="wp-block-column"><p class="kosmos-profile-form-row"><label for="profile_password">New password</label><input id="profile_password" type="password" name="password" autocomplete="new-password" <?php echo !empty($errors) ? 'aria-describedby="kosmos-profile-form-errors"' : ''; ?> /></p></div>
          </div>
          <div class="wp-block-columns">
            <div class="wp-block-column"><p class="kosmos-profile-form-row"><label for="profile_password_confirm">Confirm password</label><input id="profile_password_confirm" type="password" name="password_confirm" autocomplete="new-password" <?php echo !empty($errors) ? 'aria-describedby="kosmos-profile-form-errors"' : ''; ?> /></p></div>
          </div>
          <div class="kosmos-profile-form__actions wp-block-buttons"><div class="wp-block-button"><button type="submit" class="wp-block-button__link wp-element-button">Save profile</button></div></div>
        </form>
      </div>
      </div>
    </section>
    <?php
    return (string) ob_get_clean();
}

function kosmos_registration_form_shortcode() {
    if (is_user_logged_in()) {
        return '<section class="kosmos-profile-page kosmos-page wp-block-group"><div class="kosmos-profile-shell kosmos-section wp-block-group"><div class="kosmos-profile-card kosmos-contact-panel wp-block-group"><p class="kosmos-profile-intro">You are already signed in.</p></div></div></section>';
    }

    $errors = [];
    $success = '';
    $username = '';
    $email = '';
    $firstName = '';
    $lastName = '';
    $requestMethod = isset($_SERVER['REQUEST_METHOD']) ? (string) $_SERVER['REQUEST_METHOD'] : '';

    if ($requestMethod === 'POST' && isset($_POST['kosmos_register_action']) && wp_unslash((string) $_POST['kosmos_register_action']) === 'register') {
        $nonce = isset($_POST['kosmos_register_nonce']) ? sanitize_text_field(wp_unslash((string) $_POST['kosmos_register_nonce'])) : '';
        if (!wp_verify_nonce($nonce, 'kosmos_register_submit')) {
            $errors[] = 'Security check failed. Please try again.';
        }

        $username = sanitize_user(wp_unslash((string) ($_POST['username'] ?? '')), true);
        $email = sanitize_email(wp_unslash((string) ($_POST['email'] ?? '')));
        $firstName = sanitize_text_field(wp_unslash((string) ($_POST['first_name'] ?? '')));
        $lastName = sanitize_text_field(wp_unslash((string) ($_POST['last_name'] ?? '')));
        $password = (string) wp_unslash((string) ($_POST['password'] ?? ''));
        $passwordConfirm = (string) wp_unslash((string) ($_POST['password_confirm'] ?? ''));

        if ($username === '' || strlen($username) < 3) {
            $errors[] = 'Username must have at least 3 characters.';
        }
        if (!is_email($email)) {
            $errors[] = 'Email must be valid.';
        }
        if ($password === '' || strlen($password) < 12) {
            $errors[] = 'Password must have at least 12 characters.';
        }
        if ($password !== $passwordConfirm) {
            $errors[] = 'Passwords do not match.';
        }
        if (username_exists($username)) {
            $errors[] = 'Username already exists.';
        }
        if (email_exists($email)) {
            $errors[] = 'Email already exists.';
        }

        if (empty($errors)) {
            $userId = wp_create_user($username, $password, $email);
            if (is_wp_error($userId) || (int) $userId <= 0) {
                $errors[] = 'Unable to create user with provided details.';
            } else {
                $user = get_user_by('id', (int) $userId);
                if ($user instanceof WP_User) {
                    $user->set_role('subscriber');
                }
                $displayName = trim($firstName . ' ' . $lastName);
                $updatePayload = [
                    'ID' => (int) $userId,
                    'first_name' => $firstName,
                    'last_name' => $lastName,
                ];
                if ($displayName !== '') {
                    $updatePayload['display_name'] = $displayName;
                }
                wp_update_user($updatePayload);
                kosmos_sync_user_to_authentik($username, $email, $password);
                $success = 'Account created successfully. You can now login.';
                $username = '';
                $email = '';
                $firstName = '';
                $lastName = '';
            }
        }
    }

    ob_start();
    ?>
    <section class="kosmos-profile-page kosmos-page wp-block-group">
      <div class="kosmos-profile-shell kosmos-section wp-block-group">
      <div class="kosmos-profile-card kosmos-contact-panel wp-block-group">
        <p class="kosmos-profile-intro">Create your account and get started with the Kosmos workspace.</p>
        <?php if ($success !== '') : ?>
          <p class="kosmos-form-notice kosmos-form-notice--success" role="status"><?php echo esc_html($success); ?></p>
        <?php endif; ?>
        <?php if (!empty($errors)) : ?>
          <div id="kosmos-register-form-errors" class="kosmos-form-notice kosmos-form-notice--error" role="alert">
            <strong>Please review the highlighted fields.</strong>
            <ul>
              <?php foreach ($errors as $error) : ?>
                <li><?php echo esc_html((string) $error); ?></li>
              <?php endforeach; ?>
            </ul>
          </div>
        <?php endif; ?>
        <form class="kosmos-profile-form" method="post" action="<?php echo esc_url(kosmos_register_url()); ?>">
          <?php echo wp_nonce_field('kosmos_register_submit', 'kosmos_register_nonce', true, false); ?>
          <input type="hidden" name="kosmos_register_action" value="register" />
          <div class="wp-block-columns">
            <div class="wp-block-column"><p class="kosmos-profile-form-row"><label for="register_username">Username</label><input id="register_username" type="text" name="username" value="<?php echo esc_attr($username); ?>" required placeholder="Choose your username" <?php echo !empty($errors) ? 'aria-invalid="true" aria-describedby="kosmos-register-form-errors"' : ''; ?> /></p></div>
            <div class="wp-block-column"><p class="kosmos-profile-form-row"><label for="register_email">Email</label><input id="register_email" type="email" name="email" value="<?php echo esc_attr($email); ?>" required <?php echo !empty($errors) ? 'aria-invalid="true" aria-describedby="kosmos-register-form-errors"' : ''; ?> /></p></div>
          </div>
          <div class="wp-block-columns">
            <div class="wp-block-column"><p class="kosmos-profile-form-row"><label for="register_first_name">First name</label><input id="register_first_name" type="text" name="first_name" value="<?php echo esc_attr($firstName); ?>" /></p></div>
            <div class="wp-block-column"><p class="kosmos-profile-form-row"><label for="register_last_name">Last name</label><input id="register_last_name" type="text" name="last_name" value="<?php echo esc_attr($lastName); ?>" /></p></div>
          </div>
          <div class="wp-block-columns">
            <div class="wp-block-column"><p class="kosmos-profile-form-row"><label for="register_password">Password</label><input id="register_password" type="password" name="password" autocomplete="new-password" required <?php echo !empty($errors) ? 'aria-describedby="kosmos-register-form-errors"' : ''; ?> /></p></div>
            <div class="wp-block-column"><p class="kosmos-profile-form-row"><label for="register_password_confirm">Confirm password</label><input id="register_password_confirm" type="password" name="password_confirm" autocomplete="new-password" required <?php echo !empty($errors) ? 'aria-describedby="kosmos-register-form-errors"' : ''; ?> /></p></div>
          </div>
          <div class="kosmos-profile-form__actions wp-block-buttons"><div class="wp-block-button"><button type="submit" class="wp-block-button__link wp-element-button">Create account</button></div></div>
        </form>
        <p class="kosmos-auth-footnote">Already registered? <a href="<?php echo esc_url(wp_login_url(kosmos_profile_url())); ?>">Sign in to your account</a>.</p>
      </div>
      </div>
    </section>
    <?php
    return (string) ob_get_clean();
}

add_shortcode('kosmos_profile_form', 'kosmos_profile_form_shortcode');
add_shortcode('kosmos_registration_form', 'kosmos_registration_form_shortcode');

add_filter('wp_nav_menu_objects', static function ($items) {
    if (!is_array($items)) {
        return $items;
    }

    $filtered = [];
    foreach ($items as $item) {
        if (!is_object($item)) {
            continue;
        }

         $url = (string) ($item->url ?? '');
         if ($url === '#loginpress-login-logout#' || $url === '#kosmos-login-logout#') {
             if (is_user_logged_in()) {
                 $item->title = 'Logout';
                 $item->url = wp_logout_url(home_url('/'));
             } else {
                 $item->title = 'Login';
                 $item->url = oidcg_get_authentication_url();
             }
         } elseif ($url === '#kosmos-dashboard#') {
             if (!is_user_logged_in()) {
                 continue;
             }
             $item->title = 'Dashboard';
             $item->url = rtrim(OIDC_ISSUER, '/') . '/if/user/';
         } elseif (
            $url === '#loginpress-username#'
            || $url === '#loginpress-profile#'
            || str_contains($url, '/wp-admin/profile.php')
        ) {
            if (!is_user_logged_in()) {
                continue;
            }
            $user = wp_get_current_user();
            $item->title = $user->display_name !== '' ? $user->display_name : $user->user_login;
            $item->url = kosmos_profile_url();
        } elseif (
            $url === '#loginpress-register#'
            || str_contains($url, 'wp-login.php?action=register')
            || str_contains($url, '/register')
        ) {
            if (is_user_logged_in()) {
                continue;
            }
            $item->title = 'Register';
            $item->url = kosmos_register_url();
        }

        $filtered[] = $item;
    }

    return $filtered;
}, 999);

add_filter('nav_menu_link_attributes', static function ($atts, $item) {
    if (!is_object($item)) {
        return $atts;
    }

    if (((string) ($item->url ?? '')) === '#kosmos-account#') {
        unset($atts['href']);
        $atts['aria-disabled'] = 'true';
        $atts['tabindex'] = '-1';
    }

    return $atts;
}, 20, 2);

function kosmos_sync_oidc_role(\WP_User $user, array $user_claim): void {
    // Guard: never change the WordPress bootstrap admin's role
    $admin_email = defined('KOSMOS_ADMIN_EMAIL') ? KOSMOS_ADMIN_EMAIL : '';
    if ($admin_email !== '' && $user->user_email === $admin_email) {
        return;
    }

    $groups = $user_claim['groups'] ?? null;
    if (!is_array($groups)) {
        error_log('kosmos_sync_oidc_role: groups claim missing or not an array in OIDC user claims');
        $groups = [];
    }

    if (in_array('kosmos-admins', $groups, true)) {
        $user->set_role('administrator');
    } else {
        $user->set_role('subscriber');
    }
}

add_action('openid-connect-generic-user-create', 'kosmos_sync_oidc_role', 10, 2);
add_action('openid-connect-generic-update-user-using-current-claim', 'kosmos_sync_oidc_role', 10, 2);

function kosmos_sync_user_to_authentik(string $username, string $email, string $password): void {
    if (!defined('AUTHENTIK_API_TOKEN') || !defined('OIDC_ISSUER')) {
        error_log('kosmos_sync_user_to_authentik: AUTHENTIK_API_TOKEN or OIDC_ISSUER constant is not defined, skipping sync');
        return;
    }

    $token = AUTHENTIK_API_TOKEN;
    $baseUrl = rtrim(OIDC_ISSUER, '/');
    $headers = [
        'Authorization' => 'Bearer ' . $token,
        'Content-Type'  => 'application/json',
    ];

    // Step 1: Check if the user already exists in Authentik by email
    $checkUrl = $baseUrl . '/api/v3/core/users/?email=' . rawurlencode($email);
    $checkResponse = wp_remote_get($checkUrl, [
        'headers'   => $headers,
        'sslverify' => true,
    ]);

    if (is_wp_error($checkResponse)) {
        error_log('kosmos_sync_user_to_authentik: failed to check existing user - ' . $checkResponse->get_error_message());
        return;
    }

    $checkCode = wp_remote_retrieve_response_code($checkResponse);
    if ($checkCode !== 200) {
        error_log('kosmos_sync_user_to_authentik: user existence check returned HTTP ' . $checkCode);
        return;
    }

    $checkBody = json_decode(wp_remote_retrieve_body($checkResponse), true);
    if (!is_array($checkBody)) {
        error_log('kosmos_sync_user_to_authentik: could not decode user existence check response');
        return;
    }

    $existingCount = isset($checkBody['count']) ? (int) $checkBody['count'] : 0;
    $userPk = null;

    if ($existingCount === 0) {
        // Step 2: Create the user in Authentik
        $createUrl = $baseUrl . '/api/v3/core/users/';
        $createPayload = json_encode([
            'username'  => $username,
            'email'     => $email,
            'name'      => $username,
            'is_active' => true,
        ]);

        $createResponse = wp_remote_post($createUrl, [
            'headers'   => $headers,
            'body'      => $createPayload,
            'sslverify' => true,
        ]);

        if (is_wp_error($createResponse)) {
            error_log('kosmos_sync_user_to_authentik: failed to create user - ' . $createResponse->get_error_message());
            return;
        }

        $createCode = wp_remote_retrieve_response_code($createResponse);
        if ($createCode !== 201) {
            error_log('kosmos_sync_user_to_authentik: user creation returned HTTP ' . $createCode . ' - ' . wp_remote_retrieve_body($createResponse));
            return;
        }

        $createBody = json_decode(wp_remote_retrieve_body($createResponse), true);
        if (!is_array($createBody) || empty($createBody['pk'])) {
            error_log('kosmos_sync_user_to_authentik: could not decode user creation response or missing pk');
            return;
        }

        $userPk = $createBody['pk'];

        // Step 3: Set password on the newly created user
        $setPasswordUrl = $baseUrl . '/api/v3/core/users/' . $userPk . '/set_password/';
        $setPasswordPayload = json_encode(['password' => $password]);

        $setPasswordResponse = wp_remote_post($setPasswordUrl, [
            'headers'   => $headers,
            'body'      => $setPasswordPayload,
            'sslverify' => true,
        ]);

        if (is_wp_error($setPasswordResponse)) {
            error_log('kosmos_sync_user_to_authentik: failed to set password - ' . $setPasswordResponse->get_error_message());
            return;
        }

        $setPasswordCode = wp_remote_retrieve_response_code($setPasswordResponse);
        if ($setPasswordCode !== 204) {
            error_log('kosmos_sync_user_to_authentik: set_password returned HTTP ' . $setPasswordCode . ' - user will have no Authentik password - ' . wp_remote_retrieve_body($setPasswordResponse));
        }
    } else {
        $results = $checkBody['results'] ?? [];
        if (is_array($results) && !empty($results[0]['pk'])) {
            $userPk = $results[0]['pk'];
        }
    }

    if ($userPk === null) {
        error_log('kosmos_sync_user_to_authentik: could not determine user pk for group assignment');
        return;
    }

    // Step 4: Look up the kosmos-users group
    $groupUrl = $baseUrl . '/api/v3/core/groups/?name=' . rawurlencode('kosmos-users');
    $groupResponse = wp_remote_get($groupUrl, [
        'headers'   => $headers,
        'sslverify' => true,
    ]);

    if (is_wp_error($groupResponse)) {
        error_log('kosmos_sync_user_to_authentik: failed to look up kosmos-users group - ' . $groupResponse->get_error_message());
        return;
    }

    $groupCode = wp_remote_retrieve_response_code($groupResponse);
    if ($groupCode !== 200) {
        error_log('kosmos_sync_user_to_authentik: group lookup returned HTTP ' . $groupCode);
        return;
    }

    $groupBody = json_decode(wp_remote_retrieve_body($groupResponse), true);
    if (!is_array($groupBody) || empty($groupBody['results'][0]['pk'])) {
        error_log('kosmos_sync_user_to_authentik: kosmos-users group not found or missing pk');
        return;
    }

    $groupPk = $groupBody['results'][0]['pk'];

    // Step 5: Add user to the kosmos-users group
    $addUserUrl = $baseUrl . '/api/v3/core/groups/' . $groupPk . '/add_user/';
    $addUserPayload = json_encode(['pk' => $userPk]);

    $addUserResponse = wp_remote_post($addUserUrl, [
        'headers'   => $headers,
        'body'      => $addUserPayload,
        'sslverify' => true,
    ]);

    if (is_wp_error($addUserResponse)) {
        error_log('kosmos_sync_user_to_authentik: failed to add user to kosmos-users group - ' . $addUserResponse->get_error_message());
        return;
    }

    $addUserCode = wp_remote_retrieve_response_code($addUserResponse);
    if ($addUserCode !== 204) {
        error_log('kosmos_sync_user_to_authentik: add_user returned HTTP ' . $addUserCode . ' - ' . wp_remote_retrieve_body($addUserResponse));
    }
}
PHP;

    if (file_put_contents($pluginPath, $pluginCode) === false) {
        fail_seed('mu_plugin_write_failed');
    }
}

$seedDir = '/tmp/kosmos-seed/seed-content';
$siteTitle = trim((string) (getenv('WORDPRESS_SITE_TITLE') ?: 'Kosmos'));

$adminUser = required_env('WORDPRESS_ADMIN_USER');
$adminPassword = required_env('WORDPRESS_ADMIN_PASSWORD');
$adminEmail = required_env('WORDPRESS_ADMIN_EMAIL');

if (!is_email($adminEmail)) {
    fail_seed('invalid_admin_email');
}

if (!wordpress_core_installed()) {
    $installResult = wp_install($siteTitle, $adminUser, $adminEmail, true, '', $adminPassword);
    if (is_wp_error($installResult)) {
        drop_wordpress_tables();
        $installResult = wp_install($siteTitle, $adminUser, $adminEmail, true, '', $adminPassword);
        if (is_wp_error($installResult)) {
            fail_seed('wp_install_failed');
        }
    }
}

ensure_managed_theme();
ensure_managed_plugin();
ensure_oidc_plugin();
ensure_kosmos_mu_plugin();

$seedSlugs = ['home', 'platform', 'pricing', 'security', 'contact'];
$homeId = 0;
$platformId = 0;
$pricingId = 0;
$securityId = 0;
$contactId = 0;

foreach ($seedSlugs as $slug) {
    $postId = upsert_seed_page_from_json($seedDir, $slug);

    if ($slug === 'home') {
        $homeId = $postId;
    } elseif ($slug === 'platform') {
        $platformId = $postId;
    } elseif ($slug === 'pricing') {
        $pricingId = $postId;
    } elseif ($slug === 'security') {
        $securityId = $postId;
    } elseif ($slug === 'contact') {
        $contactId = $postId;
    }
}

$samplePageId = upsert_page('sample-page', 'Sample page', 'This is a sample page used by the primary menu.');
upsert_page('profile', 'Profile', '[kosmos_profile_form]');
upsert_page('register', 'Register', '[kosmos_registration_form]');

if ($platformId <= 0 || $pricingId <= 0 || $securityId <= 0 || $contactId <= 0) {
    fail_seed('missing_seed_page_ids');
}

ensure_primary_menu($samplePageId, $platformId, $pricingId, $securityId, $contactId);

if ($homeId <= 0) {
    fail_seed('home_page_missing');
}

update_option('show_on_front', 'page');
update_option('page_on_front', $homeId);
update_option('permalink_structure', '/%postname%/');
flush_rewrite_rules();

echo "WORDPRESS_SEED_STATUS=OK\n";
