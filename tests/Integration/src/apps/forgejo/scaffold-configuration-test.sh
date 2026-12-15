#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "FORGEJO SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating forgejo scaffold configuration"

FORGEJO_ROOT="src/apps/forgejo"
FORGEJO_K8S_DIR="$FORGEJO_ROOT/k8s"

required_paths=(
  "$FORGEJO_K8S_DIR/forgejo.yaml"
  "$FORGEJO_K8S_DIR/ingress.yaml"
  "$FORGEJO_K8S_DIR/login-redirect.yaml"
  "$FORGEJO_K8S_DIR/network-policy.yaml"
  "$FORGEJO_K8S_DIR/storage.yaml"
  "$FORGEJO_ROOT/config/app.ini.template"
  "$FORGEJO_ROOT/scripts/set-secrets.sh"
  "$FORGEJO_ROOT/scripts/set-config.sh"
  "$FORGEJO_ROOT/scripts/register-oidc.sh"
  "$FORGEJO_ROOT/README.md"
)

for path in "${required_paths[@]}"; do
  if [ ! -e "$path" ]; then
    fail "Missing required forgejo scaffold path: $path"
  fi
done

echo "      - checking the hooks the Makefile runs are executable"
for script in set-secrets.sh set-config.sh register-oidc.sh; do
  if [ ! -x "$FORGEJO_ROOT/scripts/$script" ]; then
    fail "$FORGEJO_ROOT/scripts/$script must be executable — the Makefile skips non-executable hooks"
  fi
done

# LoadBalancer is allowed here and nowhere else: k3d reaches the SSH port only
# through klipper, which serves LoadBalancer services.
echo "      - checking for forbidden manifest patterns"
forbidden=(
  'image:[[:space:]]*[^[:space:]]+:latest([[:space:]]|$)'
  'hostNetwork:[[:space:]]*true([[:space:]]|$)'
  'hostPort:[[:space:]]*[0-9]+'
  'privileged:[[:space:]]*true([[:space:]]|$)'
  'externalIPs:'
  'externalName:[[:space:]]*.+'
)

for pattern in "${forbidden[@]}"; do
  if grep -R --include="*.yaml" --include="*.yml" -Eq "$pattern" "$FORGEJO_K8S_DIR"; then
    fail "Found forbidden pattern in forgejo manifests: $pattern"
  fi
done

echo "    - forgejo scaffold configuration is valid"
