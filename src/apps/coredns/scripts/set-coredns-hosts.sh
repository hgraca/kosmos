#!/usr/bin/env bash
# Configure CoreDNS custom hosts to resolve all *.talos-cloud.local ingress
# hostnames to the Traefik LoadBalancer ClusterIP.
#
# K3s CoreDNS imports /etc/coredns/custom/*.server files as additional
# server blocks. This script creates/updates a 'coredns-custom' ConfigMap
# in kube-system with a 'talos-cloud.server' key containing a CoreDNS server
# block with a 'hosts' plugin for all discovered ingress hostnames.
#
# NOTE: *.override files are imported INSIDE the main .:53 server block
# which already has a 'hosts' plugin — adding a second one causes
# "plugin/hosts: this plugin can only be used once per Server Block".
# *.server files create a separate server block, avoiding this conflict.
#
# The script is idempotent: safe to run multiple times.
# Called from the in-cluster CronJob (gitops/local, kube-system/coredns)

set -euo pipefail

# Called from the host with the checkout kubeconfig, or from the in-cluster
# CronJob with KUBECONFIG_PATH empty so kubectl uses its ServiceAccount.
KUBECONFIG_PATH="${KUBECONFIG_PATH-.kube/config}"
KUBECTL=(kubectl)
if [ -n "$KUBECONFIG_PATH" ]; then KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH"); fi

# ============================================================================
# Step 1: Discover Traefik ClusterIP
# ============================================================================
printf "  [coredns] Discovering Traefik ClusterIP...\n"

TRAEFIK_CLUSTER_IP="$("${KUBECTL[@]}" -n kube-system get svc traefik -o jsonpath='{.spec.clusterIP}')"

if [ -z "$TRAEFIK_CLUSTER_IP" ]; then
  printf "  [coredns] ERROR: Could not discover Traefik ClusterIP\n" >&2
  exit 1
fi

printf "  [coredns] Traefik ClusterIP: %s\n" "$TRAEFIK_CLUSTER_IP"

# ============================================================================
# Step 2: Discover all ingress hostnames dynamically
# ============================================================================
printf "  [coredns] Discovering ingress hostnames...\n"

raw_hosts="$("${KUBECTL[@]}" get ingress -A -o jsonpath='{range .items[*]}{.spec.rules[*].host}{" "}{end}')"

# IngressRoutes carry their host inside the match rule, and Traefik serves more
# than one thing that way (the dashboards, for instance) — those hosts need
# resolution inside the cluster too.
raw_router_hosts="$("${KUBECTL[@]}" get ingressroutes.traefik.io \
  -A -o jsonpath='{range .items[*]}{.spec.routes[*].match}{" "}{end}' 2>/dev/null \
  | grep -oE 'Host\(`[^`]+`\)' | sed -e 's/^Host(`//' -e 's/`)$//' | tr '\n' ' ' || true)"

raw_hosts="${raw_hosts} ${raw_router_hosts}"

# Split space-separated hosts into an array and deduplicate
declare -A seen_hosts
unique_hosts=()
for host in $raw_hosts; do
  if [ -n "$host" ] && [ -z "${seen_hosts[$host]:-}" ]; then
    seen_hosts["$host"]=1
    unique_hosts+=("$host")
  fi
done

if [ "${#unique_hosts[@]}" -eq 0 ]; then
  printf "  [coredns] WARNING: No ingress hostnames found. Skipping CoreDNS custom config.\n"
  exit 0
fi

printf "  [coredns] Discovered %d hostname(s): %s\n" "${#unique_hosts[@]}" "${unique_hosts[*]:-}"

# ============================================================================
# Step 3: Build the CoreDNS server block
#
# Use a *.server key so K3s CoreDNS imports it as a separate server block.
# The 'hosts' plugin is used within this dedicated server block, which avoids
# the "plugin/hosts: this plugin can only be used once per Server Block"
# error that occurs when using *.override (imported into the main .:53 block
# which already has a hosts plugin).
# ============================================================================
printf "  [coredns] Building CoreDNS server block...\n"

# Build the server block header with all discovered hostnames (space-separated)
server_header="${unique_hosts[*]:-}"

hosts_entries=""
for host in "${unique_hosts[@]}"; do
  hosts_entries+="    ${TRAEFIK_CLUSTER_IP} ${host}
"
done

server_block="${server_header} {
  hosts {
${hosts_entries}    fallthrough
  }
  cache 30
  loop
  reload
  loadbalance
}"

# ============================================================================
# Step 4: Create/update the coredns-custom ConfigMap
# ============================================================================
printf "  [coredns] Applying coredns-custom ConfigMap to kube-system...\n"

previous_block="$("${KUBECTL[@]}" -n kube-system get configmap coredns-custom \
  --ignore-not-found -o go-template='{{index .data "talos-cloud.server"}}' 2>/dev/null || true)"

"${KUBECTL[@]}" -n kube-system create configmap coredns-custom \
  --from-literal="talos-cloud.server=${server_block}" \
  --dry-run=client -o yaml \
  | "${KUBECTL[@]}" apply -f -

printf "  [coredns] ConfigMap coredns-custom applied\n"

# A steady cluster renders the same block on every CronJob run; only a change
# needs the CoreDNS rollout below.
if [ "$previous_block" = "$server_block" ]; then
  printf "  [coredns] Hosts block unchanged; not restarting CoreDNS\n"
  exit 0
fi

# ============================================================================
# Step 5: Restart CoreDNS to pick up the new configuration
# ============================================================================
printf "  [coredns] Restarting CoreDNS deployment...\n"

"${KUBECTL[@]}" -n kube-system rollout restart deployment/coredns

# ============================================================================
# Step 6: Wait for CoreDNS rollout to complete
# ============================================================================
printf "  [coredns] Waiting for CoreDNS rollout to complete...\n"

"${KUBECTL[@]}" -n kube-system rollout status deployment/coredns --timeout=60s

printf "  [coredns] CoreDNS custom hosts configuration applied successfully\n"
