#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "TRAEFIK HELMCHART TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the traefik helmchart"

HELMCHART_PATH="src/apps/traefik/k8s/helmchart.yaml"
MAKEFILE_PATH="Makefile"

# ─── Test 1: the chart CR exists ────────────────────────────────────────────
echo "      - checking helmchart.yaml exists"
if [ ! -f "$HELMCHART_PATH" ]; then
  fail "Missing $HELMCHART_PATH — k3s ships Traefik 2.x, so the cluster needs our own chart"
fi

file_content="$(cat "$HELMCHART_PATH")"

# ─── Test 2: it is a k3s chart CR in kube-system ────────────────────────────
echo "      - checking it declares kind: HelmChart and apiVersion: helm.cattle.io/v1"
if ! grep -Eq '^kind:[[:space:]]+HelmChart$' <<<"$file_content"; then
  fail "helmchart.yaml must declare kind: HelmChart — HelmChartConfig only overrides an existing chart"
fi
if ! grep -Eq '^apiVersion:[[:space:]]+helm\.cattle\.io/v1$' <<<"$file_content"; then
  fail "helmchart.yaml must use apiVersion: helm.cattle.io/v1"
fi
echo "      - checking it lands in kube-system"
if ! grep -Eq '^[[:space:]]+namespace:[[:space:]]+kube-system$' <<<"$file_content"; then
  fail "helmchart.yaml must be namespaced kube-system, where the ingress controller lives"
fi

# ─── Test 3: the chart and the image are both pinned ────────────────────────
echo "      - checking the chart version is pinned"
if ! grep -Eq '^[[:space:]]+version:[[:space:]]+[0-9]+\.[0-9]+\.[0-9]+$' <<<"$file_content"; then
  fail "helmchart.yaml must pin the chart version — an unpinned chart moves the ingress controller on every reconcile"
fi
echo "      - checking the chart comes from the traefik charts repository"
if ! grep -Eq 'chart:[[:space:]]+https://traefik\.github\.io/charts/traefik/traefik-[0-9]+\.[0-9]+\.[0-9]+\.tgz' <<<"$file_content"; then
  fail "helmchart.yaml must pull the Traefik chart from traefik.github.io"
fi
echo "      - checking the image tag is pinned to Traefik 3"
if ! grep -Eq 'tag:[[:space:]]*"?v3\.[0-9]+\.[0-9]+"?' <<<"$file_content"; then
  fail "helmchart.yaml must pin image.tag to an explicit Traefik 3 release"
fi

# ─── Test 4: the dashboard keeps its route and its gate ─────────────────────
echo "      - checking the dashboard route is enabled on websecure"
if ! grep -Eq 'enabled:[[:space:]]*true' <<<"$file_content"; then
  fail "helmchart.yaml must enable ingressRoute.dashboard"
fi
if ! grep -Fq 'traefik.kosmos.local' <<<"$file_content"; then
  fail "the dashboard route must answer on traefik.kosmos.local"
fi
echo "      - checking the dashboard keeps its basic-auth middleware"
if ! grep -Fq 'traefik-dashboard-auth' <<<"$file_content"; then
  fail "the dashboard route must keep the traefik-dashboard-auth middleware — the console is never public"
fi
echo "      - checking the default certificate comes from the mkcert secret"
if ! grep -Fq 'traefik-dashboard-tls' <<<"$file_content"; then
  fail "tlsStore and the dashboard route must use the traefik-dashboard-tls secret"
fi

# ─── Test 5: it is applied as-is, so no template variables ──────────────────
echo "      - checking the file contains no \$ variables (applied without envsubst)"
if grep -Fq '$' <<<"$file_content"; then
  fail "helmchart*.yaml files are applied as-is; a \$ variable would reach the API server literally"
fi

# ─── Test 6: the cluster starts without the bundled chart ───────────────────
echo "      - checking the cluster is created with traefik disabled"
if ! grep -Fq -- '--disable=traefik@server:0' "$MAKEFILE_PATH"; then
  fail "k3d cluster create must pass --k3s-arg \"--disable=traefik@server:0\" — otherwise k3s installs its own 2.x chart"
fi

# ─── Test 7: make up installs the chart before waiting on it ────────────────
echo "      - checking .wait-traefik installs the chart and explains why"
if ! grep -Fq '.wait-traefik:' "$MAKEFILE_PATH"; then
  fail "Makefile is missing the .wait-traefik target"
fi
wait_traefik_body="$(sed -n '/^\.wait-traefik:/,/^[a-z][a-z-]*:/p' "$MAKEFILE_PATH")"
if ! grep -Fq 'src/apps/traefik/k8s/helmchart.yaml' <<<"$wait_traefik_body"; then
  fail ".wait-traefik must apply the app's HelmChart — with the bundled chart disabled, nothing else installs Traefik"
fi
if ! grep -Eq '^[[:space:]]*#' <<<"$wait_traefik_body"; then
  fail ".wait-traefik needs a comment explaining why the polling wait exists"
fi

# ─── Test 8: no manifest still speaks the v2 CRD group ──────────────────────
echo "      - checking no manifest uses the retired traefik.containo.us group"
if grep -rq --include="*.yaml" --include="*.yml" 'traefik.containo.us' src/apps/; then
  fail "Traefik 3 dropped the traefik.containo.us group — migrate to traefik.io/v1alpha1"
fi

echo "    - traefik helmchart and cluster wiring are valid"
