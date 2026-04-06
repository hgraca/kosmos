#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "AUTHENTIK BACKEND DEPENDENCIES TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating authentik backend dependency manifests"

AUTHENTIK_K8S_DIR="src/apps/authentik/k8s"
AUTHENTIK_MANIFEST="$AUTHENTIK_K8S_DIR/helmchart.yaml"

if [ ! -d "$AUTHENTIK_K8S_DIR" ]; then
  fail "Missing Authentik k8s directory: $AUTHENTIK_K8S_DIR"
fi

if [ ! -f "$AUTHENTIK_MANIFEST" ]; then
  fail "Missing Authentik workload manifest: $AUTHENTIK_MANIFEST"
fi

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

postgres_host=""
if ! postgres_host="$(extract_literal_env_value "AUTHENTIK_POSTGRESQL__HOST")"; then
  fail "AUTHENTIK_POSTGRESQL__HOST must use an explicit literal host value"
fi

postgres_service_name="${postgres_host%%.*}"
if [ -z "$postgres_service_name" ]; then
  fail "Could not resolve PostgreSQL service name from AUTHENTIK_POSTGRESQL__HOST"
fi

echo "      - checking app-local PostgreSQL workload exists"
if ! grep -R --include="*.yaml" --include="*.yml" -Eq '^[[:space:]]*image:[[:space:]]*[^[:space:]]*postgres[^[:space:]]*([[:space:]]|$)' "$AUTHENTIK_K8S_DIR"; then
  fail "No PostgreSQL workload image found in $AUTHENTIK_K8S_DIR"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq '^[[:space:]]*image:[[:space:]]*[^[:space:]]*postgres[^[:space:]]*:latest([[:space:]]|$)' "$AUTHENTIK_K8S_DIR"; then
  fail "PostgreSQL workload must not use the latest tag"
fi

echo "      - checking app-local PostgreSQL Service exists and stays private"
if awk -v service_name="$postgres_service_name" '
  BEGIN {
    in_service_doc = 0
    matched_name = 0
    found_service = 0
  }

  function flush_doc() {
    if (in_service_doc && matched_name) {
      found_service = 1
    }
    in_service_doc = 0
    matched_name = 0
  }

  /^---[[:space:]]*$/ {
    flush_doc()
    next
  }

  /^kind:[[:space:]]*Service([[:space:]]|$)/ {
    in_service_doc = 1
    next
  }

  in_service_doc && /^[[:space:]]*name:[[:space:]]*/ {
    line = $0
    sub(/^[[:space:]]*name:[[:space:]]*/, "", line)
    gsub(/^\"|\"$/, "", line)
    if (line == service_name) {
      matched_name = 1
    }
    next
  }

  in_service_doc && matched_name && /^[[:space:]]*type:[[:space:]]*(NodePort|LoadBalancer)([[:space:]]|$)/ {
    exit 2
  }

  in_service_doc && matched_name && /^[[:space:]]*(externalIPs|externalName):[[:space:]]*/ {
    exit 3
  }

  END {
    if (in_service_doc && matched_name) {
      found_service = 1
    }

    if (!found_service) {
      exit 1
    }
  }
 ' "$AUTHENTIK_K8S_DIR"/*.yaml "$AUTHENTIK_K8S_DIR"/*.yml 2>/dev/null; then
  :
else
  status="$?"
  if [ "$status" -eq 2 ]; then
    fail "PostgreSQL Service must not use NodePort/LoadBalancer"
  fi

  if [ "$status" -eq 3 ]; then
    fail "PostgreSQL Service must not use externalIPs/externalName"
  fi

  fail "No app-local PostgreSQL Service found for host '${postgres_service_name}'"
fi

echo "    - authentik backend dependency manifests are valid"
