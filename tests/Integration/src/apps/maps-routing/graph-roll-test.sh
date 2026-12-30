#!/usr/bin/env bash
# The graph build swaps the current symlink on the host; a running engine keeps
# its mmap'd files, so the in-cluster CronJob rolls each Deployment when the
# graph version changes.

set -euo pipefail

fail() {
  echo "MAPS ROUTING GRAPH ROLL TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the maps-routing graph restart-on-change"

SCRIPT="src/apps/maps-routing/scripts/roll-graphs.sh"
[ -x "$SCRIPT" ] || fail "missing or not executable: $SCRIPT"

TESTDIR="$(mktemp -d)"
trap 'rm -r "$TESTDIR"' EXIT
mkdir -p "$TESTDIR/bin" "$TESTDIR/data/graphs/abcdef123456/car"
ln -s graphs/abcdef123456 "$TESTDIR/data/current"

cat >"$TESTDIR/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
case " $* " in
  *" get deployment "*)
    name=""
    prev=""
    for arg in "$@"; do
      [ "$prev" = "deployment" ] && { name="$arg"; break; }
      prev="$arg"
    done
    case "${STUB_DEPLOYMENTS:-maps-routing-car maps-routing-bicycle maps-routing-foot}" in
      *"$name"*) ;;
      *) echo "Error from server (NotFound): deployments.apps \"$name\" not found" >&2; exit 1 ;;
    esac
    case " $* " in
      *" -o json "*)
        json="${STUB_DEPLOYMENT_JSON:-}"
        if [ -z "$json" ]; then
          json="{\"metadata\":{\"name\":\"${name}\"},\"spec\":{\"template\":{\"metadata\":{\"annotations\":{}}}}}"
        fi
        printf '%s' "$json"
        ;;
      *)
        printf 'deployment.apps/%s\n' "$name"
        ;;
    esac
    ;;
  *" patch deployment "*)
    for arg in "$@"; do
      case "$arg" in
        *talos-cloud-graph-version*) printf '%s\n' "$arg" >> "$STUB_PATCHES" ;;
      esac
    done
    ;;
  *" rollout status "*)
    if [ -n "${STUB_ROLLOUT_FAIL:-}" ] && [[ "$*" == *"${STUB_ROLLOUT_FAIL}"* ]]; then
      echo "error: deployment \"${STUB_ROLLOUT_FAIL}\" exceeded its progress deadline" >&2
      exit 1
    fi
    ;;
esac
exit 0
STUB
chmod +x "$TESTDIR/bin/kubectl"

run_roll() {
  : >"$TESTDIR/log"
  : >"$TESTDIR/patches"
  PATH="$TESTDIR/bin:$PATH" \
    STUB_LOG="$TESTDIR/log" STUB_PATCHES="$TESTDIR/patches" \
    TALOS_CLOUD_NAMESPACE=talos-cloud \
    MAPS_ROUTING_DATA_DIR="${CASE_DATA_DIR:-$TESTDIR/data}" \
    STUB_DEPLOYMENTS="${CASE_DEPLOYMENTS:-maps-routing-car maps-routing-bicycle maps-routing-foot}" \
    STUB_DEPLOYMENT_JSON="${CASE_DEPLOYMENT_JSON:-}" \
    STUB_ROLLOUT_FAIL="${CASE_ROLLOUT_FAIL:-}" \
    bash "$SCRIPT" >"$TESTDIR/out" 2>&1
}

echo "      - checking a rebuilt graph rolls the three engines"
run_roll || fail "the roll should succeed with a current graph link: $(cat "$TESTDIR/out")"
[ "$(grep -Fc 'graphs/abcdef123456' "$TESTDIR/patches")" -eq 3 ] ||
  fail "all three engines must be patched with the current graph version"
[ "$(grep -Fc 'rollout status' "$TESTDIR/log")" -ge 3 ] ||
  fail "each engine must wait for its rollout to become ready"

echo "      - checking an unchanged graph version does not roll"
CASE_DEPLOYMENT_JSON='{"metadata":{"name":"maps-routing-car"},"spec":{"template":{"metadata":{"annotations":{"talos-cloud-graph-version":"graphs/abcdef123456"}}}}}' \
  run_roll || fail "the roll should succeed when the version is unchanged: $(cat "$TESTDIR/out")"
if [ -s "$TESTDIR/patches" ]; then
  fail "engines already on the current version must not be patched"
fi

echo "      - checking a missing Deployment is skipped"
CASE_DEPLOYMENTS="maps-routing-car" run_roll ||
  fail "a missing engine must not fail the roll"
[ "$(grep -Fc 'graphs/abcdef123456' "$TESTDIR/patches")" -eq 1 ] ||
  fail "only the present engine must be patched"

echo "      - checking a failing rollout fails the Job"
if CASE_ROLLOUT_FAIL=maps-routing-car run_roll; then
  fail "a rollout that does not become ready must fail the Job"
fi
grep -Fq 'Maps routing graph roll: maps-routing-car did not become ready' "$TESTDIR/out" ||
  fail "the Job must name the engine that did not become ready"

echo "      - checking a missing current graph link fails"
mkdir -p "$TESTDIR/empty"
if CASE_DATA_DIR="$TESTDIR/empty" run_roll; then
  fail "a missing current graph link must fail"
fi
grep -Fq 'Maps routing graph roll: no current graph link' "$TESTDIR/out" ||
  fail "the Job must say the current graph link is missing"

echo "      - checking the CronJob is wired into the local maps-routing overlay"
OVERLAY="gitops/local/manifests/talos-cloud/maps-routing"
[ -f "$OVERLAY/graph-roll-cronjob.yaml" ] || fail "missing $OVERLAY/graph-roll-cronjob.yaml"
[ -f "$OVERLAY/graph-roll-rbac.yaml" ] || fail "missing $OVERLAY/graph-roll-rbac.yaml"
grep -Fq 'graph-roll-cronjob.yaml' "$OVERLAY/kustomization.yaml" ||
  fail "the maps-routing overlay must run the graph roll CronJob"
grep -Fq 'graph-roll-rbac.yaml' "$OVERLAY/kustomization.yaml" ||
  fail "the maps-routing overlay must carry the graph roll RBAC"
grep -Fq 'roll-graphs.sh' "$OVERLAY/kustomization.yaml" ||
  fail "the maps-routing overlay must generate the graph roll script ConfigMap"
grep -Fq 'kind: CronJob' "$OVERLAY/graph-roll-cronjob.yaml" ||
  fail "the graph roll must be a CronJob (a PostSync hook skips graph-only rebuilds)"
grep -Fq 'claimName: maps-routing-data-pvc' "$OVERLAY/graph-roll-cronjob.yaml" ||
  fail "the graph roll must mount the maps-routing data claim"
grep -Fq 'name: maps-routing-graph-roll' "$OVERLAY/graph-roll-cronjob.yaml" ||
  fail "the CronJob must run under its own label, not the maps-routing policy selector"
if sed -n '/^      template:/,$p' "$OVERLAY/graph-roll-cronjob.yaml" |
  grep -Eq '^[[:space:]]+app\.kubernetes\.io/name: maps-routing[[:space:]]*$'; then
  fail "the CronJob pod must not carry the maps-routing policy label"
fi
grep -Fq 'name: maps-routing-graph-roll' "$OVERLAY/graph-roll-rbac.yaml" ||
  fail "the RBAC must name the graph roll ServiceAccount"
grep -Fq 'resources: ["deployments"]' "$OVERLAY/graph-roll-rbac.yaml" &&
  grep -Fq '"patch"' "$OVERLAY/graph-roll-rbac.yaml" ||
  fail "the graph roll RBAC must allow patching the engine Deployments"
grep -Fq 'talos-cloud-graph-version' src/scripts/local-bootstrap.sh &&
  grep -Fq 'RespectIgnoreDifferences=true' src/scripts/local-bootstrap.sh &&
  grep -Fq 'talos-cloud-graph-version' src/platform/tofu/env/argocd/main.tf ||
  fail "the ApplicationSets must ignore the runtime graph-version annotation"

echo "    - the maps-routing graph restart-on-change is valid"
