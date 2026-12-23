#!/usr/bin/env bash
# Every bootstrap runs right after its HelmChart is applied; the chart controller
# creates the workload asynchronously, so rollout status would fail outright.
set -euo pipefail

fail() {
  echo "WAIT FOR WORKLOAD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the workload wait shared by the bootstraps"

HELPER="src/scripts/wait-for-workload.sh"
[ -f "$HELPER" ] || fail "missing $HELPER"

echo "      - checking every chart-backed bootstrap waits before its rollout status"
wait_call() {
  local path="$1" kind="$2" name="$3"
  grep -nF -- "wait_for_workload \"\$TALOS_CLOUD_NAMESPACE\" $kind $name" "$path" | head -1 | cut -d: -f1 || true
}
for triple in \
  "src/apps/nextcloud/scripts/bootstrap.sh:deployment:nextcloud" \
  "src/apps/keycloak/scripts/bootstrap.sh:deployment:keycloak" \
  "src/apps/euro-office/scripts/bootstrap.sh:deployment:euro-office" \
  "src/apps/forgejo/scripts/register-oidc.sh:deployment:forgejo" \
  "src/apps/openbao/scripts/bootstrap.sh:statefulset:openbao"; do
  path="${triple%%:*}"
  rest="${triple#*:}"
  kind="${rest%%:*}"
  name="${rest##*:}"
  [ -f "$path" ] || fail "missing $path"
  grep -Fq '. src/scripts/wait-for-workload.sh' "$path" ||
    fail "$path must source the wait helper"
  wait_line="$(wait_call "$path" "$kind" "$name")"
  rollout_line="$(grep -nF "rollout status $kind/$name" "$path" | head -1 | cut -d: -f1 || true)"
  [ -n "$wait_line" ] || fail "$path must call wait_for_workload for $kind/$name"
  [ -n "$rollout_line" ] || fail "$path must wait for the $kind/$name rollout"
  [ "$wait_line" -lt "$rollout_line" ] ||
    fail "$path must wait for $kind/$name to exist before rollout status"
done

echo "      - checking it waits until the workload appears and gives up on time"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/kubectl" <<'STUB'
#!/usr/bin/env bash
n=$(( $(cat "$FAKE_KUBECTL_COUNT" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$FAKE_KUBECTL_COUNT"
[ "$n" -ge 3 ]
STUB
chmod +x "$tmp/kubectl"
export FAKE_KUBECTL_COUNT="$tmp/count"
KUBECTL=("$tmp/kubectl")
# shellcheck source=src/scripts/wait-for-workload.sh
. "$HELPER"
wait_for_workload talos-cloud statefulset demo 10 || fail "wait_for_workload must succeed when the workload appears"
[ "$(cat "$FAKE_KUBECTL_COUNT")" -eq 3 ] ||
  fail "wait_for_workload must poll until the workload appears"

cat > "$tmp/kubectl" <<'STUB'
#!/usr/bin/env bash
echo x >> "$FAKE_KUBECTL_COUNT"
exit 1
STUB
chmod +x "$tmp/kubectl"
if wait_for_workload talos-cloud deployment demo 1; then
  fail "wait_for_workload must fail when the workload never appears"
fi

echo "    - workload wait is valid"
