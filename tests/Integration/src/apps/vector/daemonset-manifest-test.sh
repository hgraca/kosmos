#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "VECTOR DAEMONSET TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating vector DaemonSet manifest"

MANIFEST_DIR="src/apps/vector/k8s"
MANIFEST="$MANIFEST_DIR/vector.yaml"

if [ ! -f "$MANIFEST" ]; then
  fail "Vector manifest not found: $MANIFEST"
fi

# ============================================================================
# Test 1: DaemonSet kind is present
# ============================================================================
echo "      - checking DaemonSet kind is present"
if ! grep -Eq 'kind:[[:space:]]*DaemonSet([[:space:]]|$)' "$MANIFEST"; then
  fail "DaemonSet kind not found in $MANIFEST"
fi

# ============================================================================
# Test 2: RBAC resources — ServiceAccount, ClusterRole, ClusterRoleBinding
# ============================================================================
echo "      - checking ServiceAccount resource exists"
if ! grep -Eq 'kind:[[:space:]]*ServiceAccount([[:space:]]|$)' "$MANIFEST"; then
  fail "ServiceAccount kind not found in $MANIFEST"
fi

if ! grep -Eq 'name:[[:space:]]*vector([[:space:]]|$)' "$MANIFEST"; then
  fail "ServiceAccount named 'vector' not found in $MANIFEST"
fi

echo "      - checking ClusterRole resource exists"
if ! grep -Eq 'kind:[[:space:]]*ClusterRole([[:space:]]|$)' "$MANIFEST"; then
  fail "ClusterRole kind not found in $MANIFEST"
fi

if ! grep -Eq 'name:[[:space:]]*vector-cluster-role([[:space:]]|$)' "$MANIFEST"; then
  fail "ClusterRole named 'vector-cluster-role' not found in $MANIFEST"
fi

echo "      - checking ClusterRoleBinding resource exists"
if ! grep -Eq 'kind:[[:space:]]*ClusterRoleBinding([[:space:]]|$)' "$MANIFEST"; then
  fail "ClusterRoleBinding kind not found in $MANIFEST"
fi

if ! grep -Eq 'name:[[:space:]]*vector-cluster-role-binding([[:space:]]|$)' "$MANIFEST"; then
  fail "ClusterRoleBinding named 'vector-cluster-role-binding' not found in $MANIFEST"
fi

# ============================================================================
# Test 3: ClusterRole grants only list + watch, only on pods/namespaces/nodes,
#         no secrets access
# ============================================================================
echo "      - checking ClusterRole permissions are minimal (list+watch, no get, no secrets)"
if ! grep -Eq '"list"' "$MANIFEST" && ! grep -Eq -- "- list([[:space:]]|$)" "$MANIFEST"; then
  fail "ClusterRole must grant 'list' verb"
fi

if ! grep -Eq '"watch"' "$MANIFEST" && ! grep -Eq -- "- watch([[:space:]]|$)" "$MANIFEST"; then
  fail "ClusterRole must grant 'watch' verb"
fi

# Ensure 'get' is not listed as a standalone verb (not part of another word)
if grep -Eq '^[[:space:]]*-[[:space:]]*get([[:space:]]|$)' "$MANIFEST"; then
  fail "ClusterRole must NOT grant 'get' verb — only list+watch are required"
fi

# Ensure secrets are not in ClusterRole rules
if grep -Eq '"secrets"' "$MANIFEST" || grep -Eq -- "- secrets([[:space:]]|$)" "$MANIFEST"; then
  fail "ClusterRole must NOT include 'secrets' resource — Vector never reads k8s secrets"
fi

echo "      - checking ClusterRole covers required resources (pods, namespaces, nodes)"
if ! grep -q '"pods"' "$MANIFEST" && ! grep -Eq -- '- pods([[:space:]]|$)' "$MANIFEST"; then
  fail "ClusterRole must include 'pods' resource"
fi

if ! grep -q '"namespaces"' "$MANIFEST" && ! grep -Eq -- '- namespaces([[:space:]]|$)' "$MANIFEST"; then
  fail "ClusterRole must include 'namespaces' resource"
fi

if ! grep -q '"nodes"' "$MANIFEST" && ! grep -Eq -- '- nodes([[:space:]]|$)' "$MANIFEST"; then
  fail "ClusterRole must include 'nodes' resource"
fi

# ============================================================================
# Test 4: Self-exclusion label vector.dev/exclude: "true" on pod template
# ============================================================================
echo "      - checking self-exclusion label vector.dev/exclude: \"true\" on pod template"
if ! grep -Eq 'vector\.dev/exclude:[[:space:]]*"true"' "$MANIFEST"; then
  fail "DaemonSet pod template must have label vector.dev/exclude: \"true\" to prevent log feedback loops"
fi

# ============================================================================
# Test 5: serviceAccountName: vector
# ============================================================================
echo "      - checking serviceAccountName: vector is set"
if ! grep -Eq 'serviceAccountName:[[:space:]]*vector([[:space:]]|$)' "$MANIFEST"; then
  fail "DaemonSet must set serviceAccountName: vector"
fi

# ============================================================================
# Test 6: Image tag is pinned (not :latest)
# ============================================================================
echo "      - checking image tag is pinned (not :latest)"
if grep -Eq 'image:[[:space:]]*[^[:space:]]+:latest([[:space:]]|$)' "$MANIFEST"; then
  fail "DaemonSet must not use :latest image tag — pin to a specific version"
fi

if ! grep -Eq 'image:[[:space:]]*timberio/vector:' "$MANIFEST"; then
  fail "DaemonSet must use timberio/vector image with a pinned tag"
fi

# ============================================================================
# Test 7: Security context — container-level hardening
# ============================================================================
echo "      - checking allowPrivilegeEscalation: false"
if ! grep -Eq 'allowPrivilegeEscalation:[[:space:]]*false([[:space:]]|$)' "$MANIFEST"; then
  fail "DaemonSet container must set allowPrivilegeEscalation: false"
fi

echo "      - checking readOnlyRootFilesystem: true"
if ! grep -Eq 'readOnlyRootFilesystem:[[:space:]]*true([[:space:]]|$)' "$MANIFEST"; then
  fail "DaemonSet container must set readOnlyRootFilesystem: true"
fi

echo "      - checking capabilities drop ALL"
if ! grep -Eq -- '- ALL([[:space:]]|$)' "$MANIFEST"; then
  fail "DaemonSet container must drop ALL capabilities"
fi

# ============================================================================
# Test 8: Resource limits and requests are defined
# ============================================================================
echo "      - checking resource requests are defined"
if ! grep -Eq 'requests:' "$MANIFEST"; then
  fail "DaemonSet must define resource requests"
fi

echo "      - checking resource limits are defined"
if ! grep -Eq 'limits:' "$MANIFEST"; then
  fail "DaemonSet must define resource limits"
fi

# ============================================================================
# Test 9: Source volume mounts are readOnly: true
# ============================================================================
echo "      - checking /var/log source mount is readOnly: true"
if ! awk '
  BEGIN { in_var_log=0; found_readonly=0 }
  /mountPath:[[:space:]]*\/var\/log([[:space:]]|$)/ { in_var_log=1 }
  in_var_log && /readOnly:[[:space:]]*true/ { found_readonly=1 }
  in_var_log && /mountPath:/ && !/\/var\/log/ { in_var_log=0 }
  END { exit !found_readonly }
' "$MANIFEST"; then
  fail "Volume mount /var/log must be readOnly: true — it is a log source, not a write target"
fi

echo "      - checking containerd source mount is readOnly: true"
if ! awk '
  BEGIN { in_containerd=0; found_readonly=0 }
  /mountPath:[[:space:]]*\/var\/lib\/rancher/ { in_containerd=1 }
  in_containerd && /readOnly:[[:space:]]*true/ { found_readonly=1 }
  in_containerd && /mountPath:/ && !/\/var\/lib\/rancher/ { in_containerd=0 }
  END { exit !found_readonly }
' "$MANIFEST"; then
  fail "Volume mount /var/lib/rancher/k3s/agent/containerd must be readOnly: true — it is a log source, not a write target"
fi

# ============================================================================
# Test 10: ConfigMap named vector-config exists
# ============================================================================
echo "      - checking ConfigMap vector-config exists"
if ! grep -Eq 'name:[[:space:]]*vector-config([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap named 'vector-config' not found in $MANIFEST"
fi

if ! grep -Eq 'kind:[[:space:]]*ConfigMap([[:space:]]|$)' "$MANIFEST"; then
  fail "ConfigMap kind not found in $MANIFEST"
fi

# ============================================================================
# Test 11: Health probes are defined (startupProbe, readinessProbe, livenessProbe)
# ============================================================================
echo "      - checking health probes are defined"
if ! grep -Eq 'startupProbe:' "$MANIFEST"; then
  fail "DaemonSet must define a startupProbe"
fi

if ! grep -Eq 'readinessProbe:' "$MANIFEST"; then
  fail "DaemonSet must define a readinessProbe"
fi

if ! grep -Eq 'livenessProbe:' "$MANIFEST"; then
  fail "DaemonSet must define a livenessProbe"
fi

# ============================================================================
# Test 12: Tolerations defined (to schedule on all nodes including control-plane)
# ============================================================================
echo "      - checking tolerations are defined for all-node scheduling"
if ! grep -Eq 'tolerations:' "$MANIFEST"; then
  fail "DaemonSet must define tolerations to schedule on all nodes including control-plane"
fi

if ! grep -Eq 'operator:[[:space:]]*Exists([[:space:]]|$)' "$MANIFEST"; then
  fail "DaemonSet tolerations must use operator: Exists to schedule on all nodes"
fi

# ============================================================================
# Test 13: restartPolicy: Always is explicitly set
# ============================================================================
echo "      - checking explicit restartPolicy: Always"
if ! grep -Eq 'restartPolicy:[[:space:]]*Always([[:space:]]|$)' "$MANIFEST"; then
  fail "DaemonSet pod template must have explicit restartPolicy: Always"
fi

echo "    - vector DaemonSet manifest is valid"
