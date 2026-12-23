#!/usr/bin/env bash
# Publishes the platform site into the talos-cloud/website repository.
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
PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# What is published is the tree this names — a branch's worktree when a branch
# instance is being published, this checkout otherwise.
SOURCE="${TALOS_CLOUD_PUBLISH_SOURCE:-$ROOT}"
PROJECT="${SOURCE}/src/apps/sites/platform"
DESIGN_SYSTEM="${SOURCE}/src/design-system"
PLATFORM_ORG="${PLATFORM_ORG:-${PLATFORM_NAME:-talos-cloud}}"
FORGE_USER="${FORGEJO_SEED_USER:-${KEYCLOAK_REALM_ADMIN_USERNAME:-${PLATFORM_NAME:-talos-cloud}-admin@${PLATFORM_DOMAIN}}}"
FORGE_USER="${FORGE_USER%%@*}"
WORK="${PUBLISH_WORK:-/tmp/talos-cloud-website-publish}"
KUBECTL=(kubectl --kubeconfig "${TALOS_CLOUD_KUBECONFIG:-${ROOT}/.kube/config}")
NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"

fail() { echo "ERROR: $*" >&2; exit 1; }

usage() {
  cat >&2 <<'EOF'
usage: publish-platform-site.sh <stage <dir> | publish> [--with-content] [--ref <branch>]

  --with-content   also copy src/content/, which normally stays as the CMS left it
  --ref <branch>   publish onto <branch> instead of main — a branch instance's own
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
  # --delete on every mirrored tree: a page or script the branch dropped must
  # not survive in the checkout and be published again.
  rsync -a --delete "${PROJECT}/public/" "${dest}/public/"
  rsync -a --delete "${PROJECT}/scripts/" "${dest}/scripts/"
  cp "${PROJECT}/package.json" "${PROJECT}/package-lock.json" "${PROJECT}/astro.config.mjs" "${dest}/"

  if [ "${with_content}" = "yes" ]; then
    rsync -a --delete "${PROJECT}/src/" "${dest}/src/"
  else
    rsync -a --delete --exclude content/ "${PROJECT}/src/" "${dest}/src/"
  fi

  cat > "${dest}/.gitignore" <<'EOF'
node_modules/
dist/
.astro/
design-system/dist/
EOF
}

publish() {
  local with_content="${1:-no}" ref="${2:-main}"

  echo "==> minting a forge token"
  local token
  token="$("${KUBECTL[@]}" -n "${NAMESPACE}" exec deployment/forgejo -- forgejo -w /data \
    admin user generate-access-token --username "${FORGE_USER}" \
    --token-name "publish-$(date +%s)" --scopes all --raw 2>/dev/null)" ||
    fail "could not mint a token; is the cluster up? try 'make up'"
  [ -n "${token}" ] || fail "the forge returned an empty token"

  local remote="https://seed-bootstrap:${token}@git.${PLATFORM_DOMAIN}/${PLATFORM_ORG}/website.git"
  echo "==> syncing ${PLATFORM_ORG}/website (${ref})"
  if [ -d "${WORK}/.git" ]; then
    git -C "${WORK}" remote set-url origin "${remote}"
    git -C "${WORK}" fetch --quiet --prune origin
  else
    git clone --quiet "${remote}" "${WORK}"
    git -C "${WORK}" remote set-url origin "${remote}"
  fi
  # The branch this publish writes onto: its own, if it already exists, so a QA
  # run adds to it; the default branch otherwise, so the first run starts level.
  if git -C "${WORK}" rev-parse --verify --quiet "refs/remotes/origin/${ref}" >/dev/null; then
    git -C "${WORK}" checkout --quiet -B "${ref}" "origin/${ref}"
  else
    git -C "${WORK}" checkout --quiet -B "${ref}" origin/main
  fi

  stage "${WORK}" "${with_content}"

  git -C "${WORK}" add -- \
    .gitignore astro.config.mjs package.json package-lock.json \
    public scripts src design-system

  if git -C "${WORK}" diff --cached --quiet; then
    # A branch that changes nothing in the site still needs its ref to exist, or
    # its instance has nothing to serve.
    if [ "${ref}" != "main" ] &&
      ! git -C "${WORK}" rev-parse --verify --quiet "refs/remotes/origin/${ref}" >/dev/null; then
      git -C "${WORK}" push --quiet origin "HEAD:refs/heads/${ref}" ||
        fail "could not publish ${ref}"
      echo "==> published ${ref} at the default branch's tip: this branch changes nothing in the site"
      return 0
    fi
    echo "==> nothing to publish: the repository already matches"
    return 0
  fi

  git -C "${WORK}" -c user.name="${FORGE_USER}" -c user.email="${FORGE_USER}@${PLATFORM_DOMAIN}" \
    commit --quiet -F - <<'EOF'
chore(site): publish the platform site

Problems:
- the site repository only follows src/apps/sites/platform at seed time
- a change here therefore never reaches the live site on its own

Solutions:
- copy the project and the shared design system into the repository
- leave src/content as the CMS has it, unless asked otherwise
EOF
  git -C "${WORK}" push --quiet origin "HEAD:refs/heads/${ref}"
  echo "==> published ${ref}: $(git -C "${WORK}" log --oneline -1)"
  echo "    the sites service rebuilds within a minute"
}

command="${1:-}"
shift || true

with="no"
ref="main"
positional=()
while [ $# -gt 0 ]; do
  case "$1" in
    --with-content)
      with="yes"
      shift
      ;;
    --ref)
      [ -n "${2:-}" ] || usage
      ref="$2"
      shift 2
      ;;
    *)
      positional+=("$1")
      shift
      ;;
  esac
done

case "${command}" in
  stage)
    if [ "${#positional[@]}" -lt 1 ]; then usage; fi
    stage "${positional[0]}" "${with}"
    ;;
  publish)
    publish "${with}" "${ref}"
    ;;
  *) usage ;;
esac
