#!/usr/bin/env bash
# `make qa-website` puts a branch in a worktree and serves its site on a port of
# its own. Several branches must be able to run at once, and asking twice must
# find the server that is already up instead of starting a second one.

set -euo pipefail

fail() {
  echo "QA-WEBSITE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the qa-website target"

SCRIPT="src/scripts/qa-website.sh"
MAKEFILE="Makefile"

for f in "$SCRIPT" "$MAKEFILE"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the make target asks for a branch"
if ! grep -Fq 'BRANCH is required: make qa-website BRANCH=<branch>' "$MAKEFILE"; then
  fail "the target must refuse to guess which branch to serve"
fi
if ! grep -Fq 'src/scripts/qa-website.sh start "$(BRANCH)"' "$MAKEFILE"; then
  fail "the target must hand the branch to the script"
fi
if ! grep -Fq 'src/scripts/qa-website.sh stop "$(BRANCH)"' "$MAKEFILE"; then
  fail "a server started here must be stoppable by the same name"
fi

echo "      - checking the script refuses before doing anything"
usage="$(bash "$SCRIPT" 2>&1 || true)"
printf '%s' "$usage" | grep -Fq 'usage: qa-website.sh start|stop <branch>' ||
  fail "no branch must print the usage, not start a server"

unknown="$(bash "$SCRIPT" start devbot/definitely-not-a-branch 2>&1 || true)"
printf '%s' "$unknown" | grep -Fq 'no such branch' ||
  fail "an unknown branch must be named, not given a worktree"

echo "      - checking a branch that is not in a worktree gets one"
if ! grep -Fq 'git -C "$ROOT" worktree add' "$SCRIPT"; then
  fail "the branch must be put in a worktree through git, not a guessed path"
fi
if ! grep -Fq 'refs/remotes/origin/$BRANCH' "$SCRIPT"; then
  fail "a branch that only exists on origin must still be servable"
fi

echo "      - checking a server already up is found, not duplicated"
if ! grep -Fq 'astro dev status' "$SCRIPT"; then
  fail "the running server must be discovered, not assumed"
fi
if ! grep -Fq 'already serving' "$SCRIPT"; then
  fail "asking twice must say where the server is instead of restarting"
fi

echo "      - checking a second branch takes another port"
if ! grep -Fq 'candidate=$((candidate + 1))' "$SCRIPT"; then
  fail "the port must be searched, so two branches can be up at once"
fi
if ! grep -Fq 'port_in_use' "$SCRIPT"; then
  fail "the search must check what is already listening"
fi

echo "      - checking the URL is printed ready to click"
if ! grep -Fq 'QA ready — %s' "$SCRIPT"; then
  fail "the target must answer with the address, on its own line"
fi
if ! grep -Fq 'http://${HOST}:$1/' "$SCRIPT"; then
  fail "the address must be a bare URL, which a terminal links"
fi

echo "    qa-website contract is valid"
