#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "CROWDSEC MANIFEST TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the crowdsec helmchart"

CHART="src/apps/crowdsec/k8s/helmchart.yaml"
[ -f "$CHART" ] || fail "Missing $CHART"
content="$(cat "$CHART")"

echo "      - checking it is a k3s chart CR applied into talos-cloud"
grep -Eq '^kind:[[:space:]]+HelmChart$' <<<"$content" ||
  fail "helmchart.yaml must declare kind: HelmChart"
grep -Eq '^apiVersion:[[:space:]]+helm\.cattle\.io/v1$' <<<"$content" ||
  fail "helmchart.yaml must use apiVersion: helm.cattle.io/v1"
grep -Eq '^[[:space:]]+targetNamespace:[[:space:]]+talos-cloud$' <<<"$content" ||
  fail "the chart must install its workloads into talos-cloud"
grep -Eq '^[[:space:]]+namespace:[[:space:]]+kube-system$' <<<"$content" ||
  fail "the HelmChart CR itself lives in kube-system, like the traefik one"

echo "      - checking the chart and the image are pinned"
grep -Eq 'crowdsec-0\.24\.3\.tgz' <<<"$content" ||
  fail "the chart must be pinned to a release tarball"
grep -Eq '^[[:space:]]+version:[[:space:]]+0\.24\.3$' <<<"$content" ||
  fail "the chart version must match the pinned tarball"
grep -Eq 'tag:[[:space:]]*"?v1\.8\.2@sha256:[0-9a-f]{64}"?' <<<"$content" ||
  fail "the image must match the chart's appVersion v1.8.2 and carry a digest"

echo "      - checking the chart file is applied as-is"
if grep -Fq '$' <<<"$content"; then
  fail "helmchart*.yaml files are applied without envsubst; a \$ variable would reach the cluster literally"
fi

echo "      - checking the agent reads Traefik's logs through containerd"
grep -Eq '^[[:space:]]+container_runtime:[[:space:]]+containerd$' <<<"$content" ||
  fail "k3s runs containerd; the agent log paths follow the runtime"
grep -Fq 'namespace: kube-system' <<<"$content" &&
  grep -Eq 'podName:[[:space:]]+traefik-\*' <<<"$content" ||
  fail "the agent must acquire the kube-system traefik pods"
grep -Eq 'program:[[:space:]]+traefik' <<<"$content" ||
  fail "the acquisition must label the log type as traefik"
grep -Fq 'crowdsecurity/traefik' <<<"$content" ||
  fail "the agent needs the traefik collection to parse the access logs"

echo "      - checking the node logs arrive through a read-only PVC, not hostPath"
# PodSecurity baseline rejects a hostPath volume in the pod spec outright.
grep -Eq 'hostVarLog:[[:space:]]*false' <<<"$content" ||
  fail "agent.hostVarLog must be false — a hostPath volume in the pod is rejected by baseline"
grep -A4 'extraVolumes:' <<<"$content" | grep -Fq 'claimName: crowdsec-agent-logs-pvc' ||
  fail "the agent must mount crowdsec-agent-logs-pvc instead"
grep -A4 'extraVolumeMounts:' <<<"$content" | grep -Eq 'mountPath:[[:space:]]*/var/log' ||
  fail "the PVC must mount at /var/log where the acquisition reads"
grep -A8 'extraVolumeMounts:' <<<"$content" | grep -Eq 'readOnly:[[:space:]]*true' ||
  fail "the agent must not write to the node's logs"
STORAGE="src/apps/crowdsec/k8s/storage.yaml"
[ -f "$STORAGE" ] || fail "missing $STORAGE"
grep -Fq 'path: /var/log' "$STORAGE" ||
  fail "the PV must point at the node's /var/log"
grep -Fq 'name: crowdsec-agent-logs-pvc' "$STORAGE" ||
  fail "the PV must bind the claim the agent mounts"

echo "      - checking the LAPI registers the Traefik bouncer from the shared secret"
grep -Fq 'BOUNCER_KEY_traefik' <<<"$content" ||
  fail "the LAPI must register the bouncer key the Traefik middleware uses"
grep -Fq 'name: crowdsec-keys' <<<"$content" ||
  fail "the bouncer key must come from the crowdsec-keys secret"

echo "      - checking the LAPI database stays ephemeral"
# A persisted database keeps the old bouncer key hash and the startup only adds
# a missing bouncer name, so a key rotation would be stranded forever.
if ! sed -n '/persistentVolume:/,/metrics:/p' <<<"$content" |
  grep -A2 'data:' | grep -Eq 'enabled:[[:space:]]*false'; then
  fail "lapi.persistentVolume.data must stay disabled — a kept record strands a rotated key"
fi

echo "      - checking AppSec stays disabled and metrics stay closed"
if grep -Eq '^[[:space:]]+appsec:' <<<"$content"; then
  fail "AppSec is deferred: no appsec block until that decision is taken"
fi
grep -Eq 'seccompProfile:' <<<"$content" ||
  fail "the rendered pods must carry the seccomp profile the namespace audits for"
grep -A2 'metrics:' <<<"$content" | grep -Eq 'enabled:[[:space:]]*false' ||
  fail "the LAPI metrics port must stay disabled until something scrapes it"

echo "    - crowdsec helmchart is valid"
