#!/usr/bin/env bash
# The Inbuxa Admin console has its own proxy-mode oauth2-proxy instance, in the
# same shape as the two local ones: locked to talos-cloud-admins, a distinct
# cookie, the shared issuer and client, and a dedicated callback.

set -euo pipefail

fail() {
  echo "OAUTH2-PROXY MAIL-ADMIN TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the mail-admin oauth2-proxy instance"

GATE="src/apps/inbuxa-admin/k8s/oauth2-proxy.yaml"
OVERLAY="gitops/remote-template/manifests/talos-cloud/inbuxa-admin"
for f in "$GATE" "$OVERLAY/oauth2-proxy-env-patch.yaml" "$OVERLAY/ingress.yaml" \
  "$OVERLAY/secret-generator.yaml"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking it is a proxy-mode gate to the console"
grep -Fq -- '--upstream=http://inbuxa-admin.talos-cloud.svc.cluster.local:8080/' "$GATE" ||
  fail "the mail-admin proxy must forward to the console"
grep -Fq -- '--provider=keycloak-oidc' "$GATE" &&
  grep -Fq -- '--oidc-issuer-url=${TALOS_CLOUD_ISSUER}' "$GATE" ||
  fail "the mail-admin proxy must use Keycloak OIDC against the shared issuer"
grep -Fq -- '--allowed-group=talos-cloud-admins' "$GATE" ||
  fail "the mail-admin proxy must admit only talos-cloud-admins"
grep -Fq -- '--cookie-name=_mail_admin_oauth2' "$GATE" ||
  fail "the mail-admin proxy needs a cookie name of its own"
grep -Eq 'image: quay\.io/oauth2-proxy/oauth2-proxy:v7\.15\.6@sha256:[0-9a-f]{64}' "$GATE" ||
  fail "the mail-admin proxy image must be pinned by digest"
grep -Fq 'name: oauth2-proxy-secrets' "$GATE" &&
  grep -Fq 'key: client-secret' "$GATE" &&
  grep -Fq 'key: cookie-secret' "$GATE" ||
  fail "the mail-admin proxy must read the operator-created oauth2-proxy-secrets"
grep -Fq -- '--cookie-expire=30m' "$GATE" &&
  grep -Fq -- '--cookie-refresh=10m' "$GATE" ||
  fail "the mail-admin proxy cookie must expire with the realm session and refresh before it"
if grep -Fq 'forwardAuth' "$GATE"; then
  fail "the mail-admin gate is proxy mode, never forwardAuth"
fi

echo "      - checking the remote instance drops the local CA"
grep -Fq '$patch: delete' "$OVERLAY/mkcert-ca.yaml" ||
  fail "the remote overlay must drop the mkcert CA mount"
if grep -Fq 'SSL_CERT_FILE' "$OVERLAY/oauth2-proxy-env-patch.yaml"; then
  fail "the remote patch must not reintroduce SSL_CERT_FILE"
fi

echo "      - checking the host route targets the proxy"
grep -Fq 'host: mail-admin.demo.talos-cloud.eu' "$OVERLAY/ingress.yaml" ||
  fail "the route must serve mail-admin.<domain>"
grep -Fq 'name: oauth2-proxy-mail-admin' "$OVERLAY/ingress.yaml" &&
  grep -Fq 'number: 4180' "$OVERLAY/ingress.yaml" ||
  fail "the route must point at the mail-admin proxy on 4180"

echo "    - mail-admin oauth2-proxy instance is valid"
