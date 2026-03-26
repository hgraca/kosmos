#!/usr/bin/env bash

set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
KUBECONFIG_PATH=".kube/config"
BOOTSTRAP_SECRET_NAME="authentik-bootstrap-credentials"

fail() {
  echo "AUTHENTIK ADMIN LOGIN RECOVERY FAILED: $1" >&2
  exit 1
}

get_secret_value() {
  local secret_name="$1"
  local secret_key="$2"
  local secret_value

  secret_value="$(kubectl --kubeconfig "$KUBECONFIG_PATH" -n "$KOSMOS_NAMESPACE" get secret "$secret_name" -o "jsonpath={.data.$secret_key}" 2>/dev/null | base64 -d 2>/dev/null || true)"
  printf '%s' "$secret_value"
}

secret_exists() {
  local secret_name="$1"

  kubectl --kubeconfig "$KUBECONFIG_PATH" -n "$KOSMOS_NAMESPACE" get secret "$secret_name" >/dev/null 2>&1
}

validate_required_non_placeholder() {
  local value_name="$1"
  local value="$2"

  if [ -z "$value" ]; then
    fail "$value_name is required but missing"
  fi

  if [[ "$value" == CHANGE_ME* ]]; then
    fail "$value_name uses placeholder value ($value); set a real credential first"
  fi
}

bootstrap_email=""
bootstrap_password=""
credentials_source=""

if secret_exists "$BOOTSTRAP_SECRET_NAME"; then
  bootstrap_email="$(get_secret_value "$BOOTSTRAP_SECRET_NAME" "email")"
  bootstrap_password="$(get_secret_value "$BOOTSTRAP_SECRET_NAME" "password")"
  credentials_source="cluster secret '$BOOTSTRAP_SECRET_NAME'"
else
  bootstrap_email="${AUTHENTIK_BOOTSTRAP_EMAIL:-}"
  bootstrap_password="${AUTHENTIK_BOOTSTRAP_PASSWORD:-}"
  credentials_source="environment fallback"
fi

validate_required_non_placeholder "Bootstrap email" "$bootstrap_email"
validate_required_non_placeholder "Bootstrap password" "$bootstrap_password"

if [ "$credentials_source" = "environment fallback" ]; then
  kubectl --kubeconfig "$KUBECONFIG_PATH" -n "$KOSMOS_NAMESPACE" create secret generic "$BOOTSTRAP_SECRET_NAME" \
    --from-literal=email="$bootstrap_email" \
    --from-literal=password="$bootstrap_password" \
    --dry-run=client -o yaml | kubectl --kubeconfig "$KUBECONFIG_PATH" apply -f - >/dev/null
fi

kubectl --kubeconfig "$KUBECONFIG_PATH" -n "$KOSMOS_NAMESPACE" exec deploy/authentik -- \
  env RECOVER_EMAIL="$bootstrap_email" RECOVER_PASSWORD="$bootstrap_password" \
  ak shell -c 'import os; from django.contrib.auth import get_user_model; email = os.environ["RECOVER_EMAIL"].strip(); password = os.environ["RECOVER_PASSWORD"]; User = get_user_model(); user = User.objects.filter(email__iexact=email).order_by("pk").first();
if user is None:
    user = User.objects.filter(username__in=["akadmin", "admin"]).order_by("pk").first();
if user is None:
    user = User.objects.order_by("pk").first();
if user is None:
    raise RuntimeError("No Authentik user exists yet; run initial bootstrap before recovery")
user.email = email;
user.is_active = True;
user.set_password(password);
user.save();
print("AUTHENTIK_ADMIN_LOGIN_RECOVERY_APPLIED")' >/dev/null

echo "Authentik admin login recovery applied using $credentials_source"
