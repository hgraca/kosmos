#!/usr/bin/env bash
# The service that administers the object store on a member's behalf.
#
# Its behaviour is covered by `node --test src/apps/sites/test/storage.test.js`
# and by the member e2e spec; this file holds the wiring, because a wrong label in
# a NetworkPolicy or a master token in an env var reads as correct in the file and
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
GARAGE_POLICY="src/apps/garage/k8s/network-policy.yaml"
SEED="src/scripts/seed-platform.sh"

for f in "$STORAGE" "$SERVER" "$HOSTS" "$MANIFEST" "$SITES" "$POLICY" "$GARAGE_POLICY" "$SEED"; do
    [ -f "$f" ] || fail "missing $f"
done
for f in "$STORAGE" "$SERVER" "$HOSTS"; do node --check "$f" || fail "$f does not parse"; done

echo "      - checking the service runs on the scoped token alone"
grep -Fq 'name: garage-storage-token' "$MANIFEST" || fail "the service must read the scoped token"
if grep -Fq 'garage-credentials' "$MANIFEST"; then
    fail "the master token must never reach the service"
fi
grep -Fq 'GARAGE_ADMIN_URL' "$MANIFEST" || fail "the address must be declared, not assumed"
grep -Fq 'garage-bucket-quotas' "$MANIFEST" || fail "the service must mount the quota policy"
if grep -A2 'name: quotas' "$MANIFEST" | grep -Fq 'subPath'; then
    fail "a subPath mount never refreshes, so a changed default would never arrive"
fi
# The policy is the garage app's to publish; this workload must start without it.
if ! grep -A4 'name: garage-bucket-quotas' "$MANIFEST" | grep -Fq 'optional: true'; then
    fail "the policy volume must be optional, or a sites-only apply leaves no pod"
fi

echo "      - checking it refuses to start without its credentials"
for guard in ADMIN_TOKEN TOKEN; do
    grep -Fq "if (!${guard}) throw" "$STORAGE" || fail "the service must refuse to boot without ${guard}"
done
grep -Fq 'GARAGE_ADMIN_URL is not a URL' "$STORAGE" || fail "a malformed address must refuse to boot"

echo "      - checking the fence is a policy and not a comment"
grep -Fq 'app.kubernetes.io/name: sites-storage' "$POLICY" || fail "the service needs a policy"
grep -Fq 'port: 8091' "$POLICY" || fail "the policy must name its port"
grep -Fq 'app.kubernetes.io/name: sites-storage' "$GARAGE_POLICY" ||
    fail "Garage must admit the service on its administration API"
grep -Fq 'port: 3903' "$GARAGE_POLICY" || fail "the administration API is the port to name"

echo "      - checking the portal asks it, and never holds a key it issued"
grep -Fq 'STORAGE_URL' "$SITES" || fail "the portal needs the service's address"
grep -Fq 'name: sites-storage' "$SITES" || fail "the portal reads the shared bearer from its Secret"
grep -Fq 'trustedWriteOrigin' "$SERVER" || fail "a write the cookie authorises must check where it came from"
grep -Fq "url.pathname.startsWith('/account/storage')" "$SERVER" ||
    fail "the portal must serve the account page's routes"
# The portal forwards the rest of the path verbatim: the routes live in the
# service, and a copy of them here would be a second contract to keep in step.
grep -Fq "url.pathname.slice('/account/storage'.length)" "$SERVER" ||
    fail "the portal must forward the remainder of the path untouched"
grep -Fq '/accounts/${encodeURIComponent(slug)}${rest}' "$SERVER" ||
    fail "the portal must address the service under the session's own namespace"

echo "      - checking the namespace comes from the session, never the request"
if ! grep -Fq 'slugFor(session.login)' "$SERVER"; then
    fail "the namespace must be derived from the signed-in account"
fi
if grep -Fq 'slugFor(req' "$SERVER"; then
    fail "nothing in the request may choose the namespace"
fi

echo "      - checking a member cannot name another account's bucket"
# The separator is the safety: no label may carry it, so no member bucket can be
# spelled as any account's default bucket.
grep -Fq 'return `user-${slug}--${label}`' "$STORAGE" ||
    fail "member buckets must be separated from the slug by a reserved double dash"
grep -Fq 'const LABEL = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;' "$STORAGE" ||
    fail "a label must reject a double dash, or the boundary is ambiguous"

echo "      - checking the caps exist and are enforced where it counts"
for cap in 'LIMITS = { buckets' 'withinLimit(buckets.length' 'withinLimit(bucket.credentials.length'; do
    grep -Fq "$cap" "$STORAGE" || fail "the service must bound what one account creates: $cap"
done

echo "      - checking the seeded key is never widened"
# A marker grant on the member's own key would hand that key — the one `make
# creds` prints — read on every bucket they create.
# The seeded key is read to prove the default bucket is granted to it; it must
# never be the key a bucket is *granted* to, which would widen what it can open.
if grep -Fq 'accessKeyId: owner.accessKeyId' "$STORAGE"; then
    fail "the service must not grant the seeded key on a member-created bucket"
fi
if ! grep -Fq 'info.keys.some((key) => key.accessKeyId === owner.accessKeyId)' "$STORAGE"; then
    fail "the default bucket must be trusted only with the seeded key's grant on it"
fi
# Ownership is a grant on a key the member never sees, not the bucket's name.
if ! grep -Fq 'function markerKeyName' "$STORAGE"; then
    fail "a member-created bucket needs a durable ownership record"
fi
grep -Fq 'markerKeyName(slug), neverExpires' "$STORAGE" ||
    fail "the ownership record must be created before the bucket it marks"
if ! grep -Fq 'marked.includes(key.accessKeyId)' "$STORAGE"; then
    fail "listing must check the ownership record, not only the name"
fi

echo "      - checking one lock covers provisioning, minting and deletion"
# Two creates must not make two ownership records, and a mint must not land while
# a bucket is being deleted: the same account lock is what makes that true.
if ! grep -Fq 'const busy = new Set();' "$STORAGE"; then
    fail "the service needs one account lock for the operations that write records"
fi
for op in 'busy.add(slug)' 'busy.delete(slug)'; do
    grep -Fq "$op" "$STORAGE" || fail "the lock must be taken and released: $op"
done
# A reference to a lock set that no longer exists throws at run time and looks
# like working code in the file; the declaration above is what it must match.
if grep -Eq '\b(provisioning|minting)\.(add|delete|has)\(' "$STORAGE"; then
    fail "one lock, not several: a stale reference reads as working code"
fi

echo "      - checking an empty bucket is the only one removable"
grep -Eq 'not empty' "$STORAGE" ||
    fail "the service must tell Garage's refusal of a non-empty bucket from an outage"

echo "    - site storage contract is valid"
