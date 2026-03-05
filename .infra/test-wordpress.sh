#!/usr/bin/env bash
set -euo pipefail

public_code="$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --connect-timeout 5 --max-time 15 "https://www.kosmos.local/")"
if [ "${public_code}" -ne 200 ]; then
  echo "ERROR: WordPress public entrypoint failed with HTTP ${public_code}"
  exit 1
fi

public_effective_url="$(curl --silent --show-error --insecure --location --output /dev/null --write-out "%{url_effective}" --connect-timeout 5 --max-time 15 "https://www.kosmos.local/")"
if [[ "${public_effective_url}" == *"authentik.kosmos.local"* ]]; then
  echo "ERROR: WordPress public entrypoint is unexpectedly protected by Authentik."
  exit 1
fi

root_alias_code="$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --location --connect-timeout 5 --max-time 15 "https://kosmos.local/")"
if [ "${root_alias_code}" -ne 200 ]; then
  echo "ERROR: kosmos.local did not resolve to the WordPress frontpage (HTTP ${root_alias_code})."
  exit 1
fi

root_alias_effective_url="$(curl --silent --show-error --insecure --location --output /dev/null --write-out "%{url_effective}" --connect-timeout 5 --max-time 15 "https://kosmos.local/")"
if [[ "${root_alias_effective_url}" == *"authentik.kosmos.local"* ]]; then
  echo "ERROR: kosmos.local unexpectedly redirected to Authentik."
  exit 1
fi
if [[ "${root_alias_effective_url}" != https://www.kosmos.local/* ]] && [[ "${root_alias_effective_url}" != https://kosmos.local/* ]]; then
  echo "ERROR: kosmos.local did not resolve to a WordPress URL."
  echo "Final URL: ${root_alias_effective_url}"
  exit 1
fi

wp_admin_headers="$(curl --silent --show-error --insecure --head "https://www.kosmos.local/wp-admin/" | tr -d '\r')"
wp_admin_location="$(printf '%s\n' "${wp_admin_headers}" | awk 'tolower($1)=="location:"{print $2; exit}')"
wp_admin_authentik_header="$(printf '%s\n' "${wp_admin_headers}" | awk 'tolower($1)=="x-authentik-id:"{print $2; exit}')"
if [[ "${wp_admin_location}" != https://authentik.kosmos.local/* ]] && [ -z "${wp_admin_authentik_header}" ]; then
  echo "ERROR: /wp-admin is not protected by Authentik."
  echo "Headers: ${wp_admin_headers}"
  exit 1
fi

wp_login_headers="$(curl --silent --show-error --insecure --head "https://www.kosmos.local/wp-login.php" | tr -d '\r')"
wp_login_location="$(printf '%s\n' "${wp_login_headers}" | awk 'tolower($1)=="location:"{print $2; exit}')"
wp_login_authentik_header="$(printf '%s\n' "${wp_login_headers}" | awk 'tolower($1)=="x-authentik-id:"{print $2; exit}')"
if [[ "${wp_login_location}" != https://authentik.kosmos.local/* ]] && [ -z "${wp_login_authentik_header}" ]; then
  echo "ERROR: /wp-login.php is not protected by Authentik."
  echo "Headers: ${wp_login_headers}"
  exit 1
fi

wp_json_headers="$(curl --silent --show-error --insecure --head "https://www.kosmos.local/wp-json/" | tr -d '\r')"
wp_json_status="$(printf '%s\n' "${wp_json_headers}" | awk 'tolower($1) ~ /^http\// {print $2; exit}')"
wp_json_location="$(printf '%s\n' "${wp_json_headers}" | awk 'tolower($1)=="location:"{print $2; exit}')"
if [ "${wp_json_status}" != "200" ] && [ "${wp_json_status}" != "401" ]; then
  echo "ERROR: /wp-json returned unexpected HTTP status ${wp_json_status}."
  echo "Headers: ${wp_json_headers}"
  exit 1
fi
if [[ "${wp_json_location}" == https://authentik.kosmos.local/* ]]; then
  echo "ERROR: /wp-json is unexpectedly protected by Authentik."
  echo "Headers: ${wp_json_headers}"
  exit 1
fi

nextcloud_effective_url="$(curl --silent --show-error --insecure --location --output /dev/null --write-out "%{url_effective}" --connect-timeout 5 --max-time 15 "https://nextcloud.kosmos.local/")"
if [[ "${nextcloud_effective_url}" != https://authentik.kosmos.local/* ]]; then
  echo "ERROR: Nextcloud unauthenticated entrypoint should redirect to Authentik."
  echo "Final URL: ${nextcloud_effective_url}"
  exit 1
fi

if ! docker compose --env-file .env -f .infra/docker-compose.yml exec -T wordpress php -r 'require "/var/www/html/wp-load.php"; $version=get_option("kosmos_bootstrap_version"); if ($version !== "1") {fwrite(STDERR, "sentinel version mismatch\n"); exit(1);} $required=["home","platform","pricing","security","contact"]; foreach ($required as $slug) { $page=get_page_by_path($slug, OBJECT, "page"); if (!$page) {fwrite(STDERR, "missing page: $slug\n"); exit(1);} $dupes=get_posts(["name"=>$slug,"post_type"=>"page","post_status"=>["publish","draft","pending","private"],"numberposts"=>50]); if (count($dupes) > 1) {fwrite(STDERR, "duplicate page: $slug\n"); exit(1);} }'; then
  echo "ERROR: WordPress bootstrap sentinel/pages validation failed."
  exit 1
fi

bootstrap_exit_code="$(docker inspect --format='{{.State.ExitCode}}' wordpress-bootstrap 2>/dev/null || true)"
if [ "${bootstrap_exit_code}" != "0" ]; then
  echo "ERROR: wordpress-bootstrap did not complete successfully (exit=${bootstrap_exit_code})."
  exit 1
fi

if ! docker compose --env-file .env -f .infra/docker-compose.yml up --no-deps wordpress-bootstrap >/tmp/wordpress-bootstrap-rerun.log 2>&1; then
  echo "ERROR: wordpress-bootstrap rerun failed."
  sed -n '$p' /tmp/wordpress-bootstrap-rerun.log
  exit 1
fi

if ! docker compose --env-file .env -f .infra/docker-compose.yml exec -T wordpress php -r 'require "/var/www/html/wp-load.php"; $version=get_option("kosmos_bootstrap_version"); if ($version !== "1") {fwrite(STDERR, "sentinel version mismatch\n"); exit(1);} $required=["home","platform","pricing","security","contact"]; $required_ids=[]; foreach ($required as $slug) { $page=get_page_by_path($slug, OBJECT, "page"); if (!$page) {fwrite(STDERR, "missing page: $slug\n"); exit(1);} $required_ids[$slug]=(int)$page->ID; } $about=get_page_by_path("about", OBJECT, "page"); $about_id=$about ? (int)$about->ID : 0; $menu=wp_get_nav_menu_object("Kosmos Primary"); if (!$menu) {fwrite(STDERR, "missing menu\n"); exit(1);} $menu_items=wp_get_nav_menu_items($menu->term_id); $counts=["home"=>0,"platform"=>0,"pricing"=>0,"security"=>0,"contact"=>0,"about"=>0]; foreach (($menu_items ?: []) as $item) { foreach ($required_ids as $slug=>$id) { if ((int)($item->object_id ?? 0) === $id) { $counts[$slug]++; } } if ($about_id > 0 && (int)($item->object_id ?? 0) === $about_id) { $counts["about"]++; } } foreach (["home","platform","pricing","security","contact"] as $slug) { if ($counts[$slug] !== 1) {fwrite(STDERR, "menu duplicates for $slug: {$counts[$slug]}\n"); exit(1);} } if ($counts["about"] !== 0) {fwrite(STDERR, "legacy about still in menu\n"); exit(1);}'; then
  echo "ERROR: WordPress bootstrap rerun validation failed."
  exit 1
fi

echo "OK: WordPress routing/auth/bootstrap checks passed."
