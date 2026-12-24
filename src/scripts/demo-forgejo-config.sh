#!/usr/bin/env bash
# Renders Forgejo's app.ini for the demo and writes it as a SOPS-encrypted
# ConfigMap into the demo overlay.
#
# `render-config.sh` fills the committed template from the environment and
# refuses template secrets; load-env.sh layers .env.dist and .env underneath
# whatever the caller exported. The template names the local domain on its
# host lines, so the render rewrites kosmos.local to KOSMOS_PUBLIC_DOMAIN - the
# one domain the demo overlay serves. The plaintext lives in temporary files
# only: the ConfigMap is encrypted to the recipient in .sops.yaml before it
# reaches the overlay.
#
# Usage: demo-forgejo-config.sh <overlay-dir>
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

# shellcheck source=src/scripts/load-env.sh
. src/scripts/load-env.sh .

domain="${KOSMOS_PUBLIC_DOMAIN:-talos-cloud.eu}"
if [ "$domain" != "talos-cloud.eu" ]; then
    echo "demo-forgejo-config.sh: the demo overlay serves git.talos-cloud.eu, so KOSMOS_PUBLIC_DOMAIN must stay talos-cloud.eu: $domain" >&2
    exit 1
fi

command -v sops >/dev/null 2>&1 || {
    echo "demo-forgejo-config.sh needs sops on PATH" >&2
    exit 1
}

rendered="$(mktemp "${TMPDIR:-/tmp}/kosmos-forgejo-ini.XXXXXX")"
rewritten="$(mktemp "${TMPDIR:-/tmp}/kosmos-forgejo-ini-domain.XXXXXX")"
plain="$(mktemp "${TMPDIR:-/tmp}/kosmos-forgejo-config.XXXXXX.yaml")"
tmp_out="$(mktemp "${TMPDIR:-/tmp}/kosmos-forgejo-config-sops.XXXXXX.yaml")"
trap 'rm -f "$rendered" "$rewritten" "$plain" "$tmp_out"' EXIT

KOSMOS_ENV=demo src/apps/forgejo/scripts/render-config.sh "$rendered"

# Only the host-bearing settings are rewritten: DOMAIN, ROOT_URL, SSH_DOMAIN
# and ALLOWED_ORIGINS. A secret or token that happens to contain the string
# keeps its value.
sed -E "/^(DOMAIN|ROOT_URL|SSH_DOMAIN|ALLOWED_ORIGINS)[[:space:]]*=/ s/kosmos\.local/${domain}/g" \
    "$rendered" > "$rewritten"

{
    printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: forgejo-config\n'
    printf '  namespace: %s\ndata:\n  app.ini: |\n' "${KOSMOS_NAMESPACE:-kosmos}"
    sed 's/^/    /' "$rewritten"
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
    printf '  namespace: %s\nspec:\n  template:\n    metadata:\n' "${KOSMOS_NAMESPACE:-kosmos}"
    printf '      annotations:\n        kosmos-config-hash: "%s"\n' \
        "$(sha256sum "$rewritten" | cut -c1-16)"
} > "$hash_patch"
printf 'hashed %s\n' "$hash_patch"
