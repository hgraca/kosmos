#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "COREDNS CUSTOM HOSTS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating CoreDNS custom hosts script and Makefile wiring"

SCRIPT_PATH="src/apps/coredns/scripts/set-coredns-hosts.sh"
MAKEFILE_PATH="Makefile"

# ============================================================================
# (1) Script exists and is executable
# ============================================================================
echo "      - (1) checking script exists and is executable"

if [ ! -f "$SCRIPT_PATH" ]; then
  fail "CoreDNS custom hosts script does not exist: $SCRIPT_PATH"
fi

if [ ! -x "$SCRIPT_PATH" ]; then
  fail "CoreDNS custom hosts script is not executable: $SCRIPT_PATH"
fi

script_content=$(cat "$SCRIPT_PATH")

# ============================================================================
# (2) Script has set -euo pipefail
# ============================================================================
echo "      - (2) checking script has set -euo pipefail"

if ! grep -q "set -euo pipefail" <<< "$script_content"; then
  fail "Script must use 'set -euo pipefail' for safety"
fi

# ============================================================================
# (3) Script references the coredns-custom ConfigMap name
# ============================================================================
echo "      - (3) checking script references the 'coredns-custom' ConfigMap"

if ! grep -q "coredns-custom" <<< "$script_content"; then
  fail "Script must reference the ConfigMap name 'coredns-custom'"
fi

# ============================================================================
# (3b) Script uses 'talos-cloud.server' as the ConfigMap data key
#      (*.server files are imported by k3s CoreDNS as separate server blocks;
#       *.override would cause a duplicate-plugin parse error)
# ============================================================================
echo "      - (3b) checking script uses 'talos-cloud.server' as the ConfigMap data key"

if ! grep -q 'talos-cloud\.server' <<< "$script_content"; then
  fail "Script must use 'talos-cloud.server' as the ConfigMap data key (*.server files are imported as separate CoreDNS server blocks by k3s)"
fi

# ============================================================================
# (4) Script discovers Traefik ClusterIP dynamically (must NOT hardcode an IP)
# ============================================================================
echo "      - (4) checking script discovers Traefik ClusterIP dynamically"

if ! grep -Eq "kubectl.*(get).*(svc|service).*traefik|kubectl.*(svc|service).*traefik.*(get)" <<< "$script_content"; then
  fail "Script must discover the Traefik ClusterIP dynamically via 'kubectl get svc traefik' (or 'service'), not hardcode an IP"
fi

# Guard against hardcoded IP addresses in assignment context (e.g. TRAEFIK_IP=10.x.x.x)
if grep -Eq "TRAEFIK.*=\s*[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+" <<< "$script_content"; then
  fail "Script must NOT hardcode a Traefik IP address. ClusterIP must be discovered dynamically via kubectl"
fi

# ============================================================================
# (5) Script discovers ingress hostnames dynamically (must NOT hardcode hostnames)
# ============================================================================
echo "      - (5) checking script discovers ingress hostnames dynamically"

if ! grep -Eq "kubectl.*(get).*(ingress|Ingress)|kubectl.*(ingress|Ingress).*(get)" <<< "$script_content"; then
  fail "Script must discover ingress hostnames dynamically via 'kubectl get ingress', not hardcode them"
fi

# Guard against hardcoded *.talos-cloud.local hostnames being listed statically as an array/list
if grep -Eq "^\s*(hosts|HOSTS)\s*=\s*\(" <<< "$script_content"; then
  fail "Script must NOT define a hardcoded list of hostnames. Hostnames must be discovered dynamically from Ingress resources"
fi

# ============================================================================
# (6) Script includes 'fallthrough' in the hosts block template
# ============================================================================
echo "      - (6) checking script includes 'fallthrough' in the CoreDNS hosts block"

if ! grep -q "fallthrough" <<< "$script_content"; then
  fail "Script must include the 'fallthrough' directive in the CoreDNS hosts block so that non-matching names resolve upstream"
fi

# ============================================================================
# (7) Script restarts CoreDNS after updating the ConfigMap
# ============================================================================
echo "      - (7) checking script restarts CoreDNS after updating the ConfigMap"

if ! grep -Eq "kubectl.*(rollout.*restart|delete.*pod).*(coredns|CoreDNS)|kubectl.*(coredns|CoreDNS).*(rollout.*restart|delete.*pod)" <<< "$script_content"; then
  fail "Script must restart CoreDNS after updating the ConfigMap (via 'kubectl rollout restart' or 'kubectl delete pod' targeting coredns)"
fi

# ============================================================================
# (8) Makefile apply target calls set-coredns-hosts.sh
# ============================================================================
echo "      - (8) checking Makefile apply target calls set-coredns-hosts.sh"

if [ ! -f "$MAKEFILE_PATH" ]; then
  fail "Missing Makefile"
fi

apply_target_body="$({
  awk '
    BEGIN { in_target = 0 }
    /^apply:/ { in_target = 1; next }
    in_target == 1 && /^[[:alnum:]_.-]+:/ { exit }
    in_target == 1 { print }
  ' "$MAKEFILE_PATH"
} || true)"

if [ -z "$apply_target_body" ]; then
  fail "Could not read apply target body from Makefile"
fi

if ! grep -Eq "src/apps/coredns/scripts/set-coredns-hosts\.sh" <<< "$apply_target_body"; then
  fail "Makefile apply target must call src/apps/coredns/scripts/set-coredns-hosts.sh"
fi

# ============================================================================
# (9) set-coredns-hosts.sh call appears AFTER the app apply loop
#     (after the 'for app_k8s_dir' loop so all Ingress resources exist before
#     CoreDNS is configured with hostnames)
# ============================================================================
echo "      - (9) checking set-coredns-hosts.sh is called AFTER the 'for app_k8s_dir' loop"

coredns_script_line="$(grep -n "set-coredns-hosts\.sh" "$MAKEFILE_PATH" | awk -F: 'NR==1{print $1}')"
app_loop_line="$(grep -n "for app_k8s_dir" "$MAKEFILE_PATH" | awk -F: 'NR==1{print $1}')"

if [ -z "$coredns_script_line" ]; then
  fail "Makefile does not reference set-coredns-hosts.sh at all"
fi

if [ -z "$app_loop_line" ]; then
  fail "Makefile does not contain the expected 'for app_k8s_dir' loop in the apply target"
fi

if [ "$coredns_script_line" -le "$app_loop_line" ]; then
  fail "set-coredns-hosts.sh call (line $coredns_script_line) must appear AFTER the 'for app_k8s_dir' loop (line $app_loop_line) in the apply target so all Ingress resources exist before CoreDNS is configured"
fi

# ============================================================================
# (10) Old script path no longer exists
# ============================================================================
echo "      - (10) checking old script path is removed"

if [ -f "src/scripts/set-coredns-hosts.sh" ]; then
  fail "Old CoreDNS script path 'src/scripts/set-coredns-hosts.sh' still exists — it must be removed after relocation to src/apps/coredns/scripts/"
fi

# ============================================================================
# (11) IngressRoute hosts are discovered too
# ============================================================================
echo "      - (11) checking IngressRoute hosts are discovered"

if ! grep -Fq 'ingressroutes.traefik.io' src/apps/coredns/scripts/set-coredns-hosts.sh; then
  fail "set-coredns-hosts.sh must read IngressRoute hostnames — the dashboards are served that way and would not resolve in-cluster"
fi

echo "    - CoreDNS custom hosts script and Makefile wiring are valid"
