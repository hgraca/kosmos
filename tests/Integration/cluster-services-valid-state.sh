#!/usr/bin/env bash
# requires-cluster: the platform's pods must be running and healthy

set -euo pipefail

KUBECONFIG_PATH="${KUBECONFIG_PATH:-.kube/config}"
TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-talos-cloud}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")

fail() {
  echo "INTEGRATION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating cluster services state in namespace '$TALOS_CLOUD_NAMESPACE'"

"${KUBECTL[@]}" get nodes >/dev/null 2>&1 || fail "kubernetes API is not reachable"

pods_output="$("${KUBECTL[@]}" get pods -n "$TALOS_CLOUD_NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"|"}{.status.phase}{"|"}{range .status.containerStatuses[*]}{.ready}{","}{end}{"\n"}{end}')"
while IFS='|' read -r pod_name pod_phase container_ready; do
  [ -n "$pod_name" ] || continue
  # A build Job's pod lives and dies with one owner's repository: a failed build is
  # that repository's problem, not an unhealthy platform, and it is removed by its TTL.
  case "$pod_name" in sites-build-*) continue ;; esac
  case "$pod_phase" in
    Running|Succeeded) ;;
    *) fail "pod '$TALOS_CLOUD_NAMESPACE/$pod_name' is in phase '$pod_phase'" ;;
  esac

  if [ "$pod_phase" = "Running" ] && [ -n "$container_ready" ]; then
    IFS=',' read -r -a readiness_values <<<"$container_ready"
    for value in "${readiness_values[@]}"; do
      [ -z "$value" ] && continue
      [ "$value" = "true" ] || fail "pod '$TALOS_CLOUD_NAMESPACE/$pod_name' has non-ready containers"
    done
  fi
done <<<"$pods_output"

deployments_output="$("${KUBECTL[@]}" get deployments -n "$TALOS_CLOUD_NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"|"}{.spec.replicas}{"|"}{.status.availableReplicas}{"\n"}{end}')"
while IFS='|' read -r deployment_name desired_replicas available_replicas; do
  [ -n "$deployment_name" ] || continue
  desired_replicas="${desired_replicas:-1}"
  available_replicas="${available_replicas:-0}"
  [ "$available_replicas" -ge "$desired_replicas" ] || fail "deployment '$TALOS_CLOUD_NAMESPACE/$deployment_name' available replicas ($available_replicas) < desired replicas ($desired_replicas)"
done <<<"$deployments_output"

statefulsets_output="$("${KUBECTL[@]}" get statefulsets -n "$TALOS_CLOUD_NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"|"}{.spec.replicas}{"|"}{.status.readyReplicas}{"\n"}{end}')"
while IFS='|' read -r statefulset_name desired_replicas ready_replicas; do
  [ -n "$statefulset_name" ] || continue
  desired_replicas="${desired_replicas:-1}"
  ready_replicas="${ready_replicas:-0}"
  [ "$ready_replicas" -ge "$desired_replicas" ] || fail "statefulset '$TALOS_CLOUD_NAMESPACE/$statefulset_name' ready replicas ($ready_replicas) < desired replicas ($desired_replicas)"
done <<<"$statefulsets_output"

daemonsets_output="$("${KUBECTL[@]}" get daemonsets -n "$TALOS_CLOUD_NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"|"}{.status.desiredNumberScheduled}{"|"}{.status.numberReady}{"\n"}{end}')"
while IFS='|' read -r daemonset_name desired_ready ready_count; do
  [ -n "$daemonset_name" ] || continue
  desired_ready="${desired_ready:-0}"
  ready_count="${ready_count:-0}"
  [ "$ready_count" -ge "$desired_ready" ] || fail "daemonset '$TALOS_CLOUD_NAMESPACE/$daemonset_name' ready pods ($ready_count) < desired pods ($desired_ready)"
done <<<"$daemonsets_output"

services_output="$("${KUBECTL[@]}" get services -n "$TALOS_CLOUD_NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"|"}{.spec.type}{"|"}{.spec.selector}{"\n"}{end}')"
while IFS='|' read -r service_name service_type service_selector; do
  [ -n "$service_name" ] || continue
  [ "$service_type" = "ExternalName" ] && continue
  case "$service_selector" in
    ""|map[]) continue ;;
  esac

  endpoint_slices_output="$("${KUBECTL[@]}" get endpointslices.discovery.k8s.io -n "$TALOS_CLOUD_NAMESPACE" -l "kubernetes.io/service-name=$service_name" -o jsonpath='{range .items[*].endpoints[*]}{.conditions.ready}{"|"}{range .addresses[*]}{.}{" "}{end}{"\n"}{end}')"
  has_ready_endpoint=0
  while IFS='|' read -r endpoint_ready endpoint_addresses; do
    [ -n "$endpoint_addresses" ] || continue
    if [ -z "$endpoint_ready" ] || [ "$endpoint_ready" = "true" ]; then
      has_ready_endpoint=1
      break
    fi
  done <<<"$endpoint_slices_output"

  [ "$has_ready_endpoint" -eq 1 ] || fail "service '$TALOS_CLOUD_NAMESPACE/$service_name' has no ready endpoints"
done <<<"$services_output"

echo "    - cluster services state is valid"
