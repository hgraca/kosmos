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

# The S3 gateway fronts Garage; no Ingress exposes Garage itself, and Garage
# applies only in local and demo, where it is the gateway's backend.
echo "      - checking Garage is not exposed directly"
ingress_files="$(grep -Rl --include="*.yaml" --include="*.yml" 'kind:[[:space:]]*Ingress' "$GARAGE_K8S_DIR" || true)"
if [ -n "$ingress_files" ]; then
  fail "Garage must expose no Ingress — the S3 gateway owns s3.<domain>"
fi
echo "      - checking Garage is gated to local and demo"
[ -f "$GARAGE_ROOT/ENVIRONMENTS" ] || fail "Garage must carry an ENVIRONMENTS marker"
grep -qw 'local' "$GARAGE_ROOT/ENVIRONMENTS" || fail "Garage must run in local"
grep -qw 'demo' "$GARAGE_ROOT/ENVIRONMENTS" || fail "Garage must stay the demo backend"
for env in staging prod; do
  if grep -qw "$env" "$GARAGE_ROOT/ENVIRONMENTS"; then
    fail "Garage must not apply in ${env}"
  fi
done
# The console dials Garage and needs its admin Secret: it is gated with it.
[ -f src/apps/garage-webui/ENVIRONMENTS ] || fail "garage-webui must carry an ENVIRONMENTS marker"
grep -qw local src/apps/garage-webui/ENVIRONMENTS || fail "garage-webui must run in local"
grep -qw demo src/apps/garage-webui/ENVIRONMENTS || fail "garage-webui must run in demo"
for env in staging prod; do
  if grep -qw "$env" src/apps/garage-webui/ENVIRONMENTS; then
    fail "garage-webui must not apply in ${env}"
  fi
done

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
