#!/usr/bin/env bash
# Publishes the platform site into the kosmos/website repository.
#
# Seeding runs once per site and then leaves it alone, so a change to the platform
# project only reaches the live site through this. Two steps are separated on
# purpose: `stage` copies files into a working tree and is testable without a
# cluster, and `publish` clones, stages, commits and pushes.
#
#   publish-platform-site.sh stage <dir> [--with-content]
#   publish-platform-site.sh publish [--with-content]
#
# By default `src/content/` is left as the CMS has it; --with-content takes the
# copy held in this repository as well.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PROJECT="${ROOT}/src/apps/sites/platform"
DESIGN_SYSTEM="${ROOT}/src/design-system"
PLATFORM_ORG="${PLATFORM_ORG:-kosmos}"
FORGE_USER="${FORGEJO_SEED_USER:-kosmos-admin}"
WORK="${PUBLISH_WORK:-/tmp/kosmos-website-publish}"
KUBECTL=(kubectl --kubeconfig "${ROOT}/.kube/config")
NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"

fail() { echo "ERROR: $*" >&2; exit 1; }

usage() {
  cat >&2 <<'EOF'
usage: publish-platform-site.sh <stage <dir> | publish> [--with-content]

  --with-content   also copy src/content/, which normally stays as the CMS left it
EOF
  exit 1
}

# Copies the project and the shared design system into a repository working tree.
stage() {
  local dest="$1" with_content="${2:-no}"
  [ -d "${dest}" ] || fail "no such directory: ${dest}"
  [ -d "${PROJECT}" ] || fail "missing ${PROJECT}"
  [ -d "${DESIGN_SYSTEM}" ] || fail "missing ${DESIGN_SYSTEM}"

  mkdir -p "${dest}/design-system" "${dest}/public" "${dest}/scripts" "${dest}/src"
  rsync -a --delete --exclude dist/ "${DESIGN_SYSTEM}/" "${dest}/design-system/"
  rsync -a "${PROJECT}/public/" "${dest}/public/"
  rsync -a "${PROJECT}/scripts/" "${dest}/scripts/"
  cp "${PROJECT}/package.json" "${PROJECT}/package-lock.json" "${PROJECT}/astro.config.mjs" "${dest}/"

  if [ "${with_content}" = "yes" ]; then
    rsync -a "${PROJECT}/src/" "${dest}/src/"
  else
    rsync -a --exclude content/ "${PROJECT}/src/" "${dest}/src/"
  fi

  cat > "${dest}/.gitignore" <<'EOF'
node_modules/
dist/
.astro/
design-system/dist/
EOF
}

publish() {
  local with_content="${1:-no}"

  echo "==> minting a forge token"
  local token
  token="$("${KUBECTL[@]}" -n "${NAMESPACE}" exec deployment/forgejo -- forgejo -w /data \
    admin user generate-access-token --username "${FORGE_USER}" \
    --token-name "publish-$(date +%s)" --scopes all --raw 2>/dev/null)" ||
    fail "could not mint a token; is the cluster up? try 'make up'"
  [ -n "${token}" ] || fail "the forge returned an empty token"

  local remote="https://seed-bootstrap:${token}@git.kosmos.local/${PLATFORM_ORG}/website.git"
  echo "==> syncing ${PLATFORM_ORG}/website"
  if [ -d "${WORK}/.git" ]; then
    git -C "${WORK}" remote set-url origin "${remote}"
    git -C "${WORK}" pull --quiet --ff-only origin main
  else
    git clone --quiet "${remote}" "${WORK}"
  fi

  stage "${WORK}" "${with_content}"

  git -C "${WORK}" add -- \
    .gitignore astro.config.mjs package.json package-lock.json \
    public scripts src design-system

  if git -C "${WORK}" diff --cached --quiet; then
    echo "==> nothing to publish: the repository already matches"
    return 0
  fi

  git -C "${WORK}" -c user.name="${FORGE_USER}" -c user.email="${FORGE_USER}@kosmos.local" \
    commit --quiet -F - <<'EOF'
chore(site): publish the platform site

Problems:
- the site repository only follows src/apps/sites/platform at seed time
- a change here therefore never reaches the live site on its own

Solutions:
- copy the project and the shared design system into the repository
- leave src/content as the CMS has it, unless asked otherwise
EOF
  git -C "${WORK}" push --quiet origin main
  echo "==> published: $(git -C "${WORK}" log --oneline -1)"
  echo "    the sites service rebuilds within a minute"
}

command="${1:-}"
shift || true

case "${command}" in
  stage)
    [ -n "${1:-}" ] || usage
    dir="$1"; shift || true
    with="no"; [ "${1:-}" = "--with-content" ] && with="yes"
    stage "${dir}" "${with}"
    ;;
  publish)
    with="no"; [ "${1:-}" = "--with-content" ] && with="yes"
    publish "${with}"
    ;;
  *) usage ;;
esac
