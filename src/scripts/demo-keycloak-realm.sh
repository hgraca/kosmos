#!/usr/bin/env bash
# Renders the committed Keycloak realm template for the demo and writes it as a
# SOPS-encrypted ConfigMap into the demo overlay.
#
# `render-realm.sh` fills the template's placeholders from the environment and
# refuses template secrets; load-env.sh layers .env.dist and .env underneath
# whatever the caller exported, so the operator's values are used without being
# exported by hand. The template's realm name and host placeholders come from
# PLATFORM_NAME and PLATFORM_DOMAIN, which this script sets to the demo domain.
# The plaintext lives in temporary files only: the ConfigMap is encrypted to the
# recipient in .sops.yaml before it reaches the overlay.
#
# Usage: [TALOS_CLOUD_ENV=<env>] demo-keycloak-realm.sh <overlay-dir>
# Needs `sops` on PATH.
set -euo pipefail

if [ "$#" -ne 1 ]; then
    echo "Usage: demo-keycloak-realm.sh <overlay-dir>" >&2
    exit 1
fi

dir="$1"
[ -d "$dir" ] || {
    echo "No overlay directory at $dir" >&2
    exit 1
}

# The overlay's environment decides the domain (default demo: the template):
# the realm's logins and issuer derive under it, not the platform's local
# suffix. TALOS_CLOUD_ENV=local|staging|prod renders that environment's own
# overlay.
env_name="${TALOS_CLOUD_ENV:-demo}"
case "$env_name" in
    local | demo | staging | prod) ;;
    *)
        echo "demo-keycloak-realm.sh: TALOS_CLOUD_ENV must be local, demo, staging or prod: ${env_name}" >&2
        exit 1
        ;;
esac
expected_domain="$(bash src/scripts/env-domain.sh "$env_name" "${PLATFORM_NAME:-talos-cloud}")"
export TALOS_CLOUD_ENV="$env_name" PLATFORM_DOMAIN="$expected_domain"
# Layer .env.dist and .env underneath whatever the caller exported before
# deriving anything from it: a TALOS_CLOUD_PUBLIC_DOMAIN in .env must win over the
# default.
# shellcheck source=src/scripts/load-env.sh
. src/scripts/load-env.sh .

# A bare DNS name, the same grammar the Makefile enforces: labels of
# alphanumerics and inner hyphens, each at most 63 characters, 253 in total.
domain="${PLATFORM_DOMAIN}"
invalid_domain() {
    echo "demo-keycloak-realm.sh: invalid public domain: $domain" >&2
    exit 1
}
case "$domain" in
    "" | *[!a-z0-9.-]*) invalid_domain ;;
esac
if [ "${#domain}" -gt 253 ] ||
    ! printf '%s\n' "$domain" |
    grep -Eq '^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]*[a-z0-9])?$'; then
    invalid_domain
fi
IFS=. read -r -a domain_labels <<<"$domain"
for label in "${domain_labels[@]}"; do
    [ "${#label}" -le 63 ] || invalid_domain
done

# The overlay's issuer patch and Ingress serve auth.<environment domain>; a
# realm rendered for another domain would point at hosts the cluster does not
# serve.
if [ "$domain" != "$expected_domain" ]; then
    echo "demo-keycloak-realm.sh: the $env_name overlay serves auth.$expected_domain, so PLATFORM_DOMAIN must be $expected_domain: $domain" >&2
    exit 1
fi

for tool in sops; do
    command -v "$tool" >/dev/null 2>&1 || {
        echo "demo-keycloak-realm.sh needs $tool on PATH" >&2
        exit 1
    }
done

rendered="$(mktemp "${TMPDIR:-/tmp}/talos-cloud-realm.XXXXXX.json")"
plain="$(mktemp "${TMPDIR:-/tmp}/talos-cloud-realm.XXXXXX.yaml")"
tmp_out="$(mktemp "${TMPDIR:-/tmp}/talos-cloud-realm-sops.XXXXXX.yaml")"
trap 'rm -f "$rendered" "$plain" "$tmp_out"' EXIT

TALOS_CLOUD_ENV="$env_name" PLATFORM_DOMAIN="$domain" src/apps/keycloak/scripts/render-realm.sh "$rendered"

{
    printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: keycloak-realm\n'
    printf '  namespace: %s\ndata:\n  realm.json: |\n' "${TALOS_CLOUD_NAMESPACE:-talos-cloud}"
    sed 's/^/    /' "$rendered"
} > "$plain"

out="$dir/keycloak-realm.sops.yaml"
sops --encrypt --filename-override "$out" --input-type yaml --output-type yaml "$plain" > "$tmp_out"
mv "$tmp_out" "$out"
printf 'encrypted %s\n' "$out"
