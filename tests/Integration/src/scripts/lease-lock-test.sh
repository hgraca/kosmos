#!/usr/bin/env bash
# The seed, a backup and a restore all take one Lease before they touch
# anything: a second run must wait for the holder (or leave, for the
# CronJob-shaped caller), and a run that loses the lease must stop writing. That
# is a distributed-systems property with subtle failure modes, so every one of
# them is pinned here, in the one implementation all three share.

set -euo pipefail

fail() {
  echo "LEASE-LOCK TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the shared lease lock"

LOCK="src/scripts/lease-lock.sh"
[ -f "$LOCK" ] || fail "missing $LOCK"
bash -n "$LOCK" || fail "$LOCK does not parse"

echo "      - checking the lease is a Lease, read and written one way"
if ! grep -Fq 'coordination.k8s.io/v1' "$LOCK"; then
  fail "a workstation run and an in-cluster run must share a Lease"
fi
if ! grep -Fq 'kind: Lease' "$LOCK"; then
  fail "the lock object must be a Lease"
fi
# A read that fails is not a free lease: taking it then is the second run.
if ! grep -Fq 'if ! exists="$(lease_lock_exists)"; then' "$LOCK"; then
  fail "an unreadable lease must fail closed"
fi
if ! grep -Fq 'get lease "${LEASE_NAME}"' "$LOCK"; then
  fail "the lease is read by name, never by listing"
fi

echo "      - checking a live lease is never taken over"
# Only an expired lease may be taken over, and the test ops make the takeover
# atomic against a renewal or a waiter.
if ! grep -Fq 'path: "/spec/holderIdentity"' "$LOCK"; then
  fail "a live lease must be left to the run that holds it"
fi
# A `test` on a MicroTime field compares the raw JSON, whose representation is
# not stable: the takeover is guarded by the object's version instead.
if ! grep -Fq '{op: "test", path: "/metadata/resourceVersion", value: $version}' "$LOCK"; then
  fail "a takeover must be guarded by the resourceVersion it read"
fi
if ! grep -Fq 'if [ $((epoch + duration - $(date +%s))) -gt 0 ]; then' "$LOCK"; then
  fail "a lease with time left must not be taken"
fi
# The expiry decision and the version it is guarded by must come from one read:
# a renewal between two reads looks like an expiry, and taking it over evicts a
# live holder.
if ! grep -Fq 'lease_lock_snapshot' "$LOCK"; then
  fail "the expiry decision and the version it tests must come from one read"
fi
# The duration is the taker's, not the one the run before it wrote.
if ! grep -Fq '{op: "add", path: "/spec/leaseDurationSeconds", value: $seconds}' "$LOCK"; then
  fail "a takeover must write its own lease duration"
fi

echo "      - checking a run that holds the lease keeps it"
# A run longer than the lease would be taken over mid-write without this.
if ! grep -Fq 'lease_lock_renew_loop &' "$LOCK"; then
  fail "the holder must renew the lease while it works"
fi
# A renewal must be tied to the state it last wrote: otherwise a delayed one can
# revive a lease another run has since taken or released.
if ! grep -Fq '{op: "test", path: "/metadata/resourceVersion", value: $rv}' "$LOCK"; then
  fail "a renewal must test the resourceVersion it last wrote"
fi
# An expired lease is never renewed back, and one about to expire is not renewed
# either: the renewal lands a request later, after another run may own it.
if ! grep -Fq 'if [ "${remaining}" -le "${LEASE_EXPIRY_MARGIN}" ]; then' "$LOCK"; then
  fail "a renewal must refuse an expired lease, with a margin"
fi
# After a failed renewal, ownership must be proven, not assumed.
if ! grep -Fq 'LEASE LOST' "$LOCK" || ! grep -Fq 'renewal failed; stopping' "$LOCK"; then
  fail "any failed renewal must stop the run"
fi
# A run that lost the lease must not clear a fence the new holder relies on.
if ! grep -Fq "LEASE_LOST=yes; exit 1" "$LOCK"; then
  fail "losing the lease must stop the run before it touches the fences"
fi
# Nor may a lost run release the lease: it is not provably the holder, and the
# next run must not start beside the fences it left up.
if ! grep -Fq '"${1:-release}" = hold' "$LOCK"; then
  fail "a lost lease must be left to expire, not released"
fi
# Holding the lease still stops the renewal: a loop left behind would renew the
# very lease the run meant to let go.
if ! grep -Fq 'lease_lock_stop_renewing' "$LOCK"; then
  fail "stopping the renewal must be separate from releasing"
fi
# An expired lease is not enough: a run that left a fence marks it on the lease,
# and the next acquisition refuses until it is gone.
if ! grep -Fq 'lease_lock_mark_fence' "$LOCK" || ! grep -Fq 'lease_lock_pending_fence' "$LOCK"; then
  fail "a fence left behind must be durable, not just a lease left to expire"
fi
if ! grep -Fq 'a previous run left a fence up' "$LOCK"; then
  fail "the next run must refuse a lease that carries a fence"
fi
# A create whose confirmation cannot be read must not hold the lock anyway.
if ! grep -Fq 'for _ in 1 2 3' "$LOCK"; then
  fail "a create must be confirmed before the run believes it holds the lock"
fi
if ! grep -Fq 'LEASE_RENEWED_RV="${state##*|}"' "$LOCK"; then
  fail "an acquired lease must seed the version the renewal tests"
fi
# The renewal interval must follow the duration: a near-equal pair expires
# before the first renewal.
if ! grep -Fq 'LEASE_RENEW_SECONDS=$((LEASE_SECONDS / 3))' "$LOCK"; then
  fail "the renewal interval must be derived from the lease duration"
fi

echo "      - checking a release cannot resurrect or steal a lease"
# Get-then-delete is a race: the release must be bound to the holder.
if ! grep -Fq '1970-01-01T00:00:00.000000Z' "$LOCK" || grep -Fq 'delete lease' "$LOCK"; then
  fail "a release must expire the lease, never delete another run's"
fi
# A renewal already in flight still tests for the old holder: the tombstone
# makes it fail instead of resurrecting a released lease.
if ! grep -Fq 'value: ("released:" + $me)' "$LOCK"; then
  fail "a release must leave a tombstone a late renewal cannot match"
fi
# A renewal stopped mid-flight can land and bump the version after the loop is
# gone: the release rereads the lease and retries rather than fail silently.
# The same read exists in mark_fence, so count the release's second one.
reread_pattern='lease_lock_state 2>/dev/null)" || state=""'
rereads="$(grep -c -F -- "${reread_pattern}" "$LOCK" || true)"
[ "${rereads:-0}" -eq 2 ] ||
  fail "a release must reread the lease when its version conflicts"
# An unreadable lease may merely be gone: the release may skip only on a
# confirmed absence, never on a failed read alone.
if ! grep -Fq 'if lease_lock_absent; then' "$LOCK"; then
  fail "a release must confirm the lease is absent before skipping it"
fi
if ! grep -Fq 'lease_lock_cleanup()' "$LOCK"; then
  fail "the caller must be able to stop the renewal and release in one call"
fi

echo "      - checking a second run says who holds the lock"
if ! grep -Fq 'held by %s; waiting up to %ss' "$LOCK"; then
  fail "a waiting run must name the holder and how long it will wait"
fi
if ! grep -Fq 'if [ "$(date +%s)" -ge "${deadline}" ]; then' "$LOCK"; then
  fail "the wait must be bounded: a CronJob cannot afford to hang"
fi
if ! grep -Fq 'LEASE_WAIT_SECONDS' "$LOCK"; then
  fail "the wait must be configurable per caller"
fi

echo "    lease lock contract is valid"
