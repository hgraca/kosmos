#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "AUTHENTIK BOOTSTRAP CREDENTIALS INJECTION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating authentik bootstrap credentials injection in helmchart"

AUTHENTIK_MANIFEST="src/apps/authentik/k8s/helmchart.yaml"

if [ ! -f "$AUTHENTIK_MANIFEST" ]; then
  fail "Missing Authentik workload manifest: $AUTHENTIK_MANIFEST"
fi

# Verify the HelmChart CRD declares the bootstrap env vars with secretKeyRef.
# In the Helm chart migration, bootstrap credentials are declared in global.env
# inside valuesContent — they apply to both server and worker pods automatically.

check_secret_key_ref() {
  local env_var_name="$1"
  local expected_secret_name="$2"
  local expected_key="$3"

  # Use awk to locate the env var block anywhere in the file (global.env applies
  # to all pods), then assert that the following lines contain a secretKeyRef
  # pointing to the expected secret name and key.
  # Exits non-zero if any assertion fails.
  awk -v env_var="$env_var_name" \
      -v secret_name="$expected_secret_name" \
      -v secret_key="$expected_key" '
    BEGIN {
      found_env_var     = 0
      in_value_from     = 0
      in_secret_key_ref = 0
      saw_secret_name   = 0
      saw_secret_key    = 0
    }

    # Find the target env var anywhere in the file (global.env scope)
    $0 ~ "^[[:space:]]*- name:[[:space:]]*" env_var "([[:space:]]|$)" {
      found_env_var = 1
      in_value_from = 0
      in_secret_key_ref = 0
      saw_secret_name = 0
      saw_secret_key = 0
      next
    }

    # After finding the env var, look for valueFrom:
    found_env_var && !in_value_from && /^[[:space:]]*valueFrom:[[:space:]]*$/ {
      in_value_from = 1
      next
    }

    # Inside valueFrom, look for secretKeyRef:
    found_env_var && in_value_from && !in_secret_key_ref && /^[[:space:]]*secretKeyRef:[[:space:]]*$/ {
      in_secret_key_ref = 1
      next
    }

    # Inside secretKeyRef, match name:
    found_env_var && in_secret_key_ref && /^[[:space:]]*name:[[:space:]]*/ {
      line = $0
      sub(/^[[:space:]]*name:[[:space:]]*/, "", line)
      gsub(/^\"|\"$/, "", line)
      gsub(/^\047|\047$/, "", line)
      if (line == secret_name) {
        saw_secret_name = 1
      }
      next
    }

    # Inside secretKeyRef, match key:
    found_env_var && in_secret_key_ref && /^[[:space:]]*key:[[:space:]]*/ {
      line = $0
      sub(/^[[:space:]]*key:[[:space:]]*/, "", line)
      gsub(/^\"|\"$/, "", line)
      gsub(/^\047|\047$/, "", line)
      if (line == secret_key) {
        saw_secret_key = 1
      }
      next
    }

    # Stop parsing this env var block once a new env entry begins
    found_env_var && in_secret_key_ref && /^[[:space:]]*- name:[[:space:]]*/ {
      exit 0
    }

    END {
      if (!found_env_var) {
        print "env var not found in helmchart: " env_var > "/dev/stderr"
        exit 1
      }
      if (!in_value_from) {
        print env_var " does not use valueFrom" > "/dev/stderr"
        exit 2
      }
      if (!in_secret_key_ref) {
        print env_var " does not use secretKeyRef" > "/dev/stderr"
        exit 3
      }
      if (!saw_secret_name) {
        print env_var " secretKeyRef.name is not " secret_name > "/dev/stderr"
        exit 4
      }
      if (!saw_secret_key) {
        print env_var " secretKeyRef.key is not " secret_key > "/dev/stderr"
        exit 5
      }
    }
  ' "$AUTHENTIK_MANIFEST"
}

echo "      - checking AUTHENTIK_BOOTSTRAP_EMAIL uses secretKeyRef from authentik-bootstrap-credentials[email]"
if ! check_secret_key_ref "AUTHENTIK_BOOTSTRAP_EMAIL" "authentik-bootstrap-credentials" "email"; then
  fail "AUTHENTIK_BOOTSTRAP_EMAIL must be wired via secretKeyRef to secret 'authentik-bootstrap-credentials', key 'email', in the HelmChart global.env"
fi

echo "      - checking AUTHENTIK_BOOTSTRAP_PASSWORD uses secretKeyRef from authentik-bootstrap-credentials[password]"
if ! check_secret_key_ref "AUTHENTIK_BOOTSTRAP_PASSWORD" "authentik-bootstrap-credentials" "password"; then
  fail "AUTHENTIK_BOOTSTRAP_PASSWORD must be wired via secretKeyRef to secret 'authentik-bootstrap-credentials', key 'password', in the HelmChart global.env"
fi

echo "    - authentik bootstrap credentials injection is valid"
