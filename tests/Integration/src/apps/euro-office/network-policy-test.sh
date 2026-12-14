#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "EURO-OFFICE NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the euro-office network policy"

POLICY="src/apps/euro-office/k8s/network-policy.yaml"
[ -f "$POLICY" ] || fail "missing $POLICY"

echo "      - checking the pod is denied by default"
grep -Fq 'app.kubernetes.io/name: euro-office' "$POLICY" || fail "the policies must select the euro-office pods"
grep -Eq '^[[:space:]]*-[[:space:]]*Ingress([[:space:]]|$)' "$POLICY" || fail "the default deny must cover ingress"
grep -Eq '^[[:space:]]*-[[:space:]]*Egress([[:space:]]|$)' "$POLICY" || fail "the default deny must cover egress"

# One policy document: the egress rules, and the ingress rule the drive needs.
# Each is read on its own, so a port in another rule cannot satisfy it.
policy_doc() {
  awk -v name="$1" '$0 ~ "name: " name "$" { f = 1 } f && /^---/ { exit } f' "$POLICY"
}

echo "      - checking traffic arrives only from the ingress controller and the drive"
ingress_doc="$(policy_doc euro-office-allow-http-from-ingress)"
grep -Fq 'app.kubernetes.io/name: traefik' <<<"$ingress_doc" ||
  fail "Traefik is the only legitimate browser-facing source"
grep -Fq 'port: 80' <<<"$ingress_doc" ||
  fail "the browser loads the editor through Traefik on the container's 80"
drive_doc="$(policy_doc euro-office-allow-drive-from-nextcloud)"
grep -Fq 'app.kubernetes.io/name: nextcloud' <<<"$drive_doc" ||
  fail "the drive checks the server and fetches fonts from its pod, not through Traefik"
grep -Fq 'port: 80' <<<"$drive_doc" ||
  fail "the drive reaches the container's 80"

echo "      - checking the two peers it talks to are admitted"
egress_doc="$(policy_doc euro-office-allow-runtime-dependencies-egress)"
postgres_peer="$(sed -n '/app.kubernetes.io\/name: postgresql/,/^    - to:/p' <<<"$egress_doc")"
grep -Fq 'app.kubernetes.io/name: postgresql' <<<"$egress_doc" ||
  fail "egress must admit the shared database"
grep -Fq 'port: 5432' <<<"$postgres_peer" || fail "egress must admit the database port"
drive_peer="$(sed -n '/app.kubernetes.io\/name: nextcloud/,/^    - to:/p' <<<"$egress_doc")"
grep -Fq 'app.kubernetes.io/name: nextcloud' <<<"$egress_doc" ||
  fail "the document server fetches every document from the drive"
grep -Fq 'port: 8080' <<<"$drive_peer" ||
  fail "the drive is reached through its Service's 8080"
dns_peer="$(sed -n '/k8s-app: kube-dns/,$p' <<<"$egress_doc")"
grep -Fq 'port: 53' <<<"$egress_doc" || fail "the document server resolves the two Services by name"
grep -Fq 'port: 53' <<<"$dns_peer" || fail "the DNS ports must belong to the DNS peer"

echo "      - checking the database and the drive admit it back"
grep -Fq 'euro-office' src/apps/postgresql/k8s/network-policy.yaml ||
  fail "the postgresql policy lists its consumers; the document server is one"
grep -Fq 'app.kubernetes.io/name: euro-office' src/apps/nextcloud/k8s/network-policy.yaml ||
  fail "the document server posts callbacks and fetches files, so the drive must admit it"
grep -Fq 'euro-office' src/apps/nextcloud/k8s/network-policy.yaml ||
  fail "the drive's own egress must reach the server it checks"

echo "      - checking no peer is a bare namespace"
# A namespaceSelector without a podSelector admits every pod in that namespace.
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

echo "    - the euro-office network policy is valid"
