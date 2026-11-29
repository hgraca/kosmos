#!/usr/bin/env bash
# Puts a branch on the main checkout and waits until the dev site serves it.
#
#   qa-branch.sh <branch>     QA_NO_DEPLOY=1 stops after the checkout
#                             QA_FORCE=1 removes a worktree holding local config
#
# Three things may stand in the way, and each is handled rather than assumed: the
# branch may still be held by a linked worktree, the sites app may differ from
# what the cluster runs, and the platform site may be stale (kosmos/website is
# what the service builds). The service reports nothing over HTTP when it
# rebuilds, so a build of exactly what it builds is the signal that it is live.
set -euo pipefail

SITE_URL="https://kosmos.local/"
IMAGE="kosmos-sites:local"
# What the cluster's copy of the sites app was built from, kept on the Deployment.
BUILT_ANNOTATION="kosmos.local/server-commit"
IMAGE_ANNOTATION="kosmos.local/server-image"

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The first entry of git's own worktree list is the main checkout, even when this
# runs from a linked worktree — that checkout is where the branch has to land.
ROOT="$(git -C "${SCRIPT_DIR}/../.." worktree list --porcelain 2>/dev/null |
    sed -n 's/^worktree //p' | head -1 || true)"
[ -n "$ROOT" ] || fail "not inside a git checkout"

BRANCH="${1:-}"
[ -n "$BRANCH" ] || fail "usage: make qa <branch> | make qa BRANCH=<branch>"
git check-ref-format --branch "$BRANCH" >/dev/null 2>&1 || fail "not a branch name: ${BRANCH}"

# The main checkout's own configuration, the way the Makefile exports it. The
# project root is set first: an invoking make exports the worktree it ran from,
# and every apply step has to read the main checkout's storage, not that one.
export KOSMOS_PROJECT_ROOT="$ROOT"
if [ -f "${ROOT}/.env" ]; then
    set -a
    # shellcheck disable=SC1091
    . "${ROOT}/.env"
    set +a
fi

NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
KUBECTL=(kubectl --kubeconfig "${ROOT}/.kube/config")
digest() { printf '%s' "${1##*:}"; }

# ── 1. the branch exists, and locally it is what origin has ───────────────────
if ! git -C "$ROOT" fetch --quiet origin "+refs/heads/${BRANCH}:refs/remotes/origin/${BRANCH}"; then
    git -C "$ROOT" show-ref --verify --quiet "refs/heads/${BRANCH}" ||
        fail "no such branch, locally or on origin: ${BRANCH}"
fi

# ── 2. release it from a linked worktree ──────────────────────────────────────
holder="$(git -C "$ROOT" worktree list --porcelain | awk -v ref="refs/heads/${BRANCH}" '
    /^worktree / { path = substr($0, 10) }
    /^branch /   { if ($2 == ref) print path }')"
if [ -n "$holder" ] && [ "$holder" != "$ROOT" ]; then
    case "$PWD/" in
        "$holder"/*) cd "$ROOT" ;; # removing the worktree this was invoked from
    esac
    if [ "${QA_FORCE:-}" != "1" ] &&
        [ -n "$(git -C "$holder" status --porcelain --ignored=matching -- .env .certs .kube 2>/dev/null)" ]; then
        fail "${holder} holds local config (.env, .certs, .kube) — set QA_FORCE=1 to remove it"
    fi
    echo "==> releasing ${BRANCH} from ${holder}"
    git -C "$ROOT" worktree remove "$holder" ||
        fail "cannot remove ${holder} — commit or discard its changes first"
fi

# ── 3. the main checkout carries the branch, at origin's tip ──────────────────
if [ "$(git -C "$ROOT" branch --show-current)" = "$BRANCH" ]; then
    echo "==> ${BRANCH} is already checked out"
else
    changes="$(git -C "$ROOT" status --porcelain)"
    if [ -n "$changes" ]; then
        echo "==> local changes carried across the switch:"
        printf '%s\n' "$changes" | sed 's/^/    /'
    fi
    git -C "$ROOT" checkout --quiet "$BRANCH" ||
        fail "cannot switch to ${BRANCH} — its files conflict with local changes"
    echo "==> checked out ${BRANCH}"
fi

if git -C "$ROOT" rev-parse --verify --quiet "refs/remotes/origin/${BRANCH}" >/dev/null; then
    if git -C "$ROOT" merge-base --is-ancestor HEAD "origin/${BRANCH}"; then
        git -C "$ROOT" merge --ff-only --quiet "origin/${BRANCH}" ||
            fail "could not fast-forward ${BRANCH} to origin"
    elif [ "$(git -C "$ROOT" rev-parse HEAD)" != "$(git -C "$ROOT" rev-parse "origin/${BRANCH}")" ]; then
        echo "==> ${BRANCH} differs from origin/${BRANCH}: QAing the local commits"
    fi
fi

if [ "${QA_NO_DEPLOY:-}" = "1" ]; then
    echo "==> stopping after the checkout"
    exit 0
fi

# Every later step builds and applies the working tree, so a modified input would
# be deployed while the recorded commit said otherwise.
modified="$(git -C "$ROOT" status --porcelain -- src/apps/sites src/design-system)"
[ -z "$modified" ] || fail "the sites app or the design system is modified — commit or discard it first:
${modified}"

# ── 4. what the cluster runs, against what this branch holds ──────────────────
annotation() {
    "${KUBECTL[@]}" -n "$NAMESPACE" get deployment/sites \
        -o jsonpath="{.metadata.annotations.${1//./\\.}}" 2>/dev/null || true
}
running_image() {
    "${KUBECTL[@]}" -n "$NAMESPACE" get pods -l app.kubernetes.io/name=sites \
        -o jsonpath='{.items[0].status.containerStatuses[0].imageID}' 2>/dev/null || true
}

recorded="$(annotation "$BUILT_ANNOTATION")"
recorded_image="$(annotation "$IMAGE_ANNOTATION")"

# A reused annotation is only worth something while the pod still runs the image
# it names: `make up` on another branch replaces the tag without touching it.
reused=no
if [ -n "$recorded" ] && [ -n "$recorded_image" ] &&
    [ "$(digest "$recorded_image")" = "$(digest "$(running_image)")" ] &&
    git -C "$ROOT" rev-parse --verify --quiet "${recorded}^{commit}" >/dev/null; then
    reused=yes
fi

# A branch brings every app it touched, not only the site: a new client, a new
# CronJob or a new Secret lives in another app's manifests, and applying the site
# alone would serve a page whose feature is missing from the cluster.
apps=()
if [ "$reused" = yes ]; then
    while IFS= read -r app; do [ -n "$app" ] && apps+=("$app"); done < <(
        git -C "$ROOT" diff --name-only "$recorded" HEAD -- src/apps |
            awk -F/ 'NF > 3 { print $3 }' | sort -u)
    # A restart loads whatever the local tag holds, so an image the cluster is not
    # running means the site has to be built and applied again as well.
    if [ "$(digest "${recorded_image}")" != "$(digest "$(running_image)")" ]; then
        apps+=("sites")
    fi
else
    echo "==> the cluster records no branch: applying every app this branch has"
    while IFS= read -r app; do [ -n "$app" ] && apps+=("${app}"); done < <(
        ls -d src/apps/*/ 2>/dev/null | sed 's|src/apps/||; s|/$||' | sort)
fi
apps=($(printf '%s\n' "${apps[@]:-}" | awk 'NF && !seen[$0]++'))

for app in "${apps[@]:-}"; do
    [ -n "$app" ] || continue
    # `_template` is the scaffold every app is copied from, never an app.
    [ "$app" = "_template" ] && continue
    [ -d "${ROOT}/src/apps/${app}/k8s" ] || continue
    [ -f "${ROOT}/src/apps/${app}/DISABLED" ] && continue
    # The apply loop honours ENVIRONMENTS; this one has to as well, or a dev-only
    # app would be pushed at whatever environment this checkout happens to name.
    if [ -f "${ROOT}/src/apps/${app}/ENVIRONMENTS" ] &&
        ! grep -qw "${KOSMOS_ENV:-dev}" "${ROOT}/src/apps/${app}/ENVIRONMENTS"; then
        echo "==> ${app} does not run in ${KOSMOS_ENV:-dev}: skipped"
        continue
    fi
    if [ -x "${ROOT}/src/apps/${app}/scripts/build-image.sh" ]; then
        echo "==> building the ${app} image"
        (cd "$ROOT" && "src/apps/${app}/scripts/build-image.sh") ||
            fail "the ${app} image did not build"
    fi
    echo "==> applying ${app}"
    (cd "$ROOT" && make apply APP="$app") || fail "applying ${app} failed"
done

# A role an earlier branch added and this one does not define must go: the image
# it is restarted with no longer carries the script it runs.
if [ -f "${ROOT}/src/apps/sites/k8s/sites.yaml" ] && [ ! -f "${ROOT}/src/apps/sites/k8s/sync.yaml" ]; then
    # Everything the dropped manifest defined, including the identity and the
    # permission that outlives a Deployment.
    "${KUBECTL[@]}" -n "$NAMESPACE" delete \
        deployment,serviceaccount,role,rolebinding,networkpolicy \
        -l app.kubernetes.io/name=sites-sync --ignore-not-found >/dev/null ||
        fail "could not remove the sites-sync resources this branch does not define"
fi

# Nothing restarts a deployment whose image tag never changes.
if printf '%s\n' "${apps[@]:-}" | grep -qx sites; then
    # Only the roles this branch defines: one it dropped was just removed.
    workloads=(sites)
    [ -f "${ROOT}/src/apps/sites/k8s/sync.yaml" ] && workloads+=(sites-sync)
    for workload in "${workloads[@]}"; do
        "${KUBECTL[@]}" -n "$NAMESPACE" rollout restart deployment/"$workload" >/dev/null ||
            fail "could not restart the ${workload} deployment"
        "${KUBECTL[@]}" -n "$NAMESPACE" rollout status deployment/"$workload" --timeout=180s ||
            fail "the ${workload} deployment did not become ready"
    done
else
    echo "==> the cluster already runs this branch's site"
fi

# A changed identity provider means the realm, its clients and the secret the
# portal reads: the seed reconciles them, and it is idempotent.
if printf '%s\n' "${apps[@]:-}" | grep -qx keycloak; then
    echo "==> seeding the realm this branch describes"
    (cd "$ROOT" && make seed) || fail "seeding failed"
fi

"${KUBECTL[@]}" -n "$NAMESPACE" annotate --overwrite deployment/sites \
    "${BUILT_ANNOTATION}=$(git -C "$ROOT" rev-parse HEAD)" \
    "${IMAGE_ANNOTATION}=$(docker image inspect "$IMAGE" --format '{{.Id}}' 2>/dev/null || true)" >/dev/null ||
    fail "could not record what the cluster now runs"

# ── 5. the platform site: publish is a no-op when the repository matches ──────
echo "==> publishing the platform site"
KOSMOS_NAMESPACE="$NAMESPACE" "${ROOT}/src/scripts/publish-platform-site.sh" publish

# ── 6. the page itself, built from what the service builds ────────────────────
# The publish step keeps this clone at kosmos/website's tip, with this branch's
# sources and the CMS's own content — the same inputs the service builds from, so
# the whole page can be compared, text included.
work="${PUBLISH_WORK:-/tmp/kosmos-website-publish}"
[ -d "${work}/.git" ] || fail "no publish work tree at ${work} — did the publish step run?"
echo "==> building the page the service will serve"
(cd "$work" && npm ci --no-audit --no-fund >/dev/null && npm run --silent build >/dev/null) ||
    fail "the published site did not build"

if command -v sha256sum >/dev/null; then
    fingerprint() { sha256sum "$1" | cut -d' ' -f1; }
else
    fingerprint() { shasum -a 256 "$1" | cut -d' ' -f1; }
fi

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
want="$(fingerprint "${work}/dist/index.html")"
deadline=$(($(date +%s) + 300))
state="the site did not answer"

echo "==> waiting for ${SITE_URL} to serve ${BRANCH}"
while :; do
    if curl -skf --max-time 10 "$SITE_URL" -o "$tmp"; then
        [ "$(fingerprint "$tmp")" = "$want" ] && break
        state="the served page is not this branch's build"
    fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
        fail "${SITE_URL} ${state} after 5 minutes — the service builds within a minute, so check
that the publish landed and that the sites service can build this tree"
    fi
    sleep 5
done

echo "==> ${SITE_URL} serves ${BRANCH} — ready to QA"
git -C "$ROOT" --no-pager log --oneline -1
