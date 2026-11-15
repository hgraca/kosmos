#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "OAUTH2-PROXY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the oauth2-proxy deployment"

DEPLOYMENT="src/apps/oauth2-proxy/k8s/oauth2-proxy.yaml"

if [ ! -f "$DEPLOYMENT" ]; then
  fail "Missing $DEPLOYMENT"
fi

echo "      - checking the proxy forwards to the console behind it"
if ! grep -Fq -- '--upstream=http://garage-webui.kosmos.svc.cluster.local:3909/' "$DEPLOYMENT"; then
  fail "oauth2-proxy must run in proxy mode with garage-webui as its upstream"
fi

echo "      - checking only kosmos-admins is admitted"
if ! grep -Fq -- '--allowed-group=kosmos-admins' "$DEPLOYMENT"; then
  fail "oauth2-proxy must restrict access to the kosmos-admins group"
fi

echo "      - checking the provider is Keycloak OIDC against the realm"
if ! grep -Fq -- '--provider=keycloak-oidc' "$DEPLOYMENT"; then
  fail "oauth2-proxy must use the keycloak-oidc provider"
fi
if ! grep -Fq -- '--oidc-issuer-url=https://auth.kosmos.local/realms/kosmos' "$DEPLOYMENT"; then
  fail "oauth2-proxy must discover the kosmos realm on the public issuer URL"
fi

echo "      - checking it waits for the issuer instead of crash-looping"
# The proxy resolves the discovery document once, at start-up, and exits if the
# issuer is unreachable — which is the case on a fresh cluster.
if ! grep -Fq 'initContainers:' "$DEPLOYMENT"; then
  fail "oauth2-proxy needs an initContainer that waits for the issuer on a fresh cluster"
fi
if ! grep -Fq 'openid-configuration' "$DEPLOYMENT"; then
  fail "the initContainer must wait on the OIDC discovery document"
fi
if ! grep -Fq 'wait-for-issuer' "$DEPLOYMENT"; then
  fail "the initContainer must be named wait-for-issuer"
fi

# ─── The dashboard has its own instance ────────────────────────────────────
DASHBOARD="src/apps/oauth2-proxy/k8s/oauth2-proxy-traefik.yaml"
if [ ! -f "$DASHBOARD" ]; then
  fail "Missing $DASHBOARD — the Traefik dashboard needs its own proxy instance"
fi
echo "      - checking the dashboard proxy forwards to Traefik's internal API"
if ! grep -Fq 'traefik-api.kube-system.svc.cluster.local:80' "$DASHBOARD"; then
  fail "the dashboard proxy must forward to the API service on plain 80"
fi
# Two hosts go through this instance, so the callback comes from the host that
# started the login instead of a fixed URL.
if ! grep -Fq -- '--whitelist-domain=.kosmos.local' "$DASHBOARD"; then
  fail "the dashboard proxy must derive its callback from the requesting host"
fi
if grep -Fq -- '--redirect-url' "$DASHBOARD"; then
  fail "a fixed --redirect-url would break the second hostname"
fi
if ! grep -Fq -- '--allowed-group=kosmos-admins' "$DASHBOARD"; then
  fail "the dashboard must stay restricted to kosmos-admins"
fi
echo "      - checking the proxy is allowed to reach that API"
if ! grep -Fq 'port: 8080' src/apps/oauth2-proxy/k8s/network-policy.yaml; then
  fail "the proxy's egress policy must allow port 8080 towards Traefik"
fi

echo "    oauth2-proxy deployment is valid"
