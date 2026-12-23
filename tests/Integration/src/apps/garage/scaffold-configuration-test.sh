#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GARAGE SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating garage scaffold configuration"

GARAGE_ROOT="src/apps/garage"
GARAGE_K8S_DIR="$GARAGE_ROOT/k8s"

echo "      - checking baseline app structure"
required_paths=(
  "$GARAGE_K8S_DIR"
  "$GARAGE_ROOT/bootstrap"
  "$GARAGE_ROOT/migration"
  "$GARAGE_ROOT/scripts"
  "$GARAGE_ROOT/tofu"
  "$GARAGE_ROOT/README.md"
)

for path in "${required_paths[@]}"; do
  if [ ! -e "$path" ]; then
    fail "Missing required garage scaffold path: $path"
  fi
done

echo "      - checking app-local manifests under src/apps/garage/k8s"
if ! find "$GARAGE_K8S_DIR" -type f \( -name "*.yaml" -o -name "*.yml" \) | grep -q .; then
  fail "No Kubernetes manifests found under $GARAGE_K8S_DIR"
fi

echo "      - checking garage.yaml manifest exists"
if [ ! -f "$GARAGE_K8S_DIR/garage.yaml" ]; then
  fail "Missing required manifest: $GARAGE_K8S_DIR/garage.yaml"
fi

echo "      - checking explicit NetworkPolicy manifest"
if ! grep -R --include="*.yaml" --include="*.yml" -q "kind:[[:space:]]*NetworkPolicy" "$GARAGE_K8S_DIR"; then
  fail "No NetworkPolicy manifest found under $GARAGE_K8S_DIR"
fi

# The admin API stays internal; only the S3 API is routed, because a user's key
# is scoped to their own bucket and has to be usable from the host.
echo "      - checking the only route is the S3 API on s3.talos-cloud.local"
ingress_files="$(grep -Rl --include="*.yaml" --include="*.yml" 'kind:[[:space:]]*Ingress' "$GARAGE_K8S_DIR" || true)"
ingress_count="$(printf '%s' "$ingress_files" | grep -c . || true)"
if [ "$ingress_count" -ne 1 ]; then
  fail "Garage must expose exactly one Ingress — the S3 API (found $ingress_count)"
fi
if ! grep -Eq 'host:[[:space:]]*s3\.\$\{PLATFORM_DOMAIN\}' "$ingress_files"; then
  fail "The Garage Ingress must route s3.talos-cloud.local"
fi
if ! grep -Eq 'number:[[:space:]]*3900' "$ingress_files"; then
  fail "The Garage Ingress must target the S3 API on port 3900 — the admin API stays in-cluster"
fi

echo "      - checking for forbidden manifest patterns"
if grep -R --include="*.yaml" --include="*.yml" -Eq 'image:[[:space:]]*[^[:space:]]+:latest([[:space:]]|$)' "$GARAGE_K8S_DIR"; then
  fail "Found forbidden latest image tag in garage manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostNetwork:[[:space:]]*true([[:space:]]|$)' "$GARAGE_K8S_DIR"; then
  fail "Found forbidden hostNetwork: true in garage manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostPort:[[:space:]]*[0-9]+' "$GARAGE_K8S_DIR"; then
  fail "Found forbidden hostPort exposure in garage manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'privileged:[[:space:]]*true([[:space:]]|$)' "$GARAGE_K8S_DIR"; then
  fail "Found forbidden privileged: true in garage manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'type:[[:space:]]*(NodePort|LoadBalancer)([[:space:]]|$)' "$GARAGE_K8S_DIR"; then
  fail "Found forbidden Service type NodePort/LoadBalancer in garage manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'externalIPs:' "$GARAGE_K8S_DIR"; then
  fail "Found forbidden externalIPs in garage manifests"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'externalName:[[:space:]]*.+' "$GARAGE_K8S_DIR"; then
  fail "Found forbidden externalName in garage manifests"
fi

echo "    - garage scaffold configuration is valid"
