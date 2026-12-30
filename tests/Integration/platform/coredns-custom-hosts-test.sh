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

if ! grep -Eq '("?\$\{KUBECTL\[@\]\}"?|kubectl).*(get).*(svc|service).*traefik|("?\$\{KUBECTL\[@\]\}"?|kubectl).*(svc|service).*traefik.*(get)' <<< "$script_content"; then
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

if ! grep -Eq '("?\$\{KUBECTL\[@\]\}"?|kubectl).*(get).*(ingress|Ingress)|("?\$\{KUBECTL\[@\]\}"?|kubectl).*(ingress|Ingress).*(get)' <<< "$script_content"; then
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

if ! grep -Eq '("?\$\{KUBECTL\[@\]\}"?|kubectl).*(rollout.*restart|delete.*pod).*(coredns|CoreDNS)|("?\$\{KUBECTL\[@\]\}"?|kubectl).*(coredns|CoreDNS).*(rollout.*restart|delete.*pod)' <<< "$script_content"; then
  fail "Script must restart CoreDNS after updating the ConfigMap (via 'kubectl rollout restart' or 'kubectl delete pod' targeting coredns)"
fi

# ============================================================================
# (8) The local GitOps tree runs the script in-cluster
# ============================================================================
echo "      - (8) checking the local GitOps tree runs set-coredns-hosts.sh in-cluster"

COREDNS_OVERLAY="gitops/local/manifests/kube-system/coredns"
if [ ! -f "$COREDNS_OVERLAY/kustomization.yaml" ]; then
  fail "Missing the coredns overlay: $COREDNS_OVERLAY"
fi
if ! grep -Fq 'src/apps/coredns/scripts/set-coredns-hosts.sh' "$COREDNS_OVERLAY/kustomization.yaml"; then
  fail "The coredns overlay must carry the script as a ConfigMap"
fi
if [ ! -f "$COREDNS_OVERLAY/coredns-hosts-cronjob.yaml" ]; then
  fail "The coredns overlay must run the script on a schedule in-cluster"
fi
if ! grep -Fq 'serviceAccountName: coredns-hosts' "$COREDNS_OVERLAY/coredns-hosts-cronjob.yaml"; then
  fail "The coredns Job must use its own ServiceAccount"
fi
if ! grep -Fq 'resourceNames:' "$COREDNS_OVERLAY/coredns-hosts-rbac.yaml"; then
  fail "The coredns RBAC must be scoped to the resources the script touches"
fi
if ! grep -Fq 'KUBECONFIG_PATH' "$COREDNS_OVERLAY/coredns-hosts-cronjob.yaml"; then
  fail "The coredns Job must unset KUBECONFIG_PATH so kubectl uses its ServiceAccount"
fi

# ============================================================================
# (9) The script skips the CoreDNS restart when the hosts block is unchanged
# ============================================================================
echo "      - (9) checking the script only restarts CoreDNS when the hosts block changed"

if ! grep -Fq 'previous_block' <<< "$script_content"; then
  fail "The script must compare the rendered hosts block with the existing ConfigMap before restarting CoreDNS"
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
