#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GARAGE-WEBUI DEPLOYMENT TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating garage-webui Deployment manifest"

MANIFEST_DIR="src/apps/garage-webui/k8s"
MANIFEST="$MANIFEST_DIR/garage-webui.yaml"

if [ ! -f "$MANIFEST" ]; then
  fail "Garage-webui manifest not found: $MANIFEST"
fi

# ============================================================================
# Test 1: Deployment kind is present
# ============================================================================
echo "      - checking Deployment kind is present"
if ! grep -Eq 'kind:[[:space:]]*Deployment([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment kind not found in $MANIFEST"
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
  fail "Garage-webui Service must be ClusterIP (omit type or set explicitly) — NodePort/LoadBalancer are forbidden"
fi

# ============================================================================
# Test 3: Service port 3909 targeting container port
# ============================================================================
echo "      - checking Service port 3909 is defined"
if ! grep -Eq 'port:[[:space:]]*3909([[:space:]]|$)' "$MANIFEST"; then
  fail "Service must expose port 3909 — Garage Web UI's HTTP port"
fi

echo "      - checking container port 3909 is defined"
if ! grep -Eq 'containerPort:[[:space:]]*3909([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment container must define containerPort 3909"
fi

# ============================================================================
# Test 4: Image khairul169/garage-webui:1.1.0 pinned, imagePullPolicy: IfNotPresent
# ============================================================================
echo "      - checking image tag is pinned (not :latest)"
if grep -Eq 'image:[[:space:]]*[^[:space:]]+:latest([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must not use :latest image tag — pin to a specific version"
fi

echo "      - checking image is khairul169/garage-webui:1.1.0"
if ! grep -Eq 'image:[[:space:]]*khairul169/garage-webui:1\.1\.0([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must use image khairul169/garage-webui:1.1.0 — exact pinned tag required"
fi

echo "      - checking imagePullPolicy: IfNotPresent"
if ! grep -Eq 'imagePullPolicy:[[:space:]]*IfNotPresent([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment container must set imagePullPolicy: IfNotPresent"
fi

# ============================================================================
# Test 5: Health probes (startup, readiness, liveness) with timeoutSeconds
# ============================================================================
echo "      - checking startupProbe is defined"
if ! grep -Eq 'startupProbe:' "$MANIFEST"; then
  fail "Deployment must define a startupProbe"
fi

echo "      - checking readinessProbe is defined"
if ! grep -Eq 'readinessProbe:' "$MANIFEST"; then
  fail "Deployment must define a readinessProbe"
fi

echo "      - checking livenessProbe is defined"
if ! grep -Eq 'livenessProbe:' "$MANIFEST"; then
  fail "Deployment must define a livenessProbe"
fi

echo "      - checking all probes define timeoutSeconds"
timeout_count=$(grep -Ec 'timeoutSeconds:[[:space:]]*[0-9]+' "$MANIFEST" || true)
if [ "$timeout_count" -lt 3 ]; then
  fail "All three health probes (startup, readiness, liveness) must define timeoutSeconds (found only $timeout_count)"
fi

# ============================================================================
# Test 6: Resource limits (requests + limits) defined
# ============================================================================
echo "      - checking resource requests are defined"
if ! grep -Eq 'requests:' "$MANIFEST"; then
  fail "Deployment must define resource requests"
fi

echo "      - checking resource limits are defined"
if ! grep -Eq 'limits:' "$MANIFEST"; then
  fail "Deployment must define resource limits"
fi

# ============================================================================
# Test 7: Container-level security context hardening
# ============================================================================
echo "      - checking allowPrivilegeEscalation: false"
if ! grep -Eq 'allowPrivilegeEscalation:[[:space:]]*false([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment container must set allowPrivilegeEscalation: false"
fi

echo "      - checking readOnlyRootFilesystem: true"
if ! grep -Eq 'readOnlyRootFilesystem:[[:space:]]*true([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment container must set readOnlyRootFilesystem: true"
fi

echo "      - checking capabilities drop ALL"
if ! grep -Eq -- '- ALL([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment container must drop ALL capabilities"
fi

# ============================================================================
# Test 8: Non-root user — runAsUser: 1000
# ============================================================================
echo "      - checking runAsNonRoot: true is present"
if ! grep -Eq 'runAsNonRoot:[[:space:]]*true([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must set runAsNonRoot: true"
fi

echo "      - checking pod-level runAsUser: 1000"
if ! grep -Eq 'runAsUser:[[:space:]]*1000([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must set runAsUser: 1000 at pod securityContext level"
fi

echo "      - checking pod-level runAsGroup: 1000"
if ! grep -Eq 'runAsGroup:[[:space:]]*1000([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must set runAsGroup: 1000 at pod securityContext level"
fi

echo "      - checking pod-level fsGroup: 1000"
if ! grep -Eq 'fsGroup:[[:space:]]*1000([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must set fsGroup: 1000 at pod securityContext level"
fi

# ============================================================================
# Test 9: secretKeyRef references to garage-credentials (admin-token)
# ============================================================================
echo "      - checking secretKeyRef references to garage-credentials"
if ! grep -Eq 'name:[[:space:]]*garage-credentials([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must reference K8s Secret 'garage-credentials' via secretKeyRef — Garage Web UI needs the admin token to call the Garage admin API"
fi

echo "      - checking secretKeyRef key admin-token is referenced"
if ! grep -Eq 'key:[[:space:]]*admin-token([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must reference key 'admin-token' from garage-credentials Secret"
fi

# ============================================================================
# Test 10: secretKeyRef references to garage-webui-credentials (auth-user-pass)
# ============================================================================
echo "      - checking secretKeyRef references to garage-webui-credentials"
if ! grep -Eq 'name:[[:space:]]*garage-webui-credentials([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must reference K8s Secret 'garage-webui-credentials' via secretKeyRef — Garage Web UI's own auth credentials"
fi

echo "      - checking secretKeyRef key auth-user-pass is referenced"
if ! grep -Eq 'key:[[:space:]]*auth-user-pass([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must reference key 'auth-user-pass' from garage-webui-credentials Secret"
fi

# ============================================================================
# Test 11: Env var names present
# ============================================================================
echo "      - checking env var API_BASE_URL is present"
if ! grep -Eq 'name:[[:space:]]*API_BASE_URL([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must define env var API_BASE_URL — wrong name silently breaks Garage admin API connectivity"
fi

echo "      - checking env var S3_ENDPOINT_URL is present"
if ! grep -Eq 'name:[[:space:]]*S3_ENDPOINT_URL([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must define env var S3_ENDPOINT_URL — wrong name silently breaks Garage S3 API connectivity"
fi

echo "      - checking env var API_ADMIN_KEY is present"
if ! grep -Eq 'name:[[:space:]]*API_ADMIN_KEY([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must define env var API_ADMIN_KEY — wrong name silently breaks Garage admin API authentication"
fi

echo "      - checking env var AUTH_USER_PASS is present"
if ! grep -Eq 'name:[[:space:]]*AUTH_USER_PASS([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must define env var AUTH_USER_PASS — wrong name silently breaks Garage Web UI authentication"
fi

# ============================================================================
# Test 12: Plain env values for internal Garage service endpoints
# ============================================================================
echo "      - checking plain env value http://garage:3903 is present (admin API endpoint)"
if ! grep -Eq 'value:[[:space:]]*http://garage:3903([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must set API_BASE_URL value to http://garage:3903 — Garage admin API internal service DNS"
fi

echo "      - checking plain env value http://garage:3900 is present (S3 endpoint)"
if ! grep -Eq 'value:[[:space:]]*http://garage:3900([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must set S3_ENDPOINT_URL value to http://garage:3900 — Garage S3 API internal service DNS"
fi

# ============================================================================
# Test 13: terminationGracePeriodSeconds: 30 is set
# ============================================================================
echo "      - checking terminationGracePeriodSeconds is set"
if ! grep -Eq 'terminationGracePeriodSeconds:[[:space:]]*30([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must set terminationGracePeriodSeconds: 30 — explicit for consistency with all other workloads"
fi

# ============================================================================
# Test 14: No strategy.type: Recreate — stateless app defaults to RollingUpdate
#          Garage Web UI has no PVC; Recreate is unnecessary and slows rollouts
# ============================================================================
echo "      - checking no strategy.type: Recreate (stateless — RollingUpdate default is correct)"
if grep -Eq 'type:[[:space:]]*Recreate([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must NOT use strategy type: Recreate — Garage Web UI is stateless with no PVC, so RollingUpdate (the default) is correct"
fi

echo "    - garage-webui Deployment manifest is valid"
