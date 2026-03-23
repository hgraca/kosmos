#!/usr/bin/env bash
set -euo pipefail

force_refresh="${FORCE:-0}"
artifacts_dir="src/apps/wordpress/artifacts"

mkdir -p "$artifacts_dir"

download_artifact() {
    local file_name="$1"
    local source_url="$2"
    local destination_path="$artifacts_dir/$file_name"
    local temporary_path

    if [ "$force_refresh" != "1" ] && [ -f "$destination_path" ]; then
        printf "WordPress artifact already present: %s\n" "$destination_path"
        return 0
    fi

    temporary_path="${destination_path}.tmp"
    rm -f "$temporary_path"
    curl -fsSL "$source_url" -o "$temporary_path"
    mv "$temporary_path" "$destination_path"
    printf "WordPress artifact downloaded: %s\n" "$destination_path"
}

download_artifact "wp-cli.phar" "https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar"
download_artifact "saas-software-technology.0.8.8.zip" "https://downloads.wordpress.org/theme/saas-software-technology.0.8.8.zip"
download_artifact "login-logout-menu.1.5.2.zip" "https://downloads.wordpress.org/plugin/login-logout-menu.1.5.2.zip"
download_artifact "daggerhart-openid-connect-generic.3.11.3.zip" "https://downloads.wordpress.org/plugin/daggerhart-openid-connect-generic.3.11.3.zip"
