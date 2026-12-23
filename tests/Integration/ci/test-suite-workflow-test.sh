#!/usr/bin/env bash
# CI has no cluster, so the test-suite workflow runs only the slices that need
# none — the unit suite and the integration tests without a `# requires-cluster`
# header. The parent job is the single required check, so it must fail whenever
# a slice did not pass, and never go green because one skipped.

set -euo pipefail

fail() {
  echo "TEST SUITE WORKFLOW TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the test-suite workflow"

WORKFLOW=".github/workflows/tests.yml"
MAKEFILE="Makefile"

[ -f "$WORKFLOW" ] || fail "Missing $WORKFLOW"

if ! grep -Eq '^  pull_request:' "$WORKFLOW"; then
  fail "The workflow must run on pull_request"
fi
if ! grep -Eq '^  workflow_dispatch:' "$WORKFLOW"; then
  fail "The workflow must be runnable by hand"
fi
if ! grep -Fq 'contents: read' "$WORKFLOW"; then
  fail "The workflow must hold no more than read permission on the repository"
fi

job_block() {
  awk -v job="$1" '
    $0 ~ "^  " job ":$" { found = 1; next }
    found && /^  [a-zA-Z0-9_-]+:$/ { exit }
    found { print }
  ' "$WORKFLOW"
}

unit_job="$(job_block unit)"
integration_job="$(job_block integration)"
gate_job="$(job_block test)"

echo "      - the two slices run in parallel, each against a clusterless target"
[ -n "$unit_job" ] || fail "The workflow has no unit job"
grep -Fq 'run: make ci-unit' <<<"$unit_job" ||
  fail "The unit job must run 'make ci-unit'"
if grep -Eq '^    needs:' <<<"$unit_job"; then
  fail "The unit job must not wait on another job: the slices run in parallel"
fi

[ -n "$integration_job" ] || fail "The workflow has no integration job"
grep -Fq 'run: make ci-integration' <<<"$integration_job" ||
  fail "The integration job must run 'make ci-integration'"
if grep -Eq '^    needs:' <<<"$integration_job"; then
  fail "The integration job must not wait on another job: the slices run in parallel"
fi

echo "      - the parent job gates on both slices and only passes when they passed"
[ -n "$gate_job" ] || fail "The workflow has no parent test job"
grep -Fq 'name: "test"' <<<"$gate_job" ||
  fail "The parent job must be named 'test' — it is the required check"
grep -Fq 'needs: [unit, integration]' <<<"$gate_job" ||
  fail "The parent job must need both slices"
grep -Fq 'if: always()' <<<"$gate_job" ||
  fail "The parent job must report even when a slice fails or is skipped"
for slice in unit integration; do
  grep -Fq "[ \"\${{ needs.${slice}.result }}\" = \"success\" ]" <<<"$gate_job" ||
    fail "The parent job must fail unless the ${slice} slice succeeded"
done
if grep -Eq 'continue-on-error|if: success\(\)' <<<"$gate_job"; then
  fail "The parent gate must not swallow a failed slice"
fi

echo "      - the ci-integration target skips only the tests that declare a cluster"
recipe_of() {
  awk -v target="$1" '
    $0 == target ":" { found = 1; next }
    found && /^\t/ { print; next }
    found { exit }
  ' "$MAKEFILE"
}

ci_integration_recipe="$(recipe_of ci-integration)"
[ -n "$ci_integration_recipe" ] || fail "The Makefile has no ci-integration target"
grep -Fq "grep -qE '^# requires-cluster'" <<<"$ci_integration_recipe" ||
  fail "ci-integration must skip the tests carrying a '# requires-cluster' header"
if ! grep -qE '^ci-unit:' "$MAKEFILE"; then
  fail "The Makefile has no ci-unit target"
fi

integration_recipe="$(recipe_of integration)"
if grep -Fq 'requires-cluster' <<<"$integration_recipe"; then
  fail "make integration must still run the whole suite, cluster tests included"
fi

echo "      - every cluster test declares it in the first lines"
shopt -s globstar nullglob
marked=0
for test_script in tests/Integration/**/*.sh; do
  if grep -qE '^# requires-cluster' "$test_script"; then
    marked=$((marked + 1))
    line="$(grep -nE '^# requires-cluster' "$test_script" | head -1 | cut -d: -f1)"
    if [ "$line" -gt 5 ]; then
      fail "${test_script} declares '# requires-cluster' after line 5; it belongs in the header"
    fi
  fi
done
[ "$marked" -gt 0 ] || fail "No integration test declares '# requires-cluster'"

echo "      - no unmarked test reaches for a live cluster"
# The gate cannot prove a script needs a cluster — that is what running the
# clusterless suite in CI catches — but a test that executes a live command
# must not rely on that failure alone.
for test_script in tests/Integration/**/*.sh; do
  if grep -qE '^# requires-cluster' "$test_script"; then
    continue
  fi
  # Executed live commands, not prose, greps, printed expectations or
  # assignments: those name the same strings without touching a cluster.
  live="$(grep -nE '"\$\{KUBECTL\[@\]\}"|\bkubectl[[:space:]]+--kubeconfig|\bprobe_from_pod\b|\bcurl\b.*https?://[^ ]*\.talos-cloud\.local' "$test_script" \
    | grep -vE 'grep |echo |printf |fail |cat >|KUBECTL=\(' || true)"
  if [ -n "$live" ]; then
    printf '%s\n' "$live" >&2
    fail "$test_script runs a live-cluster command but has no '# requires-cluster' header"
  fi
done

echo "    - test-suite workflow is valid"
