#!/usr/bin/env bash
# requires-cluster: applies the shipped AppProject guard and probes it
# The backup ServiceAccount holds get and patch on AppProject default; RBAC
# cannot limit that patch to one field, so the manifest's
# ValidatingAdmissionPolicy is the field-level half of the grant. Only a live
# API server shows it admits the account's own sync window, refuses every other
# field change and every other window's change, and leaves other callers
# alone. Every AppProject patch below is a server-side dry run; only a
# throwaway test AppProject is created, and removed again on exit.

set -euo pipefail

fail() {
  echo "ARGOCD SYNC WINDOW RBAC TEST FAILED: $1" >&2
  exit 1
}

KUBECTL=(kubectl --kubeconfig ".kube/config")
MANIFEST="src/apps/argocd/k8s/backup-sync-window.yaml"
[ -f "$MANIFEST" ] || fail "missing $MANIFEST"

TEST_NAME="backup-sync-window-only-test-$$"
TEST_PROJECT="backup-sync-window-guard-test-$$"
BACKUP_AS=(--as=system:serviceaccount:talos-cloud:backup)

cleanup() {
  "${KUBECTL[@]}" -n argocd delete appproject "$TEST_PROJECT" \
    --ignore-not-found >/dev/null 2>&1 || true
  "${KUBECTL[@]}" -n argocd delete role "$TEST_PROJECT" \
    --ignore-not-found >/dev/null 2>&1 || true
  "${KUBECTL[@]}" -n argocd delete rolebinding "$TEST_PROJECT" \
    --ignore-not-found >/dev/null 2>&1 || true
  "${KUBECTL[@]}" delete validatingadmissionpolicybinding "$TEST_NAME" \
    --ignore-not-found >/dev/null 2>&1 || true
  "${KUBECTL[@]}" delete validatingadmissionpolicy "$TEST_NAME" \
    --ignore-not-found >/dev/null 2>&1 || true
}
trap cleanup EXIT

# The shipped manifest under a name only this run owns for the policy and its
# binding, so the probe never touches a live policy. The Role and RoleBinding
# go in as shipped: the backup ServiceAccount needs its RBAC to reach
# admission at all.
manifest="$(sed "s/backup-sync-window-only/${TEST_NAME}/g" "$MANIFEST")"
printf '%s\n' "${manifest}" | "${KUBECTL[@]}" apply -f - >/dev/null ||
  fail "could not apply the test copy of the AppProject guard"

# The API server compiles a policy asynchronously: wait until it reports an
# observed generation before trusting an admitted probe as its answer.
observed=0
for _ in $(seq 1 30); do
  observed="$("${KUBECTL[@]}" get validatingadmissionpolicy "$TEST_NAME" \
    -o jsonpath='{.status.observedGeneration}' 2>/dev/null || echo 0)"
  [ "${observed:-0}" -ge 1 ] && break
  sleep 1
done
[ "${observed:-0}" -ge 1 ] || fail "the test policy was never observed by the API server"

probe_admitted() { # <project> <json-patch> <what>
  local out
  if ! out="$("${KUBECTL[@]}" "${BACKUP_AS[@]}" -n argocd patch appproject "$1" \
    --type merge --dry-run=server -p "$2" 2>&1)"; then
    fail "$3: ${out}"
  fi
}

probe_denied() { # <project> <json-patch>
  local attempt out
  # The first requests can land before the compiled policy is live: retry
  # until it answers, then require the refusal to name what is allowed.
  for attempt in $(seq 1 15); do
    if ! out="$("${KUBECTL[@]}" "${BACKUP_AS[@]}" -n argocd patch appproject "$1" \
      --type merge --dry-run=server -p "$2" 2>&1)"; then
      grep -Fq 'may change only spec.syncWindows' <<<"${out}" ||
        fail "the refusal must name what the backup ServiceAccount may change: ${out}"
      return 0
    fi
    sleep 1
  done
  fail "the backup ServiceAccount could change more than its own sync window: $2"
}

echo "    - probing the AppProject guard on the backup ServiceAccount"

echo "      - checking the sync window patch is admitted"
probe_admitted default \
  '{"spec":{"syncWindows":[{"kind":"deny","schedule":"* * * * *","duration":"1h","applications":["*"],"timeZone":"UTC","manualSync":false,"description":"platform-lock:test"}]}}' \
  "the backup ServiceAccount must be allowed to set its own deny sync window"

echo "      - checking any other spec field is refused"
probe_denied default '{"spec":{"sourceRepos":["https://example.invalid/repo.git"]}}'
probe_denied default '{"spec":{"destinations":[{"namespace":"default","server":"https://kubernetes.default.svc"}]}}'
probe_denied default '{"spec":{"roles":[{"name":"escalate","policies":["*"]}]}}'

echo "      - checking other callers are not constrained"
if ! out="$("${KUBECTL[@]}" -n argocd patch appproject default \
  --type merge --dry-run=server \
  -p '{"spec":{"description":"policy probe"}}' 2>&1)"; then
  fail "the guard must constrain only the backup ServiceAccount: ${out}"
fi

echo "      - checking an operator's window survives the backup account's patch"
# A throwaway AppProject carrying an operator's deny window, with RBAC for the
# backup ServiceAccount, so the list rules are probed without touching default.
cat <<YAML | "${KUBECTL[@]}" apply -f - >/dev/null ||
apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata:
  name: ${TEST_PROJECT}
  namespace: argocd
spec:
  sourceRepos: ["*"]
  destinations:
    - namespace: talos-cloud
      server: https://kubernetes.default.svc
  syncWindows:
    - kind: deny
      schedule: "0 22 * * *"
      duration: 1h
      applications: ["*"]
      manualSync: true
      description: change freeze
    - kind: deny
      schedule: "* * * * *"
      duration: 1h
      applications: ["*"]
      timeZone: UTC
      manualSync: false
      description: platform-lock:stale-run
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: ${TEST_PROJECT}
  namespace: argocd
rules:
  - apiGroups: ["argoproj.io"]
    resources: ["appprojects"]
    resourceNames: ["${TEST_PROJECT}"]
    verbs: ["get", "patch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: ${TEST_PROJECT}
  namespace: argocd
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: ${TEST_PROJECT}
subjects:
  - kind: ServiceAccount
    name: backup
    namespace: talos-cloud
YAML
  fail "could not create the throwaway AppProject for the probe"

operator_window="$("${KUBECTL[@]}" -n argocd get appproject "${TEST_PROJECT}" -o json |
  jq -c '.spec.syncWindows[] | select(.description == "change freeze")')"
[ -n "${operator_window}" ] ||
  fail "the throwaway AppProject has no operator window to probe"

own_window='{"kind":"deny","schedule":"* * * * *","duration":"1h","applications":["*"],"timeZone":"UTC","manualSync":false,"description":"platform-lock:test"}'
allow_window='{"kind":"allow","schedule":"* * * * *","duration":"1h","applications":["*"],"timeZone":"UTC","manualSync":false,"description":"platform-lock:test"}'
other_window='{"kind":"deny","schedule":"* * * * *","duration":"1h","applications":["*"],"timeZone":"UTC","manualSync":false,"description":"second freeze"}'
odd_window='{"kind":"deny","schedule":"0 22 * * *","duration":"1h","applications":["*"],"timeZone":"UTC","manualSync":false,"description":"platform-lock:test"}'
extra_window='{"kind":"deny","schedule":"* * * * *","duration":"1h","applications":["*"],"timeZone":"UTC","manualSync":false,"description":"platform-lock:test","syncOverrun":true}'

# Adding its own deny window beside the operator's may also drop the stale
# platform-lock window the test project carries.
probe_admitted "${TEST_PROJECT}" \
  "$(jq -nc --argjson op "${operator_window}" --argjson own "${own_window}" \
    '{spec: {syncWindows: [$op, $own]}}')" \
  "the backup ServiceAccount must be allowed to add its deny window beside the operator's"
probe_denied "${TEST_PROJECT}" '{"spec":{"syncWindows":[]}}'
probe_denied "${TEST_PROJECT}" \
  "$(jq -nc --argjson op "${operator_window}" --argjson allow "${allow_window}" \
    '{spec: {syncWindows: [$op, $allow]}}')"
probe_denied "${TEST_PROJECT}" \
  "$(jq -nc --argjson op "${operator_window}" --argjson other "${other_window}" \
    '{spec: {syncWindows: [$op, $other]}}')"
probe_denied "${TEST_PROJECT}" \
  "$(jq -nc --argjson op "${operator_window}" --argjson odd "${odd_window}" \
    '{spec: {syncWindows: [$op, $odd]}}')"
probe_denied "${TEST_PROJECT}" \
  "$(jq -nc --argjson op "${operator_window}" --argjson extra "${extra_window}" \
    '{spec: {syncWindows: [$op, $extra]}}')"

echo "    - the AppProject guard admits only the backup account's own deny window"
