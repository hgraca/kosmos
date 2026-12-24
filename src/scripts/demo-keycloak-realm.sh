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
# Usage: demo-keycloak-realm.sh <overlay-dir>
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

# The demo serves auth.talos-cloud.eu, so the realm's logins and issuer derive
# under it, not the platform's local suffix.
export TALOS_CLOUD_ENV=demo PLATFORM_DOMAIN=talos-cloud.eu
# Layer .env.dist and .env underneath whatever the caller exported before
# deriving anything from it: a TALOS_CLOUD_PUBLIC_DOMAIN in .env must win over the
# default.
# shellcheck source=src/scripts/load-env.sh
. src/scripts/load-env.sh .

# A bare DNS name, the same grammar the Makefile enforces: labels of
# alphanumerics and inner hyphens, each at most 63 characters, 253 in total.
domain="${TALOS_CLOUD_PUBLIC_DOMAIN:-talos-cloud.eu}"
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

# The overlay's issuer patch and Ingress serve auth.talos-cloud.eu - the same
# fixed domain the Makefile enforces for the demo - so a realm rendered for
# another domain would point at hosts the cluster does not serve.
if [ "$domain" != "talos-cloud.eu" ]; then
    echo "demo-keycloak-realm.sh: the demo overlay serves auth.talos-cloud.eu, so TALOS_CLOUD_PUBLIC_DOMAIN must stay talos-cloud.eu: $domain" >&2
    exit 1
fi

# The realm's password policy rejects a weak credential at import and leaves
# Keycloak unable to start; refuse the render before the ciphertext is built.
require_policy_password() { # <variable> <username> <email>
    local variable="$1" username="$2" email="$3"
    local value="${!variable:-}"
    local lvalue="${value,,}" lusername="${username,,}" lemail="${email,,}"
    if [ "${#value}" -lt 12 ] || [ "$lvalue" = "$lusername" ] || [ "$lvalue" = "$lemail" ]; then
        echo "demo-keycloak-realm.sh: $variable does not satisfy the realm password policy (12+ characters, not the username or the email)" >&2
        return 1
    fi
}
require_policy_password KEYCLOAK_REALM_ADMIN_PASSWORD \
    "$KEYCLOAK_REALM_ADMIN_USERNAME" "$KEYCLOAK_REALM_ADMIN_EMAIL" || exit 1
require_policy_password KEYCLOAK_USER_PASSWORD \
    "$KEYCLOAK_USER_USERNAME" "$KEYCLOAK_USER_EMAIL" || exit 1
require_policy_password KEYCLOAK_USER2_PASSWORD \
    "$KEYCLOAK_USER2_USERNAME" "$KEYCLOAK_USER2_EMAIL" || exit 1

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

TALOS_CLOUD_ENV=demo PLATFORM_DOMAIN="$domain" src/apps/keycloak/scripts/render-realm.sh "$rendered"

{
    printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: keycloak-realm\n'
    printf '  namespace: %s\ndata:\n  realm.json: |\n' "${TALOS_CLOUD_NAMESPACE:-talos-cloud}"
    sed 's/^/    /' "$rendered"
} > "$plain"

out="$dir/keycloak-realm.sops.yaml"
sops --encrypt --filename-override "$out" --input-type yaml --output-type yaml "$plain" > "$tmp_out"
mv "$tmp_out" "$out"
printf 'encrypted %s\n' "$out"
