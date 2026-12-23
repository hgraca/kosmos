#!/usr/bin/env bash
# Publishes the shared design system and the vendored Decap bundle into existing
# tenant site repositories.
#
# Seeding runs once per site and then leaves the repository alone, so a change to
# the design system or to the admin bundle only reaches an existing `<user>/site`
# or `<org>/website` through this script.
#
#   publish-tenant-sites.sh stage <dir>
#   publish-tenant-sites.sh publish <owner/repo>...
#
# `stage` copies the shared files into a tenant working tree and is testable
# without a cluster; `publish` clones, stages, commits and pushes each repository
# in the list (for example the owner/repo pairs the forge shows for tenants).
set -euo pipefail
PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SOURCE="${TALOS_CLOUD_PUBLISH_SOURCE:-$ROOT}"
DESIGN_SYSTEM="${SOURCE}/src/design-system"
ADMIN_FILES="${SOURCE}/src/apps/sites/platform/public/admin"
KUBECTL=(kubectl --kubeconfig "${TALOS_CLOUD_KUBECONFIG:-${ROOT}/.kube/config}")
NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
FORGE_USER="${FORGEJO_SEED_USER:-${KEYCLOAK_REALM_ADMIN_USERNAME:-${PLATFORM_NAME:-talos-cloud}-admin@${PLATFORM_DOMAIN}}}"
FORGE_USER="${FORGE_USER%%@*}"
WORK="${PUBLISH_TENANT_WORK:-/tmp/talos-cloud-tenant-publish}"

fail() { echo "ERROR: $*" >&2; exit 1; }

usage() {
  cat >&2 <<'EOF'
usage: publish-tenant-sites.sh stage <dir>
       publish-tenant-sites.sh publish <owner/repo>...

  stage <dir>            copy the design system and admin bundle into <dir>
  publish <owner/repo>…  update those tenant repositories and push main
EOF
  exit 1
}

# Copy the shared design system and the admin bundle into a tenant working tree.
# The tenant's own src/, content and config.yml are left alone.
stage() {
  local dest="$1"
  [ -d "${dest}" ] || fail "no such directory: ${dest}"
  [ -d "${DESIGN_SYSTEM}" ] || fail "missing ${DESIGN_SYSTEM}"
  [ -f "${ADMIN_FILES}/decap-cms.js" ] || fail "missing the vendored Decap bundle"
  [ -f "${ADMIN_FILES}/decap-cms.js.LICENSE.txt" ] ||
    fail "missing the Decap licence notice"
  # Tenant sites keep the shared design system at src/design-system.
  mkdir -p "${dest}/src/design-system" "${dest}/public/admin"
  rsync -a --delete --exclude dist/ "${DESIGN_SYSTEM}/" "${dest}/src/design-system/"
  cp "${ADMIN_FILES}/decap-cms.js" "${ADMIN_FILES}/decap-cms.js.LICENSE.txt" \
    "${dest}/public/admin/"
}

# The narrow, long-lived forge token the seed already keeps in sites-sync; no
# new credential is minted (or must be revoked) by this script.
forge_token() {
  local encoded value
  encoded="$("${KUBECTL[@]}" -n "${NAMESPACE}" get secret sites-sync \
    -o jsonpath='{.data.forge-token}' 2>/dev/null)" || return 1
  value="$(printf '%s' "${encoded}" | base64 -d 2>/dev/null)" || return 1
  [ -n "${value}" ] || return 1
  printf '%s\n' "${value}"
}

publish_one() {
  local spec="$1" owner repo dir remote
  [ "$(printf '%s' "${spec}" | tr -cd '/' | wc -c)" -eq 1 ] ||
    fail "expected <owner>/<repo>, got: ${spec}"
  owner="${spec%%/*}"
  repo="${spec#*/}"
  [ -n "${owner}" ] && [ -n "${repo}" ] && [[ "${repo}" != */* ]] ||
    fail "expected <owner>/<repo>, got: ${spec}"

  # Nested by owner and repo so a-b/c and a/b-c cannot collide.
  dir="${WORK}/${owner}/${repo}"
  remote="https://git.${PLATFORM_DOMAIN}/${owner}/${repo}.git"
  mkdir -p "$(dirname "${dir}")"
  if [ -d "${dir}/.git" ]; then
    git -C "${dir}" remote set-url origin "${remote}"
    git -C "${dir}" fetch --quiet --prune origin
  else
    git clone --quiet "${remote}" "${dir}" ||
      fail "could not clone ${spec}"
    git -C "${dir}" remote set-url origin "${remote}"
  fi
  git -C "${dir}" checkout --quiet -B main origin/main

  stage "${dir}"
  git -C "${dir}" add -- \
    src/design-system public/admin/decap-cms.js public/admin/decap-cms.js.LICENSE.txt

  if git -C "${dir}" diff --cached --quiet; then
    echo "==> ${spec}: nothing to publish"
    rm -r "${dir}" 2>/dev/null || true
    return 0
  fi

  git -C "${dir}" -c user.name="${FORGE_USER}" -c user.email="${FORGE_USER}@${PLATFORM_DOMAIN}" \
    commit --quiet -m "chore(site): update the design system and admin bundle" \
    -m "Problems:
- the shared design system and admin bundle are copied only at seed time
- a later change therefore never reaches an existing tenant site

Solutions:
- copy the shared design system and vendored Decap bundle into the repository
- leave the tenant's own content and admin config untouched"
  git -C "${dir}" push --quiet origin "HEAD:refs/heads/main"
  rm -r "${dir}" 2>/dev/null || true
  echo "==> ${spec}: updated"
}

command="${1:-}"
shift || true

case "${command}" in
  stage)
    [ "${#@}" -ge 1 ] || usage
    stage "${1}"
    ;;
  publish)
    [ "${#@}" -ge 1 ] || usage
    token="$(forge_token)" ||
      fail "could not read sites-sync forge-token; run 'make seed' first"
    export TALOS_CLOUD_PUBLISH_TOKEN="${token}"
    askpass="$(mktemp -d)"
    cat >"${askpass}/askpass.sh" <<'ASKPASS'
#!/bin/sh
case "$1" in
  *Username*) printf '%s\n' 'seed-bootstrap' ;;
  *) printf '%s\n' "$TALOS_CLOUD_PUBLISH_TOKEN" ;;
esac
ASKPASS
    chmod 700 "${askpass}" "${askpass}/askpass.sh"
    export GIT_ASKPASS="${askpass}/askpass.sh" GIT_TERMINAL_PROMPT=0
    WORK="$(mktemp -d)"
    trap 'rm -r "${askpass}" "${WORK}" 2>/dev/null || true' EXIT
    for spec in "$@"; do
      publish_one "${spec}"
    done
    ;;
  *) usage ;;
esac
