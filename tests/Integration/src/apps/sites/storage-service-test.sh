#!/usr/bin/env bash
# The service that administers the S3 gateway on a member's behalf.
#
# Its behaviour is covered by `node --test src/apps/sites/test/storage.test.js`
# and by the member e2e spec; this file holds the wiring, because a wrong label in
# a NetworkPolicy or a wrong token in an env var reads as correct in the file and
# refuses nothing in the cluster.

set -euo pipefail

fail() {
    echo "SITE STORAGE TEST FAILED: $1" >&2
    exit 1
}

echo "    - validating the storage service contract"

STORAGE="src/apps/sites/storage.js"
SERVER="src/apps/sites/server.js"
HOSTS="src/apps/sites/hosts.js"
MANIFEST="src/apps/sites/k8s/storage-service.yaml"
SITES="src/apps/sites/k8s/sites.yaml"
POLICY="src/apps/sites/k8s/network-policy.yaml"
GATEWAY_POLICY="src/apps/s3-gateway/k8s/network-policy.yaml"
SEED="src/scripts/seed-platform.sh"

for f in "$STORAGE" "$SERVER" "$HOSTS" "$MANIFEST" "$SITES" "$POLICY" "$GATEWAY_POLICY" "$SEED"; do
    [ -f "$f" ] || fail "missing $f"
done
for f in "$STORAGE" "$SERVER" "$HOSTS"; do node --check "$f" || fail "$f does not parse"; done

echo "      - checking the service runs on the gateway's administration token"
grep -Fq 'name: s3-gateway' "$MANIFEST" || fail "the service must read the gateway token Secret"
if grep -Fq 'garage-credentials' "$MANIFEST" || grep -Fq 'garage-storage-token' "$MANIFEST"; then
    fail "the retired Garage credentials must never reach the service"
fi
grep -Fq 'STORAGE_ADMIN_URL' "$MANIFEST" || fail "the address must be declared, not assumed"
grep -Fq 'STORAGE_ADMIN_TOKEN' "$MANIFEST" || fail "the token env must be named"
grep -Fq 'STORAGE_S3_URL' "$MANIFEST" || fail "the data path must be declared"
grep -Fq 's3-gateway-bucket-quotas' "$MANIFEST" || fail "the service must mount the quota policy"
if grep -A2 'name: quotas' "$MANIFEST" | grep -Fq 'subPath'; then
    fail "a subPath mount never refreshes, so a changed default would never arrive"
fi
# The policy is the gateway's to publish; this workload must start without it.
if ! grep -A4 'name: s3-gateway-bucket-quotas' "$MANIFEST" | grep -Fq 'optional: true'; then
    fail "the policy volume must be optional, or a sites-only apply leaves no pod"
fi

echo "      - checking it refuses to start without its credentials"
for guard in ADMIN_TOKEN TOKEN; do
    grep -Fq "if (!${guard}) throw" "$STORAGE" || fail "the service must refuse to boot without ${guard}"
done
grep -Fq 'STORAGE_ADMIN_URL is not a URL' "$STORAGE" || fail "a malformed address must refuse to boot"

echo "      - checking the fence is a policy and not a comment"
grep -Fq 'app.kubernetes.io/name: sites-storage' "$POLICY" || fail "the service needs a policy"
grep -Fq 'port: 8091' "$POLICY" || fail "the policy must name its port"
grep -Fq 'app.kubernetes.io/name: s3-gateway' "$POLICY" ||
    fail "the service must reach the gateway on its administration port"
grep -Fq 'port: 9001' "$POLICY" || fail "the administration port is the one to name"
grep -Fq 'app.kubernetes.io/name: sites-storage' "$GATEWAY_POLICY" ||
    fail "the gateway policy must admit the service on its administration API"

echo "      - checking the portal asks it, and never holds a key it issued"
grep -Fq 'STORAGE_URL' "$SITES" || fail "the portal needs the service's address"
grep -Fq 'name: sites-storage' "$SITES" || fail "the portal reads the shared bearer from its Secret"
grep -Fq 'trustedWriteOrigin' "$SERVER" || fail "a write the cookie authorises must check where it came from"
grep -Fq "url.pathname.startsWith('/account/storage')" "$SERVER" ||
    fail "the portal must serve the storage page's routes"
grep -Fq "url.pathname.slice('/account/storage'.length)" "$SERVER" ||
    fail "the portal must forward the remainder of the path untouched"
grep -Fq '/accounts/${encodeURIComponent(namespace)}${rest}' "$SERVER" ||
    fail "the portal must address the service under the session's own namespace"

echo "      - checking the namespace is the session's Keycloak user id"
if ! grep -Fq 'session.sub' "$SERVER"; then
    fail "the namespace must be derived from the signed-in account's subject"
fi
if grep -Fq 'slugFor(req' "$SERVER"; then
    fail "nothing in the request may choose the namespace"
fi

echo "      - checking a member cannot name another account's bucket"
grep -Fq 'return `${namespace}-${label || DEFAULT_LABEL}`' "$STORAGE" ||
    fail "member buckets must be <uuid>-<label> with the default label 'default'"
grep -Fq 'const LABEL = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;' "$STORAGE" ||
    fail "a label must reject a double dash"
grep -Fq 'const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;' "$STORAGE" ||
    fail "the namespace must be validated as a Keycloak user uuid"

echo "      - checking the caps exist and are enforced where it counts"
for cap in 'LIMITS = { buckets' 'withinLimit(buckets.length' 'withinLimit(bucket.credentials.length'; do
    grep -Fq "$cap" "$STORAGE" || fail "the service must bound what one account creates: $cap"
done

echo "      - checking duplicate owner keys fail closed"
grep -Fq 'named.length > 1' "$STORAGE" ||
    fail "the service must fail closed on duplicate owner key names"

echo "      - checking the seeded key is never widened"
if grep -Fq 'accessKeyId: owner.accessKeyId' "$STORAGE"; then
    fail "the service must not grant the seeded key on a member-created bucket"
fi
if ! grep -Fq 'info.keys.some((key) => key.accessKeyId === owner.accessKeyId)' "$STORAGE"; then
    fail "the default bucket must be trusted only with the seeded key's grant on it"
fi
if ! grep -Fq 'function markerKeyName' "$STORAGE"; then
    fail "a member-created bucket needs a durable ownership record"
fi
grep -Fq 'markerKeyName(namespace), neverExpires' "$STORAGE" ||
    fail "the ownership record must be created before the bucket it marks"
if ! grep -Fq 'marked.includes(key.accessKeyId)' "$STORAGE"; then
    fail "listing must check the ownership record, not only the name"
fi

echo "      - checking one lock covers provisioning, minting and deletion"
if ! grep -Fq 'const busy = new Set();' "$STORAGE"; then
    fail "the service needs one account lock for the operations that write records"
fi
for op in 'busy.add(namespace)' 'busy.delete(namespace)'; do
    grep -Fq "$op" "$STORAGE" || fail "the lock must be taken and released: $op"
done
if grep -Eq '\b(provisioning|minting)\.(add|delete|has)\(' "$STORAGE"; then
    fail "one lock, not several: a stale reference reads as working code"
fi

echo "      - checking the default bucket is never removable"
grep -Fq 'the default bucket cannot be deleted' "$STORAGE" ||
    fail "the service must refuse to delete the member's default bucket"

echo "      - checking an empty bucket is the only one removable"
grep -Eq 'not empty' "$STORAGE" ||
    fail "the service must tell the gateway's refusal of a non-empty bucket from an outage"

echo "    - site storage contract is valid"
