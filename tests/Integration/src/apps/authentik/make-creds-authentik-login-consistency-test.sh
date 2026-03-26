#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "AUTHENTIK MAKE-CREDS LOGIN CONSISTENCY TEST FAILED: $1" >&2
  exit 1
}

trim() {
  local value="$1"
  value="${value#${value%%[![:space:]]*}}"
  value="${value%${value##*[![:space:]]}}"
  printf '%s' "$value"
}

extract_authentik_bootstrap_row() {
  local output="$1"
  printf '%s\n' "$output" | awk -F'|' '
    $0 ~ /\|[[:space:]]*Authentik[[:space:]]*\|[[:space:]]*Bootstrap[[:space:]]*\|/ {
      username=$4
      password=$5
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", username)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", password)
      print username "\t" password
      exit
    }
  '
}

login_via_flow_api() {
  local identifier="$1"
  local password="$2"
  local tmp_dir=".ai/tmp/authentik-login-consistency"
  mkdir -p "$tmp_dir"

  local cookies_file="$tmp_dir/cookies.txt"
  local identify_file="$tmp_dir/identify.json"
  local password_file="$tmp_dir/password.json"

  rm -f "$cookies_file" "$identify_file" "$password_file"

  curl -k -sS -c "$cookies_file" \
    "https://authentik.kosmos.local/api/v3/flows/executor/default-authentication-flow/?query=next%3D%252F" \
    >/dev/null

  curl -k -sS -b "$cookies_file" -c "$cookies_file" \
    -H "Content-Type: application/json" \
    -X POST \
    "https://authentik.kosmos.local/api/v3/flows/executor/default-authentication-flow/?query=next%3D%252F" \
    --data "{\"component\":\"ak-stage-identification\",\"uid_field\":\"$identifier\"}" \
    -o "$identify_file"

  local password_status
  password_status="$(curl -k -sS -b "$cookies_file" -c "$cookies_file" \
    -H "Content-Type: application/json" \
    -X POST \
    "https://authentik.kosmos.local/api/v3/flows/executor/default-authentication-flow/?query=next%3D%252F" \
    --data "{\"component\":\"ak-stage-password\",\"password\":\"$password\"}" \
    -o "$password_file" \
    -w '%{http_code}')"

  if [ "$password_status" = "302" ]; then
    printf '%s\n' "SUCCESS_REDIRECT"
    return 0
  fi

  python3 - "$password_file" <<'PY'
import json
import sys

payload_path = sys.argv[1]
with open(payload_path, "r", encoding="utf-8") as f:
    data = json.load(f)

component = data.get("component", "")
response_errors = data.get("response_errors") or {}
password_errors = response_errors.get("password") or []

if password_errors:
    message = password_errors[0].get("string", "unknown password error")
    print(f"PASSWORD_ERROR:{message}")
    sys.exit(2)

if component == "ak-stage-password":
    print("PASSWORD_STAGE_STILL_ACTIVE")
    sys.exit(3)

print(f"SUCCESS_COMPONENT:{component}")
PY
}

echo "    - validating Authentik credentials reporting login consistency"

creds_output="$(make creds)"
bootstrap_row="$(extract_authentik_bootstrap_row "$creds_output")"

if [ -z "$bootstrap_row" ]; then
  fail "Could not find Authentik Bootstrap row in make creds output"
fi

bootstrap_username="$(trim "${bootstrap_row%%$'\t'*}")"
bootstrap_password="$(trim "${bootstrap_row#*$'\t'}")"

if [ -z "$bootstrap_username" ] || [ -z "$bootstrap_password" ]; then
  fail "Authenik Bootstrap row must include non-empty username/password"
fi

if [ "$bootstrap_username" = "<set in secret>" ] || [ "$bootstrap_password" = "<set in secret>" ]; then
  fail "Authenik Bootstrap row is non-operational; reporting must provide deterministic login credentials"
fi

echo "      - attempting login with make creds Authentik Bootstrap credentials"
set +e
login_result="$(login_via_flow_api "$bootstrap_username" "$bootstrap_password" 2>&1)"
login_exit=$?
set -e

if [ "$login_exit" -ne 0 ]; then
  fail "Credentials reported by make creds do not authenticate via Authentik flow API: $login_result"
fi

echo "    - Authentik credentials reporting login consistency is valid"
