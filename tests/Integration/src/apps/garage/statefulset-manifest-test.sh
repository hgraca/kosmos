#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GARAGE STATEFULSET TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating garage StatefulSet manifest"

MANIFEST_DIR="src/apps/garage/k8s"
MANIFEST="$MANIFEST_DIR/garage.yaml"

if [ ! -f "$MANIFEST" ]; then
  fail "Garage manifest not found: $MANIFEST"
fi

# ============================================================================
# Test 1: StatefulSet kind is present
# ============================================================================
echo "      - checking StatefulSet kind is present"
if ! grep -Eq 'kind:[[:space:]]*StatefulSet([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet kind not found in $MANIFEST"
fi

# ============================================================================
# Test 2: Service kind is present and uses headless clusterIP: None
#         Headless service is required for StatefulSet stable pod DNS
#         (e.g., garage-0.garage.talos-cloud.svc.cluster.local)
# ============================================================================
echo "      - checking Service kind is present"
if ! grep -Eq 'kind:[[:space:]]*Service([[:space:]]|$)' "$MANIFEST"; then
  fail "Service kind not found in $MANIFEST"
fi

echo "      - checking Service is headless (clusterIP: None) for StatefulSet DNS"
if ! grep -Eq 'clusterIP:[[:space:]]*None([[:space:]]|$)' "$MANIFEST"; then
  fail "Garage Service must be headless (clusterIP: None) — required for StatefulSet stable pod DNS names"
fi

echo "      - checking Service is not explicitly NodePort or LoadBalancer (headless ClusterIP: None)"
if grep -Eq 'type:[[:space:]]*(NodePort|LoadBalancer)([[:space:]]|$)' "$MANIFEST"; then
  fail "Garage Service must be headless (clusterIP: None) — NodePort/LoadBalancer are forbidden"
fi

# ============================================================================
# Test 3: Service ports 3900 (S3 API) and 3903 (admin API) are exposed
# ============================================================================
echo "      - checking Service port 3900 is defined (S3 API)"
if ! grep -Eq 'port:[[:space:]]*3900([[:space:]]|$)' "$MANIFEST"; then
  fail "Service must expose port 3900 — Garage's S3-compatible API port"
fi

echo "      - checking Service port 3903 is defined (admin API)"
if ! grep -Eq 'port:[[:space:]]*3903([[:space:]]|$)' "$MANIFEST"; then
  fail "Service must expose port 3903 — Garage's admin API port"
fi

# ============================================================================
# Test 4: Port 3901 (RPC) is NOT exposed as a Service port
#         The container defines containerPort: 3901 for inter-node RPC, but the
#         Service must NOT expose it — RPC is internal to the StatefulSet headless
#         communication, not a service endpoint.
# ============================================================================
echo "      - checking port 3901 (RPC) is NOT exposed as a Service port value"
if grep -Eq 'port:[[:space:]]*3901([[:space:]]|$)' "$MANIFEST"; then
  fail "Service must NOT expose port 3901 — RPC port is for inter-node communication only, not a service endpoint"
fi

# ============================================================================
# Test 5: ConfigMap garage-config exists with garage.toml key and required config
# ============================================================================
echo "      - checking ConfigMap garage-config exists"
if ! grep -Eq 'kind:[[:space:]]*ConfigMap([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap kind not found in $MANIFEST"
fi

if ! grep -Eq 'name:[[:space:]]*garage-config([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap named 'garage-config' not found in $MANIFEST"
fi

echo "      - checking ConfigMap has garage.toml key"
if ! grep -Eq 'garage\.toml:' "$MANIFEST"; then
  fail "ConfigMap garage-config must have a 'garage.toml' key — Garage reads config from a TOML file"
fi

echo "      - checking replication_factor = 1 in ConfigMap"
if ! grep -Eq 'replication_factor[[:space:]]*=[[:space:]]*1([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap garage-config must set replication_factor = 1 — single-node dev/staging deployment"
fi

echo "      - checking db_engine = \"sqlite\" in ConfigMap"
if ! grep -Eq 'db_engine[[:space:]]*=[[:space:]]*"sqlite"' "$MANIFEST"; then
  fail "ConfigMap garage-config must set db_engine = \"sqlite\" — lightweight embedded DB for single-node use"
fi

echo "      - checking __GARAGE_ADMIN_TOKEN__ placeholder in ConfigMap"
if ! grep -Eq '__GARAGE_ADMIN_TOKEN__' "$MANIFEST"; then
  fail "ConfigMap garage-config must contain __GARAGE_ADMIN_TOKEN__ placeholder — injected by initContainer at startup"
fi

echo "      - checking __GARAGE_METRICS_TOKEN__ placeholder in ConfigMap"
if ! grep -Eq '__GARAGE_METRICS_TOKEN__' "$MANIFEST"; then
  fail "ConfigMap garage-config must contain __GARAGE_METRICS_TOKEN__ placeholder — injected by initContainer at startup"
fi

echo "      - checking __GARAGE_RPC_SECRET__ placeholder in ConfigMap"
if ! grep -Eq '__GARAGE_RPC_SECRET__' "$MANIFEST"; then
  fail "ConfigMap garage-config must contain __GARAGE_RPC_SECRET__ placeholder — injected by initContainer at startup"
fi

# ============================================================================
# Test 6: Image dxflrs/garage pinned to a release, imagePullPolicy: IfNotPresent
# ============================================================================
echo "      - checking image tag is pinned (not :latest)"
if grep -Eq 'image:[[:space:]]*[^[:space:]]+:latest([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must not use :latest image tag — pin to a specific version"
fi

echo "      - checking a pinned dxflrs/garage release is used"
if ! grep -Eq 'image:[[:space:]]*dxflrs/garage:v2\.[0-9]+\.[0-9]+@sha256:[0-9a-f]{64}([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must use a pinned dxflrs/garage v2.x release — a floating tag would swap the storage engine under live data"
fi

echo "      - checking imagePullPolicy: IfNotPresent"
if ! grep -Eq 'imagePullPolicy:[[:space:]]*IfNotPresent([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet container must set imagePullPolicy: IfNotPresent"
fi

# ============================================================================
# Test 7: Health probes (startup, readiness, liveness) with timeoutSeconds
# ============================================================================
echo "      - checking startupProbe is defined"
if ! grep -Eq 'startupProbe:' "$MANIFEST"; then
  fail "StatefulSet must define a startupProbe"
fi

echo "      - checking readinessProbe is defined"
if ! grep -Eq 'readinessProbe:' "$MANIFEST"; then
  fail "StatefulSet must define a readinessProbe"
fi

echo "      - checking livenessProbe is defined"
if ! grep -Eq 'livenessProbe:' "$MANIFEST"; then
  fail "StatefulSet must define a livenessProbe"
fi

echo "      - checking probes define timeoutSeconds"
timeout_count=$(grep -Ec 'timeoutSeconds:[[:space:]]*[0-9]+' "$MANIFEST" || true)
if [ "$timeout_count" -lt 3 ]; then
  fail "All three health probes (startup, readiness, liveness) must define timeoutSeconds (found only $timeout_count)"
fi

# ============================================================================
# Test 8: Resource limits (requests + limits) defined
# ============================================================================
echo "      - checking resource requests are defined"
if ! grep -Eq 'requests:' "$MANIFEST"; then
  fail "StatefulSet must define resource requests"
fi

echo "      - checking resource limits are defined"
if ! grep -Eq 'limits:' "$MANIFEST"; then
  fail "StatefulSet must define resource limits"
fi

# ============================================================================
# Test 9: Security context — container-level hardening
# ============================================================================
echo "      - checking allowPrivilegeEscalation: false"
if ! grep -Eq 'allowPrivilegeEscalation:[[:space:]]*false([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet container must set allowPrivilegeEscalation: false"
fi

echo "      - checking readOnlyRootFilesystem: true"
if ! grep -Eq 'readOnlyRootFilesystem:[[:space:]]*true([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet container must set readOnlyRootFilesystem: true"
fi

echo "      - checking capabilities drop ALL"
if ! grep -Eq -- '- ALL([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet container must drop ALL capabilities"
fi

# ============================================================================
# Test 10: Non-root user runAsUser: 1000
# ============================================================================
echo "      - checking runAsUser: 1000"
if ! grep -Eq 'runAsUser:[[:space:]]*1000([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must set runAsUser: 1000 — Garage non-root user"
fi

# ============================================================================
# Test 11: initContainer fix-permissions is present
# ============================================================================
echo "      - checking initContainers section is present"
if ! grep -Eq 'initContainers:' "$MANIFEST"; then
  fail "StatefulSet must define initContainers — required for fix-permissions chown and inject-secrets"
fi

echo "      - checking initContainer fix-permissions is present"
if ! grep -Eq 'name:[[:space:]]*fix-permissions([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must define an initContainer named 'fix-permissions' to chown volumes for the non-root Garage user"
fi

# ============================================================================
# Test 12: initContainer inject-secrets is present with runAsNonRoot: true
# ============================================================================
echo "      - checking initContainer inject-secrets is present"
if ! grep -Eq 'name:[[:space:]]*inject-secrets([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must define an initContainer named 'inject-secrets' to substitute credential placeholders in garage.toml"
fi

echo "      - checking inject-secrets initContainer has runAsNonRoot: true"
if ! grep -Eq 'runAsNonRoot:[[:space:]]*true([[:space:]]|$)' "$MANIFEST"; then
  fail "inject-secrets initContainer must set runAsNonRoot: true — it does not need root access to perform sed substitutions"
fi

# ============================================================================
# Test 12b: Pod-level securityContext does NOT contain runAsNonRoot: true
#           runAsNonRoot must be set per-container (inject-secrets + main container)
#           but NOT at the pod level, because fix-permissions initContainer runs as root (UID 0).
#           Expected count: exactly 2 (inject-secrets + main container).
# ============================================================================
echo "      - checking runAsNonRoot: true appears exactly 2 times (inject-secrets + main container, NOT pod level)"
runnasnonroot_count=$(grep -Ec 'runAsNonRoot:[[:space:]]*true([[:space:]]|$)' "$MANIFEST" || true)
if [ "$runnasnonroot_count" -ne 2 ]; then
  fail "runAsNonRoot: true must appear exactly 2 times (inject-secrets initContainer + main container). Found $runnasnonroot_count. Pod-level runAsNonRoot: true is forbidden — fix-permissions runs as root."
fi

# ============================================================================
# Test 13: secretKeyRef references to garage-credentials
# ============================================================================
echo "      - checking secretKeyRef references garage-credentials"
if ! grep -Eq 'name:[[:space:]]*garage-credentials([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must reference Secret 'garage-credentials' via secretKeyRef — credentials must not be hardcoded"
fi

if ! grep -Eq 'secretKeyRef:' "$MANIFEST"; then
  fail "StatefulSet must use secretKeyRef to inject credentials from garage-credentials Secret"
fi

# ============================================================================
# Test 14: Env var names GARAGE_ADMIN_TOKEN, GARAGE_METRICS_TOKEN, GARAGE_RPC_SECRET
# ============================================================================
echo "      - checking env var GARAGE_ADMIN_TOKEN is defined"
if ! grep -Eq 'name:[[:space:]]*GARAGE_ADMIN_TOKEN([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must define env var GARAGE_ADMIN_TOKEN — used by inject-secrets to substitute __GARAGE_ADMIN_TOKEN__ in garage.toml"
fi

echo "      - checking env var GARAGE_METRICS_TOKEN is defined"
if ! grep -Eq 'name:[[:space:]]*GARAGE_METRICS_TOKEN([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must define env var GARAGE_METRICS_TOKEN — used by inject-secrets to substitute __GARAGE_METRICS_TOKEN__ in garage.toml"
fi

echo "      - checking env var GARAGE_RPC_SECRET is defined"
if ! grep -Eq 'name:[[:space:]]*GARAGE_RPC_SECRET([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must define env var GARAGE_RPC_SECRET — used by inject-secrets to substitute __GARAGE_RPC_SECRET__ in garage.toml"
fi

# ============================================================================
# Test 15: terminationGracePeriodSeconds: 30 is set
# ============================================================================
echo "      - checking terminationGracePeriodSeconds: 30 is set"
if ! grep -Eq 'terminationGracePeriodSeconds:[[:space:]]*30([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must set terminationGracePeriodSeconds: 30 — project convention for stateful workloads"
fi

# ============================================================================
# Test 16: serviceName: garage is set (required for StatefulSet stable DNS)
# ============================================================================
echo "      - checking serviceName: garage is set"
if ! grep -Eq 'serviceName:[[:space:]]*garage([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must set serviceName: garage — required for stable pod DNS names in headless or named Services"
fi

# ============================================================================
# Test 17: restartPolicy: Always is NOT explicitly set (StatefulSet convention: omit)
# ============================================================================
echo "      - checking restartPolicy: Always is NOT explicitly set (omit convention for StatefulSets)"
if grep -Eq 'restartPolicy:[[:space:]]*Always([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must NOT explicitly set restartPolicy: Always — omit it (project convention: Valkey and OpenBao both omit it)"
fi

echo "    - garage StatefulSet manifest is valid"
