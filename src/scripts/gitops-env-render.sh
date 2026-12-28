#!/usr/bin/env bash
# Renders one remote environment's GitOps tree from the demo template: every
# file under gitops/demo with the environment's domain and name in place of the
# demo's, except the SOPS-encrypted secrets, which only the environment's own
# operator key can produce (src/scripts/demo-sops.sh writes them into the
# overlay). The rendered tree is a mirror: a file the template no longer has
# is removed, while operator-created *.sops.yaml files are kept.
#
# Usage: gitops-env-render.sh <env>            render gitops/<env>
#        gitops-env-render.sh --check <env>    compare gitops/<env> with the template
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
mode="render"
if [ "${1:-}" = "--check" ]; then
  mode="check"
  shift
fi
env_name="${1:-}"
case "$env_name" in
  staging | prod) ;;
  *)
    printf 'Usage: %s [--check] <staging|prod>\n' "$(basename "$0")" >&2
    exit 1
    ;;
esac

demo_domain="$(bash "$repo_root/src/scripts/env-domain.sh" demo "${PLATFORM_NAME:-talos-cloud}")"
env_domain="$(bash "$repo_root/src/scripts/env-domain.sh" "$env_name" "${PLATFORM_NAME:-talos-cloud}")"
template="$repo_root/gitops/demo"
target="$repo_root/gitops/$env_name"

# The rendered file: the demo's domain becomes the environment's, and the
# environment name replaces demo where the template spells it (the
# TALOS_CLOUD_ENV value, the root Application and the ApplicationSet names in
# the README). Both the plain and the regex-escaped spelling of the domain are
# replaced: a Traefik regex writes `git\.demo\.talos-cloud\.eu`.
render_file() { # <relative path>
  local rel="$1"
  case "$rel" in
    *.sops.yaml) return 0 ;;
  esac
  local src="$template/$rel" content esc_demo esc_env line inenv=0
  esc_demo="$(printf '%s' "$demo_domain" | sed 's/\./\\./g')"
  esc_env="$(printf '%s' "$env_domain" | sed 's/\./\\./g')"
  content="$(cat "$src")"
  content="${content//"$esc_demo"/$esc_env}"
  content="${content//"$demo_domain"/$env_domain}"
  content="${content//demo-manifests/${env_name}-manifests}"
  content="${content//talos-cloud-demo-root/talos-cloud-${env_name}-root}"
  while IFS= read -r line || [ -n "$line" ]; do
    if [[ "$line" =~ ^[[:space:]]*-?[[:space:]]*name:[[:space:]]*TALOS_CLOUD_ENV[[:space:]]*$ ]]; then
      printf '%s\n' "$line"
      inenv=1
      continue
    fi
    if [ "$inenv" = 1 ] && [[ "$line" =~ ^[[:space:]]*value:[[:space:]]*demo[[:space:]]*$ ]]; then
      printf '%s\n' "${line/demo/$env_name}"
      inenv=0
      continue
    fi
    inenv=0
    printf '%s\n' "$line"
  done <<<"$content"
}

# The secrets the overlays reference, which the operator must create for this
# environment. Their names are read from the template so the list cannot drift.
render_secrets_md() {
  local secrets
  secrets="$(cd "$template" && find . -type f -name '*.sops.yaml' | sed 's|^\./||' | sort)"
  cat <<EOF
# Secrets for \`gitops/$env_name\`

The overlays reference SOPS-encrypted secrets that are not committed for
\`$env_name\`: each environment's secrets are encrypted to its own age key.
Add a \`creation_rules\` entry for \`^gitops/$env_name/\` with that key to
\`.sops.yaml\` first (see the comment there); the demo rule does not encrypt to
it.

Create them with \`$env_name\`'s key pair:

    TALOS_CLOUD_ENV=$env_name src/scripts/demo-sops.sh gitops/$env_name/manifests/talos-cloud/<app> <secret-name> < values.env

Then regenerate the rendered realm and forge configuration for \`$env_name\`:

    TALOS_CLOUD_ENV=$env_name src/scripts/demo-keycloak-realm.sh gitops/$env_name/manifests/talos-cloud/keycloak
    TALOS_CLOUD_ENV=$env_name src/scripts/demo-forgejo-config.sh gitops/$env_name/manifests/talos-cloud/forgejo

**Commit and push** the created \`*.sops.yaml\` files (they are encrypted, so
they belong in git) to the revision Argo CD tracks: the cluster renders from
the remote repository, so an uncommitted secret is invisible and every
Application whose kustomization lists it fails to render. A later
\`gitops-env-render.sh\` run keeps the operator's \`*.sops.yaml\` files and
\`--check\` ignores them.

| Secret |
| ------ |
$(printf '%s\n' "$secrets" | sed 's|^manifests/talos-cloud/||; s|\.sops\.yaml$||' | awk -F/ '{ printf "| `%s` (`%s`) |\n", $2, $1 }')
EOF
}

# Renders the whole tree into a directory (the caller gives an empty one).
render_tree_into() { # <dir>
  local out="$1" rel
  (cd "$template" && find . -type f ! -name '*.sops.yaml' -print0) |
    while IFS= read -r -d '' rel; do
      rel="${rel#./}"
      mkdir -p "$out/$(dirname "$rel")"
      render_file "$rel" > "$out/$rel"
    done
  render_secrets_md > "$out/SECRETS.md"
}

if [ "$mode" = "check" ]; then
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  render_tree_into "$tmp"
  # Operator-created secrets are not part of the rendering: compare the rest.
  # SECRETS.md is compared by content below, because format-md reflows its
  # table while the renderer writes unaligned rows.
  diff_out="$(diff -ruN --exclude='*.sops.yaml' --exclude='SECRETS.md' "$tmp" "$target" 2>&1 || true)"
  if [ -n "$diff_out" ]; then
    printf 'ERROR: gitops/%s is out of date with the gitops/demo template; re-run:\n  src/scripts/gitops-env-render.sh %s\n%s\n' \
      "$env_name" "$env_name" "$diff_out" >&2
    exit 1
  fi
  expected_secrets="$(cd "$template" && find . -type f -name '*.sops.yaml' |
    sed 's|^\./manifests/talos-cloud/||; s|\.sops\.yaml$||' | awk -F/ '{ print $1 "/" $2 }' | sort)"
  listed_secrets="$(sed -n 's/^| `\([^`]*\)` (`\([^`]*\)`).*/\2\/\1/p' "$target/SECRETS.md" 2>/dev/null | sort)"
  if [ "$expected_secrets" != "$listed_secrets" ]; then
    printf 'ERROR: gitops/%s/SECRETS.md does not list the template'\''s secrets; re-run:\n  src/scripts/gitops-env-render.sh %s\n' \
      "$env_name" "$env_name" >&2
    exit 1
  fi
  printf 'gitops/%s matches the template\n' "$env_name"
  exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
render_tree_into "$tmp"

printf 'Rendering gitops/%s from gitops/demo (%s)\n' "$env_name" "$env_domain"
mkdir -p "$target"
# A rendered tree mirrors the template: remove what the template no longer
# has, keeping the operator-created SOPS secrets.
(cd "$target" && find . -type f ! -name '*.sops.yaml' -print0) |
  while IFS= read -r -d '' stale; do
    stale="${stale#./}"
    [ -f "$tmp/$stale" ] || rm -f "$target/$stale"
  done
(cd "$tmp" && find . -type f -print0) |
  while IFS= read -r -d '' rel; do
    rel="${rel#./}"
    mkdir -p "$target/$(dirname "$rel")"
    cp "$tmp/$rel" "$target/$rel"
  done
# Remove directories the template dropped.
find "$target" -mindepth 1 -type d -empty -delete
printf 'Wrote gitops/%s (secrets list in SECRETS.md)\n' "$env_name"
