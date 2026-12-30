#!/usr/bin/env bash
# Renders Forgejo's app.ini for the demo and writes it as a SOPS-encrypted
# ConfigMap into the demo overlay.
#
# `render-config.sh` fills the committed template from the environment and
# refuses template secrets; load-env.sh layers .env.dist and .env underneath
# whatever the caller exported. The template's host lines take their domain
# from PLATFORM_DOMAIN, which this script sets to TALOS_CLOUD_PUBLIC_DOMAIN -
# the one domain the demo overlay serves. The plaintext lives in temporary
# files only: the ConfigMap is encrypted to the recipient in .sops.yaml before
# it reaches the overlay.
#
# Usage: [TALOS_CLOUD_ENV=<env>] demo-forgejo-config.sh <overlay-dir>
# Needs `sops` on PATH; reads the same variables as render-config.sh.
set -euo pipefail

if [ "$#" -ne 1 ]; then
    echo "Usage: demo-forgejo-config.sh <overlay-dir>" >&2
    exit 1
fi

dir="$1"
[ -d "$dir" ] || {
    echo "No overlay directory at $dir" >&2
    exit 1
}

# The overlay's environment decides the domain (default demo: the template).
env_name="${TALOS_CLOUD_ENV:-demo}"
case "$env_name" in
    local | demo | staging | prod) ;;
    *)
        echo "demo-forgejo-config.sh: TALOS_CLOUD_ENV must be local, demo, staging or prod: ${env_name}" >&2
        exit 1
        ;;
esac
expected_domain="$(bash src/scripts/env-domain.sh "$env_name" "${PLATFORM_NAME:-talos-cloud}")"
export TALOS_CLOUD_ENV="$env_name" PLATFORM_DOMAIN="$expected_domain"
# shellcheck source=src/scripts/load-env.sh
. src/scripts/load-env.sh .

domain="${PLATFORM_DOMAIN}"
if [ "$domain" != "$expected_domain" ]; then
    echo "demo-forgejo-config.sh: the $env_name overlay serves git.$expected_domain, so PLATFORM_DOMAIN must be $expected_domain: $domain" >&2
    exit 1
fi

command -v sops >/dev/null 2>&1 || {
    echo "demo-forgejo-config.sh needs sops on PATH" >&2
    exit 1
}

rendered="$(mktemp "${TMPDIR:-/tmp}/talos-cloud-forgejo-ini.XXXXXX")"
plain="$(mktemp "${TMPDIR:-/tmp}/talos-cloud-forgejo-config.XXXXXX.yaml")"
tmp_out="$(mktemp "${TMPDIR:-/tmp}/talos-cloud-forgejo-config-sops.XXXXXX.yaml")"
trap 'rm -f "$rendered" "$plain" "$tmp_out"' EXIT

TALOS_CLOUD_ENV="$env_name" PLATFORM_DOMAIN="$domain" src/apps/forgejo/scripts/render-config.sh "$rendered"

{
    printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: forgejo-config\n'
    printf '  namespace: %s\ndata:\n  app.ini: |\n' "${TALOS_CLOUD_NAMESPACE:-talos-cloud}"
    sed 's/^/    /' "$rendered"
} > "$plain"

out="$dir/forgejo-config.sops.yaml"
sops --encrypt --filename-override "$out" --input-type yaml --output-type yaml "$plain" > "$tmp_out"
mv "$tmp_out" "$out"
printf 'encrypted %s\n' "$out"

# A ConfigMap mounted through subPath is not refreshed in a running pod, and
# Forgejo reads app.ini only at startup. The rendered file's hash goes into a
# Deployment annotation, so a changed app.ini changes the pod template and
# Argo CD rolls a new pod - the GitOps counterpart of set-config.sh's
# rollout restart.
hash_patch="$dir/config-hash.yaml"
{
    printf 'apiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: forgejo\n'
    printf '  namespace: %s\nspec:\n  template:\n    metadata:\n' "${TALOS_CLOUD_NAMESPACE:-talos-cloud}"
    printf '      annotations:\n        talos-cloud-config-hash: "%s"\n' \
        "$(sha256sum "$rendered" | cut -c1-16)"
} > "$hash_patch"
printf 'hashed %s\n' "$hash_patch"
