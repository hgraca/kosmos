#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "AUTHENTIK BACKEND ENV WIRING TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating authentik backend environment wiring"

AUTHENTIK_MANIFEST="src/apps/authentik/k8s/authentik.yaml"

if [ ! -f "$AUTHENTIK_MANIFEST" ]; then
  fail "Missing Authentik workload manifest: $AUTHENTIK_MANIFEST"
fi

required_backend_env_keys=(
  "AUTHENTIK_POSTGRESQL__HOST"
  "AUTHENTIK_REDIS__HOST"
)

for required_key in "${required_backend_env_keys[@]}"; do
  if ! grep -Eq "^[[:space:]]*- name:[[:space:]]*${required_key}([[:space:]]|$)" "$AUTHENTIK_MANIFEST"; then
    fail "Missing required backend environment key in Authentik manifest: ${required_key}"
  fi
done

loopback_pattern='(localhost|127\.0\.0\.1|::1)'

extract_literal_env_value() {
  local env_key="$1"
  awk -v env_key="$env_key" '
    BEGIN {
      found = 0
      waiting_for_value = 0
    }

    $0 ~ "^[[:space:]]*- name:[[:space:]]*" env_key "([[:space:]]|$)" {
      found = 1
      waiting_for_value = 1
      next
    }

    waiting_for_value && $0 ~ /^[[:space:]]*value:[[:space:]]*/ {
      line = $0
      sub(/^[[:space:]]*value:[[:space:]]*/, "", line)
      gsub(/^\"|\"$/, "", line)
      gsub(/^\047|\047$/, "", line)
      print line
      exit 0
    }

    waiting_for_value && $0 ~ /^[[:space:]]*valueFrom:[[:space:]]*$/ {
      exit 2
    }

    waiting_for_value && $0 ~ /^[[:space:]]*- name:[[:space:]]*/ {
      exit 1
    }

    END {
      if (!found) {
        exit 1
      }
    }
  ' "$AUTHENTIK_MANIFEST"
}

for host_key in "AUTHENTIK_POSTGRESQL__HOST" "AUTHENTIK_REDIS__HOST"; do
  host_value=""
  if ! host_value="$(extract_literal_env_value "$host_key")"; then
    fail "${host_key} must be declared with an explicit literal value (valueFrom is not allowed)"
  fi

  if [ -z "$host_value" ]; then
    fail "${host_key} must not be empty"
  fi

  if [[ "$host_value" =~ $loopback_pattern ]]; then
    fail "${host_key} must not use a loopback address"
  fi

  if [[ "$host_value" != *.* ]] && [[ ! "$host_value" =~ ^[a-z0-9]([-.a-z0-9]*[a-z0-9])?$ ]]; then
    fail "${host_key} must point to an in-cluster service DNS name"
  fi
done

echo "    - authentik backend environment wiring is valid"
