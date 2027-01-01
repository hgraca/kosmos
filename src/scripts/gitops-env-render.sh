#!/usr/bin/env bash
# Renders one remote environment's GitOps tree: every file under gitops/demo
# (the template shared by every environment) and every file under
# gitops/remote-template (the overlays only staging and prod run, such as
# inbuxa), with the environment's domain and name in place of the demo's. The
# SOPS-encrypted secrets are never rendered: only the environment's own
# operator key can produce them (src/scripts/demo-sops.sh writes them into the
# overlay). The rendered tree is a mirror: a file the templates no longer have
# is removed, while operator-created *.sops.yaml files are kept.
#
# Usage: gitops-env-render.sh <env>            render gitops/<env>
#        gitops-env-render.sh --check <env>    compare gitops/<env> with the templates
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
remote_template="$repo_root/gitops/remote-template"
target="$repo_root/gitops/$env_name"
roots=("$template")
[ -d "$remote_template" ] && roots+=("$remote_template")

# The Inbuxa Admin console's auth mode is the one operator-gated cutover switch
# that lives in a rendered environment patch rather than a SOPS secret. Each
# environment's rendered patch is its source of truth for that one value: the
# renderer carries the existing value (inbuxa or keycloak) forward, so an
# unrelated re-render cannot undo a staging or prod cutover, and `--check`
# accepts either value while still comparing every other line with the template.
auth_mode_rel="manifests/talos-cloud/inbuxa-admin/inbuxa-admin-env-patch.yaml"

rendered_auth_mode() { # <rendered patch file>
  local file="$1" line inauth=0
  while IFS= read -r line || [ -n "$line" ]; do
    if [[ "$line" =~ ^[[:space:]]*-[[:space:]]*name:[[:space:]]*INBUXA_ADMIN_AUTH_MODE[[:space:]]*$ ]]; then
      inauth=1
      continue
    fi
    if [ "$inauth" = 1 ] && [[ "$line" =~ ^[[:space:]]*value:[[:space:]]*([^[:space:]]+)[[:space:]]*$ ]]; then
      printf '%s' "${BASH_REMATCH[1]}"
      return 0
    fi
    inauth=0
  done < "$file"
  return 1
}

# Forgejo's config hash is derived from the environment's own app.ini, which
# is a SOPS secret the renderer cannot read: each environment's rendered value
# is its source of truth, so the renderer carries the hash forward and --check
# accepts any 16-char hex value there.
config_hash_rel="manifests/talos-cloud/forgejo/config-hash.yaml"
config_hash_read_re='^[[:space:]]*talos-cloud-config-hash:[[:space:]]*"([0-9a-f]{16})"[[:space:]]*$'
config_hash_line_re='^([[:space:]]*talos-cloud-config-hash:[[:space:]]*")[0-9a-f]{16}(".*)$'

rendered_config_hash() { # <rendered hash patch file>
  local file="$1" line
  while IFS= read -r line || [ -n "$line" ]; do
    if [[ "$line" =~ $config_hash_read_re ]]; then
      printf '%s' "${BASH_REMATCH[1]}"
      return 0
    fi
  done < "$file"
  return 1
}

# The rendered file: the demo's domain becomes the environment's, and the
# environment name replaces demo where the template spells it (the
# TALOS_CLOUD_ENV value, the root Application, the ApplicationSet, the bucket
# names, the lifecycle targets and the TALOS_CLOUD_DEMO_* variables). Both the
# plain and the regex-escaped spelling of the domain are replaced: a Traefik
# regex writes `git\.demo\.talos-cloud\.eu`.
render_file() { # <source file> <relative path>
  local src="$1" rel="$2" content esc_demo esc_env line inenv=0
  local auth_mode="" inauth=0 auth_replaced=0 config_hash="" hash_replaced=0 env_upper cmd
  esc_demo="$(printf '%s' "$demo_domain" | sed 's/\./\\./g')"
  esc_env="$(printf '%s' "$env_domain" | sed 's/\./\\./g')"
  env_upper="$(printf '%s' "$env_name" | tr '[:lower:]' '[:upper:]')"
  if [ "$rel" = "$auth_mode_rel" ] && [ -f "$target/$rel" ]; then
    auth_mode="$(rendered_auth_mode "$target/$rel")" || {
      printf 'ERROR: gitops/%s/%s does not set INBUXA_ADMIN_AUTH_MODE\n' "$env_name" "$rel" >&2
      return 1
    }
    case "$auth_mode" in
      inbuxa | keycloak) ;;
      *)
        printf 'ERROR: gitops/%s/%s sets INBUXA_ADMIN_AUTH_MODE to %s; expected inbuxa or keycloak\n' \
          "$env_name" "$rel" "${auth_mode:-<empty>}" >&2
        return 1
        ;;
    esac
  fi
  if [ "$rel" = "$config_hash_rel" ] && [ -f "$target/$rel" ]; then
    config_hash="$(rendered_config_hash "$target/$rel")" || {
      printf 'ERROR: gitops/%s/%s does not carry a 16-char talos-cloud-config-hash\n' \
        "$env_name" "$rel" >&2
      return 1
    }
  fi
  content="$(cat "$src")"
  content="${content//"$esc_demo"/$esc_env}"
  content="${content//"$demo_domain"/$env_domain}"
  content="${content//demo-manifests/${env_name}-manifests}"
  content="${content//talos-cloud-demo-/talos-cloud-${env_name}-}"
  content="${content//TALOS_CLOUD_DEMO_/TALOS_CLOUD_${env_upper}_}"
  for cmd in up down purge rebuild reset; do
    content="${content//"${cmd}-demo"/"${cmd}-${env_name}"}"
  done
  content="$(printf '%s\n' "$content" | awk '
    /<!-- demo-only -->/ { skip = 1; next }
    /<!-- \/demo-only -->/ { skip = 0; closed = 1; next }
    skip { next }
    closed && /^[[:space:]]*$/ && prev_blank { closed = 0; next }
    { closed = 0; prev_blank = ($0 ~ /^[[:space:]]*$/); print }
    END { if (skip) exit 2 }
  ')" || {
    printf 'ERROR: %s has an unclosed demo-only block\n' "$src" >&2
    return 1
  }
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
    if [ -n "$auth_mode" ] &&
      [[ "$line" =~ ^[[:space:]]*-[[:space:]]*name:[[:space:]]*INBUXA_ADMIN_AUTH_MODE[[:space:]]*$ ]]; then
      printf '%s\n' "$line"
      inauth=1
      continue
    fi
    if [ "$inauth" = 1 ] &&
      [[ "$line" =~ ^([[:space:]]*value:[[:space:]]*)(inbuxa|keycloak)([[:space:]]*)$ ]]; then
      printf '%s%s%s\n' "${BASH_REMATCH[1]}" "$auth_mode" "${BASH_REMATCH[3]}"
      inauth=0
      auth_replaced=1
      continue
    fi
    inauth=0
    if [ -n "$config_hash" ] && [[ "$line" =~ $config_hash_line_re ]]; then
      printf '%s%s%s\n' "${BASH_REMATCH[1]}" "$config_hash" "${BASH_REMATCH[2]}"
      hash_replaced=1
      continue
    fi
    printf '%s\n' "$line"
  done <<<"$content"
  if [ -n "$auth_mode" ] && [ "$auth_replaced" = 0 ]; then
    printf 'ERROR: gitops/%s/%s does not carry a replaceable INBUXA_ADMIN_AUTH_MODE\n' \
      "$env_name" "$rel" >&2
    return 1
  fi
  if [ -n "$config_hash" ] && [ "$hash_replaced" = 0 ]; then
    printf 'ERROR: gitops/%s/%s does not carry a replaceable talos-cloud-config-hash\n' \
      "$env_name" "$rel" >&2
    return 1
  fi
}

# The overlay directory an app's files live under: manifests/<namespace>/<app>/...
overlay_app() { # <relative path>
  local rel="$1" rest
  case "$rel" in
    manifests/*/*/*)
      rest="${rel#manifests/*/}"
      printf '%s' "${rest%%/*}"
      ;;
  esac
}

# Whether the target environment applies that app: an app's ENVIRONMENTS file
# limits it, as the local overlay tree and the shared rule also follow.
env_admits_overlay() { # <app>
  local app="$1" marker="$repo_root/src/apps/$1/ENVIRONMENTS"
  [ -n "$app" ] || return 0
  [ -f "$marker" ] || return 0
  grep -qw "$env_name" "$marker"
}

# Every secret the overlays reference, read from their ksops generators in
# both templates: "<app>/<name>" sorted and unique. The demo's generator lists
# the SOPS files it keeps; a remote-only overlay lists the ones its operator
# creates, which are never committed for staging or prod. An app gated out of
# this environment by ENVIRONMENTS contributes neither overlays nor secrets.
template_secrets() {
  local root gen app file
  for root in "${roots[@]}"; do
    while IFS= read -r gen; do
      [ -n "$gen" ] || continue
      app="$(basename "$(dirname "$gen")")"
      env_admits_overlay "$app" || continue
      while IFS= read -r file; do
        file="${file#"${file%%[![:space:]]*}"}"
        file="${file#- }"
        file="${file%.sops.yaml}"
        file="${file//[[:space:]]/}"
        [ -n "$file" ] || continue
        printf '%s/%s\n' "$app" "$file"
      done < <(grep -E '^[[:space:]]*-[[:space:]]+[^[:space:]]+\.sops\.yaml' "$gen" |
        sed -E 's/^[[:space:]]*-[[:space:]]+//')
    done < <(find "$root/manifests" -name secret-generator.yaml -type f 2>/dev/null | sort)
  done | sort -u
}

# Age recipient on the matching creation rule in .sops.yaml.
# Empty when no rule matches, so the render refuses.
env_sops_recipient() { # <path_regex literal>
  RENDER_SOPS_PAT="$1" awk '
    BEGIN { pat = ENVIRON["RENDER_SOPS_PAT"] }
    /^[[:space:]]*#/ { next }
    /path_regex:/ { active = index($0, pat) > 0; next }
    active && /age:/ {
      sub(/.*age:[[:space:]]*/, "")
      gsub(/["'\''[:space:]]/, "")
      print
      exit
    }
  ' "$repo_root/.sops.yaml"
}

render_secrets_md() {
  local secrets recipient env_var shared_note
  secrets="$(template_secrets)"
  recipient="$(env_sops_recipient "^gitops/$env_name/")"
  if [ -z "$recipient" ]; then
    printf 'ERROR: .sops.yaml has no creation rule for ^gitops/%s/ with an age recipient\n' "$env_name" >&2
    return 1
  fi
  env_var="TALOS_CLOUD_$(printf '%s' "$env_name" | tr '[:lower:]' '[:upper:]')_SOPS_AGE_KEY_FILE"
  shared_note=""
  if [ "$recipient" = "$(env_sops_recipient '\.sops\.ya?ml$')" ]; then
    shared_note=" This recipient is shared with the demo rule until the environment gets its own key."
  fi
  cat <<EOF
# Secrets for \`gitops/$env_name\`

The overlays reference SOPS-encrypted secrets that are not committed for
\`$env_name\`: they encrypt to the environment's rule in \`.sops.yaml\`.
The \`^gitops/$env_name/\` creation rule in \`.sops.yaml\` encrypts them to
\`$recipient\` — the public key the operator's \`$env_var\` must hold.$shared_note
To rotate to a new key, update the recipient on the rule and re-encrypt the
environment's \`*.sops.yaml\` files with \`sops updatekeys\`.

Create them with \`$env_name\`'s key pair:

    TALOS_CLOUD_ENV=$env_name src/scripts/demo-sops.sh gitops/$env_name/manifests/talos-cloud/<app> <secret-name> < values.env

Then regenerate the rendered realm and forge configuration for \`$env_name\`
(neither embeds the mail sender credential; the seeder reconciles the no-reply
app password into the live realm and the \`sites-mail\` Secret). The realm
render also needs \`ARGOCD_OIDC_CLIENT_SECRET\` set for the Argo CD client —
re-render the realm after any change to \`src/apps/keycloak/config/realm.json\`,
such as a new client, and create \`argocd-oidc.sops.yaml\` with the same
\`clientSecret\`:

    ARGOCD_OIDC_CLIENT_SECRET=... TALOS_CLOUD_ENV=$env_name src/scripts/demo-keycloak-realm.sh gitops/$env_name/manifests/talos-cloud/keycloak
    TALOS_CLOUD_ENV=$env_name src/scripts/demo-forgejo-config.sh gitops/$env_name/manifests/talos-cloud/forgejo

**Commit and push** the created \`*.sops.yaml\` files (they are encrypted, so
they belong in git) to the revision Argo CD tracks: the cluster renders from
the remote repository, so an uncommitted secret is invisible and every
Application whose kustomization lists it fails to render. A later
\`gitops-env-render.sh\` run keeps the operator's \`*.sops.yaml\` files and
\`--check\` ignores them.

The remote-only overlays (and the keys their secrets need) are described in
\`NOTES.md\`.

| Secret |
| ------ |
$(printf '%s\n' "$secrets" | awk -F/ '{ printf "| `%s` (`%s`) |\n", $2, $1 }')

For \`s3-gateway-hetzner\`, set \`access-key\` and \`secret-key\` to this
environment's Hetzner Object Storage key pair
(\`TALOS_CLOUD_<ENV>_S3_ACCESS_KEY\` / \`TALOS_CLOUD_<ENV>_S3_SECRET_KEY\`), and
\`endpoint\`/\`region\` when \`TALOS_CLOUD_<ENV>_S3_ENDPOINT\` /
\`TALOS_CLOUD_<ENV>_S3_REGION\` override the nbg1 defaults.
EOF
}

# Renders the whole tree into a directory (the caller gives an empty one).
render_tree_into() { # <dir>
  local out="$1" root rel
  for root in "${roots[@]}"; do
    (cd "$root" && find . -type f ! -name '*.sops.yaml' -print0) |
      while IFS= read -r -d '' rel; do
        rel="${rel#./}"
        env_admits_overlay "$(overlay_app "$rel")" || continue
        mkdir -p "$out/$(dirname "$rel")"
        render_file "$root/$rel" "$rel" > "$out/$rel"
      done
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
    printf 'ERROR: gitops/%s is out of date with the gitops templates; re-run:\n  src/scripts/gitops-env-render.sh %s\n%s\n' \
      "$env_name" "$env_name" "$diff_out" >&2
    exit 1
  fi
  expected_secrets="$(template_secrets)"
  listed_secrets="$(sed -n 's/^| `\([^`]*\)` (`\([^`]*\)`).*/\2\/\1/p' "$target/SECRETS.md" 2>/dev/null | sort)"
  if [ "$expected_secrets" != "$listed_secrets" ]; then
    printf 'ERROR: gitops/%s/SECRETS.md does not list the templates'\'' secrets; re-run:\n  src/scripts/gitops-env-render.sh %s\n' \
      "$env_name" "$env_name" >&2
    exit 1
  fi
  printf 'gitops/%s matches the templates\n' "$env_name"
  exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
render_tree_into "$tmp"

printf 'Rendering gitops/%s from gitops/demo and gitops/remote-template (%s)\n' "$env_name" "$env_domain"
mkdir -p "$target"
# A rendered tree mirrors the templates: remove what they no longer have,
# keeping the operator-created SOPS secrets.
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
# Remove directories the templates dropped.
find "$target" -mindepth 1 -type d -empty -delete
printf 'Wrote gitops/%s (secrets list in SECRETS.md)\n' "$env_name"
