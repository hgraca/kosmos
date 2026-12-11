#!/usr/bin/env bash
# What branch instances are up on this cluster, and where each one is served.
#
#   qa-list.sh
#
# The list comes from the namespace label the boot writes, so it reflects the
# cluster rather than a file that can fall behind it.
set -euo pipefail

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMMON_DIR="$(git -C "${SCRIPT_DIR}/../.." rev-parse --git-common-dir 2>/dev/null || true)"
[ -n "$COMMON_DIR" ] || fail "not inside a git checkout"
ROOT="$(cd "${SCRIPT_DIR}/../.." && cd "${COMMON_DIR}/.." && pwd)"

KUBECTL=(kubectl --kubeconfig "${ROOT}/.kube/config")

# A failed listing is not an empty cluster: it would read as "nothing is up".
rows="$("${KUBECTL[@]}" get namespaces -l kosmos.local/qa \
    -o jsonpath='{range .items[*]}{.metadata.labels.kosmos\.local/qa}{" "}{.metadata.annotations.kosmos\.local/branch}{" "}{.metadata.creationTimestamp}{"\n"}{end}')" ||
    fail "cannot read the cluster's namespaces"

if [ -z "$rows" ]; then
    echo "no branch instances are up"
    exit 0
fi

printf '%-32s %-28s %-12s %s\n' "HOST" "BRANCH" "AGE" "NAMESPACE"
while read -r slug branch created; do
    [ -n "$slug" ] || continue
    age="$(date -d "$created" +%s 2>/dev/null || echo "")"
    if [ -n "$age" ]; then
        minutes=$((($(date +%s) - age) / 60))
        if [ "$minutes" -ge 1440 ]; then
            age="$((minutes / 1440))d"
        elif [ "$minutes" -ge 60 ]; then
            age="$((minutes / 60))h"
        else
            age="${minutes}m"
        fi
    fi
    printf '%-32s %-28s %-12s %s\n' "${slug}.kosmos.local" "${branch:--}" "$age" "qa-${slug}"
done <<<"$rows"
