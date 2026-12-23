#!/usr/bin/env bash
# Re-issues the host certificate with every live branch instance's hosts in it.
#
# The wildcard covers `<slug>.talos-cloud.local`, so the apex of a branch is already
# served; `www.<slug>.talos-cloud.local` is two labels deep and has to be named. The
# set comes from the cluster, not from arguments, so a teardown cannot leave a
# stale name behind and a second run cannot forget one.
#
#   qa-cert.sh            re-issue and install for every live instance
set -euo pipefail

# The main checkout owns .certs and the kubeconfig, even from
# a worktree: they are the platform's, not a branch's.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMMON_DIR="$(git -C "${SCRIPT_DIR}/../.." rev-parse --git-common-dir 2>/dev/null || true)"
[ -n "$COMMON_DIR" ] || { echo "ERROR: not inside a git checkout" >&2; exit 1; }
ROOT="$(cd "${SCRIPT_DIR}/../.." && cd "${COMMON_DIR}/.." && pwd)"
KUBECTL=(kubectl --kubeconfig "${ROOT}/.kube/config")
PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"
PLATFORM_DOMAIN_RE="${PLATFORM_DOMAIN//./\\.}"
CERT="${ROOT}/.certs/${PLATFORM_DOMAIN}-cert.pem"
KEY="${ROOT}/.certs/${PLATFORM_DOMAIN}-key.pem"

fail() { echo "ERROR: $*" >&2; exit 1; }

command -v mkcert >/dev/null || fail "mkcert is not installed"

# A failed listing is not an empty cluster: it would quietly drop every branch
# name.
live_slugs() {
    "${KUBECTL[@]}" get namespaces -l "${PLATFORM_DOMAIN}/qa" \
        -o jsonpath="{range .items[*]}{.metadata.labels.${PLATFORM_DOMAIN_RE}/qa}{\"\\n\"}{end}"
}

issue() {
    local slugs names
    slugs="$(live_slugs)" || fail "cannot list the cluster's namespaces"

    names=("*.${PLATFORM_DOMAIN}" "${PLATFORM_DOMAIN}" 'localhost2' '127.0.0.2')
    while IFS= read -r slug; do
        [ -n "$slug" ] || continue
        names+=("www.${slug}.${PLATFORM_DOMAIN}")
    done <<<"${slugs}"

    mkdir -p "${ROOT}/.certs"
    mkcert -cert-file "$CERT" -key-file "$KEY" "${names[@]}" >/dev/null ||
        fail "could not issue the certificate"

    "${KUBECTL[@]}" -n kube-system create secret tls traefik-dashboard-tls \
        --cert="$CERT" --key="$KEY" --dry-run=client -o yaml |
        "${KUBECTL[@]}" apply -f - >/dev/null || fail "could not install the certificate"

    echo "==> certificate carries ${#names[@]} names"
}

# Two instances can boot at once, each re-issuing from the list it saw: a write
# that lost that race does not name the other's host. The certificate is read
# back against a fresh listing, and redone once if it fell short.
for attempt in 1 2; do
    issue
    missing=no
    # Captured, not substituted into the loop: a failed listing inside a
    # here-string would read as an empty one and pass.
    live="$(live_slugs)" || fail "cannot list the cluster's namespaces while verifying"
    while IFS= read -r slug; do
        [ -n "$slug" ] || continue
        openssl x509 -in "$CERT" -noout -text | grep -q "www.${slug}.${PLATFORM_DOMAIN}" ||
            missing=yes
    done <<<"${live}"

    [ "$missing" = no ] && break
    [ "$attempt" -lt 2 ] || fail "the certificate keeps losing an instance's host — re-run once the cluster settles"
    echo "==> an instance appeared while this ran; issuing again" >&2
done
