#!/usr/bin/env bash
# `make e2e FILE=<path>` runs the one spec named, whatever shape the path has:
# resolving the relative path after `cd tests/e2e` finds nothing and hands
# Playwright an empty filter, which silently runs the whole suite.

set -euo pipefail

fail() {
  echo "E2E FILE TARGET TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the e2e FILE filter resolves from the repository root"

MAKEFILE_PATH="Makefile"
[ -f "$MAKEFILE_PATH" ] || fail "missing $MAKEFILE_PATH"

sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT
mkdir -p "$sandbox/bin"
cat >"$sandbox/bin/npx" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$STUB_ARGS"
STUB
chmod +x "$sandbox/bin/npx"

run_e2e() {
    : >"$sandbox/args"
    env PATH="$sandbox/bin:$PATH" STUB_ARGS="$sandbox/args" \
        make --no-print-directory e2e FILE="$1" >"$sandbox/out" 2>&1
}

# A path relative to the repository root, and one relative to tests/e2e.
for file in "tests/e2e/specs/member.spec.js" "specs/member.spec.js"; do
    run_e2e "$file" || fail "make e2e FILE=$file failed: $(cat "$sandbox/out")"
    args="$(tr '\n' ' ' <"$sandbox/args")"
    [ "$args" = "playwright test specs/member.spec.js " ] ||
        fail "FILE=$file must run only specs/member.spec.js, got: $args"
done

# A file outside tests/e2e is refused, not turned into an empty filter — and the
# `tests/e2e/$(FILE)` candidate must not let a `../` path through.
for outside in "Makefile" "../../Makefile" "tests/e2e/../../Makefile"; do
    if run_e2e "$outside"; then
        fail "FILE=$outside resolves outside tests/e2e and must be refused"
    fi
    grep -Fq 'outside tests/e2e' "$sandbox/out" ||
        fail "the outside-tests/e2e refusal must name the rule, got: $(cat "$sandbox/out")"
done

echo "    - e2e FILE filter is valid"
