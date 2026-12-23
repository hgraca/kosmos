#!/usr/bin/env bash
# requires-cluster: probes the live cluster's network policies from a pod
# What a manifest cannot show: whether the port is actually closed. A policy that
# selects nothing, a `policyTypes` typo or a wrong label all read as correct in the
# file and refuse nothing in the cluster.

set -euo pipefail

# shellcheck disable=SC1091  # sourced at run time from the repository root
. tests/Integration/lib/assert.bash

fail() {
  echo "RUNTIME POSTURE TEST FAILED: $1" >&2
  exit 1
}

echo "    - probing the running cluster's posture"

NS="talos-cloud"

echo "      - checking the probe can reach the ingress at all"
# The control comes first and is asserted: without it a refusal cannot be told
# from a cluster where nothing resolves.
probe_from_pod "$NS" traefik.kube-system.svc.cluster.local 80 reach \
  "control: traefik web entrypoint" ||
  fail "the probe cannot reach Traefik on its public entrypoint, so a refusal below would prove nothing"

echo "      - checking the API port is closed to a pod that is not a proxy"
probe_from_pod "$NS" traefik-api.kube-system.svc.cluster.local 80 refuse \
  "traefik-api from a non-proxy pod" ||
  fail "the Traefik API answers a pod outside oauth2-proxy — the fence is not in force"

echo "      - checking the datastore refuses a pod that is not a client"
probe_from_pod "$NS" postgresql 5432 refuse "postgresql from a non-client pod" ||
  fail "Postgres answers a pod that is not keycloak or forgejo"

echo "      - checking the session service is reachable only from the portal"
probe_from_pod "$NS" sites-sessions 8090 refuse "sites-sessions from a probe pod" ||
  fail "the session service answers a pod other than the portal"

echo "      - checking the storage service is reachable only from the portal"
# It holds the one credential that can administer the object store, so a wrong
# label here moves the boundary from "the caller's own namespace" to "anything
# that can reach the port".
probe_from_pod "$NS" sites-storage 8091 refuse "sites-storage from a probe pod" ||
  fail "the storage service answers a pod other than the portal"

echo "      - checking the browser-only services refuse a pod that is not the ingress"
probe_from_pod "$NS" drawio 80 refuse "drawio from a probe pod" ||
  fail "the diagrams.net editor answers a pod outside the ingress"
probe_from_pod "$NS" maps-routing-car 80 refuse "maps-routing-car from a probe pod" ||
  fail "the routing engine answers a pod outside the ingress"

echo "    - the cluster's posture holds at runtime"
