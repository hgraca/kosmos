#!/usr/bin/env bash
# The seed runs on a timer once an account can be created without a workstation.
# A re-run with nothing new must change nothing — otherwise it would restart the
# site every minute and mint a forge token on every pass.

set -euo pipefail

fail() {
  echo "SEED-PLATFORM RERUN TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the seed's re-run contract"

SEED="src/scripts/seed-platform.sh"
[ -f "$SEED" ] || fail "missing $SEED"

echo "      - checking the seed reaches the cluster from a pod as well as a laptop"
if ! grep -Fq 'KUBECTL=(kubectl)' "$SEED"; then
  fail "kubectl must work without a kubeconfig, for the in-cluster run"
fi
if ! grep -Fq 'if [ -f .kube/config ]; then KUBECTL=(kubectl --kubeconfig ".kube/config"); fi' "$SEED"; then
  fail "a workstation must keep using the checkout's kubeconfig"
fi

echo "      - checking a working token is reused, not minted again"
if ! grep -Fq 'stored="$(secret_value sites-sync "$1")"' "$SEED"; then
  fail "the seed must try the token the sites app already holds"
fi
# A probe from inside the seeder pod fails on the platform CA, so it would mint a
# fresh token every run and restart both deployments each minute.
if grep -Fq 'Authorization: token ${stored}' "$SEED"; then
  fail "a stored token must be reused, not probed from the pod"
fi
if ! grep -Fq 'forgejo admin user generate-access-token' "$SEED"; then
  fail "a token is minted only when there is none that works"
fi

echo "      - checking the sites deployment restarts only on a real change"
if ! grep -Fq 'echo "==> the sites app already serves every account"' "$SEED"; then
  fail "an unchanged account list must skip the write"
fi
if ! grep -Fq 'sites-sync secret updated' "$SEED"; then
  fail "a changed account list must still be written"
fi
restarts="$(grep -cF 'rollout restart deployment/' "$SEED" || true)"
if [ "$restarts" -ne 1 ]; then
  fail "the sites deployments must be restarted from one place only"
fi

echo "      - checking a name the platform cannot serve never reaches a sink"
if ! grep -Fq 'test("^[a-z0-9][a-z0-9._-]{0,61}[a-z0-9]$")' "$SEED"; then
  fail "the seed must refuse a login whose local part is not a forge name"
fi
if ! grep -Fq 'forge_user="${username%@*}"' "$SEED"; then
  fail "the forge takes the address's local part as its username"
fi

echo "      - checking an unchanged site is not cloned again"
if ! grep -Fq 'contents/${marker}' "$SEED"; then
  fail "the marker must be read through the API before the repository is cloned"
fi

echo "      - checking only an enabled account is provisioned"
if ! grep -Fq '.enabled != false' "$SEED"; then
  fail "a half-made account must not be provisioned"
fi

echo "      - checking a site answers on its login"
if grep -Fq 'slugify_user' "$SEED"; then
  fail "the hostname must follow the login, not the email's local part"
fi
if ! grep -Fq 'printf '\''%s\t%s\n'\'' "${forge_user}" "$(slugify_name "${forge_user}")"' "$SEED"; then
  fail "each account's hostname must be the local part of its login"
fi

echo "      - checking only one seed runs at a time"
if ! grep -Fq 'kind: Lease' "$SEED" || ! grep -Fq 'coordination.k8s.io/v1' "$SEED"; then
  fail "a workstation run and the CronJob must share a Lease"
fi
if ! grep -Fq 'trap seed_cleanup EXIT' "$SEED"; then
  fail "the seed must release the lock on every exit"
fi
# A second EXIT trap replaces the first, which is how a lock leaks for its
# whole duration: the sites step must assign its directory, not trap it.
if grep -Fq "trap 'rm -rf" "$SEED" || ! grep -Fq 'SEED_WORK="${work}"' "$SEED"; then
  fail "one cleanup trap must own both the temp dir and the lock"
fi
# A live lease belongs to its holder: only an expired one may be taken over,
# and the test ops make the takeover atomic against a renewal or a waiter.
if ! grep -Fq 'path: "/spec/holderIdentity"' "$SEED"; then
  fail "a live lease must be left to the run that holds it"
fi
if ! grep -Fq '{op: "test", path: "/spec/renewTime", value: $renew}' "$SEED"; then
  fail "a takeover must test the renewTime it read"
fi
# A read that fails is not a free lease: taking it then is the second seed.
if ! grep -Fq 'if ! exists="$(seed_lock_exists)"; then' "$SEED"; then
  fail "an unreadable lease must fail closed"
fi
# A run longer than the lease would be taken over mid-write without this.
if ! grep -Fq 'seed_lock_renew_loop &' "$SEED"; then
  fail "the holder must renew the lease while it works"
fi
# A renewal must be tied to the state it last wrote: otherwise a delayed one
# can revive a lease another run has since taken or released.
if ! grep -Fq '{op: "test", path: "/spec/renewTime", value: $last}' "$SEED"; then
  fail "a renewal must test the renewTime it last wrote"
fi
# An expired lease is never renewed back: a delayed renewal would undo it.
if ! grep -Fq 'if [ "${remaining}" -le 0 ]; then' "$SEED"; then
  fail "a renewal must refuse an already-expired lease"
fi
if ! grep -Fq 'SEED_LOCK_RENEWED_AT="${renewal}"' "$SEED"; then
  fail "an acquired lease must seed the renewal state"
fi
# The duration is the taker's, not the one the run before it wrote.
if ! grep -Fq '{op: "replace", path: "/spec.leaseDurationSeconds", value: $seconds}' "$SEED"; then
  fail "a takeover must write its own lease duration"
fi
if ! grep -Fq 'SEED LOCK LOST' "$SEED"; then
  fail "a run that lost the lease must stop writing"
fi
# Get-then-delete is a race: the release must be bound to the holder.
if ! grep -Fq '1970-01-01T00:00:00.000000Z' "$SEED" || grep -Fq 'delete lease' "$SEED"; then
  fail "a release must expire the lease, never delete another run's"
fi
# A renewal already in flight still tests for the old holder: the tombstone
# makes it fail instead of resurrecting a released lease.
if ! grep -Fq 'value: ("released:" + $me)' "$SEED"; then
  fail "a release must leave a tombstone a late renewal cannot match"
fi
# A create whose confirmation cannot be read must not hold the lock anyway.
if ! grep -Fq 'for attempt in 1 2 3' "$SEED"; then
  fail "a create must be confirmed before the run believes it holds the lock"
fi
# After a failed renewal, ownership must be proven, not assumed.
if ! grep -Fq 'renewal failed; stopping' "$SEED"; then
  fail "any failed renewal must stop the run"
fi
# The renewal interval must follow the duration: a near-equal pair expires
# before the first renewal.
if ! grep -Fq 'SEED_LOCK_RENEW_SECONDS=$(( SEED_LOCK_SECONDS / 3 ))' "$SEED"; then
  fail "the renewal interval must be derived from the lease duration"
fi
# The CronJob cannot wait out another run without blowing its 600s deadline.
if ! grep -Fq 'SEED_LOCK_WAIT_SECONDS:-0' "$SEED"; then
  fail "the in-cluster run must leave a pass it cannot get the lock for"
fi
if ! grep -Fq 'SEED_LOCK_WAIT_SECONDS:-600' "$SEED"; then
  fail "a workstation run must wait for the run that holds the lock"
fi
# The lock is only worth anything if it is taken before the first cluster read:
# a run that reads the realm, waits, then writes would write a stale map.
lock_line="$(grep -nF 'if ! seed_lock_acquire; then' "$SEED" | head -1 | cut -d: -f1)"
first_line="$(grep -nF 'rollout status deployment/forgejo' "$SEED" | head -1 | cut -d: -f1)"
if [ -z "$lock_line" ] || [ -z "$first_line" ] || [ "$lock_line" -ge "$first_line" ]; then
  fail "the lock must be taken before the seed reads the cluster"
fi

echo "    seed re-run contract is valid"
