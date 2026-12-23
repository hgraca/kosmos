#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "WHITEBOARD MANIFEST TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the whiteboard collaboration server manifests"

WORKLOAD="src/apps/whiteboard/k8s/workload.yaml"
INGRESS="src/apps/whiteboard/k8s/ingress.yaml"
[ -f "$WORKLOAD" ] || fail "missing $WORKLOAD"
workload="$(cat "$WORKLOAD")"

echo "      - checking the image is pinned to a version and a digest"
grep -Eq 'image: ghcr\.io/nextcloud-releases/whiteboard:v[0-9]+\.[0-9]+\.[0-9]+@sha256:[0-9a-f]{64}' <<<"$workload" ||
  fail "the whiteboard server must be pinned by version tag and digest"
if grep -Eq 'whiteboard:(latest|stable|daily|release)' <<<"$workload"; then
  fail "a floating tag is not a pin"
fi
grep -Fq 'imagePullPolicy: IfNotPresent' <<<"$workload" ||
  fail "the image is pinned, so it is not pulled again on every start"

echo "      - checking the JWT secret comes from the module's own Secret"
jwt_env="$(awk '/- name: JWT_SECRET_KEY/{f=1;next} f && /- name:/{exit} f' <<<"$workload")"
grep -Fq 'name: whiteboard-credentials' <<<"$jwt_env" ||
  fail "the secret is the module's own Secret, written by set-secrets"
grep -Fq 'key: jwt-secret' <<<"$jwt_env" || fail "the JWT secret key has one name on both sides"
if grep -Fq 'value:' <<<"$jwt_env"; then
  fail "the JWT secret must never be a literal in the manifest"
fi

echo "      - checking the server reaches Nextcloud by its public URL and trusts the platform CA"
grep -A1 'name: NEXTCLOUD_URL' <<<"$workload" | grep -Fq 'value: https://cloud.${PLATFORM_DOMAIN}' ||
  fail "NEXTCLOUD_URL must be the browser's origin, which is the server's CORS allow-list"
grep -A1 'name: NODE_EXTRA_CA_CERTS' <<<"$workload" | grep -Fq 'value: /etc/ssl/certs/talos-cloud-rootCA.pem' ||
  fail "Node must trust the platform's mkcert CA for its HTTPS calls"
grep -Fq 'name: mkcert-ca' <<<"$workload" || fail "the CA ConfigMap must be mounted"

echo "      - checking the server exposes its port and answers its own health endpoint"
grep -Eq 'containerPort: 3002([^0-9]|$)' <<<"$workload" || fail "the server listens on 3002"
grep -Fq 'name: whiteboard' <<<"$workload" || fail "the workload is named whiteboard"
grep -Fq 'port: 3002' <<<"$workload" || fail "the Service must expose 3002"
grep -Fq 'path: /status' <<<"$workload" || fail "the server documents /status as its health endpoint"
if [ "$(grep -c 'Probe:' <<<"$workload")" -lt 3 ]; then
  fail "startup, readiness and liveness probes are required"
fi

echo "      - checking hardening and the namespace ceiling"
grep -Fq 'seccompProfile:' <<<"$workload" || fail "the pod must declare a seccomp profile"
grep -Fq 'runAsNonRoot: true' <<<"$workload" || fail "the server must run as non-root"
grep -Fq 'allowPrivilegeEscalation: false' <<<"$workload" || fail "privilege escalation must be off"
grep -Fq 'readOnlyRootFilesystem: true' <<<"$workload" || fail "the root filesystem must stay read-only"
limits_block="$(sed -n '/^[[:space:]]*resources:/,/^[[:space:]]*securityContext:/p' <<<"$workload")"
if grep -Eq 'memory: ([3-9][0-9]*|1[0-9]+)Gi' <<<"$limits_block"; then
  fail "anything above the LimitRange maximum is rejected by the API, not scheduled"
fi

echo "      - checking the collaboration server is served on the platform's hostname"
grep -Fq 'host: whiteboard.${PLATFORM_DOMAIN}' "$INGRESS" ||
  fail "the collaboration server answers at whiteboard.talos-cloud.local"
backend="$(sed -n '/backend:/,$p' "$INGRESS")"
grep -Fq 'name: whiteboard' <<<"$backend" || fail "the route's backend must be the module's Service"
grep -Fq 'number: 3002' <<<"$backend" || fail "the backend port is the server's 3002"
grep -Fq 'traefik.ingress.kubernetes.io/router.entrypoints: websecure' "$INGRESS" ||
  fail "the route is TLS-only, like every other host"
grep -Fq 'talos-cloud-security-headers@kubernetescrd' "$INGRESS" ||
  fail "the route carries the platform's security headers"

echo "    - the whiteboard manifests are valid"
