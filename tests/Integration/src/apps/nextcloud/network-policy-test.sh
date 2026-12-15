#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "NEXTCLOUD NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the nextcloud network policy"

POLICY="src/apps/nextcloud/k8s/network-policy.yaml"
[ -f "$POLICY" ] || fail "missing $POLICY"

echo "      - checking the pod is denied by default"
grep -Fq 'app.kubernetes.io/name: nextcloud' "$POLICY" || fail "the policies must select the nextcloud pods"
grep -Eq '^[[:space:]]*-[[:space:]]*Ingress([[:space:]]|$)' "$POLICY" || fail "the default deny must cover ingress"
grep -Eq '^[[:space:]]*-[[:space:]]*Egress([[:space:]]|$)' "$POLICY" || fail "the default deny must cover egress"

echo "      - checking traffic arrives only from the ingress controller"
grep -Fq 'kubernetes.io/metadata.name: kube-system' "$POLICY" || fail "Traefik is the only legitimate source"
awk '/name: nextcloud-allow-http-from-ingress/,/^---/' "$POLICY" | grep -Fq 'port: 8080' ||
  fail "the ingress reaches the container through the Service's 8080"
grep -Fq 'number: 8080' src/apps/nextcloud/k8s/ingress.yaml ||
  fail "the Ingress must target the Service's port, which the chart sets to 8080"

echo "      - checking every dependency it talks to is admitted"
for dependency in 'app.kubernetes.io/name: postgresql:5432' 'app.kubernetes.io/name: valkey:6379' 'app.kubernetes.io/name: garage:3900'; do
  label="${dependency%:*}"
  port="${dependency##*:}"
  grep -Fq "$label" "$POLICY" || fail "egress must admit ${label}"
  grep -Fq "port: $port" "$POLICY" || fail "egress must admit port $port"
done
grep -Fq 'port: 53' "$POLICY" || fail "the pod must resolve the issuer, which needs DNS"

echo "      - checking no peer is a bare namespace"
# The SSRF switch is on for the issuer; the policy is what bounds where a
# user-supplied URL can go, so a namespace-wide peer would undo it.
if awk '
  function close_item() { if (item && ns && !ps) bad = 1; item = 0; ns = 0; ps = 0 }
  function close_peer() { close_item(); open = 0 }
  /^---/ { close_peer(); next }
  /^[[:space:]]+-[[:space:]]*(to|from):/ { close_peer(); open = 1; next }
  open && /^[[:space:]]+-[[:space:]]*namespaceSelector:/ { close_item(); item = 1; ns = 1; next }
  open && /^[[:space:]]+-[[:space:]]*(podSelector|ipBlock):/ { close_item(); item = 1; next }
  open && item && /^[[:space:]]+podSelector:/ { ps = 1; next }
  END { close_peer(); exit bad ? 0 : 1 }
' "$POLICY"; then
  fail "every namespace peer must be narrowed by a podSelector"
fi

echo "      - checking the database admits the drive in"
grep -Fq 'nextcloud' src/apps/postgresql/k8s/network-policy.yaml ||
  fail "the postgresql policy lists its consumers; the drive is one"
grep -Fq 'port: 5432' src/apps/postgresql/k8s/network-policy.yaml ||
  fail "the postgresql policy must open 5432 to it"

echo "      - checking the cache admits the drive back"
grep -Fq 'app.kubernetes.io/name: nextcloud' src/apps/valkey/k8s/network-policy.yaml ||
  fail "the valkey policy must name its consumer"
grep -Fq 'port: 6379' src/apps/valkey/k8s/network-policy.yaml ||
  fail "the valkey policy must open 6379 to it"

echo "      - checking Garage admits the drive on the S3 API only"
grep -Fq 'name: garage-allow-s3-from-nextcloud' src/apps/garage/k8s/network-policy.yaml ||
  fail "garage's policy must admit the drive's external storage"
garage_doc="$(awk 'BEGIN{RS="---"} /name:[[:space:]]*garage-allow-s3-from-nextcloud/ {print}' src/apps/garage/k8s/network-policy.yaml)"
grep -Fq 'app.kubernetes.io/name: nextcloud' <<<"$garage_doc" ||
  fail "the Garage allowance must select the drive"
grep -Fq 'port: 3900' <<<"$garage_doc" ||
  fail "the drive talks to Garage's S3 API on 3900"
if grep -Fq 'port: 3903' <<<"$garage_doc"; then
  fail "the drive must not reach Garage's administration API"
fi

echo "      - checking the mail edge lives beside the mail server"
# One allowance per sender, owned by the app that is not deployed everywhere.
grep -Fq 'smtp4dev-allow-nextcloud-mail-egress' src/apps/smtp4dev/k8s/network-policy.yaml ||
  fail "smtp4dev's policy must admit the drive's mail"
grep -Fq 'app.kubernetes.io/name: nextcloud' src/apps/smtp4dev/k8s/network-policy.yaml ||
  fail "the allowance must select the sender"

echo "    - nextcloud network policy is valid"
