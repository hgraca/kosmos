#!/usr/bin/env bash
# Inbuxa Admin is a remote-only console at mail-admin.<domain>, behind its own
# oauth2-proxy admin gate. This locks the manifests, the gate, the remote
# overlay, the rendered trees and the reserved host.

set -euo pipefail

fail() {
  echo "INBUXA ADMIN MANIFEST TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the inbuxa-admin manifests and admin gate"

APP="src/apps/inbuxa-admin"
WORKLOAD="$APP/k8s/inbuxa-admin.yaml"
GATE="$APP/k8s/oauth2-proxy.yaml"
POLICY="$APP/k8s/network-policy.yaml"
OVERLAY="gitops/remote-template/manifests/talos-cloud/inbuxa-admin"
INGRESS="$OVERLAY/ingress.yaml"
KUSTOMIZATION="$OVERLAY/kustomization.yaml"
ENV_PATCH="$OVERLAY/inbuxa-admin-env-patch.yaml"
GATE_PATCH="$OVERLAY/oauth2-proxy-env-patch.yaml"
MKCERT_PATCH="$OVERLAY/mkcert-ca.yaml"
SECRET_GEN="$OVERLAY/secret-generator.yaml"
NET_PATCH="$OVERLAY/network-policy-patch.yaml"
GATE_NET_PATCH="$OVERLAY/oauth2-proxy-network-policy-patch.yaml"

for f in "$WORKLOAD" "$GATE" "$POLICY" "$INGRESS" "$KUSTOMIZATION" "$ENV_PATCH" \
  "$GATE_PATCH" "$MKCERT_PATCH" "$SECRET_GEN" "$NET_PATCH" "$GATE_NET_PATCH" \
  gitops/remote-template/NOTES.md; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the console Deployment, Service and hardening"
grep -Fq 'kind: Deployment' "$WORKLOAD" || fail "the console runs as a Deployment"
grep -Fq 'name: inbuxa-admin' "$WORKLOAD" || fail "the Deployment must be named inbuxa-admin"
grep -Fq 'image: docker.io/library/talos-cloud-inbuxa-admin:27.1-rc.32' "$WORKLOAD" ||
  fail "the console must run the derived image"
grep -Fq 'name: API_BASE_URL' "$WORKLOAD" && grep -Fq 'value: https://mail-admin.${PLATFORM_DOMAIN}' "$WORKLOAD" ||
  fail "the console must point its same-origin API base at the console host"
grep -Fq 'name: INBUXA_PUBLIC_URL' "$WORKLOAD" && grep -Fq 'value: https://mail.${PLATFORM_DOMAIN}' "$WORKLOAD" ||
  fail "the console must name the environment's mail host for the default mode"
grep -Fq 'name: INBUXA_UPSTREAM_URL' "$WORKLOAD" && grep -Fq 'value: http://inbuxa.talos-cloud.svc.cluster.local:8080' "$WORKLOAD" ||
  fail "the same-origin API proxy must use the inbuxa Service"
grep -Fq 'name: INBUXA_ADMIN_AUTH_MODE' "$WORKLOAD" && grep -Fq 'value: inbuxa' "$WORKLOAD" ||
  fail "the console must ship with the Keycloak mode gated off by default"
grep -Fq 'name: KEYCLOAK_ISSUER' "$WORKLOAD" && grep -Fq 'value: ${TALOS_CLOUD_ISSUER}' "$WORKLOAD" ||
  fail "the console must take the shared Keycloak issuer"
for check in 'runAsNonRoot: true' 'allowPrivilegeEscalation: false' \
  'readOnlyRootFilesystem: true' 'seccompProfile:' 'drop:' 'automountServiceAccountToken: false'; do
  grep -Fq "$check" "$WORKLOAD" || fail "the console is missing $check"
done
for probe in 'startupProbe:' 'readinessProbe:' 'livenessProbe:'; do
  grep -Fq "$probe" "$WORKLOAD" || fail "the console must carry $probe"
done
grep -Fq 'mountPath: /tmp' "$WORKLOAD" || fail "the console needs a writable /tmp"
grep -Fq 'emptyDir: {}' "$WORKLOAD" || fail "/tmp must be an emptyDir"
grep -Fq 'port: 8080' "$WORKLOAD" || fail "the console Service must listen on 8080"

echo "      - checking the console Service does not collide with Inbuxa's"
inbuxa_services="$(awk '/^kind: Service/{in_service=1; next} in_service && /^  name: /{print $2; in_service=0}' src/apps/inbuxa/k8s/inbuxa.yaml)"
console_services="$(awk '/^kind: Service/{in_service=1; next} in_service && /^  name: /{print $2; in_service=0}' "$WORKLOAD")"
for service in $console_services; do
  if printf '%s\n' "$inbuxa_services" | grep -Fxq "$service"; then
    fail "Service $service is declared by both inbuxa and inbuxa-admin in the same namespace"
  fi
done

echo "      - checking the console NetworkPolicy admits only its gate and its egress"
console_ingress="$(awk -v RS='---' '/name: inbuxa-admin-default-deny|name: inbuxa-admin-allow-ingress/' "$POLICY")"
[ -n "$console_ingress" ] || fail "missing the console NetworkPolicy"
grep -Fq 'name: inbuxa-admin-default-deny' <<<"$console_ingress" ||
  fail "the console needs a default-deny policy"
grep -Fq 'name: inbuxa-admin-allow-ingress' <<<"$console_ingress" ||
  fail "the console needs its ingress allowance"
grep -Fq 'app.kubernetes.io/name: oauth2-proxy-mail-admin' <<<"$console_ingress" ||
  fail "the console must admit its oauth2-proxy instance"
grep -Fq 'port: 8080' <<<"$console_ingress" || fail "the console must admit 8080"
if grep -Fq 'kubernetes.io/metadata.name: traefik' <<<"$console_ingress"; then
  fail "Traefik must reach the proxy, not the console directly"
fi
console_egress="$(awk '/name: inbuxa-admin-allow-egress/,/^---/' "$POLICY")"
[ -n "$console_egress" ] || fail "the console needs an egress allowance for the same-origin layer"
grep -Fq 'name: inbuxa-admin-allow-egress' <<<"$console_egress" ||
  fail "the console needs its egress policy"
grep -Fq 'app.kubernetes.io/name: inbuxa' <<<"$console_egress" &&
  grep -Fq 'port: 8080' <<<"$console_egress" ||
  fail "the console must reach the Inbuxa Service on 8080"
grep -Fq 'kubernetes.io/metadata.name: traefik' <<<"$console_egress" &&
  grep -Fq 'app.kubernetes.io/name: traefik' <<<"$console_egress" &&
  grep -Fq 'port: 443' <<<"$console_egress" ||
  fail "the console must reach the Keycloak issuer through Traefik"
grep -Fq 'svccontroller.k3s.cattle.io/svcname: traefik' <<<"$console_egress" ||
  fail "the console egress must also admit the k3s serviceLB pod that fronts Traefik"
grep -Fq 'k8s-app: kube-dns' <<<"$console_egress" ||
  fail "the console must resolve the issuer and Inbuxa Service names"

echo "      - checking the oauth2-proxy admin gate"
grep -Fq 'name: oauth2-proxy-mail-admin' "$GATE" || fail "the gate needs its own proxy instance"
grep -Eq 'image: quay\.io/oauth2-proxy/oauth2-proxy:v7\.15\.6@sha256:[0-9a-f]{64}' "$GATE" ||
  fail "the gate image must be pinned by digest"
grep -Fq -- '--provider=keycloak-oidc' "$GATE" || fail "the gate must use Keycloak OIDC"
grep -Fq -- '--oidc-issuer-url=${TALOS_CLOUD_ISSUER}' "$GATE" ||
  fail "the gate must take the shared issuer"
grep -Fq -- '--client-id=oauth2-proxy' "$GATE" || fail "the gate uses the oauth2-proxy client"
grep -Fq -- '--upstream=http://inbuxa-admin.talos-cloud.svc.cluster.local:8080/' "$GATE" ||
  fail "the gate must forward to the inbuxa-admin Service"
grep -Fq -- '--allowed-group=talos-cloud-admins' "$GATE" ||
  fail "the gate must admit only talos-cloud-admins"
grep -Fq -- '--keycloak-group=talos-cloud-admins' "$GATE" ||
  fail "the gate must read the realm's admins group"
grep -Fq -- '--redirect-url=https://mail-admin.${PLATFORM_DOMAIN}/oauth2/callback' "$GATE" ||
  fail "the gate must declare the mail-admin callback"
grep -Fq -- '--cookie-name=_mail_admin_oauth2' "$GATE" ||
  fail "the gate needs a distinct cookie name"
grep -Fq -- '--cookie-expire=30m' "$GATE" && grep -Fq -- '--cookie-refresh=10m' "$GATE" ||
  fail "the gate cookie must expire with the realm session and refresh before it"
for key in client-secret cookie-secret; do
  grep -Fq "key: $key" "$GATE" || fail "the gate must read oauth2-proxy-secrets' $key"
done
grep -Fq 'name: oauth2-proxy-secrets' "$GATE" || fail "the gate secret must be oauth2-proxy-secrets"
grep -Fq 'port: 4180' "$GATE" || fail "the gate Service must listen on 4180"
grep -Fq 'mkcert-ca' "$GATE" || fail "the base gate follows the local CA pattern"
grep -Fq 'seccompProfile:' "$GATE" || fail "the gate pod needs a seccomp profile"
grep -Fq 'name: wait-for-issuer' "$GATE" || fail "the gate must wait for the issuer"

echo "      - checking the gate's own network policy"
grep -Fq 'name: oauth2-proxy-mail-admin-default-deny' "$POLICY" ||
  fail "the gate needs a default-deny policy"
grep -Fq 'name: oauth2-proxy-mail-admin-allow-egress' "$POLICY" ||
  fail "the gate needs an egress allowance"
gate_egress="$(awk '/name: oauth2-proxy-mail-admin-allow-egress/,/^---/' "$POLICY")"
grep -Fq 'app.kubernetes.io/name: inbuxa-admin' <<<"$gate_egress" &&
  grep -Fq 'port: 8080' <<<"$gate_egress" ||
  fail "the gate must reach the console on 8080"
grep -Fq 'kubernetes.io/metadata.name: traefik' <<<"$gate_egress" &&
  grep -Fq 'port: 443' <<<"$gate_egress" ||
  fail "the gate must reach the issuer through Traefik"
grep -Fq 'kubernetes.io/metadata.name: kube-system' <<<"$gate_egress" &&
  grep -Fq 'svccontroller.k3s.cattle.io/svcname: traefik' <<<"$gate_egress" ||
  fail "the gate must also admit the k3s serviceLB pod that fronts Traefik"
grep -Fq 'k8s-app: kube-dns' <<<"$gate_egress" || fail "the gate must resolve names"

echo "      - checking the remote overlay and host route"
grep -Fq 'src/apps/inbuxa-admin/k8s/inbuxa-admin.yaml' "$KUSTOMIZATION" ||
  fail "the overlay must build from the console manifests"
grep -Fq 'src/apps/inbuxa-admin/k8s/oauth2-proxy.yaml' "$KUSTOMIZATION" ||
  fail "the overlay must include the gate"
grep -Fq 'src/apps/inbuxa-admin/k8s/network-policy.yaml' "$KUSTOMIZATION" ||
  fail "the overlay must include the policies"
grep -Fq 'ingress.yaml' "$KUSTOMIZATION" || fail "the overlay must render the host route"
grep -Fq 'secret-generator.yaml' "$KUSTOMIZATION" ||
  fail "the overlay must generate its SOPS secret"
grep -Fq 'mkcert-ca.yaml' "$KUSTOMIZATION" || fail "the overlay must drop the local CA"
grep -Fq 'oauth2-proxy-secrets.sops.yaml' "$SECRET_GEN" ||
  fail "the ksops generator must list oauth2-proxy-secrets"
grep -Fq 'host: mail-admin.demo.talos-cloud.eu' "$INGRESS" ||
  fail "the route must use the renderer's demo placeholder"
grep -Fq 'path: /oauth2' "$INGRESS" || fail "the route must carry the /oauth2 callback path"
grep -Fq 'path: /' "$INGRESS" || fail "the route must serve the console at /"
grep -Fq 'name: oauth2-proxy-mail-admin' "$INGRESS" &&
  grep -Fq 'number: 4180' "$INGRESS" ||
  fail "the route must point at the proxy Service on 4180"
grep -Fq 'talos-cloud-security-headers@kubernetescrd' "$INGRESS" ||
  fail "the route must apply the platform security headers"
if grep -Fq 'traefik.ingress.kubernetes.io/router.entrypoints' "$INGRESS" ||
  grep -Fq 'traefik.ingress.kubernetes.io/router.tls' "$INGRESS"; then
  fail "the route must use Traefik's wildcard certificate"
fi
grep -Fq 'value: https://mail-admin.demo.talos-cloud.eu' "$ENV_PATCH" ||
  fail "the overlay must point API_BASE_URL at the environment's console host"
grep -Fq 'name: INBUXA_PUBLIC_URL' "$ENV_PATCH" &&
  grep -Fq 'value: https://mail.demo.talos-cloud.eu' "$ENV_PATCH" ||
  fail "the overlay must name the environment's mail host for the default mode"
grep -Fq 'name: INBUXA_ADMIN_AUTH_MODE' "$ENV_PATCH" &&
  grep -Fq 'value: inbuxa' "$ENV_PATCH" ||
  fail "the overlay must keep the Keycloak mode off by default"
grep -Fq 'https://auth.demo.talos-cloud.eu/realms/talos-cloud' "$ENV_PATCH" ||
  fail "the overlay must name the environment's Keycloak issuer for the console"
grep -Fq 'https://auth.demo.talos-cloud.eu/realms/talos-cloud' "$GATE_PATCH" ||
  fail "the overlay must set the public issuer"
grep -Fq 'https://mail-admin.demo.talos-cloud.eu/oauth2/callback' "$GATE_PATCH" ||
  fail "the overlay must set the public callback"
grep -Fq -- '--upstream=http://inbuxa-admin.talos-cloud.svc.cluster.local:8080/' "$GATE_PATCH" ||
  fail "the patched args must keep the console upstream"
grep -Fq -- '--allowed-group=talos-cloud-admins' "$GATE_PATCH" ||
  fail "the patched args must keep the admin group"
for deletion in 'name: SSL_CERT_FILE' 'mountPath: /etc/ssl/certs/mkcert-rootCA.pem' 'name: mkcert-ca'; do
  grep -Fq "$deletion" "$MKCERT_PATCH" || fail "the CA drop must name $deletion"
done
[ "$(grep -Fc '$patch: delete' "$MKCERT_PATCH")" -ge 3 ] ||
  fail "the CA drop must delete the env, mount and volume"
grep -Fq 'cidr: 10.200.0.12/32' "$NET_PATCH" &&
  grep -Fq 'cidr: 10.200.0.12/32' "$GATE_NET_PATCH" ||
  fail "the remote patches must admit the kubelet probe address"

echo "      - checking the rendered trees and secrets notes"
for env in staging prod; do
  domain="$(bash src/scripts/env-domain.sh "$env")"
  tree="gitops/$env/manifests/talos-cloud/inbuxa-admin"
  [ -d "$tree" ] || fail "gitops/$env must carry the inbuxa-admin overlay"
  grep -Fq "host: mail-admin.$domain" "$tree/ingress.yaml" ||
    fail "$env must route mail-admin.$domain"
  grep -Fq "value: https://mail-admin.$domain" "$tree/inbuxa-admin-env-patch.yaml" ||
    fail "$env must point the console API base at mail-admin.$domain"
  grep -Fq "value: https://mail.$domain" "$tree/inbuxa-admin-env-patch.yaml" ||
    fail "$env must keep the mail host for the default auth mode"
  grep -Fq "value: https://auth.$domain/realms/talos-cloud" \
    "$tree/inbuxa-admin-env-patch.yaml" ||
    fail "$env must set its own Keycloak issuer for the console"
  grep -Eq 'value: (inbuxa|keycloak)' "$tree/inbuxa-admin-env-patch.yaml" ||
    fail "$env must set the console auth mode explicitly (inbuxa or keycloak)"
  grep -Fq "https://auth.$domain/realms/talos-cloud" "$tree/oauth2-proxy-env-patch.yaml" ||
    fail "$env must use its own issuer"
  grep -Fq "https://mail-admin.$domain/oauth2/callback" "$tree/oauth2-proxy-env-patch.yaml" ||
    fail "$env must use its own callback"
  grep -Fq 'oauth2-proxy-secrets' "gitops/$env/SECRETS.md" ||
    fail "$env SECRETS.md must list oauth2-proxy-secrets"
  grep -Fq 'inbuxa-admin' "gitops/$env/SECRETS.md" ||
    fail "$env SECRETS.md must attribute oauth2-proxy-secrets to inbuxa-admin"
  grep -Fq 'oauth2-proxy-secrets' "gitops/$env/NOTES.md" ||
    fail "$env NOTES.md must document oauth2-proxy-secrets"
  grep -Fq 'OAUTH2_PROXY_CLIENT_SECRET' "gitops/$env/NOTES.md" &&
    grep -Fq 'cookie-secret' "gitops/$env/NOTES.md" &&
    grep -Fq 'base64url' "gitops/$env/NOTES.md" ||
    fail "$env NOTES.md must document the secret keys and cookie format"
  grep -Fq 'value: https://mail-admin.' "gitops/$env/manifests/talos-cloud/inbuxa/env-patch.yaml" ||
    fail "$env must set INBUXA_ADMIN_URL to the console host"
  grep -Fq "value: https://mail-admin.$domain" "gitops/$env/manifests/talos-cloud/inbuxa/env-patch.yaml" ||
    fail "$env INBUXA_ADMIN_URL must name mail-admin.$domain"
done
grep -Fq 'oauth2-proxy-secrets' gitops/remote-template/NOTES.md ||
  fail "the remote template NOTES.md must document oauth2-proxy-secrets"
grep -Fq 'OAUTH2_PROXY_CLIENT_SECRET' gitops/remote-template/NOTES.md &&
  grep -Fq 'openssl rand -base64 32' gitops/remote-template/NOTES.md ||
  fail "NOTES.md must say how to make the cookie secret"

echo "      - checking the Inbuxa NetworkPolicy admits the console's API proxy"
grep -Fq 'name: inbuxa-admin' "$APP/../inbuxa/k8s/network-policy.yaml" ||
  fail "the Inbuxa policy must admit the inbuxa-admin console pods on 8080"
inbuxa_ingress="$(awk '/name: inbuxa-allow-ingress/,/^---/' src/apps/inbuxa/k8s/network-policy.yaml)"
grep -Fq 'app.kubernetes.io/name: inbuxa-admin' <<<"$inbuxa_ingress" &&
  grep -Fq 'port: 8080' <<<"$inbuxa_ingress" ||
  fail "the Inbuxa admin API must be reachable by the console pods"
grep -Fq 'app.kubernetes.io/name: inbuxa-admin' \
  gitops/remote-template/manifests/talos-cloud/inbuxa/network-policy-patch.yaml ||
  fail "the remote Inbuxa policy patch must keep the console in the 8080 ingress"
for env in staging prod; do
  grep -Fq 'app.kubernetes.io/name: inbuxa-admin' \
    "gitops/$env/manifests/talos-cloud/inbuxa/network-policy-patch.yaml" ||
    fail "$env Inbuxa policy patch must admit the console on 8080"
done

echo "      - checking the Inbuxa wiring moved to the console host"
grep -Fq 'INBUXA_ADMIN_URL' gitops/remote-template/manifests/talos-cloud/inbuxa/env-patch.yaml &&
  grep -Fq 'value: https://mail-admin.demo.talos-cloud.eu' \
    gitops/remote-template/manifests/talos-cloud/inbuxa/env-patch.yaml ||
  fail "the Inbuxa env patch must register the console host"
grep -Fq 'redirect="https://mail-admin.${TALOS_CLOUD_DOMAIN}/oauth/callback"' src/scripts/seed-platform.sh ||
  fail "the seeder's redirect must be mail-admin.<domain>"
if grep -Fq 'redirect="https://mail.${TALOS_CLOUD_DOMAIN}/oauth/callback"' src/scripts/seed-platform.sh; then
  fail "the seeder must not keep the old mail.<domain> redirect"
fi

echo "      - checking the derived image is built and imported remotely"
grep -Fq 'docker.io/library/talos-cloud-inbuxa-admin:27.1-rc.32' src/scripts/env-images.sh ||
  fail "env-images.sh must name the inbuxa-admin image"
grep -Fq 'src/apps/inbuxa-admin/scripts/build-image.sh --no-import' src/scripts/env-images.sh ||
  fail "env-images.sh must build the inbuxa-admin image"
grep -Fq 'INBUXA_ADMIN_IMAGE' src/scripts/env-images.sh ||
  fail "env-images.sh must pin the INBUXA_ADMIN_IMAGE override"
grep -Fq 'inbuxa-admin' src/scripts/env-images.sh ||
  fail "env-images.sh must roll the inbuxa-admin deployment"
if grep -Fq 'k3d image import' src/scripts/env-images.sh; then
  fail "env-images.sh must import into the remote containerd, never k3d"
fi

echo "      - checking mail-admin is reserved"
awk '/const RESERVED_HOSTS = new Set\(\[/{flag=1} flag{print} flag && /^\]\);/{exit}' src/apps/sites/signup.js | grep -Fq "'mail-admin'" ||
  fail "signup.js must reserve mail-admin"
grep -Fq 'mail-admin' src/scripts/qa/slug.sh || fail "QA_RESERVED must include mail-admin"
grep -Fq 'mail-admin' tests/Integration/src/scripts/qa-branch-test.sh ||
  fail "the QA branch test must cover mail-admin"
grep -Fq 'mail-admin' src/apps/sites/test/signup.test.js ||
  fail "the sign-up unit test must cover mail-admin"
grep -Fq 'mail-admin' src/apps/sites/test/hosts.test.js ||
  fail "the site host unit test must cover mail-admin"

echo "    - inbuxa-admin manifests and admin gate are valid"
