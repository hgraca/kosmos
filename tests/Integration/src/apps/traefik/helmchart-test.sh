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
# The chart renders `<repository>:<tag>`, so the digest is folded into the tag.
if ! grep -Eq 'tag:[[:space:]]*"?v3\.[0-9]+\.[0-9]+@sha256:[0-9a-f]{64}"?' <<<"$file_content"; then
  fail "helmchart.yaml must pin image.tag to an explicit Traefik 3 release with its digest"
fi

# ─── Test 4: the chart does not own the dashboard route ─────────────────────
# The dashboard host is served by oauth2-proxy; the chart's own IngressRoute
# cannot point at another service, so it is disabled and ours take over.
echo "      - checking the chart's dashboard route is disabled"
if ! grep -A8 'dashboard:' <<<"$file_content" | grep -Eq 'enabled:[[:space:]]*false'; then
  fail "ingressRoute.dashboard must be disabled — the dashboard is served through oauth2-proxy"
fi
echo "      - checking the internal API is what the proxy reaches"
if ! grep -Fq -- '--api.insecure=true' <<<"$file_content"; then
  fail "the dashboard and API must be served on the internal entrypoint the proxy uses"
fi
if ! grep -A8 'web:' <<<"$file_content" | grep -Eq 'default:[[:space:]]*true'; then
  fail "the web port must be exposed so plain HTTP can answer with a redirect"
fi
REDIRECT="src/apps/traefik/k8s/ingressroute-web-redirect.yaml"
if [ ! -f "$REDIRECT" ]; then
  fail "Missing $REDIRECT — plain HTTP must redirect to https"
fi
if ! grep -Fq 'redirectScheme' "$REDIRECT" || ! grep -Fq 'entryPoints:' "$REDIRECT"; then
  fail "the redirect must be a middleware on the web entrypoint"
fi
if grep -Fq 'redirections.entrypoint.to' <<<"$file_content"; then
  fail "the entrypoint redirect builds a Location with the internal port; use the middleware instead"
fi
API_SERVICE="src/apps/traefik/k8s/api-service.yaml"
if [ ! -f "$API_SERVICE" ]; then
  fail "Missing $API_SERVICE — the proxy needs an in-cluster endpoint for the API"
fi
if ! grep -Eq 'port:[[:space:]]*80' "$API_SERVICE" || ! grep -Eq 'targetPort:[[:space:]]*8080' "$API_SERVICE"; then
  fail "the API service must listen on 80 and target the internal entrypoint on 8080"
fi
echo "      - checking the default certificate comes from the mkcert secret"
if ! grep -Fq 'traefik-dashboard-tls' <<<"$file_content"; then
  fail "tlsStore must use the traefik-dashboard-tls secret"
fi

# ─── Test 4b: break-glass keeps a basic-auth route ──────────────────────────
echo "      - checking the fallback route keeps basic auth"
FALLBACK="src/apps/traefik/k8s/ingressroute-fallback.yaml"
if [ ! -f "$FALLBACK" ]; then
  fail "Missing $FALLBACK — a dashboard you cannot open while Keycloak is down is not a diagnostic tool"
fi
if ! grep -Fq 'traefik-dashboard-auth' "$FALLBACK"; then
  fail "the fallback route must carry the basic-auth middleware"
fi
if ! grep -Fq 'api@internal' "$FALLBACK"; then
  fail "the fallback route must serve Traefik's internal API"
fi

# ─── Test 4c: the dashboard host goes through the proxy ─────────────────────
echo "      - checking the dashboard host is served by oauth2-proxy"
SSO_ROUTE="src/apps/oauth2-proxy/k8s/ingressroute-dashboard.yaml"
if [ ! -f "$SSO_ROUTE" ]; then
  fail "Missing $SSO_ROUTE — the dashboard host must be served through the proxy"
fi
if ! grep -Fq 'traefik.${PLATFORM_DOMAIN}' "$SSO_ROUTE"; then
  fail "the SSO route must answer on traefik.talos-cloud.local"
fi
if grep -Fq 'api.traefik.${PLATFORM_DOMAIN}' "$SSO_ROUTE"; then
  fail "api.traefik.talos-cloud.local has no consumer — an unused route is attack surface"
fi
if ! grep -Fq 'oauth2-proxy-traefik' "$SSO_ROUTE"; then
  fail "the SSO route must target the dashboard's own proxy instance"
fi

# ─── Test 5: it is applied as-is, so no template variables ──────────────────
echo "      - checking the file contains no \$ variables (applied without envsubst)"
if grep -Fq '$' <<<"$file_content"; then
  fail "helmchart*.yaml files are applied as-is; a \$ variable would reach the API server literally"
fi

# ─── Test 5b: the Traefik plugins are declared and pinned ───────────────────
echo "      - checking the Traefik plugins are declared with pinned versions"
for pair in \
  'denyip' 'github.com/kvncrw/denyip' \
  'bouncer' 'github.com/maxlerebourg/crowdsec-bouncer-traefik-plugin' \
  'threatdb' 'github.com/kallisti5/threatdb'; do
  if ! grep -Fq "$pair" <<<"$file_content"; then
    fail "helmchart.yaml must declare $pair — the security middlewares ride it"
  fi
done
for plugin in denyip bouncer threatdb; do
  if ! grep -A6 "^[[:space:]]*$plugin:" <<<"$file_content" | grep -Eq 'version:[[:space:]]*"?v[0-9]+\.[0-9]+\.[0-9]+'; then
    fail "the $plugin plugin must pin a version — a floating plugin changes what runs on restart"
  fi
done

# ─── Test 5c: Traefik feeds CrowdSec and mounts the bouncer key ─────────────
echo "      - checking the access log is JSON without credentials"
if ! grep -A2 '^[[:space:]]*accessLog:' <<<"$file_content" | grep -Eq 'enabled:[[:space:]]*true'; then
  fail "accessLog must be enabled — CrowdSec parses these logs"
fi
if ! grep -A6 '^[[:space:]]*accessLog:' <<<"$file_content" | grep -Eq 'format:[[:space:]]*json'; then
  fail "the access log must be json — the traefik parser reads those fields"
fi
if ! grep -A12 '^[[:space:]]*accessLog:' <<<"$file_content" | grep -Eq 'defaultMode:[[:space:]]*drop'; then
  fail "access log headers must default to drop so cookies and Authorization stay out"
fi
if ! grep -A14 '^[[:space:]]*accessLog:' <<<"$file_content" | grep -Fq 'User-Agent: keep'; then
  fail "User-Agent must survive the header filter — the traefik parser reads it"
fi
if ! grep -A14 '^[[:space:]]*accessLog:' <<<"$file_content" | grep -Fq 'Accept: keep'; then
  fail "Accept must survive the header filter — the usage collector reads it"
fi
echo "      - checking the access logs are exported to the portal as OTLP"
if ! grep -Fq 'otlpLogs: true' <<<"$file_content"; then
  fail "experimental.otlpLogs must be enabled for the access-log export"
fi
if ! grep -A30 '^[[:space:]]*accessLog:' <<<"$file_content" | grep -Fq 'otlp:'; then
  fail "accessLog.otlp must send the logs to the portal's ingest service"
fi
if ! grep -Fq 'dualOutput: true' <<<"$file_content"; then
  fail "dualOutput must keep the stdio JSON log CrowdSec parses"
fi
if ! grep -Fq 'sites-usage-ingest.talos-cloud.svc.cluster.local:8092' <<<"$file_content"; then
  fail "the OTLP endpoint must be the portal's internal ingest service"
fi
echo "      - checking the bouncer key is mounted, never inlined"
if ! grep -A3 '^[[:space:]]*volumes:' <<<"$file_content" | grep -Fq 'name: crowdsec-bouncer-key'; then
  fail "the Traefik pod must mount the crowdsec-bouncer-key secret"
fi
if ! grep -A4 '^[[:space:]]*volumes:' <<<"$file_content" | grep -Fq 'mountPath: /etc/traefik/crowdsec'; then
  fail "the key must mount at the path the bouncer middleware reads"
fi
echo "      - checking cross-namespace middleware references are allowed"
# The entrypoint Middlewares live in kube-system; routes live in other namespaces.
if ! grep -A4 'kubernetesCRD:' <<<"$file_content" | grep -Eq 'allowCrossNamespace:[[:space:]]*true'; then
  fail "providers.kubernetesCRD.allowCrossNamespace must be true — routes reference middlewares across namespaces"
fi
echo "      - checking the load balancer hands Traefik the client address"
if ! grep -A5 '^[[:space:]]*service:' <<<"$file_content" | grep -Eq 'externalTrafficPolicy:[[:space:]]*Local'; then
  fail "service.spec.externalTrafficPolicy must be Local — an IP filter cannot judge a balancer address"
fi

# ─── Test 6: the cluster starts without the bundled chart ───────────────────
echo "      - checking the cluster is created with traefik disabled"
if ! grep -Fq -- '--disable=traefik@server:0' "$MAKEFILE_PATH"; then
  fail "k3d cluster create must pass --k3s-arg \"--disable=traefik@server:0\" — otherwise k3s installs its own 2.x chart"
fi

# ─── Test 7: local GitOps carries the chart Application and its secrets ─────
echo "      - checking the local Application carries the same chart values"
python3 - "$HELMCHART_PATH" gitops/local/apps/traefik.yaml <<'PARITY'
import sys
def block(path, marker):
    lines = open(path).read().splitlines()
    out, inside, base = [], False, None
    for line in lines:
        if not inside:
            if marker in line and line.rstrip().endswith(('|', '|-')):
                inside = True
            continue
        if line.strip() == '':
            continue
        indent = len(line) - len(line.lstrip())
        if base is None:
            base = indent
        if indent < base:
            break
        out.append(line.strip())
    return [l.rstrip() for l in out if not l.startswith('#')]
a = block(sys.argv[1], 'valuesContent:')
b = block(sys.argv[2], 'values:')
if a != b:
    for i, (x, y) in enumerate(zip(a, b)):
        if x != y:
            raise SystemExit(f"first differing line {i+1}: {x!r} != {y!r}")
    raise SystemExit(f"line count differs: {len(a)} != {len(b)}")
PARITY

echo "      - checking the local GitOps tree carries the Traefik chart Application"
if [ ! -f gitops/local/apps/traefik.yaml ]; then
  fail "gitops/local/apps/traefik.yaml must reconcile the Traefik chart"
fi
grep -Fq 'chart: traefik' gitops/local/apps/traefik.yaml ||
  fail "the local Traefik Application must use the traefik chart"
grep -Fq 'targetRevision: 42.4.0' gitops/local/apps/traefik.yaml ||
  fail "the local Traefik chart version must be pinned"
grep -Fq 'secretName: traefik-dashboard-tls' gitops/local/apps/traefik.yaml ||
  fail "the local Traefik chart must keep the default TLS store certificate"
for secret in traefik-dashboard-basic-auth crowdsec-bouncer-key; do
  [ -f "gitops/local/manifests/kube-system/traefik/$secret.sops.yaml" ] ||
    fail "gitops/local must carry the SOPS-encrypted $secret secret"
  grep -Fq 'ENC[AES256_GCM' "gitops/local/manifests/kube-system/traefik/$secret.sops.yaml" ||
    fail "$secret must be SOPS-encrypted"
done

# ─── Test 8: no manifest still speaks the v2 CRD group ──────────────────────
echo "      - checking no manifest uses the retired traefik.containo.us group"
if grep -rq --include="*.yaml" --include="*.yml" 'traefik.containo.us' src/apps/; then
  fail "Traefik 3 dropped the traefik.containo.us group — migrate to traefik.io/v1alpha1"
fi

# ─── Test 9: headers stay per host; only IP filters ride the entrypoint ──────
# `auth.talos-cloud.local` already sends a year-long HSTS, `no-referrer` and a real
# CSP. A headers middleware at the entrypoint would replace all three and leave
# the identity provider weaker than it found it, so the headers are attached per
# host instead. IP-filter middlewares write no header, so they may ride the
# `websecure` entrypoint and cover every host — existing and future.
echo "      - checking the websecure entrypoint carries no headers middleware"
websecure="$file_content"
if grep -Eq 'websecure:' <<<"$(sed -n '/^    ports:/,/^    [a-z]/p' <<<"$file_content")"; then
  websecure="$(sed -n '/^    ports:/,/^    [a-z]/p' <<<"$file_content")"
else
  fail "the websecure entrypoint must carry the IP-filter middlewares so every host is covered"
fi
if grep -Eq '^[[:space:]]*-[[:space:]]*[^#]*security-headers' <<<"$websecure"; then
  fail "security-headers must stay per host: at websecure it would override auth.talos-cloud.local's own headers"
fi
for mw in \
  kube-system-security-blocklist@kubernetescrd \
  kube-system-security-reputation@kubernetescrd \
  kube-system-security-crowdsec@kubernetescrd; do
  if ! grep -Fq -- "$mw" <<<"$websecure"; then
    fail "the websecure entrypoint must carry $mw so every host is filtered by default"
  fi
done
block_line="$(grep -n 'kube-system-security-blocklist@kubernetescrd' <<<"$websecure" | cut -d: -f1 | head -1)"
reputation_line="$(grep -n 'kube-system-security-reputation@kubernetescrd' <<<"$websecure" | cut -d: -f1 | head -1)"
crowd_line="$(grep -n 'kube-system-security-crowdsec@kubernetescrd' <<<"$websecure" | cut -d: -f1 | head -1)"
if [ "$block_line" -gt "$reputation_line" ] || [ "$reputation_line" -gt "$crowd_line" ]; then
  fail "the chain must run blocklist, reputation, crowdsec: cheaper checks first"
fi
MIDDLEWARE="src/apps/traefik/k8s/middleware.yaml"
if [ ! -f "$MIDDLEWARE" ]; then
  fail "Missing $MIDDLEWARE"
fi
echo "      - checking the per-host middleware exists where its routes live"
if ! grep -A6 'name: security-headers' "$MIDDLEWARE" | grep -Eq 'namespace:[[:space:]]*talos-cloud'; then
  fail "security-headers must live in talos-cloud — Traefik resolves a middleware only in its route's namespace"
fi
for key in 'stsSeconds' 'contentTypeNosniff' 'referrerPolicy'; do
  if ! grep -Fq "$key" "$MIDDLEWARE"; then
    fail "security-headers must set $key"
  fi
done
for absent in 'frameDeny' 'customFrameOptionsValue' 'contentSecurityPolicy'; do
  if grep -Fq "$absent" "$MIDDLEWARE"; then
    fail "security-headers must not set $absent — see the comment in $MIDDLEWARE"
  fi
done

echo "    - traefik helmchart and cluster wiring are valid"
