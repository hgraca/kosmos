#!/usr/bin/env bash
# Renders the committed Keycloak realm template for the demo and writes it as a
# SOPS-encrypted ConfigMap into the demo overlay.
#
# `render-realm.sh` fills the template's placeholders from the environment and
# refuses template secrets; load-env.sh layers .env.dist and .env underneath
# whatever the caller exported, so the operator's values are used without being
# exported by hand. The template's client redirect URIs carry the local domain:
# the rewrite touches only the clients' URL strings, so a username or email
# that happens to contain kosmos.local keeps its value. The plaintext lives in
# temporary files only: the ConfigMap is encrypted to the recipient in
# .sops.yaml before it reaches the overlay.
#
# Usage: demo-keycloak-realm.sh <overlay-dir>
# Needs `sops` and `jq` on PATH.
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

# Layer .env.dist and .env underneath whatever the caller exported before
# deriving anything from it: a KOSMOS_PUBLIC_DOMAIN in .env must win over the
# default.
# shellcheck source=src/scripts/load-env.sh
. src/scripts/load-env.sh .

# A bare DNS name, the same grammar the Makefile enforces: labels of
# alphanumerics and inner hyphens, each at most 63 characters, 253 in total.
domain="${KOSMOS_PUBLIC_DOMAIN:-talos-cloud.eu}"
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
    echo "demo-keycloak-realm.sh: the demo overlay serves auth.talos-cloud.eu, so KOSMOS_PUBLIC_DOMAIN must stay talos-cloud.eu: $domain" >&2
    exit 1
fi

for tool in sops jq; do
    command -v "$tool" >/dev/null 2>&1 || {
        echo "demo-keycloak-realm.sh needs $tool on PATH" >&2
        exit 1
    }
done

rendered="$(mktemp "${TMPDIR:-/tmp}/kosmos-realm.XXXXXX.json")"
rewritten="$(mktemp "${TMPDIR:-/tmp}/kosmos-realm-domain.XXXXXX.json")"
plain="$(mktemp "${TMPDIR:-/tmp}/kosmos-realm.XXXXXX.yaml")"
tmp_out="$(mktemp "${TMPDIR:-/tmp}/kosmos-realm-sops.XXXXXX.yaml")"
trap 'rm -f "$rendered" "$rewritten" "$plain" "$tmp_out"' EXIT

KOSMOS_ENV=demo src/apps/keycloak/scripts/render-realm.sh "$rendered"

# The host lives in the clients' URL strings only; rewriting just those keeps
# every username, email and role untouched.
jq --arg d "$domain" '
  .clients = [ .clients[] |
    walk(if type == "string"
         then (gsub("//kosmos\\.local"; "//" + $d) | gsub("\\.kosmos\\.local"; "." + $d))
         else . end) ]
' "$rendered" > "$rewritten"

{
    printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: keycloak-realm\n'
    printf '  namespace: %s\ndata:\n  kosmos-realm.json: |\n' "${KOSMOS_NAMESPACE:-kosmos}"
    sed 's/^/    /' "$rewritten"
} > "$plain"

out="$dir/keycloak-realm.sops.yaml"
sops --encrypt --filename-override "$out" --input-type yaml --output-type yaml "$plain" > "$tmp_out"
mv "$tmp_out" "$out"
printf 'encrypted %s\n' "$out"
