#!/usr/bin/env bash
# `make qa <branch>` puts the branch on the main checkout and waits for the site.
#
# The interesting half is the state it has to get through — a branch still held by
# a linked worktree, a dirty worktree it must refuse — so that half is exercised
# for real in a scratch repository. The cluster-facing steps are checked as a
# contract: what they run, and in which order.

set -euo pipefail

fail() {
    echo "QA BRANCH TEST FAILED: $1" >&2
    exit 1
}

echo "    - validating the qa target contract"

MAKEFILE="Makefile"
SCRIPT="src/scripts/qa-branch.sh"

[ -f "$MAKEFILE" ] || fail "missing $MAKEFILE"
[ -f "$SCRIPT" ] || fail "missing $SCRIPT"
[ -x "$SCRIPT" ] || fail "$SCRIPT must be executable"
bash -n "$SCRIPT" || fail "$SCRIPT does not parse"

echo "      - checking the make target wires the branch through"
grep -Fq 'qa:' "$MAKEFILE" || fail "the Makefile must offer a qa target"
grep -Fq 'src/scripts/qa-branch.sh' "$MAKEFILE" ||
    fail "qa must delegate to src/scripts/qa-branch.sh"
grep -Fq 'BRANCH' "$MAKEFILE" || fail "qa must accept BRANCH=<branch>"
grep -Fq 'MAKECMDGOALS' "$MAKEFILE" ||
    fail "qa must accept the branch as a goal: make qa <branch>"

echo "      - checking it refuses to guess a branch"
if out="$(bash "$SCRIPT" 2>&1)"; then
    fail "the script must refuse to run without a branch"
fi
case "$out" in
    *usage*) ;;
    *) fail "the refusal must say how to call it, got: $out" ;;
esac

echo "      - checking the steps run in the order that makes them correct"
line_of() { grep -nF -- "$1" "$SCRIPT" | head -1 | cut -d: -f1 || true; }
release="$(line_of 'worktree remove')"
checkout="$(line_of 'checkout --quiet')"
image="$(line_of 'build-image.sh')"
publish="$(line_of 'publish-platform-site.sh')"
wait="$(line_of 'waiting for')"

for step in "$release" "$checkout" "$image" "$publish" "$wait"; do
    [ -n "$step" ] || fail "the script is missing one of its steps"
done
[ "$release" -lt "$checkout" ] || fail "the worktree must be released before the checkout"
[ "$checkout" -lt "$image" ] || fail "the branch must be checked out before its code is built"
[ "$image" -lt "$publish" ] || fail "the image must be rebuilt before the site is published"
[ "$publish" -lt "$wait" ] || fail "the page is published before the wait can succeed"

echo "      - checking the rebuild is decided from the branch"
grep -Fq 'diff --name-only "$recorded" HEAD -- src/apps' "$SCRIPT" ||
    fail "the apps to apply must come from what the branch changed"
grep -Fq 'rollout status' "$SCRIPT" ||
    fail "the rebuilt image needs a rollout that has finished"

echo "      - checking the readiness gate compares the whole page"
grep -Fq 'sha256sum "$1"' "$SCRIPT" || fail "the gate must hash the served page itself"
grep -Fq 'shasum -a 256' "$SCRIPT" || fail "the gate needs a portable hash"

echo "      - checking the branch never reaches the shell as syntax"
grep -Fq 'export QA_BRANCH' "$MAKEFILE" ||
    fail "the branch must be exported, not substituted into the recipe"

echo "      - checking the main checkout is the project root"
grep -Fq 'export KOSMOS_PROJECT_ROOT="$ROOT"' "$SCRIPT" ||
    fail "an invoking worktree must not lend its project root to the apply"

echo "      - checking a modified site source is not published"
grep -Fq 'status --porcelain -- src/apps/sites src/design-system' "$SCRIPT" ||
    fail "uncommitted sites-app sources must block the build and the publish"

echo "      - checking the cluster's own configuration is used"
grep -Fq '. "${ROOT}/.env"' "$SCRIPT" || fail "the main checkout's .env must be loaded"
grep -Fq 'server-image' "$SCRIPT" || fail "the deployed image must be recorded and compared"

echo "      - checking the expected page is the one the service builds"
grep -Fq 'PUBLISH_WORK' "$SCRIPT" ||
    fail "the fingerprint must come from the published tree, not this checkout"

echo "      - checking a branch named like a target is refused"
grep -Fq 'PROJECT_TARGETS' "$MAKEFILE" || fail "targets must be a list qa can check against"
if make -n qa reset >/dev/null 2>&1; then
    fail "make qa reset must be refused — the real reset would purge the cluster"
fi
make -n qa fix/qa-demo >/dev/null 2>&1 || fail "make qa <branch> must still expand"

echo "      - checking a restart never deploys another branch's image"
build_at="$(grep -nF 'building the ${app} image' "$SCRIPT" | head -1 | cut -d: -f1 || true)"
apply_at="$(grep -nF 'applying ${app}' "$SCRIPT" | head -1 | cut -d: -f1 || true)"
[ -n "$build_at" ] && [ -n "$apply_at" ] ||
    fail "each changed app must build its image and then be applied"
[ "$build_at" -lt "$apply_at" ] ||
    fail "an app's image must be built before that app is applied"
grep -Fq 'grep -qx sites' "$SCRIPT" ||
    fail "only a site that was applied may be restarted"

echo "      - checking a workload the branch dropped is removed"
grep -Fq 'app.kubernetes.io/name=sites-sync' "$SCRIPT" ||
    fail "qa must remove every resource its manifests no longer define"
if ! grep -Fq 'k8s/sync.yaml' "$SCRIPT"; then
    fail "the removal must be decided from the branch's own manifests"
fi

echo "      - checking the branch is released from a worktree, and a dirty one refused"
sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT

git init -q -b main "$sandbox/main"
git -C "$sandbox/main" config user.email qa@example.com
git -C "$sandbox/main" config user.name QA
echo one >"$sandbox/main/file.txt"
git -C "$sandbox/main" add file.txt
git -C "$sandbox/main" commit -qm one

for branch in fix/qa-demo fix/qa-dirty; do
    git -C "$sandbox/main" checkout -q -b "$branch"
    echo "$branch" >>"$sandbox/main/file.txt"
    git -C "$sandbox/main" commit -qam "$branch"
    git -C "$sandbox/main" checkout -q main
done

script_dir="$sandbox/main/src/scripts"
mkdir -p "$script_dir"
cp "$SCRIPT" "$script_dir/qa-branch.sh"

git -C "$sandbox/main" worktree add -q "$sandbox/dirty" fix/qa-dirty
echo uncommitted >"$sandbox/dirty/file.txt"
if QA_NO_DEPLOY=1 bash "$script_dir/qa-branch.sh" fix/qa-dirty >"$sandbox/refused" 2>&1; then
    fail "a worktree with uncommitted changes must not be removed"
fi
[ -d "$sandbox/dirty" ] || fail "the dirty worktree must be left in place"
grep -Fq 'commit or discard' "$sandbox/refused" ||
    fail "the refusal must say what to do with the dirty worktree"
git -C "$sandbox/main" worktree remove --force "$sandbox/dirty"

git -C "$sandbox/main" worktree add -q "$sandbox/wt" fix/qa-demo
QA_NO_DEPLOY=1 bash "$script_dir/qa-branch.sh" fix/qa-demo >"$sandbox/out" 2>&1 ||
    fail "the script failed in the sandbox: $(cat "$sandbox/out")"
[ ! -d "$sandbox/wt" ] || fail "the worktree holding the branch must be released"
[ "$(git -C "$sandbox/main" branch --show-current)" = "fix/qa-demo" ] ||
    fail "the branch must be checked out on the main checkout"

QA_NO_DEPLOY=1 bash "$script_dir/qa-branch.sh" fix/qa-demo >"$sandbox/again" 2>&1 ||
    fail "a second run must be harmless: $(cat "$sandbox/again")"
grep -Fq 'already checked out' "$sandbox/again" ||
    fail "a branch already on the main checkout must be recognised"

echo "    qa target contract is valid"
