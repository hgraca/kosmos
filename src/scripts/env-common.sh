#!/usr/bin/env bash
# Sourced by the remote-environment scripts (src/scripts/env-*.sh), never
# executed.
#
# Every remote environment — demo, staging, prod — shares one OpenTofu root
# (src/platform/tofu/env) and one set of per-environment variables named
# TALOS_CLOUD_<ENV>_*: OPERATOR_CIDRS, DNS_TOKEN, SSH_PUBLIC_KEY_FILE,
# SSH_PRIVATE_KEY_FILE, SOPS_AGE_KEY_FILE. The environment's domain comes from
# src/scripts/env-domain.sh, never from the caller.

env_repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
env_name="${TALOS_CLOUD_ENV:-}"
case "$env_name" in
  demo | staging | prod) ;;
  *)
    printf 'ERROR: TALOS_CLOUD_ENV must be demo, staging or prod for a remote environment target (got: %s)\n' "${env_name:-<empty>}" >&2
    return 1 2>/dev/null || exit 1
    ;;
esac
env_upper="$(printf '%s' "$env_name" | tr '[:lower:]' '[:upper:]')"
env_tofu_dir="$env_repo_root/src/platform/tofu/env"
env_kubeconfig="${KUBECONFIG_PATH:-$env_repo_root/.kube/${env_name}.config}"
# Traefik's ACME state (certificates) kept on the operator machine between runs
# of an environment without a data volume, beside its kubeconfig.
env_acme_file="${env_kubeconfig%.config}.acme.json"
env_zone="talos-cloud.eu"
env_domain="$(bash "$env_repo_root/src/scripts/env-domain.sh" "$env_name" "${PLATFORM_NAME:-talos-cloud}")"

# The TALOS_CLOUD_<ENV>_<SUFFIX> variable's value, or nothing.
env_var() { # <suffix>
  local name="TALOS_CLOUD_${env_upper}_${1}"
  printf '%s' "${!name:-}"
}

env_var_name() { # <suffix>
  printf 'TALOS_CLOUD_%s_%s' "$env_upper" "$1"
}

# True when the file is absent/empty (Traefik treats size 0 as no data) or
# holds valid JSON — a copy taken mid-write is truncated and must not be used.
env_acme_valid() { # <file>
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

env_require_env() {
  export TALOS_CLOUD_ENV="$env_name"
  export PLATFORM_NAME="${PLATFORM_NAME:-talos-cloud}"
  export PLATFORM_DOMAIN="$env_domain"
  export TALOS_CLOUD_PUBLIC_DOMAIN="$env_domain"
  export TALOS_CLOUD_ISSUER="https://auth.${env_domain}/realms/${PLATFORM_NAME}"
}

# Environments whose profile turns delete protection on (staging and prod); a
# purge or rebuild lifts it first, and the demo has none to lift.
env_has_protection() {
  [ "$env_name" != "demo" ]
}

# The repository Argo CD reconciles from, taken from this checkout's remote so a
# renamed repository needs no second declaration.
env_repo_url() {
  local url host path
  url="$(git -C "$env_repo_root" remote get-url origin 2>/dev/null || true)"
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

# The node's pinned address from the infra template, as a /32 policy CIDR.
env_node_cidr() {
  local ip cidr
  ip="$(awk '/^ *node-ip:/ { print $2; exit }' "$env_tofu_dir/infra/cloud-init.yaml.tftpl")"
  cidr="${ip}/32"
  env_valid_cidr "$cidr" || return 1
  printf '%s' "$cidr"
}

# Refuse a token that is unset or still a template placeholder.
env_require_token() { # <name> <value>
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
env_expand_path() { # <path>
  local path="$1"
  case "$path" in
    "~/"*) path="${HOME}/${path#\~/}" ;;
    '$HOME/'*) path="${HOME}/${path#\$HOME/}" ;;
  esac
  printf '%s' "$path"
}

# Accept only an IPv4 or IPv6 address with a valid numeric range and an
# optional prefix; anything that could break out of the HCL string is refused.
env_valid_cidr() { # <cidr>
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
    env_valid_ipv6 "$addr" "$prefix"
  else
    env_valid_ipv4 "$addr" "$prefix"
  fi
}

env_valid_ipv4() { # <addr> <prefix>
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

env_valid_ipv6() { # <addr> <prefix>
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

# Render the environment's operator CIDRs (space-separated) as an HCL string list.
env_operator_cidrs_hcl() {
  local var
  var="$(env_var_name OPERATOR_CIDRS)"
  if [ -z "${!var:-}" ]; then
    printf 'ERROR: %s is required (see .env.dist)\n' "$var" >&2
    return 1
  fi
  local token out=""
  for token in ${!var}; do
    if ! env_valid_cidr "$token"; then
      printf 'ERROR: invalid operator CIDR: %s\n' "$token" >&2
      return 1
    fi
    out="${out:+$out,}\"${token}\""
  done
  printf '%s' "$out"
}

# Environments that keep platform data in Hetzner Object Storage buckets; the
# demo keeps its data in-cluster.
env_has_s3() {
  [ "$env_name" = "staging" ] || [ "$env_name" = "prod" ]
}

# The Console-created S3 key pair the s3 root authenticates with.
env_require_s3_credentials() {
  local suffix var
  for suffix in S3_ACCESS_KEY S3_SECRET_KEY; do
    var="$(env_var_name "$suffix")"
    env_require_token "$var" "${!var:-}" || return 1
  done
}

# Runs the s3 root in this environment's workspace: apply creates the buckets,
# destroy wipes them (force_destroy) with everything in them.
env_s3_tofu() { # <apply|destroy> [extra args...]
  local sub="$1" endpoint region
  shift || true
  endpoint="$(env_var S3_ENDPOINT)"
  [ -n "$endpoint" ] || endpoint="nbg1.your-objectstorage.com"
  region="$(env_var S3_REGION)"
  [ -n "$region" ] || region="nbg1"
  env_tofu_init s3
  TF_VAR_environment="$env_name" \
    TF_VAR_s3_access_key="$(env_var S3_ACCESS_KEY)" \
    TF_VAR_s3_secret_key="$(env_var S3_SECRET_KEY)" \
    TF_VAR_s3_endpoint="$endpoint" \
    TF_VAR_s3_region="$region" \
    env_tofu s3 "$sub" -input=false -auto-approve "$@"
}

# A destructive target on production needs the environment named back: an
# operator who typed prod in the command confirms it with CONFIRM=prod.
env_require_confirmation() { # <action>
  local action="$1" consequence
  if [ "$env_name" != "prod" ]; then
    return 0
  fi
  if [ "${CONFIRM:-}" = "prod" ]; then
    return 0
  fi
  case "$action" in
    purge) consequence="destroys production data (server, volume, DNS records and S3 buckets)" ;;
    rebuild) consequence="replaces the production server (the data volume and DNS records are kept)" ;;
    *) consequence="changes the production environment" ;;
  esac
  printf 'ERROR: %s-prod %s; re-run with CONFIRM=prod to proceed: make %s-prod CONFIRM=prod\n' \
    "$action" "$consequence" "$action" >&2
  return 1
}

# Refuses a root whose state is still the pre-workspace terraform.tfstate: the
# scripts select the environment's workspace and would otherwise operate on an
# empty one (creating a duplicate server, or reporting success without touching
# the real stack). src/platform/tofu/env/README.md carries the migration.
env_refuse_legacy_state() { # <root: infra|argocd|s3>
  local legacy="$env_tofu_dir/$1/terraform.tfstate"
  if [ -f "$legacy" ]; then
    printf 'ERROR: %s has a pre-workspace state at %s; move it to %s/terraform.tfstate.d/%s/terraform.tfstate first (see src/platform/tofu/env/README.md)\n' \
      "$1" "$legacy" "$env_tofu_dir/$1" "$env_name" >&2
    return 1
  fi
}

# Select the environment's OpenTofu workspace (state per environment), after
# initialising the providers. Every tofu call also carries TF_WORKSPACE, so a
# concurrent run cannot redirect it to another environment's state.
env_tofu_init() { # <root: infra|argocd|s3>
  env_refuse_legacy_state "$1" || return 1
  tofu -chdir="$env_tofu_dir/$1" init -input=false >/dev/null
  # `workspace select` refuses while TF_WORKSPACE overrides the selection, and
  # an inherited TF_WORKSPACE would pick the wrong state directory.
  env -u TF_WORKSPACE tofu -chdir="$env_tofu_dir/$1" workspace select -or-create "$env_name" >/dev/null
}

# Runs tofu in the environment's workspace, never the persisted selection.
env_tofu() { # <root> <subcommand> [args...]
  local root="$1"
  shift
  TF_WORKSPACE="$env_name" tofu -chdir="$env_tofu_dir/$root" "$@"
}

env_tofu_output() { # <root> <output>
  TF_WORKSPACE="$env_name" tofu -chdir="$env_tofu_dir/$1" output -raw "$2" 2>/dev/null || true
}

# Calls the Hetzner Cloud API. The token is written to a private curl config
# file (never curl's argv, which ps shows) and the file is removed afterwards.
env_curl_hcloud() { # <method> <path> [json body]
  local method="$1" path="$2" body="${3:-}" config out rc=0
  env_require_token HCLOUD_TOKEN "${HCLOUD_TOKEN:-}" || return 1
  command -v curl >/dev/null 2>&1 || {
    printf 'ERROR: curl is not installed\n' >&2
    return 1
  }
  config="$(mktemp)"
  chmod 600 "$config"
  {
    printf 'header = "Authorization: Bearer %s"\n' "$HCLOUD_TOKEN"
    printf 'header = "Content-Type: application/json"\n'
  } > "$config"
  if [ -n "$body" ]; then
    out="$(curl -fsS -K "$config" -X "$method" --data "$body" "https://api.hetzner.cloud/v1${path}" 2>/dev/null)" || rc=$?
  else
    out="$(curl -fsS -K "$config" -X "$method" "https://api.hetzner.cloud/v1${path}" 2>/dev/null)" || rc=$?
  fi
  rm -f "$config"
  [ "$rc" -eq 0 ] || return "$rc"
  printf '%s' "$out"
}

# Calls the Hetzner Cloud API for one server action.
env_hcloud_server_action() { # <server-id> <action>
  env_curl_hcloud POST "/servers/${1}/actions/${2}" '{}' >/dev/null
}

env_hcloud_server_status() { # <server-id>
  env_curl_hcloud GET "/servers/${1}" |
    sed -n 's/.*"status"[[:space:]]*:[[:space:]]*"\([a-z_]*\)".*/\1/p' | head -1
}

# Waits for the server to reach a status; exits 1 on timeout.
env_hcloud_wait_status() { # <server-id> <status> [attempts]
  local server_id="$1" want="$2" attempts="${3:-60}" i=0 status
  while [ "$i" -lt "$attempts" ]; do
    status="$(env_hcloud_server_status "$server_id" || true)"
    [ "$status" = "$want" ] && return 0
    i=$((i + 1))
    sleep 2
  done
  printf 'ERROR: server %s did not reach status %s (last: %s)\n' "$server_id" "$want" "${status:-unknown}" >&2
  return 1
}
