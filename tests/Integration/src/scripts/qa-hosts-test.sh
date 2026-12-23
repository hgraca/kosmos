#!/usr/bin/env bash
# The realm URLs a branch instance needs. The case that matters is the one where
# no instance is up: the list is empty, and the seed has to carry on.
set -euo pipefail

fail() {
    echo "QA HOSTS TEST FAILED: $1" >&2
    exit 1
}

echo "    - validating branch instance URLs"

HOSTS="src/scripts/qa-hosts.sh"
[ -x "$HOSTS" ] || fail "missing or not executable: $HOSTS"
bash -n "$HOSTS" || fail "$HOSTS does not parse"

echo "      - checking no instance is a list that ends cleanly"
for kind in admin login logout; do
    if ! out="$(printf '%s\n' "" | "$HOSTS" "$kind")"; then
        fail "an empty instance list must not fail the seed (${kind})"
    fi
    [ -z "$out" ] || fail "an empty instance list must produce no URL, got: $out"
    if ! printf '' | "$HOSTS" "$kind" >/dev/null; then
        fail "no input at all must not fail either (${kind})"
    fi
done

echo "      - checking each instance gets its own URLs"
admin="$(printf 'feat-a\nfeat-b\n' | "$HOSTS" admin)"
login="$(printf 'feat-a\nfeat-b\n' | "$HOSTS" login)"
logout="$(printf 'feat-a\nfeat-b\n' | "$HOSTS" logout)"
[ "$(printf '%s\n' "$admin" | grep -c "^https://feat-a.talos-cloud.local/admin/auth/callback")" -eq 1 ] ||
    fail "a CMS callback per instance"
[ "$(printf '%s\n' "$admin" | grep -c "^https://www.feat-a.talos-cloud.local/admin/auth/callback")" -eq 1 ] ||
    fail "the www alias is a host the portal answers on, and must be allowed too"
[ "$(printf '%s\n' "$admin" | grep -c "feat-b.talos-cloud.local")" -eq 2 ] ||
    fail "both aliases per instance"
[ "$(printf '%s\n' "$login" | grep -c "login/callback")" -eq 4 ] || fail "a portal callback per host"
[ "$(printf '%s\n' "$logout" | grep -c "talos-cloud.local/$")" -eq 4 ] || fail "a logout URL per host"

echo "      - checking a blank line in the list adds nothing"
mixed="$(printf 'feat-a\n\nfeat-b\n' | "$HOSTS" logout)"
[ "$(printf '%s\n' "$mixed" | grep -c .)" -eq 4 ] || fail "a blank line must not become a host"

echo "      - checking it refuses an unknown kind"
if "$HOSTS" nonsense </dev/null >/dev/null 2>&1; then
    fail "an unknown URL kind must be refused"
fi

echo "    branch instance URLs are valid"
