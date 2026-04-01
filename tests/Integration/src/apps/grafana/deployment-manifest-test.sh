#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "GRAFANA DEPLOYMENT TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating grafana Deployment manifest"

MANIFEST_DIR="src/apps/grafana/k8s"
MANIFEST="$MANIFEST_DIR/grafana.yaml"

if [ ! -f "$MANIFEST" ]; then
  fail "Grafana manifest not found: $MANIFEST"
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
  fail "Grafana Service must be ClusterIP (omit type or set explicitly) — NodePort/LoadBalancer are forbidden"
fi

# ============================================================================
# Test 3: Service port 3000 targeting container port
# ============================================================================
echo "      - checking Service port 3000 is defined"
if ! grep -Eq 'port:[[:space:]]*3000([[:space:]]|$)' "$MANIFEST"; then
  fail "Service must expose port 3000 — Grafana's HTTP API port"
fi

echo "      - checking container port 3000 is defined"
if ! grep -Eq 'containerPort:[[:space:]]*3000([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment container must define containerPort 3000"
fi

# ============================================================================
# Test 4: ConfigMap grafana-datasources exists with Loki datasource
# ============================================================================
echo "      - checking ConfigMap grafana-datasources exists"
if ! grep -Eq 'kind:[[:space:]]*ConfigMap([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap kind not found in $MANIFEST"
fi

if ! grep -Eq 'name:[[:space:]]*grafana-datasources([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap named 'grafana-datasources' not found in $MANIFEST"
fi

echo "      - checking Loki datasource type: loki"
if ! grep -Eq 'type:[[:space:]]*loki([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap grafana-datasources must define a datasource with type: loki"
fi

echo "      - checking Loki datasource url: http://loki:3100"
if ! grep -Eq 'url:[[:space:]]*http://loki:3100([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap grafana-datasources Loki datasource must set url: http://loki:3100 — Loki service DNS name within the kosmos namespace"
fi

echo "      - checking Loki datasource isDefault: true"
if ! grep -Eq 'isDefault:[[:space:]]*true([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap grafana-datasources Loki datasource must set isDefault: true"
fi

echo "      - checking Loki datasource editable: false"
if ! grep -Eq 'editable:[[:space:]]*false([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap grafana-datasources Loki datasource must set editable: false — provisioned datasources must not be editable via UI"
fi

echo "      - checking Loki datasource name: Loki"
if ! grep -Eq 'name:[[:space:]]*Loki([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap grafana-datasources Loki datasource must set name: Loki"
fi

echo "      - checking Loki datasource access: proxy"
if ! grep -Eq 'access:[[:space:]]*proxy([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap grafana-datasources Loki datasource must set access: proxy"
fi

echo "      - checking datasources ConfigMap apiVersion: 1"
if ! grep -Eq 'apiVersion:[[:space:]]*1([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap grafana-datasources must set apiVersion: 1 — required by Grafana provisioning schema"
fi

# ============================================================================
# Test 5: Image tag pinned (not :latest), correct image name, imagePullPolicy: IfNotPresent
# ============================================================================
echo "      - checking image tag is pinned (not :latest)"
if grep -Eq 'image:[[:space:]]*[^[:space:]]+:latest([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must not use :latest image tag — pin to a specific version"
fi

echo "      - checking image is grafana/grafana (not deprecated grafana/grafana-oss)"
if ! grep -Eq 'image:[[:space:]]*grafana/grafana:' "$MANIFEST"; then
  fail "Deployment must use grafana/grafana image — grafana/grafana-oss is deprecated from v12.4.0"
fi

echo "      - checking imagePullPolicy: IfNotPresent"
if ! grep -Eq 'imagePullPolicy:[[:space:]]*IfNotPresent([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment container must set imagePullPolicy: IfNotPresent"
fi

# ============================================================================
# Test 6: Health probes (startup, readiness, liveness) with timeoutSeconds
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
# Test 7: Resource limits (requests + limits) defined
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
# Test 8: Container-level security context hardening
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
# Test 9: Non-root user — runAsUser: 472 (Grafana's UID)
# ============================================================================
echo "      - checking runAsUser: 472 (Grafana's default non-root user)"
if ! grep -Eq 'runAsUser:[[:space:]]*472([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must set runAsUser: 472 — Grafana's default non-root user"
fi

echo "      - checking runAsNonRoot: true on main container (NOT at pod level)"
if ! grep -Eq 'runAsNonRoot:[[:space:]]*true([[:space:]]|$)' "$MANIFEST"; then
  fail "Grafana main container must set runAsNonRoot: true"
fi

# ============================================================================
# Test 10: initContainer fix-permissions is present
# ============================================================================
echo "      - checking initContainer fix-permissions is present"
if ! grep -Eq 'initContainers:' "$MANIFEST"; then
  fail "Deployment must define initContainers — required for fix-permissions chown"
fi

if ! grep -Eq 'name:[[:space:]]*fix-permissions([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must define an initContainer named 'fix-permissions' to chown /var/lib/grafana for the non-root Grafana user"
fi

# ============================================================================
# Test 11: secretKeyRef references to grafana-admin-credentials
#          Both env var names must be present (wrong names silently break Grafana)
# ============================================================================
echo "      - checking secretKeyRef references to grafana-admin-credentials"
if ! grep -Eq 'name:[[:space:]]*grafana-admin-credentials([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must reference K8s Secret 'grafana-admin-credentials' via secretKeyRef"
fi

if ! grep -Eq 'secretKeyRef:' "$MANIFEST"; then
  fail "Deployment must use secretKeyRef to inject admin credentials from the K8s Secret"
fi

echo "      - checking GF_SECURITY_ADMIN_USER env var name is present"
if ! grep -Eq 'name:[[:space:]]*GF_SECURITY_ADMIN_USER([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must define env var GF_SECURITY_ADMIN_USER — wrong env var name silently breaks Grafana admin login"
fi

echo "      - checking GF_SECURITY_ADMIN_PASSWORD env var name is present"
if ! grep -Eq 'name:[[:space:]]*GF_SECURITY_ADMIN_PASSWORD([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must define env var GF_SECURITY_ADMIN_PASSWORD — wrong env var name silently breaks Grafana admin login"
fi

# ============================================================================
# Test 12: Plain value: environment variables (non-sensitive)
# ============================================================================
echo "      - checking plain env var GF_SERVER_ROOT_URL is present"
if ! grep -Eq 'name:[[:space:]]*GF_SERVER_ROOT_URL([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must define env var GF_SERVER_ROOT_URL — required for correct redirect URLs and future OIDC readiness"
fi

echo "      - checking plain env var GF_ANALYTICS_REPORTING_ENABLED is present"
if ! grep -Eq 'name:[[:space:]]*GF_ANALYTICS_REPORTING_ENABLED([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must define env var GF_ANALYTICS_REPORTING_ENABLED — must be false to disable anonymous usage statistics"
fi

echo "      - checking plain env var GF_AUTH_ANONYMOUS_ENABLED is present"
if ! grep -Eq 'name:[[:space:]]*GF_AUTH_ANONYMOUS_ENABLED([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must define env var GF_AUTH_ANONYMOUS_ENABLED — must be false to explicitly deny anonymous access"
fi

# ============================================================================
# Test 13: Deployment strategy Recreate is set
#          Required for ReadWriteOnce PVC safety — prevents dual-attach during rollouts
# ============================================================================
echo "      - checking Deployment strategy Recreate is set"
if ! grep -Eq 'type:[[:space:]]*Recreate([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must use strategy type: Recreate — required for ReadWriteOnce PVC safety to prevent dual-attach during rollouts"
fi

# ============================================================================
# Test 14: terminationGracePeriodSeconds: 30 is set
# ============================================================================
echo "      - checking terminationGracePeriodSeconds is set"
if ! grep -Eq 'terminationGracePeriodSeconds:[[:space:]]*30([[:space:]]|$)' "$MANIFEST"; then
  fail "Deployment must set terminationGracePeriodSeconds: 30 — explicit for consistency with all other workloads"
fi

# ============================================================================
# Test 15: Datasource provisioning volume mount is present
#          The ConfigMap must be mounted at /etc/grafana/provisioning/datasources/
# ============================================================================
echo "      - checking datasource provisioning volume mount is present"
if ! grep -Eq 'mountPath:.*provisioning/datasources' "$MANIFEST"; then
  fail "Deployment must mount the grafana-datasources ConfigMap at /etc/grafana/provisioning/datasources/ — required for Loki datasource provisioning"
fi

echo "    - grafana Deployment manifest is valid"
