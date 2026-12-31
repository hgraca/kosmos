#!/usr/bin/env bash
# Pausing Argo CD's automated sync is one deny sync window on the default
# AppProject, carrying the lease holder's description so a stale window from a
# killed run is reclaimed and a resume never removes another holder's. This
# runs the helper against a stubbed API, so the window it writes and the edits
# it makes are read from the patches it sends, not from a grep over the source.

set -euo pipefail

fail() {
  echo "GITOPS SYNC TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the Argo CD auto-sync pause"

HELPER="src/scripts/gitops-sync.sh"
[ -f "$HELPER" ] || fail "missing $HELPER"
bash -n "$HELPER" || fail "$HELPER does not parse"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cat >"$work/harness.sh" <<'HARNESS'
# Runs one pause/resume scene against a stubbed kubectl that holds the project
# document on disk, applies merge patches the way the API does (resourceVersion
# precondition, null deletes), and logs every call and patch.
set -uo pipefail

HELPER="$1"
scene="$2"
PROJECT="${WORK}/project.json"
CALLS="${WORK}/calls"
PATCHES="${WORK}/patches"

kubectl() {
  printf '%s\n' "$*" >>"${CALLS}"
  local sub="" ns="" name="" payload=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -n) ns="$2"; shift 2 ;;
      -o | --type) shift 2 ;;
      get | patch) sub="$1"; shift ;;
      appproject) name="$2"; shift 2 ;;
      -p) payload="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  [ "${ns}" = argocd ] || { echo "stub: wrong namespace ${ns}" >&2; return 1; }
  [ "${name}" = default ] || { echo "stub: wrong project ${name}" >&2; return 1; }
  case "${sub}" in
    get)
      case "${GET_MODE:-ok}" in
        absent) printf 'Error from server (NotFound): appprojects.argoproj.io "default" not found\n' >&2; return 1 ;;
        no-crd) printf "error: the server doesn't have a resource type \"appprojects\"\n" >&2; return 1 ;;
        no-kind) printf 'error: no matches for kind "AppProject" in version "argoproj.io/v1alpha1"\n' >&2; return 1 ;;
        error) printf 'Error from server (Forbidden): appprojects.argoproj.io "default" is forbidden\n' >&2; return 1 ;;
      esac
      cat "${PROJECT}"
      ;;
    patch)
      printf '%s\n' "${payload}" >>"${PATCHES}"
      local current want got next
      current="$(cat "${PROJECT}")"
      want="$(jq -r '.metadata.resourceVersion' <<<"${current}")"
      got="$(jq -r '.metadata.resourceVersion // empty' <<<"${payload}" 2>/dev/null)"
      if [ "${CONFLICT_FIRST:-0}" = 1 ] && [ ! -e "${WORK}/conflicted" ]; then
        : >"${WORK}/conflicted"
        jq '.metadata.resourceVersion = ((.metadata.resourceVersion | tonumber) + 1 | tostring)' <<<"${current}" >"${PROJECT}"
        return 1
      fi
      [ -n "${got}" ] && [ "${got}" = "${want}" ] ||
        { echo "stub: patch without the current resourceVersion (${got} vs ${want})" >&2; return 1; }
      next="$(jq --argjson patch "${payload}" '
        if ($patch.spec | has("syncWindows")) then
          if $patch.spec.syncWindows == null then del(.spec.syncWindows)
          else .spec.syncWindows = $patch.spec.syncWindows
          end
        else . end
        | .metadata.resourceVersion = ((.metadata.resourceVersion | tonumber) + 1 | tostring)
      ' <<<"${current}")" || return 1
      printf '%s\n' "${next}" >"${PROJECT}"
      ;;
    *) echo "stub: unexpected kubectl ${sub}" >&2; return 1 ;;
  esac
}

KUBECTL=(kubectl)
LEASE_HOLDER="${HOLDER:-run-A}"
# shellcheck source=src/scripts/gitops-sync.sh
. "${HELPER}"

case "${scene}" in
  pause)
    gitops_sync_pause || exit 1
    echo "PAUSED=${GITOPS_SYNC_PAUSED}"
    ;;
  pause-twice)
    gitops_sync_pause || exit 1
    cp "${PROJECT}" "${WORK}/after-first.json"
    gitops_sync_pause || exit 1
    echo "PAUSED=${GITOPS_SYNC_PAUSED}"
    ;;
  pause-rc)
    rc=0
    gitops_sync_pause || rc=$?
    echo "RC=${rc} PAUSED=${GITOPS_SYNC_PAUSED}"
    ;;
  pause-resume)
    gitops_sync_pause || exit 1
    cp "${PROJECT}" "${WORK}/paused.json"
    echo "PAUSED=${GITOPS_SYNC_PAUSED}"
    gitops_sync_resume || exit 1
    echo "RESUMED=${GITOPS_SYNC_PAUSED}"
    ;;
  resume-intruder)
    # Another holder's window appears between this run's pause and its resume:
    # the resume removes only its own.
    gitops_sync_pause || exit 1
    jq '.spec.syncWindows += [{kind: "deny", schedule: "* * * * *", duration: "1h", applications: ["*"], manualSync: false, description: "platform-lock:run-B"}]' \
      <<<"$(cat "${PROJECT}")" >"${PROJECT}.tmp" && mv "${PROJECT}.tmp" "${PROJECT}"
    gitops_sync_resume || exit 1
    echo "RESUMED=${GITOPS_SYNC_PAUSED}"
    ;;
  held)
    gitops_sync_pause || exit 1
    gitops_sync_held_note
    ;;
  *)
    echo "unknown scene ${scene}" >&2
    exit 1
    ;;
esac
HARNESS

seed_project() { # [<syncWindows-json>]
  rm -f "$work/calls" "$work/patches" "$work/conflicted" "$work/paused.json" "$work/after-first.json"
  if [ -z "${1:-}" ]; then
    jq -n '{apiVersion: "argoproj.io/v1alpha1", kind: "AppProject",
            metadata: {name: "default", namespace: "argocd", resourceVersion: "100"},
            spec: {description: "default"}}' >"$work/project.json"
  else
    jq -n --argjson windows "$1" '{apiVersion: "argoproj.io/v1alpha1", kind: "AppProject",
            metadata: {name: "default", namespace: "argocd", resourceVersion: "100"},
            spec: {description: "default", syncWindows: $windows}}' >"$work/project.json"
  fi
}

run() { # <holder> <scene> [VAR=VALUE...]
  local holder="$1" scene="$2"
  shift 2
  env WORK="$work" HOLDER="$holder" "$@" bash "$work/harness.sh" "$HELPER" "$scene"
}

patches_sent() {
  if [ -f "$work/patches" ]; then grep -c . "$work/patches" || true; else echo 0; fi
}

echo "      - checking the pause writes one deny window naming its holder"
seed_project
out="$(run run-A pause)"
grep -Fq 'PAUSED=yes' <<<"$out" || fail "the pause must record that the window is up"
jq -e '.spec.syncWindows | length == 1' "$work/project.json" >/dev/null ||
  fail "the pause must add exactly one sync window"
jq -e '.spec.syncWindows[0]
  | .kind == "deny" and .schedule == "* * * * *" and .duration == "1h"
  and .applications == ["*"] and .timeZone == "UTC" and .manualSync == false
  and .description == "platform-lock:run-A"' "$work/project.json" >/dev/null ||
  fail "the window must deny auto-sync continuously for any application, naming the lease holder"
jq -e '.metadata.resourceVersion == "101"' "$work/project.json" >/dev/null ||
  fail "the pause must write once against the version it read"

echo "      - checking the pause reclaims a stale window and keeps an operator's own"
seed_project '[{"kind":"deny","schedule":"0 22 * * *","duration":"1h","applications":["*"],"manualSync":true,"description":"change freeze"},
               {"kind":"deny","schedule":"* * * * *","duration":"1h","applications":["*"],"manualSync":false,"description":"platform-lock:dead-run"}]'
run run-A pause >/dev/null
jq -e '.spec.syncWindows | map(.description) | sort == ["change freeze", "platform-lock:run-A"]' \
  "$work/project.json" >/dev/null ||
  fail "the pause must drop a killed run's platform-lock window, add its own and keep every other window"

echo "      - checking the resume removes only this run's window"
seed_project '[{"kind":"deny","schedule":"0 22 * * *","duration":"1h","applications":["*"],"manualSync":true,"description":"change freeze"}]'
out="$(run run-A pause-resume)"
grep -Fq 'PAUSED=yes' <<<"$out" && grep -Fq 'RESUMED=no' <<<"$out" ||
  fail "the resume must mark the pause cleared"
jq -e '.spec.syncWindows | map(.description) == ["change freeze"]' "$work/project.json" >/dev/null ||
  fail "the resume must leave the operator's window in place"
jq -e '.spec.syncWindows | map(.description) == ["change freeze", "platform-lock:run-A"]' "$work/paused.json" >/dev/null ||
  fail "the pause must have added its window before the resume removed it"
seed_project
run run-A pause-resume >/dev/null
jq -e '(.spec | has("syncWindows")) | not' "$work/project.json" >/dev/null ||
  fail "the resume must remove syncWindows when this run's was the last one"
seed_project
run run-A resume-intruder >/dev/null
jq -e '.spec.syncWindows | map(.description) == ["platform-lock:run-B"]' "$work/project.json" >/dev/null ||
  fail "the resume must never remove another holder's window"

echo "      - checking one run pauses once"
seed_project
run run-A pause-twice >/dev/null
cmp -s "$work/after-first.json" "$work/project.json" ||
  fail "a second pause in the same run must leave the project as the first wrote it"
[ "$(patches_sent)" = 1 ] || fail "a second pause in the same run must not write again"

echo "      - checking an absent Argo CD is told apart from a failed read"
seed_project
out="$(run run-A pause-rc GET_MODE=absent)"
grep -Fq 'RC=0 PAUSED=no' <<<"$out" ||
  fail "no AppProject (no Argo CD yet) must leave the run to go ahead without a window"
[ "$(patches_sent)" = 0 ] || fail "an absent Argo CD must not be patched"
# Before Argo CD is ever installed the CRD is missing, and kubectl says so in
# words that carry neither NotFound nor "not found".
seed_project
out="$(run run-A pause-rc GET_MODE=no-crd)"
grep -Fq 'RC=0 PAUSED=no' <<<"$out" ||
  fail "a cluster with no appprojects resource type (no Argo CD CRD) must be treated as absent"
[ "$(patches_sent)" = 0 ] || fail "a missing CRD must not be patched"
seed_project
out="$(run run-A pause-rc GET_MODE=no-kind)"
grep -Fq 'RC=0 PAUSED=no' <<<"$out" ||
  fail "a server with no AppProject kind must be treated as absent"
[ "$(patches_sent)" = 0 ] || fail "a missing kind must not be patched"
seed_project
out="$(run run-A pause-rc GET_MODE=error)"
grep -Fq 'RC=1 PAUSED=no' <<<"$out" ||
  fail "a read that failed for any other reason must fail the pause, not read as absent"
[ "$(patches_sent)" = 0 ] || fail "a failed read must not be followed by a patch"

echo "      - checking the pause retries against a newer resourceVersion"
seed_project
out="$(run run-A pause-rc CONFLICT_FIRST=1)"
grep -Fq 'RC=0 PAUSED=yes' <<<"$out" ||
  fail "a version conflict must be retried against the version it read"
[ "$(patches_sent)" = 2 ] || fail "the conflict must have sent a second, corrected patch"
jq -e '.spec.syncWindows | length == 1 and .[0].description == "platform-lock:run-A"' "$work/project.json" >/dev/null ||
  fail "the retry must land the window on the newer project"

echo "      - checking a held platform says the window stays"
seed_project
out="$(run run-A held 2>&1)"
grep -Fq 'stays paused' <<<"$out" && grep -Fq 'platform-lock sync window' <<<"$out" ||
  fail "a held platform must tell the operator the sync window stays and how it goes"

echo "    Argo CD's auto-sync pause is valid"
