#!/usr/bin/env bash
# Sourced, never executed: holds Argo CD's automated sync — self-heal included —
# while a backup or restore has stopped the writers the platform serves from.
#
# Self-heal puts a writer scaled to 0 back to its manifest scale within minutes,
# so the wait for its pod to go would be undone mid-wait. Argo CD checks the
# project's sync windows before it auto-syncs, and a deny window lasts as long
# as its rule stands: `* * * * *` starts a one-hour window every minute, so the
# deny is continuous while the rule is there and gone when it is removed.
#
# The window's description carries the run's LEASE_HOLDER:
#   - pause drops every `platform-lock:` window before adding its own, so a
#     window a killed run left behind is reclaimed by the next holder;
#   - resume removes only this run's window, never another holder's.
# A run that leaves the platform held (a fence up, the lease lost) leaves its
# window too, as it leaves the fences: the next pause reclaims it, and an
# operator clears it once the platform is back to normal.
#
# The caller sets KUBECTL and LEASE_HOLDER, then:
#   . src/scripts/gitops-sync.sh
#   gitops_sync_pause || fail ...
#   gitops_sync_resume
#
# No Argo CD in the cluster (a lost cluster restored before its first bootstrap)
# is a no-op: the API answering NotFound, or having no AppProject kind at all
# (the CRD is absent), is an absence; a failed read is not.

ARGOCD_NAMESPACE="${ARGOCD_NAMESPACE:-argocd}"
ARGOCD_PROJECT="${ARGOCD_PROJECT:-default}"
GITOPS_SYNC_WINDOW_PREFIX="platform-lock:"
GITOPS_SYNC_PAUSED=no

gitops_sync_window_description() {
    printf '%s%s\n' "${GITOPS_SYNC_WINDOW_PREFIX}" "${LEASE_HOLDER}"
}

# Prints the project as JSON. 1: no Argo CD here; 2: the read failed.
gitops_sync_project_read() {
    local out
    if ! out="$("${KUBECTL[@]}" -n "${ARGOCD_NAMESPACE}" get appproject "${ARGOCD_PROJECT}" -o json 2>&1)"; then
        case "${out}" in
            *NotFound* | *"not found"*) return 1 ;;
            *"doesn't have a resource type"* | *"no matches for kind"*) return 1 ;;
            *) return 2 ;;
        esac
    fi
    printf '%s\n' "${out}"
}

# A merge patch carrying the resourceVersion the windows were computed from: a
# write that lands on a newer project is rejected instead of clobbering one.
gitops_sync_project_write() { # <project-json> <windows-json>
    local version payload
    version="$(jq -r '.metadata.resourceVersion' <<<"$1" 2>/dev/null)"
    [ -n "${version}" ] && [ "${version}" != null ] || return 1
    payload="$(jq -nc --arg rv "${version}" --argjson windows "$2" \
        '{metadata: {resourceVersion: $rv}, spec: {syncWindows: $windows}}')" || return 1
    "${KUBECTL[@]}" -n "${ARGOCD_NAMESPACE}" patch appproject "${ARGOCD_PROJECT}" \
        --type merge -p "${payload}" >/dev/null 2>&1
}

gitops_sync_pause() {
    local description project windows rc
    [ "${GITOPS_SYNC_PAUSED}" = yes ] && return 0
    description="$(gitops_sync_window_description)"
    for _ in 1 2 3; do
        rc=0
        project="$(gitops_sync_project_read)" || rc=$?
        case "${rc}" in
            0) ;;
            1) return 0 ;;
            *) return 1 ;;
        esac
        windows="$(jq -c --arg description "${description}" --arg prefix "${GITOPS_SYNC_WINDOW_PREFIX}" '
            [(.spec.syncWindows // [])[]
                | select(((.description // "") | startswith($prefix)) | not)]
            + [{
                kind: "deny",
                schedule: "* * * * *",
                duration: "1h",
                applications: ["*"],
                timeZone: "UTC",
                manualSync: false,
                description: $description
            }]
        ' <<<"${project}")" || return 1
        if gitops_sync_project_write "${project}" "${windows}"; then
            GITOPS_SYNC_PAUSED=yes
            return 0
        fi
        sleep 1
    done
    printf 'WARN: could not add the Argo CD sync window to AppProject %s/%s\n' \
        "${ARGOCD_NAMESPACE}" "${ARGOCD_PROJECT}" >&2
    return 1
}

gitops_sync_resume() {
    local description project windows rc
    [ "${GITOPS_SYNC_PAUSED}" = yes ] || return 0
    description="$(gitops_sync_window_description)"
    for _ in 1 2 3; do
        rc=0
        project="$(gitops_sync_project_read)" || rc=$?
        case "${rc}" in
            0) ;;
            1)
                GITOPS_SYNC_PAUSED=no
                return 0
                ;;
            *) return 1 ;;
        esac
        windows="$(jq -c --arg description "${description}" '
            [(.spec.syncWindows // [])[] | select((.description // "") != $description)]
            | if length == 0 then null else . end
        ' <<<"${project}")" || return 1
        if gitops_sync_project_write "${project}" "${windows}"; then
            GITOPS_SYNC_PAUSED=no
            return 0
        fi
        sleep 1
    done
    printf 'WARN: could not remove the Argo CD sync window from AppProject %s/%s\n' \
        "${ARGOCD_NAMESPACE}" "${ARGOCD_PROJECT}" >&2
    return 1
}

# The message a held platform leaves the operator: the window is a fence too.
gitops_sync_held_note() {
    [ "${GITOPS_SYNC_PAUSED}" = yes ] || return 0
    printf 'Argo CD auto-sync stays paused while the platform is held (AppProject %s/%s);\n' \
        "${ARGOCD_NAMESPACE}" "${ARGOCD_PROJECT}" >&2
    printf 'remove its platform-lock sync window once the fence is cleared.\n' >&2
}
