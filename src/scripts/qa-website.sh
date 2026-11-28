#!/usr/bin/env bash
# Runs a branch's website on a port of its own, so several can be looked at at
# once. The branch is put in a worktree when it is not there yet, its
# dependencies are installed once, and the site's own dev server starts in the
# background. The port is remembered per branch, so asking again reuses the
# running server instead of starting a second one on another port.
#
#   src/scripts/qa-website.sh start <branch>
#   src/scripts/qa-website.sh stop  <branch>
set -euo pipefail

ACTION="${1:-}"
BRANCH="${2:-}"
if [ -z "$ACTION" ] || [ -z "$BRANCH" ]; then
    echo "usage: qa-website.sh start|stop <branch>" >&2
    exit 1
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEV_DIR="$ROOT/.agents"
WORKTREES="$DEV_DIR/worktrees"
STATE_DIR="$DEV_DIR/qa"
PORTS="$STATE_DIR/ports"
PROJECT="src/apps/sites/platform"

HOST="${QA_HOST:-127.0.0.1}"
BASE_PORT="${QA_PORT_BASE:-4321}"
PORT_COUNT="${QA_PORT_COUNT:-50}"
WAIT_SECONDS="${QA_WAIT_SECONDS:-90}"

SLUG="${BRANCH//\//-}"

fail() {
    echo "qa-website: $*" >&2
    exit 1
}

# A listening socket, whatever is behind it. `ss` is exact; the curl probe is the
# fallback and only sees HTTP, which is what these ports serve anyway.
port_in_use() {
    if command -v ss >/dev/null 2>&1; then
        ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$1$"
    else
        curl -sS -o /dev/null --max-time 1 "http://${HOST}:$1/" >/dev/null 2>&1
    fi
}

save_port() {
    mkdir -p "$STATE_DIR"
    if [ -f "$PORTS" ]; then
        awk -v s="$SLUG" '$1 != s' "$PORTS" > "$PORTS.tmp"
    else
        : > "$PORTS.tmp"
    fi
    printf '%s %s\n' "$SLUG" "$1" >> "$PORTS.tmp"
    mv "$PORTS.tmp" "$PORTS"
}

forget_port() {
    [ -f "$PORTS" ] || return 0
    awk -v s="$SLUG" '$1 != s' "$PORTS" > "$PORTS.tmp"
    mv "$PORTS.tmp" "$PORTS"
}

# The worktree git already has for this branch, if any — never a guessed path.
existing_worktree() {
    local here
    here="$(git -C "$ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
    if [ "$here" = "$BRANCH" ]; then
        printf '%s' "$ROOT"
        return 0
    fi
    git -C "$ROOT" worktree list --porcelain 2>/dev/null | awk -v b="refs/heads/$BRANCH" '
        $1 == "worktree" { path = $2 }
        $1 == "branch" && $2 == b { print path; exit }
    '
}

create_worktree() {
    local target="$WORKTREES/$SLUG"
    if git -C "$ROOT" rev-parse --verify --quiet "refs/heads/$BRANCH" >/dev/null; then
        git -C "$ROOT" worktree add --quiet "$target" "$BRANCH" >&2
    elif git -C "$ROOT" rev-parse --verify --quiet "refs/remotes/origin/$BRANCH" >/dev/null; then
        git -C "$ROOT" worktree add --quiet -b "$BRANCH" "$target" "origin/$BRANCH" >&2
    else
        fail "no such branch: ${BRANCH} (neither local nor origin)"
    fi
    printf '%s' "$target"
}

ensure_deps() {
    local project="$1/$PROJECT"
    [ -f "$project/package.json" ] || fail "$1 has no ${PROJECT}, so there is no website to run"
    if [ ! -d "$project/node_modules" ]; then
        echo "qa-website: installing ${PROJECT} dependencies in $1" >&2
        ( cd "$project" && npm ci --no-audit --no-fund >&2 )
    fi
    printf '%s' "$project"
}

# A dev server already running for this project, and the port it answers on:
# Astro's background mode keeps one per project directory, so asking twice must
# find it rather than start a second one that cannot bind.
running_port() {
    # `astro dev status` exits non-zero when nothing runs: that is an answer, not
    # a failure, and pipefail would otherwise abort the whole script.
    ( cd "$1" && npx astro dev status 2>&1 ) \
        | grep -oE '(127\.0\.0\.1|localhost):[0-9]+' \
        | head -1 | cut -d: -f2 || true
}

ready() {
    curl -fsS -o /dev/null --max-time 2 "http://${HOST}:$1/" 2>/dev/null
}

print_url() {
    # The root exists on every branch; the sign-up page only on the branches that
    # carry it, so it is offered when it answers.
    printf '\nQA ready — %s\n\n' "http://${HOST}:$1/"
    printf '  branch    %s\n' "$BRANCH"
    printf '  worktree  %s\n' "$2"
    if curl -fsS -o /dev/null --max-time 2 "http://${HOST}:$1/signup" 2>/dev/null; then
        printf '  sign-up   %s\n' "http://${HOST}:$1/signup"
    fi
    printf '  stop      make qa-website-stop BRANCH=%s\n\n' "$BRANCH"
}

case "$ACTION" in
    start)
        worktree="$(existing_worktree)"
        if [ -z "$worktree" ]; then
            echo "qa-website: putting ${BRANCH} in ${WORKTREES}/${SLUG}" >&2
            worktree="$(create_worktree)"
        fi
        project="$(ensure_deps "$worktree")"

        port="$(running_port "${project}")"
        if [ -n "${port}" ] && ready "${port}"; then
            echo "qa-website: ${BRANCH} is already serving on port ${port}" >&2
            save_port "${port}"
            print_url "${port}" "${worktree}"
            exit 0
        fi

        port=""
        candidate="${BASE_PORT}"
        while [ "${candidate}" -lt $((BASE_PORT + PORT_COUNT)) ]; do
            if ! port_in_use "${candidate}"; then
                port="${candidate}"
                break
            fi
            candidate=$((candidate + 1))
        done
        [ -n "${port}" ] || fail "no free port in ${BASE_PORT}..$((BASE_PORT + PORT_COUNT - 1))"
        save_port "${port}"

        echo "qa-website: starting ${BRANCH} on http://${HOST}:${port}" >&2
        ( cd "${project}" && npm run dev -- --host "${HOST}" --port "${port}" --background >&2 )

        for _ in $(seq 1 "${WAIT_SECONDS}"); do
            ready "${port}" && break
            sleep 1
        done
        if ! ready "${port}"; then
            echo "qa-website: the site did not answer on port ${port}; last log lines:" >&2
            ( cd "${project}" && npx astro dev logs 2>&1 | tail -20 ) >&2 || true
            forget_port
            exit 1
        fi
        print_url "${port}" "${worktree}"
        ;;
    stop)
        worktree="$(existing_worktree)"
        if [ -n "${worktree}" ] && [ -d "${worktree}/${PROJECT}" ]; then
            ( cd "${worktree}/${PROJECT}" && npx astro dev stop >&2 ) || true
        fi
        forget_port
        echo "qa-website: stopped ${BRANCH}"
        ;;
    *)
        fail "unknown action: ${ACTION} (start or stop)"
        ;;
esac
