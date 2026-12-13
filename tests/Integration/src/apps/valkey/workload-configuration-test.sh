#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "VALKEY WORKLOAD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the valkey workload"

WORKLOAD="src/apps/valkey/k8s/valkey.yaml"

if [ ! -f "$WORKLOAD" ]; then
  fail "missing $WORKLOAD"
fi

content="$(cat "$WORKLOAD")"

echo "      - checking the chart is gone and the workload is raw manifests"
if [ -f "src/apps/valkey/k8s/helmchart.yaml" ]; then
  fail "helmchart.yaml must not come back: charts.bitnami.com answers 403"
fi
if grep -Fq 'helm.cattle.io/v1' <<<"$content"; then
  fail "$WORKLOAD must not be a HelmChart"
fi
grep -Fq 'kind: Deployment' <<<"$content" || fail "the workload must be a Deployment"
grep -Fq 'kind: Service' <<<"$content" || fail "the workload must carry its Service"

echo "      - checking the Service keeps the name every consumer addresses"
grep -Eq '^  name: valkey$' <<<"$content" || fail "the Service must be named valkey"
grep -Eq 'port: 6379' <<<"$content" || fail "the Service must expose 6379"

echo "      - checking the official image is pinned"
grep -Eq 'image: valkey/valkey:8\.[0-9.]+@sha256:[0-9a-f]{64}' <<<"$content" ||
  fail "the official valkey image must be pinned by digest"

echo "      - checking the server is started with its configuration inline"
for arg in '--appendonly' '--dir /data' '--aclfile'; do
  grep -Fq -- "$arg" <<<"$content" || fail "the server must be started with $arg"
done
grep -Fq 'valkey-server' <<<"$content" || fail "the server binary must be started directly"

echo "      - checking the ACL file and the data directory are mounted"
grep -Fq 'mountPath: /data' <<<"$content" || fail "the data directory must be /data"
grep -Fq 'claimName: valkey-data-pvc' <<<"$content" || fail "the existing PVC must be reused"
grep -Fq '/etc/valkey/acl' <<<"$content" || fail "the ACL file must be mounted at /etc/valkey/acl"
grep -Fq 'secretName: valkey-acl' <<<"$content" || fail "the ACL file must come from the valkey-acl Secret"

echo "      - checking the admin credentials come from their Secret"
for key in VALKEY_ADMIN_USERNAME VALKEY_ADMIN_PASSWORD; do
  grep -Fq "$key" <<<"$content" || fail "the probes need $key from valkey-admin-credentials"
done
grep -Fq 'name: valkey-admin-credentials' <<<"$content" || fail "the admin credentials must come from their Secret"

echo "      - checking all three probes ping the server"
[ "$(grep -c 'Probe:' <<<"$content")" -eq 3 ] || fail "startup, readiness and liveness probes are required"
[ "$(grep -c 'valkey-cli' <<<"$content")" -ge 3 ] || fail "every probe must use valkey-cli"
grep -Fq 'grep -q PONG' <<<"$content" || fail "a probe must assert PONG"

echo "      - checking resources and hardening"
for check in 'requests:' 'limits:' 'allowPrivilegeEscalation: false' 'seccompProfile:'; do
  grep -Fq "$check" <<<"$content" || fail "missing $check"
done

echo "      - checking a cluster that ran the chart retires it"
# Removing the file does not remove the object: k3s would keep reconciling the
# chart's StatefulSet against the claim this Deployment now holds.
# It runs in the set-config step, which is before this app's manifests: a
# retirement after them would race the replacement onto the same claim.
BOOTSTRAP="src/apps/valkey/scripts/set-config.sh"
[ -x "$BOOTSTRAP" ] || fail "the legacy chart has to be retired, not just deleted from the tree"
grep -Fq 'delete helmchart valkey' "$BOOTSTRAP" || fail "the chart CR must be deleted from kube-system"
grep -Fq 'app.kubernetes.io/instance=valkey' "$BOOTSTRAP" ||
  fail "only the chart's pods are waited on; this module's carry no instance label"
grep -Fq 'apply -f src/apps/valkey/k8s/valkey.yaml' "$BOOTSTRAP" ||
  fail "the Service the chart deletes carries the name every consumer uses"
# Absent is success; still there is a failure. A timeout ignored here would put
# the replacement's pod on the claim beside the chart's writer.
for refuse in 'the chart'"'"'s StatefulSet did not terminate' 'the chart'"'"'s valkey pod did not terminate'; do
  grep -Fq "$refuse" "$BOOTSTRAP" || fail "a cleanup that does not complete must fail"
done

echo "      - checking an app cannot administer the server"
# The key prefix bounds what a client can find, not what it can do: FLUSHALL and
# CONFIG touch no key, so the command families have to be denied too.
SETSECRETS="src/apps/valkey/scripts/set-secrets.sh"
for deny in '-@admin' '-@dangerous' '-flushall' '-flushdb' '-swapdb'; do
  grep -Fq -- "$deny" "$SETSECRETS" || fail "an app's ACL must deny $deny"
done
if grep -Eq 'user \$username on >\$password \$patterns &\* \+@all"\$' "$SETSECRETS"; then
  fail "an app's ACL must not be +@all on its own"
fi

echo "      - checking a single-app apply converges the ACL"
# `apply APP=<consumer>` mints the credential but only set-secrets writes the ACL
# that admits it: without this, the documented path hands out a NOPERM password.
grep -Fq 'src/apps/valkey/scripts/set-secrets.sh' src/apps/valkey/scripts/set-app-secrets.sh ||
  fail "the credential helper must regenerate the ACL too"

echo "      - checking a changed ACL is reloaded or the apply fails"
grep -Fq 'rollout restart deployment/valkey' src/apps/valkey/scripts/set-secrets.sh ||
  fail "a changed ACL only takes effect on a restart"
grep -Fq 'ERROR: valkey did not come back with the new ACL' src/apps/valkey/scripts/set-secrets.sh ||
  fail "a restart that does not land must fail the apply, not warn"

echo "      - checking the app is no longer parked"
if [ -f "src/apps/valkey/DISABLED" ]; then
  fail "the DISABLED marker must be gone: Nextcloud is the consumer it was waiting for"
fi

echo "    - the valkey workload is valid"
