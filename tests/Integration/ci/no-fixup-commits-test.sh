#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "NO FIXUP COMMITS WORKFLOW TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the no-fixup commits workflow"

WORKFLOW=".github/workflows/no_fixup_commits.yml"

if [ ! -f "$WORKFLOW" ]; then
  fail "Missing $WORKFLOW"
fi

workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT

guard="$workdir/guard.sh"
awk '/^          # A failed git log must fail the job/{found=1} found{sub(/^          /,""); print}' "$WORKFLOW" > "$guard"

if [ ! -s "$guard" ]; then
  fail "Could not extract the guard script from $WORKFLOW"
fi

echo "      - the guard must not suppress its own matches"
if grep -Eq 'grep -q|grep --quiet' "$guard"; then
  fail "The guard uses grep -q: it prints nothing, so a fixup is never reported"
fi

repo="$workdir/repo"

git init -q --bare "$workdir/remote.git"
git init -q -b main "$repo"
git -C "$repo" config user.name "talos-cloud test"
git -C "$repo" config user.email "test@talos-cloud.local"
git -C "$repo" commit -q --allow-empty -m "feat: base"
git -C "$repo" remote add origin "$workdir/remote.git"
git -C "$repo" push -q -u origin main
git -C "$repo" tag base-ref

run_guard() {
  (cd "$repo" && BASE="$1" bash -e "$guard" >/dev/null 2>&1)
}

echo "      - a branch with no fixup commit passes"
git -C "$repo" commit -q --allow-empty -m "feat: real work"
if ! run_guard main; then
  fail "A branch with no fixup commit must pass"
fi

echo "      - a fixup! marker in the body is prose, not a commit"
git -C "$repo" reset -q --hard base-ref
git -C "$repo" commit -q --allow-empty -m "docs: explain fixups" -m "fixup! is prose here"
if ! run_guard main; then
  fail "A fixup! marker in a commit body must not fail the guard"
fi

for marker in fixup squash amend; do
  echo "      - a ${marker}! commit fails the guard"
  git -C "$repo" reset -q --hard base-ref
  git -C "$repo" commit -q --allow-empty -m "${marker}! feat: base"
  if run_guard main; then
    fail "A ${marker}! commit must fail the guard"
  fi
done

echo "      - an unresolvable base ref fails the guard instead of passing"
git -C "$repo" reset -q --hard base-ref
if run_guard "no-such-branch"; then
  fail "An unresolvable base ref must fail the guard, not pass it"
fi

echo "    - the no-fixup commits workflow is valid"
