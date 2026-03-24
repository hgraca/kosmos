#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "AUTHENTIK ENV TEMPLATE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating authentik env template required secrets"

ENV_TEMPLATE_FILE=".env.dist"
AUTHENTIK_SET_SECRETS_SCRIPT="src/apps/authentik/scripts/set-secrets.sh"

if [ ! -f "$ENV_TEMPLATE_FILE" ]; then
  fail "Missing env template file: $ENV_TEMPLATE_FILE"
fi

if [ ! -f "$AUTHENTIK_SET_SECRETS_SCRIPT" ]; then
  fail "Missing Authentik secrets script: $AUTHENTIK_SET_SECRETS_SCRIPT"
fi

required_keys=(
  "AUTHENTIK_BOOTSTRAP_TOKEN"
  "AUTHENTIK_SECRET_KEY"
)

for required_key in "${required_keys[@]}"; do
  if ! grep -Eq "^${required_key}=" "$ENV_TEMPLATE_FILE"; then
    fail "Required Authentik env key is missing from $ENV_TEMPLATE_FILE: ${required_key}"
  fi

  if ! grep -Eq "${required_key}" "$AUTHENTIK_SET_SECRETS_SCRIPT"; then
    fail "Authentik secrets script no longer references required env key: ${required_key}"
  fi
done

echo "    - authentik env template includes required secrets"
