#!/usr/bin/env bash
# TALOS_CLOUD_PROJECT_ROOT is baked into PersistentVolume hostPaths, and a PV's
# hostPath is immutable: the main checkout and every linked worktree must
# resolve it to the same directory, or the second apply dies on the PV the
# first one already created.

set -euo pipefail

fail() {
  echo "PROJECT ROOT TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the project root derivation"

MAKEFILE="$(pwd)/Makefile"
[ -f "$MAKEFILE" ] || fail "missing $MAKEFILE"
command -v git >/dev/null 2>&1 || fail "git is required"

# -f names the file under test: HEAD may lack it. The outer make exports the
# root it computed, so the nested one starts from a clean environment.
project_root_of() {
  local dir="$1"
  shift
  env -u TALOS_CLOUD_PROJECT_ROOT -u TALOS_CLOUD_GIT_COMMON_DIR \
    make -s --no-print-directory -C "$dir" -f "$MAKEFILE" "$@" \
    --eval='print-project-root: ; @printf "%s\n" "$(TALOS_CLOUD_PROJECT_ROOT)"' \
    print-project-root
}

echo "      - checking the Makefile derives the root through git, not the shell"
grep -Fq 'git rev-parse --git-common-dir' "$MAKEFILE" ||
  fail "TALOS_CLOUD_PROJECT_ROOT must come from git's common dir"
grep -Eq '^[[:space:]]*TALOS_CLOUD_PROJECT_ROOT[[:space:]]*\?=.*TALOS_CLOUD_GIT_COMMON_DIR' "$MAKEFILE" ||
  fail "the root must fall through the git common dir, not the shell"

echo "      - checking the invoking checkout resolves to the common root"
expected="$(cd "$(dirname "$(git rev-parse --git-common-dir)")" && pwd)"
main_root="$(project_root_of "$PWD")"
[ "$main_root" = "$expected" ] ||
  fail "resolved ${main_root}, expected the common root ${expected}"

echo "      - checking a linked worktree agrees with it"
tmp="$(mktemp -d)"
worktree="${tmp}/worktree"
cleanup() {
  git worktree remove --force "$worktree" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT
git worktree add --quiet --detach "$worktree" HEAD ||
  fail "could not create a linked worktree"

worktree_root="$(project_root_of "$worktree")"
[ "$worktree_root" = "$main_root" ] ||
  fail "a worktree resolved ${worktree_root}, but every checkout must agree on ${main_root}"
[ "$worktree_root" != "$(cd "$worktree" && pwd)" ] ||
  fail "a worktree must never use its own storage as the project root"

echo "      - checking a checkout outside git falls back to its directory"
outside="${tmp}/outside"
mkdir -p "$outside"
cp .env.dist "$outside/.env.dist"
fallback="$(project_root_of "$outside")"
[ "$fallback" = "$(cd "$outside" && pwd -P)" ] ||
  fail "outside git the root must be the working directory, got ${fallback}"

echo "      - checking an explicit root still wins"
override="$(project_root_of "$worktree" TALOS_CLOUD_PROJECT_ROOT=/custom/root)"
[ "$override" = "/custom/root" ] ||
  fail "an explicit TALOS_CLOUD_PROJECT_ROOT must win, got ${override}"

echo "    project root derivation is valid"
