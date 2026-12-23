#!/usr/bin/env bash
# Takes a branch's instance away: its namespace, its host's permissions, its
# data and its worktree.
#
#   qa-down.sh <branch>
#
# The shared platform is left as it was — the realm only forgets the branch's
# hosts, and the certificate is re-issued from whatever instances are still up.
set -euo pipefail

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMMON_DIR="$(git -C "${SCRIPT_DIR}/../.." rev-parse --git-common-dir 2>/dev/null || true)"
[ -n "$COMMON_DIR" ] || fail "not inside a git checkout"
ROOT="$(cd "${SCRIPT_DIR}/../.." && cd "${COMMON_DIR}/.." && pwd)"

BRANCH="${1:-}"
[ -n "$BRANCH" ] || fail "usage: make qa-down <branch> | make qa-down BRANCH=<branch>"

# shellcheck source=qa/slug.sh
. "${SCRIPT_DIR}/qa/slug.sh"
SLUG="$(qa_slug "$BRANCH")"
[ -n "$SLUG" ] || fail "the branch name yields no hostname: ${BRANCH}"
NAMESPACE="qa-${SLUG}"

export TALOS_CLOUD_PROJECT_ROOT="$ROOT"
# An explicit issuer wins over the file: .env is the checkout's
# default, not an override of what the caller already chose.
issuer_set="${TALOS_CLOUD_ISSUER+x}"
caller_issuer="${TALOS_CLOUD_ISSUER:-}"
# shellcheck source=src/scripts/load-env.sh
. "${SCRIPT_DIR}/load-env.sh" "${ROOT}"
# Restore when it was set at all, so an empty value stays empty.
[ -z "${issuer_set}" ] || export TALOS_CLOUD_ISSUER="${caller_issuer}"

# Validated before anything is deleted: the realm step runs last, and a bad
# issuer must not leave a half-torn-down instance behind.
ISSUER="${TALOS_CLOUD_ISSUER:?TALOS_CLOUD_ISSUER must be set (see .env.dist)}"
if [[ ! "${ISSUER}" =~ ^https?://[^/[:space:]]+(/|$) ]]; then
    fail "TALOS_CLOUD_ISSUER must be an absolute URL: ${ISSUER}"
fi
case "${ISSUER}" in
*\?* | *\#*) fail "TALOS_CLOUD_ISSUER must not carry a query or fragment: ${ISSUER}" ;;
*/./* | */../* | */. | */..) fail "TALOS_CLOUD_ISSUER must not contain dot segments: ${ISSUER}" ;;
*/realms/*) ;;
*) fail "TALOS_CLOUD_ISSUER must be a realm issuer (…/realms/<realm>): ${ISSUER}" ;;
esac
case "${ISSUER##*/realms/}" in
"" | */*) fail "TALOS_CLOUD_ISSUER must end at the realm name: ${ISSUER}" ;;
esac

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
KUBECTL=(kubectl --kubeconfig "${ROOT}/.kube/config")
WORKTREES="${TALOS_CLOUD_QA_WORKTREES:-${ROOT}/.agents/worktrees}"

# ── 1. the instance itself ────────────────────────────────────────────────────
# The slug is lossy, so the namespace is only this branch's when it says so:
# deleting on the slug alone can take someone else's instance with it.
existing="$("${KUBECTL[@]}" get namespace "$NAMESPACE" -o json --ignore-not-found)" ||
    fail "cannot read ${NAMESPACE}: is the cluster up?"
if [ -n "$existing" ]; then
    owner="$(printf '%s' "$existing" | jq -r --arg key "${PLATFORM_DOMAIN}/qa" '.metadata.labels[$key] // ""')"
    held="$(printf '%s' "$existing" | jq -r --arg key "${PLATFORM_DOMAIN}/branch" '.metadata.annotations[$key] // ""')"
    if [ "$owner" != "$SLUG" ] || [ "$held" != "$BRANCH" ]; then
        fail "${NAMESPACE} belongs to ${held:-someone else}, not to ${BRANCH} — refusing to remove it"
    fi
    echo "==> removing ${NAMESPACE}"
    "${KUBECTL[@]}" delete namespace "$NAMESPACE" --wait=true --timeout=180s >/dev/null ||
        fail "could not delete ${NAMESPACE}"
else
    # With no namespace there is nothing that says this slug is this branch's —
    # the ref, the volume and the realm entry are found by the slug alone.
    if [ "${QA_FORCE:-}" != "1" ]; then
        fail "no instance named ${NAMESPACE}. If ${BRANCH} was torn down by hand,
set QA_FORCE=1 to clean up what is left by slug"
    fi
    echo "==> ${NAMESPACE} is not there: cleaning up by slug, as asked"
fi

# A PersistentVolume is cluster-scoped, so deleting the namespace leaves it
# behind: it would keep the instance's storage named and unavailable.
# A listing that fails is not an empty cluster: the volume would survive, named
# and bound, and the next instance would build beside it. Only the volumes this
# instance's own manifests created are touched, and their path has to say so.
pv_list="$("${KUBECTL[@]}" get pv -o name)" || fail "cannot read the cluster's volumes"
while IFS= read -r pv; do
    [ -n "$pv" ] || continue
    pv_path="$("${KUBECTL[@]}" get pv "$pv" -o jsonpath='{.spec.hostPath.path}')"
    case "$pv_path" in
        */storage/qa/"${SLUG}"/*) ;;
        *)
            echo "WARN: ${pv} is not this instance's (${pv_path:-no hostPath}); left alone" >&2
            continue
            ;;
    esac
    echo "==> removing ${pv}"
    "${KUBECTL[@]}" delete pv "$pv" --ignore-not-found >/dev/null ||
        fail "could not delete ${pv}"
done < <(printf '%s\n' "$pv_list" | sed 's|^persistentvolume/||' | grep -E -- "-pv-${SLUG}$" || true)

# The volume's data lives on the host, beside the shared instance's.
if [ -d "${ROOT}/storage/qa/${SLUG}" ]; then
    echo "==> removing the instance's data"
    rm -rf "${ROOT}/storage/qa/${SLUG}" || fail "could not remove storage/qa/${SLUG}"
fi

# ── 2. its host: sign-in and certificate ──────────────────────────────────────
"${SCRIPT_DIR}/qa-realm.sh" remove "$SLUG" ||
    fail "could not take ${SLUG}.${PLATFORM_DOMAIN} out of the realm"

echo "==> re-issuing the certificate without ${SLUG}"
"${SCRIPT_DIR}/qa-cert.sh" >/dev/null || fail "could not re-issue the certificate"

if [ -x "${ROOT}/src/apps/coredns/scripts/set-coredns-hosts.sh" ]; then
    log_file="${ROOT}/storage/logs/apply-coredns.log"
    mkdir -p "${ROOT}/storage/logs"
    if ! (cd "$ROOT" && src/apps/coredns/scripts/set-coredns-hosts.sh) >>"$log_file" 2>&1; then
        fail "CoreDNS hosts update failed (check ${log_file})"
    fi
fi

# ── 3. the worktree, if it is the one this instance created ───────────────────
if [ "${QA_KEEP_WORKTREE:-}" = "1" ]; then
    echo "==> keeping the worktree"
else
    holder="$(git -C "$ROOT" worktree list --porcelain | awk -v ref="refs/heads/${BRANCH}" '
        /^worktree / { path = substr($0, 10) }
        /^branch /   { if ($2 == ref) print path }')"
    if [ -n "$holder" ] && [ "$holder" != "$ROOT" ] &&
        [ "$(dirname "$holder")" = "$(cd "$WORKTREES" 2>/dev/null && pwd)" ]; then
        if [ -n "$(git -C "$holder" status --porcelain 2>/dev/null)" ]; then
            echo "==> ${holder} has uncommitted changes: kept"
        else
            echo "==> removing ${holder}"
            git -C "$ROOT" worktree remove "$holder" ||
                fail "could not remove ${holder}"
        fi
    fi
fi

# The ref, the image and the publish tree are the instance's too. Left behind,
# the ref outlives the branch and a later branch with this slug inherits a site
# it never published.
# The ref is dropped with the credential the shared sync already holds: minting
# one per teardown would leave a long-lived token behind every run.
echo "==> dropping qa-${SLUG} from the forge"
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec deployment/sites-sync -- \
    env "QA_REF=refs/heads/qa-${SLUG}" sh -c '
    remote="https://${SYNC_USER}:${SYNC_TOKEN}@git.${PLATFORM_DOMAIN}/${PLATFORM_NAME:-talos-cloud}/website.git"
    if ! out="$(git ls-remote "$remote" "$QA_REF" 2>&1)"; then
        printf "%s\n" "$out" | sed "s#//[^@]*@#//***@#"
        exit 1
    fi
    [ -n "$out" ] || exit 0
    if ! out="$(git push --quiet "$remote" --delete "$QA_REF" 2>&1)"; then
        printf "%s\n" "$out" | sed "s#//[^@]*@#//***@#"
        exit 1
    fi
' || fail "could not drop qa-${SLUG} from the forge"

PUBLISH_WORK="${PUBLISH_WORK:-/tmp/talos-cloud-website-publish-${SLUG}}"
if [ -d "$PUBLISH_WORK" ]; then
    rm -rf "$PUBLISH_WORK" || fail "could not remove ${PUBLISH_WORK}"
fi

if docker image inspect "talos-cloud-sites:qa-${SLUG}" >/dev/null 2>&1; then
    echo "==> removing the instance's image tag"
    docker image rm --force "talos-cloud-sites:qa-${SLUG}" >/dev/null 2>&1 ||
        echo "WARN: could not remove talos-cloud-sites:qa-${SLUG} from docker" >&2
fi

echo "==> ${SLUG}.${PLATFORM_DOMAIN} is gone — ${BRANCH} is no longer served"
