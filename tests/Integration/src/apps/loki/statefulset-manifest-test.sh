#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "LOKI STATEFULSET TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating loki StatefulSet manifest"

MANIFEST_DIR="src/apps/loki/k8s"
MANIFEST="$MANIFEST_DIR/loki.yaml"

if [ ! -f "$MANIFEST" ]; then
  fail "Loki manifest not found: $MANIFEST"
fi

# ============================================================================
# Test 1: StatefulSet kind is present
# ============================================================================
echo "      - checking StatefulSet kind is present"
if ! grep -Eq 'kind:[[:space:]]*StatefulSet([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet kind not found in $MANIFEST"
fi

# ============================================================================
# Test 2: Service kind is present (ClusterIP — no explicit type means ClusterIP)
# ============================================================================
echo "      - checking Service kind is present"
if ! grep -Eq 'kind:[[:space:]]*Service([[:space:]]|$)' "$MANIFEST"; then
  fail "Service kind not found in $MANIFEST"
fi

echo "      - checking Service is not explicitly NodePort or LoadBalancer (ClusterIP implied)"
if grep -Eq 'type:[[:space:]]*(NodePort|LoadBalancer)([[:space:]]|$)' "$MANIFEST"; then
  fail "Loki Service must be ClusterIP (omit type or set explicitly) — NodePort/LoadBalancer are forbidden"
fi

# ============================================================================
# Test 3: Service port 3100 targeting container port
# ============================================================================
echo "      - checking Service port 3100 is defined"
if ! grep -Eq 'port:[[:space:]]*3100([[:space:]]|$)' "$MANIFEST"; then
  fail "Service must expose port 3100 — Loki's HTTP API port"
fi

echo "      - checking container port 3100 is defined"
if ! grep -Eq 'containerPort:[[:space:]]*3100([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet container must define containerPort 3100"
fi

# ============================================================================
# Test 4: ConfigMap loki-config exists with auth_enabled: false
# ============================================================================
echo "      - checking ConfigMap loki-config exists"
if ! grep -Eq 'kind:[[:space:]]*ConfigMap([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap kind not found in $MANIFEST"
fi

if ! grep -Eq 'name:[[:space:]]*loki-config([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap named 'loki-config' not found in $MANIFEST"
fi

echo "      - checking auth_enabled: false in ConfigMap"
if ! grep -Eq 'auth_enabled:[[:space:]]*false([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap loki-config must set auth_enabled: false — single-tenant, no auth layer"
fi

# ============================================================================
# Test 5: Image tag pinned (not :latest), imagePullPolicy: IfNotPresent
# ============================================================================
echo "      - checking image tag is pinned (not :latest)"
if grep -Eq 'image:[[:space:]]*[^[:space:]]+:latest([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must not use :latest image tag — pin to a specific version"
fi

if ! grep -Eq 'image:[[:space:]]*grafana/loki:' "$MANIFEST"; then
  fail "StatefulSet must use grafana/loki image with a pinned tag"
fi

echo "      - checking imagePullPolicy: IfNotPresent"
if ! grep -Eq 'imagePullPolicy:[[:space:]]*IfNotPresent([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet container must set imagePullPolicy: IfNotPresent"
fi

# ============================================================================
# Test 6: Health probes (startup, readiness, liveness) with timeoutSeconds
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
# Test 7: Resource limits (requests + limits) defined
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
# Test 8: Security context — container-level hardening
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
# Test 9: Non-root user (runAsUser: 10001), runAsNonRoot: true on main container
# ============================================================================
echo "      - checking runAsUser: 10001 (Loki's default non-root user)"
if ! grep -Eq 'runAsUser:[[:space:]]*10001([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must set runAsUser: 10001 — Loki's default non-root user"
fi

echo "      - checking runAsNonRoot: true on main container"
if ! grep -Eq 'runAsNonRoot:[[:space:]]*true([[:space:]]|$)' "$MANIFEST"; then
  fail "Loki main container must set runAsNonRoot: true"
fi

# ============================================================================
# Test 10: restartPolicy: Always is NOT explicitly set (StatefulSet convention: omit)
# ============================================================================
echo "      - checking restartPolicy: Always is NOT explicitly set (omit convention for StatefulSets)"
if grep -Eq 'restartPolicy:[[:space:]]*Always([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must NOT explicitly set restartPolicy: Always — omit it (project convention: Valkey, MariaDB, OpenBao all omit it)"
fi

# ============================================================================
# Test 11: initContainer fix-permissions is present
# ============================================================================
echo "      - checking initContainer fix-permissions is present"
if ! grep -Eq 'name:[[:space:]]*fix-permissions([[:space:]]|$)' "$MANIFEST"; then
  fail "StatefulSet must define an initContainer named 'fix-permissions' to chown /loki for the non-root Loki user"
fi

if ! grep -Eq 'initContainers:' "$MANIFEST"; then
  fail "StatefulSet must define initContainers — required for fix-permissions chown"
fi

# ============================================================================
# Test 12: terminationGracePeriodSeconds is set
# ============================================================================
echo "      - checking terminationGracePeriodSeconds is set"
if ! grep -Eq 'terminationGracePeriodSeconds:[[:space:]]*[0-9]+' "$MANIFEST"; then
  fail "StatefulSet must set terminationGracePeriodSeconds — Loki should flush pending writes before termination"
fi

# ============================================================================
# Test 13: retention_period value present in ConfigMap (e.g., 720h)
# ============================================================================
echo "      - checking retention_period is set in ConfigMap"
if ! grep -Eq 'retention_period:[[:space:]]*.+' "$MANIFEST"; then
  fail "ConfigMap loki-config must set retention_period — log data must not accumulate indefinitely"
fi

# ============================================================================
# Test 14: store: tsdb present in ConfigMap schema_config
# ============================================================================
echo "      - checking store: tsdb in ConfigMap schema_config"
if ! grep -Eq 'store:[[:space:]]*tsdb([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap loki-config schema_config must use store: tsdb — TSDB is Loki's recommended index store for v13 schema"
fi

# ============================================================================
# Test 15: pattern_ingester disabled in ConfigMap
# ============================================================================
echo "      - checking pattern_ingester.enabled: false in ConfigMap"
if ! grep -Eq 'pattern_ingester:' "$MANIFEST"; then
  fail "ConfigMap loki-config must include pattern_ingester section — required to explicitly disable it for v13 schema"
fi

if ! grep -Eq 'enabled:[[:space:]]*false([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap loki-config must set pattern_ingester enabled: false — prevents spurious warnings with v13 TSDB schema"
fi

echo "    - loki StatefulSet manifest is valid"
