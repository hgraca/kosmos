#!/usr/bin/env bash
# Regenerates the Argo CD theme's design tokens in every GitOps overlay that
# carries an argocd App, because Kustomize has no build step to run the design
# system's generator at sync time.
#
# Usage:
#   render-theme.sh            write tokens.css for every environment with an overlay
#   render-theme.sh --check    fail when any committed tokens.css is stale
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
mode="render"
if [ "${1:-}" = "--check" ]; then
    mode="check"
    shift
fi

for var in src/design-system/build.mjs; do
    if [ ! -f "$repo_root/$var" ]; then
        echo "Missing design-system file: $var" >&2
        exit 1
    fi
done
if ! command -v node >/dev/null 2>&1; then
    echo "node is required to generate the Argo CD theme's design tokens" >&2
    exit 1
fi

overlays=()
for dir in "$repo_root"/gitops/*/manifests/argocd/argocd; do
    [ -d "$dir" ] || continue
    overlays+=("$dir")
done
if [ "${#overlays[@]}" -eq 0 ]; then
    echo "No argocd overlay found under gitops/*/manifests/argocd/argocd" >&2
    exit 1
fi

stale=0
for dir in "${overlays[@]}"; do
    env_name="$(basename "$(dirname "$(dirname "$(dirname "$dir")")")")"
    target="$dir/theme/tokens.css"
    if [ "$mode" = "check" ]; then
        tmp="$(mktemp "${TMPDIR:-/tmp}/argocd-tokens.XXXXXX.css")"
        node "$repo_root/src/design-system/build.mjs" --out "$tmp" >/dev/null
        if [ ! -f "$target" ] || ! cmp -s "$tmp" "$target"; then
            echo "gitops/$env_name argocd theme tokens.css is stale; re-run src/apps/argocd/scripts/render-theme.sh" >&2
            stale=1
        fi
        rm -f "$tmp"
    else
        mkdir -p "$(dirname "$target")"
        node "$repo_root/src/design-system/build.mjs" --out "$target" >/dev/null
        echo "rendered $target"
    fi
done

exit "$stale"
