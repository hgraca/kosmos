#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "OAUTH2-PROXY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the oauth2-proxy deployment"

DEPLOYMENT="src/apps/oauth2-proxy/k8s/oauth2-proxy.yaml"
DASHBOARD="src/apps/oauth2-proxy/k8s/oauth2-proxy-traefik.yaml"

if [ ! -f "$DEPLOYMENT" ]; then
  fail "Missing $DEPLOYMENT"
fi
if [ ! -f "$DASHBOARD" ]; then
  fail "Missing $DASHBOARD — the Traefik dashboard needs its own proxy instance"
fi

echo "      - checking the proxy forwards to the console behind it"
if ! grep -Fq -- '--upstream=http://garage-webui.${TALOS_CLOUD_NAMESPACE}.svc.cluster.local:3909/' "$DEPLOYMENT"; then
  fail "oauth2-proxy must run in proxy mode with garage-webui as its upstream"
fi

echo "      - checking only talos-cloud-admins is admitted"
if ! grep -Fq -- '--allowed-group=${TALOS_CLOUD_ISSUER_REALM}-admins' "$DEPLOYMENT"; then
  fail "oauth2-proxy must restrict access to the talos-cloud-admins group"
fi

echo "      - checking the provider is Keycloak OIDC against the realm"
if ! grep -Fq -- '--provider=keycloak-oidc' "$DEPLOYMENT"; then
  fail "oauth2-proxy must use the keycloak-oidc provider"
fi
for f in "$DEPLOYMENT" "$DASHBOARD"; do
  if ! grep -Fq -- '--oidc-issuer-url=${TALOS_CLOUD_ISSUER}' "$f"; then
    fail "$f must take its issuer URL from TALOS_CLOUD_ISSUER, not a second literal"
  fi
  if ! grep -Fq -- '${TALOS_CLOUD_ISSUER}/.well-known/openid-configuration' "$f"; then
    fail "$f must wait on the same address the proxy discovers"
  fi
done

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
echo "      - checking the dashboard proxy forwards to Traefik's internal API"
if ! grep -Fq 'traefik-api.kube-system.svc.cluster.local:80' "$DASHBOARD"; then
  fail "the dashboard proxy must forward to the API service on plain 80"
fi
if ! grep -Fq -- '--redirect-url=https://traefik.${PLATFORM_DOMAIN}/oauth2/callback' "$DASHBOARD"; then
  fail "the dashboard proxy must declare its single callback URL"
fi
if ! grep -Fq -- '--allowed-group=${TALOS_CLOUD_ISSUER_REALM}-admins' "$DASHBOARD"; then
  fail "the dashboard must stay restricted to talos-cloud-admins"
fi
echo "      - checking the proxy is allowed to reach that API"
if ! grep -Fq 'port: 8080' src/apps/oauth2-proxy/k8s/network-policy.yaml; then
  fail "the proxy's egress policy must allow port 8080 towards Traefik"
fi

echo "      - checking the cookie cannot outlive the realm's session"
# Keycloak's SSO idle timeout is thirty minutes and the realm does not override it.
# A cookie that expires later than the session it represents answers 401 on a
# request the person believes is signed in.
for file in "$DEPLOYMENT" "$DASHBOARD"; do
  if ! grep -Fq -- '--cookie-expire=30m' "$file"; then
    fail "$(basename "$file") must expire its cookie at 30m, matching the realm's idle timeout"
  fi
  if ! grep -Fq -- '--cookie-refresh=10m' "$file"; then
    fail "$(basename "$file") must refresh the cookie before it expires, or an active session is dropped at 30m"
  fi
done
expire="$(grep -o -- '--cookie-expire=[0-9]*m' "$DEPLOYMENT" | head -1 | cut -d= -f2 | tr -d m)"
refresh="$(grep -o -- '--cookie-refresh=[0-9]*m' "$DEPLOYMENT" | head -1 | cut -d= -f2 | tr -d m)"
if [ -z "$expire" ] || [ -z "$refresh" ] || [ "$refresh" -ge "$expire" ]; then
  fail "cookie-refresh must stay below cookie-expire, or oauth2-proxy refreshes on every request"
fi


# ─── Test: one SSO pattern, and it is the one that runs ─────────────────────
# A `forwardAuth` middleware was declared for a year and referenced by no route:
# both instances run in proxy mode. A second pattern that is never wired reads as
# an available option and teaches the wrong one.
echo "      - checking no manifest declares an unused forwardAuth middleware"
if grep -rn "forwardAuth" --include="*.yaml" src/apps/ 2>/dev/null | grep -v node_modules; then
  fail "auth is proxy mode: a forwardAuth middleware is a second pattern nothing routes to"
fi
if [ -f src/apps/oauth2-proxy/k8s/middleware.yaml ]; then
  fail "the unreferenced talos-cloud-sso middleware must stay deleted"
fi
if grep -Fq 'talos-cloud-sso@kubernetescrd' src/apps/oauth2-proxy/README.md; then
  fail "the README must not document an annotation no manifest defines"
fi

echo "    oauth2-proxy deployment is valid"
