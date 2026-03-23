#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "AUTHENTIK SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating authentik scaffold configuration"

AUTHENTIK_ROOT="src/apps/authentik"
AUTHENTIK_K8S_DIR="$AUTHENTIK_ROOT/k8s"
AUTHENTIK_SCRIPTS_DIR="$AUTHENTIK_ROOT/scripts"

echo "      - checking baseline app structure"
required_paths=(
  "$AUTHENTIK_K8S_DIR"
  "$AUTHENTIK_SCRIPTS_DIR"
  "$AUTHENTIK_ROOT/artifacts"
  "$AUTHENTIK_ROOT/migration"
  "$AUTHENTIK_ROOT/tofu"
  "$AUTHENTIK_ROOT/README.md"
)

for path in "${required_paths[@]}"; do
  if [ ! -e "$path" ]; then
    fail "Missing required authentik scaffold path: $path"
  fi
done

echo "      - checking app-local manifests under src/apps/authentik/k8s"
if ! find "$AUTHENTIK_K8S_DIR" -type f \( -name "*.yaml" -o -name "*.yml" \) | grep -q .; then
  fail "No Kubernetes manifests found under $AUTHENTIK_K8S_DIR"
fi

echo "      - checking app script hooks"
if [ ! -f "$AUTHENTIK_SCRIPTS_DIR/set-secrets.sh" ]; then
  fail "Missing authentik script hook: $AUTHENTIK_SCRIPTS_DIR/set-secrets.sh"
fi

if [ ! -x "$AUTHENTIK_SCRIPTS_DIR/set-secrets.sh" ]; then
  fail "Authentik set-secrets hook is not executable"
fi

while IFS= read -r script_path; do
  case "$script_path" in
    "$AUTHENTIK_SCRIPTS_DIR"/*) ;;
    *) fail "Config/bootstrap script is outside scripts hook directory: $script_path" ;;
  esac
done < <(find "$AUTHENTIK_ROOT" -type f \( -name "*config*.sh" -o -name "*bootstrap*.sh" \))

echo "      - checking explicit NetworkPolicy manifest"
if ! grep -R --include="*.yaml" --include="*.yml" -q "kind:[[:space:]]*NetworkPolicy" "$AUTHENTIK_K8S_DIR"; then
  fail "No NetworkPolicy manifest found under $AUTHENTIK_K8S_DIR"
fi

echo "      - checking for forbidden manifest patterns"
if grep -R --include="*.yaml" --include="*.yml" -Eq 'image:[[:space:]]*[^[:space:]]+:latest([[:space:]]|$)' "$AUTHENTIK_K8S_DIR"; then
  fail "Found forbidden latest image tag in authentik manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostNetwork:[[:space:]]*true([[:space:]]|$)' "$AUTHENTIK_K8S_DIR"; then
  fail "Found forbidden hostNetwork: true in authentik manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostPort:[[:space:]]*[0-9]+' "$AUTHENTIK_K8S_DIR"; then
  fail "Found forbidden hostPort exposure in authentik manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'privileged:[[:space:]]*true([[:space:]]|$)' "$AUTHENTIK_K8S_DIR"; then
  fail "Found forbidden privileged: true in authentik manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'type:[[:space:]]*(NodePort|LoadBalancer)([[:space:]]|$)' "$AUTHENTIK_K8S_DIR"; then
  fail "Found forbidden Service type NodePort/LoadBalancer in authentik manifests"
fi

echo "    - authentik scaffold configuration is valid"
