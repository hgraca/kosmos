#!/usr/bin/env bash
# Sourced by the demo scripts, never executed.

demo_repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
demo_tofu_dir="$demo_repo_root/src/platform/tofu/demo"
demo_kubeconfig="${KUBECONFIG_PATH:-$demo_repo_root/.kube/demo.config}"
# Traefik's ACME state (certificates) kept on the operator machine between
# demo runs, beside the demo kubeconfig.
demo_acme_file="${demo_kubeconfig%.config}.acme.json"
demo_domain="${TALOS_CLOUD_PUBLIC_DOMAIN:-$(bash "$demo_repo_root/src/scripts/env-domain.sh" demo "${PLATFORM_NAME:-talos-cloud}")}"
# The DNS zone every remote environment's records live in: the apex domain.
demo_zone="talos-cloud.eu"

# True when the file is absent/empty (Traefik treats size 0 as no data) or
# holds valid JSON — a copy taken mid-write is truncated and must not be used.
demo_acme_valid() { # <file>
  [ -f "$1" ] || return 1
  [ -s "$1" ] || return 0
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import json, sys; json.load(open(sys.argv[1]))' "$1" >/dev/null 2>&1
  elif command -v jq >/dev/null 2>&1; then
    jq -e . "$1" >/dev/null 2>&1
  else
    return 1
  fi
}

demo_require_demo_env() {
  export TALOS_CLOUD_ENV=demo
  export TALOS_CLOUD_PUBLIC_DOMAIN="$demo_domain"
  export TALOS_CLOUD_ISSUER="https://auth.${demo_domain}/realms/${PLATFORM_NAME:-talos-cloud}"
}

# The repository Argo CD reconciles from, taken from this checkout's remote so a
# renamed repository needs no second declaration.
demo_repo_url() {
  local url host path
  url="$(git -C "$demo_repo_root" remote get-url origin 2>/dev/null || true)"
  [ -n "$url" ] || return 1
  case "$url" in
    git@*:*)
      host="${url#git@}"
      host="${host%%:*}"
      path="${url#*:}"
      printf 'https://%s/%s' "$host" "$path"
      ;;
    ssh://*)
      host="${url#ssh://}"
      host="${host%%/*}"
      host="${host#*@}"
      path="${url#ssh://*/}"
      printf 'https://%s/%s' "$host" "$path"
      ;;
    *)
      printf '%s' "$url"
      ;;
  esac
}

# Refuse a token that is unset or still a template placeholder.
demo_require_token() { # <name> <value>
  local name="$1" value="${2:-}"
  case "$value" in
    "" | CHANGE_ME*)
      printf 'ERROR: %s is unset or still a placeholder (see .env.dist)\n' "$name" >&2
      return 1
      ;;
  esac
}

# Expand a leading ~/ (or a literal $HOME/) the shell would not expand inside
# a quoted -var; absolute paths pass through unchanged.
demo_expand_path() { # <path>
  local path="$1"
  case "$path" in
    "~/"*) path="${HOME}/${path#\~/}" ;;
    '$HOME/'*) path="${HOME}/${path#\$HOME/}" ;;
  esac
  printf '%s' "$path"
}

# Accept only an IPv4 or IPv6 address with a valid numeric range and an
# optional prefix; anything that could break out of the HCL string is refused.
demo_valid_cidr() { # <cidr>
  local cidr="$1" addr prefix=""
  case "$cidr" in
    "" | *[!0-9a-fA-F:./]*) return 1 ;;
  esac
  if [[ "$cidr" == */* ]]; then
    addr="${cidr%%/*}"
    prefix="${cidr#*/}"
    [ -n "$prefix" ] || return 1
  else
    addr="$cidr"
  fi
  if [[ "$cidr" == *:* ]]; then
    demo_valid_ipv6 "$addr" "$prefix"
  else
    demo_valid_ipv4 "$addr" "$prefix"
  fi
}

demo_valid_ipv4() { # <addr> <prefix>
  local addr="$1" prefix="$2" octet
  [[ "$addr" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  local IFS=.
  read -r -a octets <<< "$addr"
  for octet in "${octets[@]}"; do
    [ "$((10#$octet))" -le 255 ] || return 1
  done
  if [ -n "$prefix" ]; then
    [[ "$prefix" =~ ^[0-9]{1,2}$ ]] || return 1
    [ "$((10#$prefix))" -le 32 ] || return 1
  fi
}

demo_valid_ipv6() { # <addr> <prefix>
  local addr="$1" prefix="$2" check count=0 group has_double=0
  if [ -n "$prefix" ]; then
    [[ "$prefix" =~ ^[0-9]{1,3}$ ]] || return 1
    [ "$((10#$prefix))" -le 128 ] || return 1
  fi
  case "$addr" in
    *::*::*) return 1 ;;
  esac
  if [[ "$addr" == *::* ]]; then
    has_double=1
    check="${addr//::/:}"
  else
    check="$addr"
  fi
  check="${check#:}"
  check="${check%:}"
  local IFS=:
  read -r -a groups <<< "$check"
  for group in "${groups[@]}"; do
    [ -z "$group" ] && return 1
    [[ "$group" =~ ^[0-9a-fA-F]{1,4}$ ]] || return 1
    count=$((count + 1))
  done
  if [ "$has_double" -eq 1 ]; then
    [ "$count" -le 7 ] || return 1
  else
    [ "$count" -eq 8 ] || return 1
  fi
}

# Render TALOS_CLOUD_DEMO_OPERATOR_CIDRS (space-separated) as an HCL string list.
demo_operator_cidrs_hcl() {
  if [ -z "${TALOS_CLOUD_DEMO_OPERATOR_CIDRS:-}" ]; then
    printf 'ERROR: TALOS_CLOUD_DEMO_OPERATOR_CIDRS is required (see .env.dist)\n' >&2
    return 1
  fi
  local token out=""
  for token in $TALOS_CLOUD_DEMO_OPERATOR_CIDRS; do
    if ! demo_valid_cidr "$token"; then
      printf 'ERROR: invalid operator CIDR: %s\n' "$token" >&2
      return 1
    fi
    out="${out:+$out,}\"${token}\""
  done
  printf '%s' "$out"
}
