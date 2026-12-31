#!/usr/bin/env bash
# Boots a branch's own Talos Cloud instance from its worktree.
#
#   qa-branch.sh <branch>     QA_NO_DEPLOY=1 stops after the worktree
#
# The main checkout is never touched: it may be on any branch, mid-change, or
# busy. The branch gets a worktree of its own, and everything the instance runs
# comes from there — its own namespace, its own pods, its own hosts
# `<slug>.talos-cloud.local`. What identifies the platform rather than the branch is
# shared: the identity provider, the forge, the object store and the database.
set -euo pipefail

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# Used before load-env.sh reads the files, so default it from the platform name
# the way the sibling QA scripts do.
PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The main checkout owns storage, .kube and .env.
# git's common dir names it from any checkout.
COMMON_DIR="$(git -C "${SCRIPT_DIR}/../.." rev-parse --git-common-dir 2>/dev/null || true)"
[ -n "$COMMON_DIR" ] || fail "not inside a git checkout"
ROOT="$(cd "${SCRIPT_DIR}/../.." && cd "${COMMON_DIR}/.." && pwd)"

BRANCH="${1:-}"
[ -n "$BRANCH" ] || fail "usage: make qa <branch> | make qa BRANCH=<branch>"
git check-ref-format --branch "$BRANCH" >/dev/null 2>&1 || fail "not a branch name: ${BRANCH}"

# shellcheck source=qa/slug.sh
. "${SCRIPT_DIR}/qa/slug.sh"
SLUG="$(qa_slug "$BRANCH")"
[ -n "$SLUG" ] || fail "the branch name yields no hostname: ${BRANCH}"
if qa_reserved_slug "$SLUG"; then
    fail "${SLUG}.${PLATFORM_DOMAIN} is a host the platform already serves — QA this branch
under a name that does not collide (a branch called qa/${SLUG}-<something>)"
fi
NAMESPACE="qa-${SLUG}"
HOST="${SLUG}.${PLATFORM_DOMAIN}"
REF="qa-${SLUG}"
IMAGE="talos-cloud-sites:${NAMESPACE}"

# The platform's own configuration, the way the Makefile exports it. The project
# root is the main checkout: an invoking worktree must not lend its storage.
export TALOS_CLOUD_PROJECT_ROOT="$ROOT"
# An explicitly-set issuer wins over the file: .env is this checkout's default,
# not an override of what the caller already chose. Under `make qa` from a
# linked worktree, that is the invoking checkout's value — read the file for
# the platform's, not the issuer's.
issuer_set="${TALOS_CLOUD_ISSUER+x}"
caller_issuer="${TALOS_CLOUD_ISSUER:-}"
# shellcheck source=src/scripts/load-env.sh
. "${SCRIPT_DIR}/load-env.sh" "${ROOT}"
# Restore when it was set at all, so an empty value stays empty.
[ -z "${issuer_set}" ] || export TALOS_CLOUD_ISSUER="${caller_issuer}"

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
# The issuer is shared by every instance, and a malformed one would boot a
# preview against a realm that does not exist.
ISSUER="${TALOS_CLOUD_ISSUER:?TALOS_CLOUD_ISSUER must be set (see .env.dist)}"
if [[ ! "${ISSUER}" =~ ^https?://[^/[:space:]]+(/|$) ]]; then
    fail "TALOS_CLOUD_ISSUER must be an absolute URL: ${ISSUER}"
fi
case "${ISSUER}" in
*\?* | *\#*) fail "TALOS_CLOUD_ISSUER must not carry a query or fragment: ${ISSUER}" ;;
*/./* | */../* | */. | */..) fail "TALOS_CLOUD_ISSUER must not contain dot segments: ${ISSUER}" ;;
esac
case "${ISSUER}" in
*/realms/*) ;;
*) fail "TALOS_CLOUD_ISSUER must be a realm issuer (…/realms/<realm>): ${ISSUER}" ;;
esac
case "${ISSUER##*/realms/}" in
"" | */*) fail "TALOS_CLOUD_ISSUER must end at the realm name: ${ISSUER}" ;;
esac
KUBECTL=(kubectl --kubeconfig "${ROOT}/.kube/config")
WORKTREES="${TALOS_CLOUD_QA_WORKTREES:-${ROOT}/.agents/worktrees}"
DATA_ROOT="${ROOT}/storage/qa/${SLUG}"
PUBLISH_WORK="${PUBLISH_WORK:-/tmp/talos-cloud-website-publish-${SLUG}}"

# Apps that are the platform's, not the branch's to duplicate: the identity
# provider, the forge, the object store, the database and Argo CD are shared by
# every instance, and reaching a second copy of one from a branch would be a
# different platform wearing its name. The draw.io editor, maps routing, Talk
# and Whiteboard are singletons bound to one hostname, so a branch shares them
# as well.
SHARED_APPS=" traefik coredns postgresql keycloak forgejo garage garage-webui s3-gateway oauth2-proxy smtp4dev seeder valkey openbao nextcloud euro-office drawio maps-routing talk whiteboard argocd "

# ── 1. the branch exists, and locally it is what origin has ───────────────────
# The baseline is this branch against main, so main is refreshed with it: a stale
# copy would name apps that already landed or miss the ones that did not.
git -C "$ROOT" fetch --quiet origin "+refs/heads/main:refs/remotes/origin/main" 2>/dev/null ||
    fail "cannot refresh origin/main — the apps this branch changed are diffed against it"
if ! git -C "$ROOT" fetch --quiet origin "+refs/heads/${BRANCH}:refs/remotes/origin/${BRANCH}" 2>/dev/null; then
    git -C "$ROOT" show-ref --verify --quiet "refs/heads/${BRANCH}" ||
        fail "no such branch, locally or on origin: ${BRANCH}"
fi

# ── 2. the branch lives in a worktree of its own, never in the main checkout ──
worktree_of() {
    git -C "$ROOT" worktree list --porcelain | awk -v ref="refs/heads/${BRANCH}" '
        /^worktree / { path = substr($0, 10) }
        /^branch /   { if ($2 == ref) print path }'
}

WORKTREE="$(worktree_of)"
if [ "$WORKTREE" = "$ROOT" ]; then
    fail "${BRANCH} is checked out in the main checkout — switch it to another branch,
or give this branch its own worktree, before QAing it"
fi
managed=no
if [ -z "$WORKTREE" ]; then
    WORKTREE="${WORKTREES}/${SLUG}"
    if [ -e "$WORKTREE" ]; then
        fail "${WORKTREE} exists but holds another branch — move it aside first"
    fi
    mkdir -p "$WORKTREES"
    git -C "$ROOT" worktree add --quiet "$WORKTREE" "$BRANCH" ||
        fail "could not put ${BRANCH} in a worktree"
    echo "==> ${BRANCH} is in ${WORKTREE}"
    managed=yes
else
    echo "==> ${BRANCH} is already in ${WORKTREE}"
    case "$WORKTREE" in "${WORKTREES}"/*) managed=yes ;; esac
    # What is deployed has to be what was diffed, and a worktree is not ours to
    # move: either would make the instance something other than the branch.
    dirty="$(git -C "$WORKTREE" status --porcelain)"
    [ -z "$dirty" ] || fail "${WORKTREE} has uncommitted changes — commit or stash
them, then run this again:
${dirty}"
fi

# The tooling is the one that was invoked, never whatever the branch carries: a
# branch being QA'd may predate it. The platform's own state stays the main
# checkout's.
RENDER="${SCRIPT_DIR}/qa-render.sh"
[ -x "$RENDER" ] || fail "missing ${RENDER}"

# The app scripts read the project's kubeconfig relative to the checkout they
# run in; the worktree borrows the platform's rather than carrying a copy. One
# that already points somewhere else would apply to a different cluster.
if [ -e "${WORKTREE}/.kube/config" ] || [ -L "${WORKTREE}/.kube" ]; then
    [ "$(readlink -f "${WORKTREE}/.kube/config")" = "$(readlink -f "${ROOT}/.kube/config")" ] ||
        fail "${WORKTREE}/.kube points at another cluster — move it aside, then run this again"
else
    ln -s "${ROOT}/.kube" "${WORKTREE}/.kube"
fi

if [ "$managed" != yes ]; then
    echo "==> ${WORKTREE} is not this tooling's: QAing it where it stands"
elif git -C "$ROOT" rev-parse --verify --quiet "refs/remotes/origin/${BRANCH}" >/dev/null; then
    if git -C "$WORKTREE" merge-base --is-ancestor HEAD "origin/${BRANCH}"; then
        git -C "$WORKTREE" merge --ff-only --quiet "origin/${BRANCH}" ||
            fail "could not fast-forward ${BRANCH} to origin"
    elif [ "$(git -C "$WORKTREE" rev-parse HEAD)" != "$(git -C "$WORKTREE" rev-parse "origin/${BRANCH}")" ]; then
        echo "==> ${BRANCH} differs from origin/${BRANCH}: QAing the local commits"
    fi
fi

if [ "${QA_NO_DEPLOY:-}" = "1" ]; then
    echo "==> stopping after the worktree"
    exit 0
fi

# ── 3. the instance's namespace ───────────────────────────────────────────────
# An existing namespace is only this instance's when it says so: adopting one
# that does not would put this branch's pods in it, and `qa-down` would later
# remove whatever it turned out to be.
existing="$("${KUBECTL[@]}" get namespace "$NAMESPACE" -o json --ignore-not-found)" ||
    fail "cannot read ${NAMESPACE}: is the cluster up?"
if [ -n "$existing" ]; then
    owner="$(printf '%s' "$existing" | jq -r --arg key "${PLATFORM_DOMAIN}/qa" '.metadata.labels[$key] // ""')"
    held="$(printf '%s' "$existing" | jq -r --arg key "${PLATFORM_DOMAIN}/branch" '.metadata.annotations[$key] // ""')"
    if [ "$owner" != "$SLUG" ] || [ "$held" != "$BRANCH" ]; then
        fail "${NAMESPACE} belongs to ${held:-someone else}, and ${BRANCH} shares its
slug — take that one down first, or rename this branch"
    fi
else
    "${KUBECTL[@]}" create namespace "$NAMESPACE" --dry-run=client -o yaml |
        "${KUBECTL[@]}" apply -f - >/dev/null || fail "could not create ${NAMESPACE}"
fi
# The slug is the handle every other script looks the instance up by; the
# branch name itself is recorded beside it, where a '/' is allowed.
"${KUBECTL[@]}" label namespace "$NAMESPACE" --overwrite "${PLATFORM_DOMAIN}/qa=${SLUG}" >/dev/null ||
    fail "could not label ${NAMESPACE}"
"${KUBECTL[@]}" annotate namespace "$NAMESPACE" --overwrite "${PLATFORM_DOMAIN}/branch=${BRANCH}" >/dev/null ||
    fail "could not record the branch on ${NAMESPACE}"

# The branch's site runs on what the platform already established — the forge
# token, the CMS client, the signup key, the session service — so those are
# copied rather than re-seeded: the instance is a view of one platform.
copy_object() {
    local kind="$1" name="$2"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get "$kind" "$name" -o json |
        jq --arg ns "$NAMESPACE" '
            del(.metadata.uid, .metadata.resourceVersion, .metadata.creationTimestamp,
                .metadata.managedFields, .metadata.ownerReferences,
                .metadata.annotations["kubectl.kubernetes.io/last-applied-configuration"])
            | .metadata.namespace = $ns' |
        "${KUBECTL[@]}" apply -f - >/dev/null ||
        fail "could not copy ${kind}/${name} into ${NAMESPACE}"
}

copy_object configmap mkcert-ca
copy_object secret decap-oauth
# Not `signup-key` and not `sites-sessions`. A preview takes no sign-up — the
# portal requires PLATFORM_REF to be HEAD, and a preview serves its own ref — and
# it runs no session service, so both would be credentials held by a namespace
# nobody watches. Sign-out falls back to the provider through the portal.

# The sync controller keeps the forge credentials, but serves this instance's
# platform site only: an empty owner list means no user or organisation site is
# built a second time, in a second place.
"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret sites-sync -o json |
    jq --arg ns "$NAMESPACE" --arg empty "$(printf '' | base64)" '
        del(.metadata.uid, .metadata.resourceVersion, .metadata.creationTimestamp,
            .metadata.managedFields, .metadata.ownerReferences,
            .metadata.annotations["kubectl.kubernetes.io/last-applied-configuration"])
        | .metadata.namespace = $ns
        | .data.users = $empty
        | .data.orgs = $empty' |
    "${KUBECTL[@]}" apply -f - >/dev/null ||
    fail "could not copy the sync credentials into ${NAMESPACE}"

mkdir -p "$DATA_ROOT"

# ── 4. what this branch changed, against what the platform runs ───────────────
# What the shared instance runs is the default branch: a diff from it is what
# this branch would change there.
baseline="$(git -C "$WORKTREE" rev-parse --verify --quiet 'origin/main^{commit}' ||
    git -C "$WORKTREE" rev-parse --verify --quiet 'main^{commit}' || true)"
[ -n "$baseline" ] || fail "cannot tell what this branch changed: there is no main to diff against"

changed="$(git -C "$WORKTREE" diff --name-only "${baseline}" HEAD -- src/apps |
    awk -F/ 'NF > 3 { print $3 }' | sort -u)"

apps=()
shared=()
for app in $changed; do
    [ -n "$app" ] || continue
    case "$SHARED_APPS" in
        *" ${app} "*) shared+=("$app") ;;
        *) apps+=("$app") ;;
    esac
done
# The site is what is being looked at, so it is always the branch's own.
case " ${apps[*]:-} " in
    *" sites "*) ;;
    *) apps+=("sites") ;;
esac

if [ "${#shared[@]}" -gt 0 ]; then
    echo "==> shared, so not duplicated: ${shared[*]}"
    # A shared app is one this platform cannot run twice — a fixed hostname, a
    # cluster-scoped volume, a client registered against one callback. Saying so
    # is the difference between "QA'd" and "QA'd against yesterday's version".
    for app in "${shared[@]}"; do
        echo "    note: ${app} changed on this branch, and this branch's version is NOT deployed"
        echo "          (it cannot be duplicated); your instance answers with the shared one"
    done
fi

# ── 5. the branch's image, built from the worktree ────────────────────────────
BUILD_IMAGE="${SCRIPT_DIR}/../apps/sites/scripts/build-image.sh"
[ -x "$BUILD_IMAGE" ] || fail "missing ${BUILD_IMAGE}"
echo "==> building the sites image from ${BRANCH}"
(cd "$WORKTREE" && SITES_IMAGE="$IMAGE" "$BUILD_IMAGE") ||
    fail "the sites image did not build"

# ── 6. the platform site, published onto the branch's own ref ─────────────────
echo "==> publishing the platform site onto ${REF}"
TALOS_CLOUD_NAMESPACE="$TALOS_CLOUD_NAMESPACE" TALOS_CLOUD_KUBECONFIG="${ROOT}/.kube/config" \
    TALOS_CLOUD_PUBLISH_SOURCE="$WORKTREE" PUBLISH_WORK="$PUBLISH_WORK" \
    "${SCRIPT_DIR}/publish-platform-site.sh" publish --ref "$REF" >/dev/null ||
    fail "could not publish the branch's site"

# ── 7. the apps the branch changed, rendered into its namespace ───────────────
RENDERED="$(mktemp -d)"
trap 'rm -rf "$RENDERED"; rm -f "${page:-}"' EXIT

render_and_apply() {
    local app="$1" manifest out
    mkdir -p "${RENDERED}/${app}"
    for manifest in "${WORKTREE}/src/apps/${app}/k8s"/*.yaml; do
        [ -f "$manifest" ] || continue
        case "${manifest##*/}" in
            helmchart*) continue ;;
            # A preview holds no realm-admin credential, so it runs no session
            # service: the portal's sign-out falls back to the provider, which is
            # the one path that needs none.
            sessions.yaml) continue ;;
            # Its credentials are the shared instance's — the scoped Garage
            # administration token and the bearer the portal shares with it — so
            # a preview runs without it and its storage page reports no storage.
            storage-service.yaml) continue ;;
        esac
        out="${RENDERED}/${app}/${manifest##*/}"
        # Only the raw issuer travels: the derived host, prefix and realm are
        # used by the shared apps, which a branch never renders.
        "$RENDER" "$SLUG" <"$manifest" |
            TALOS_CLOUD_PROJECT_ROOT="$ROOT" \
            TALOS_CLOUD_CLUSTER_CIDR="${TALOS_CLOUD_CLUSTER_CIDR:-10.42.0.0/16}" \
            TALOS_CLOUD_SERVICE_CIDR="${TALOS_CLOUD_SERVICE_CIDR:-10.43.0.0/16}" \
            TALOS_CLOUD_API_CIDR="${TALOS_CLOUD_API_CIDR:-10.43.0.1/32}" \
            TALOS_CLOUD_NODE_CIDR="${TALOS_CLOUD_NODE_CIDR:-172.31.0.0/16}" \
            TALOS_CLOUD_EDGE_CIDR="${TALOS_CLOUD_EDGE_CIDR:-198.18.0.0/15}" \
            TALOS_CLOUD_DNS_FILTER_IP="${TALOS_CLOUD_DNS_FILTER_IP:-10.43.254.53}" \
            TALOS_CLOUD_TRAEFIK_NAMESPACE="${TALOS_CLOUD_TRAEFIK_NAMESPACE:-kube-system}" \
            TALOS_CLOUD_ISSUER="${ISSUER}" \
            TALOS_CLOUD_ENV="${TALOS_CLOUD_ENV:-local}" \
            PLATFORM_NAME="${PLATFORM_NAME:-talos-cloud}" \
            PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}" \
            PLATFORM_DOMAIN_RE="$(printf '%s' "${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}" | sed 's/\./\\./g')" \
            TALOS_CLOUD_NAMESPACE="$TALOS_CLOUD_NAMESPACE" \
            PUBLIC_CONTROLLER_CONTACT="${PUBLIC_CONTROLLER_CONTACT:-hallo@talos-cloud.eu}" \
            PUBLIC_PRIVACY_CONTACT="${PUBLIC_PRIVACY_CONTACT:-privacy@talos-cloud.eu}" \
            KEYCLOAK_REALM_ADMIN_USERNAME="${KEYCLOAK_REALM_ADMIN_USERNAME:-talos-cloud-admin@${PLATFORM_DOMAIN}}" \
            envsubst '$TALOS_CLOUD_PROJECT_ROOT $TALOS_CLOUD_CLUSTER_CIDR $TALOS_CLOUD_SERVICE_CIDR $TALOS_CLOUD_API_CIDR $TALOS_CLOUD_NODE_CIDR $TALOS_CLOUD_EDGE_CIDR $TALOS_CLOUD_DNS_FILTER_IP $TALOS_CLOUD_TRAEFIK_NAMESPACE $TALOS_CLOUD_ISSUER $TALOS_CLOUD_ENV $PLATFORM_NAME $PLATFORM_DOMAIN $PLATFORM_DOMAIN_RE $TALOS_CLOUD_NAMESPACE $PUBLIC_CONTROLLER_CONTACT $PUBLIC_PRIVACY_CONTACT $KEYCLOAK_REALM_ADMIN_USERNAME' >"$out" ||
            fail "could not render ${manifest##*/} of ${app}"
        if [ "$app" = sites ] && [ "${manifest##*/}" = sites.yaml ] &&
            ! grep -Fq "value: ${HOST}" "$out"; then
            fail "this branch's sites.yaml names no branch host — it predates
branch instances: rebase ${BRANCH} onto main and run this again"
        fi
        # A duplicated app's routes must be the branch's own: one naming a shared
        # host would fight the shared instance for it.
        while IFS= read -r named; do
            case "$named" in
                "$HOST" | "www.$HOST") ;;
                *) fail "${app} routes ${named}, which is not this instance's — it
belongs in SHARED_APPS, not in the branch's namespace" ;;
            esac
        done < <(grep -oE 'Host\(`[^`]+`\)|^[[:space:]]*- host: .*' "$out" |
            sed -E 's/^.*Host\(`([^`]+)`\).*$/\1/; s/^[[:space:]]*- host: //')
        "${KUBECTL[@]}" apply -f "$out" >/dev/null ||
            fail "could not apply ${manifest##*/} of ${app}"
    done
}

# A workload the branch dropped must stop: the image it runs no longer carries
# what the old manifest started. The file it lives in is the test, not its name —
# the network policies name the same workloads.
prune_dropped_workloads() {
    local workload file
    for workload in sites sites-sync sites-sessions; do
        case "$workload" in
            sites) file=sites.yaml ;;
            sites-sync) file=sync.yaml ;;
            sites-sessions) file=sessions.yaml ;;
        esac
        [ -f "${RENDERED}/sites/${file}" ] && continue
        echo "==> ${BRANCH} no longer defines ${workload}: removing it"
        "${KUBECTL[@]}" -n "$NAMESPACE" delete \
            deployment,serviceaccount,role,rolebinding,networkpolicy,service \
            -l "app.kubernetes.io/name=${workload}" --ignore-not-found >/dev/null 2>&1 || true
    done
}

run_app_scripts() {
    local app="$1" script
    for script in set-secrets.sh set-config.sh set-configs.sh bootstrap.sh seed.sh; do
        local path="${WORKTREE}/src/apps/${app}/scripts/${script}"
        [ -x "$path" ] || continue
        # SIGNUP_ENABLED=false keeps set-secrets from minting `signup-key` here:
        # a preview serves no sign-up, so the key would be a credential held by a
        # namespace for a feature it does not run.
        (cd "$WORKTREE" && APP="$app" TALOS_CLOUD_NAMESPACE="$NAMESPACE" SIGNUP_ENABLED=false "$path") ||
            fail "${app}: ${script} failed"
    done
}

for app in "${apps[@]:-}"; do
    [ -n "$app" ] || continue
    [ "$app" = "_template" ] && continue
    [ -d "${WORKTREE}/src/apps/${app}/k8s" ] || continue
    # The branch's own rule, not a copy: a preview of a branch that changes what
    # applies renders that branch's answer.
    if ! (cd "$WORKTREE" && . src/scripts/app-applies.sh && app_applies "$app"); then
        echo "==> ${app} is parked or not for ${TALOS_CLOUD_ENV:-local}: skipped"
        continue
    fi
    echo "==> applying ${app} to ${NAMESPACE}"
    render_and_apply "$app"
    run_app_scripts "$app"
done

prune_dropped_workloads

sed -e "s|__NAMESPACE__|${NAMESPACE}|g" -e "s|__HOST__|${HOST}|g" \
    -e "s|__WWW_HOST__|www.${HOST}|g" "${SCRIPT_DIR}/qa/ingress.yaml.tmpl" |
    "${KUBECTL[@]}" apply -f - >/dev/null ||
    fail "could not route ${HOST} to the branch's site"

# ── 8. the hosts: certificate, realm, in-cluster resolution ───────────────────
echo "==> issuing the certificate for ${HOST}"
"${SCRIPT_DIR}/qa-cert.sh" >/dev/null || fail "could not issue the certificate"

echo "==> allowing ${HOST} to sign in"
"${SCRIPT_DIR}/qa-realm.sh" add "$SLUG" || fail "could not allow ${HOST} to sign in"

"${KUBECTL[@]}" -n "$NAMESPACE" annotate --overwrite deployment/sites \
    "${PLATFORM_DOMAIN}/server-commit=$(git -C "$WORKTREE" rev-parse HEAD)" >/dev/null 2>&1 || true

if [ -x "${ROOT}/src/apps/coredns/scripts/set-coredns-hosts.sh" ]; then
    log_file="${ROOT}/storage/logs/apply-coredns.log"
    mkdir -p "${ROOT}/storage/logs"
    if ! (cd "$ROOT" && src/apps/coredns/scripts/set-coredns-hosts.sh) >>"$log_file" 2>&1; then
        fail "CoreDNS hosts update failed (check ${log_file})"
    fi
fi

# The tag never changes, so nothing would restart on a rebuilt image.
for workload in sites sites-sync sites-sessions; do
    "${KUBECTL[@]}" -n "$NAMESPACE" get deployment/"$workload" >/dev/null 2>&1 || continue
    "${KUBECTL[@]}" -n "$NAMESPACE" rollout restart deployment/"$workload" >/dev/null ||
        fail "could not restart ${workload}"
    "${KUBECTL[@]}" -n "$NAMESPACE" rollout status deployment/"$workload" --timeout=180s ||
        fail "${workload} did not become ready"
done

# ── 9. the page itself, built from what this instance builds ──────────────────
[ -d "${PUBLISH_WORK}/.git" ] || fail "no publish work tree at ${PUBLISH_WORK}"
echo "==> building the page this instance will serve"
(cd "$PUBLISH_WORK" && npm ci --no-audit --no-fund >/dev/null && npm run --silent build >/dev/null) ||
    fail "the published site did not build"

if command -v sha256sum >/dev/null; then
    fingerprint() { sha256sum "$1" | cut -d' ' -f1; }
else
    fingerprint() { shasum -a 256 "$1" | cut -d' ' -f1; }
fi

page="$(mktemp)"
want="$(fingerprint "${PUBLISH_WORK}/dist/index.html")"
url="https://${HOST}/"
# A cold instance clones the repository and installs its dependencies in the
# cluster before it serves anything; the build has that long on its own.
deadline=$(($(date +%s) + ${QA_WAIT_SECONDS:-900}))
state="the site did not answer"

echo "==> waiting for ${url} to serve ${BRANCH}"
while :; do
    if curl -skf --max-time 10 "$url" -o "$page"; then
        [ "$(fingerprint "$page")" = "$want" ] && break
        state="the served page is not this branch's build"
    fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
        fail "${url} ${state} after $(( ${QA_WAIT_SECONDS:-900} / 60 )) minutes — check that
${NAMESPACE} can build ${REF} and that its ingress is in place"
    fi
    sleep 5
done

echo "==> ${url} serves ${BRANCH} — ready to QA"
git -C "$WORKTREE" --no-pager log --oneline -1
