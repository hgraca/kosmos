#!/usr/bin/env bash
# Label-based pod waits exclude completed Job pods.

set -euo pipefail

fail() {
  echo "POD WAIT SELECTOR TEST FAILED: $1" >&2
  exit 1
}

selector='--field-selector=status.phase!=Succeeded,status.phase!=Failed'

# Prints "<waits> <first offending line>" for the file. A wait is one logical
# command — backslash continuations joined — so a selector in another command
# or a comment cannot satisfy it. A label-based wait is a logical command with
# a `wait` token, `--for=delete`, and a bare `pod` token (a named `pod/…` wait
# is out of scope: its pod is named for the run).
scan_script() { # <path>
  awk -v sel="${selector}" '
    function check(part, at) {
      if (part ~ /(^|[[:space:]])wait([[:space:]]|$)/ &&
          part ~ /--for=delete/ &&
          part ~ /(^|[[:space:]])pod([[:space:]]|$)/) {
        waits++
        if (index(part, sel) == 0 && bad == 0) bad = at
      }
    }
    function scan(cmd, at,   parts, n, i) {
      # Commands sharing a line are separate: a selector on one cannot satisfy
      # another.
      n = split(cmd, parts, /;|[|]|&&/)
      for (i = 1; i <= n; i++) check(parts[i], at)
    }
    {
      line = $0
      # A `#` comment is not an argument: strip it before matching, so a
      # selector named in a trailing or continued comment cannot satisfy it.
      if (line ~ /^[[:space:]]*#/) line = ""
      else sub(/[[:space:]]+#.*/, "", line)
      if (cmd == "") start = NR
      if (line ~ /\\[[:space:]]*$/) {
        sub(/\\[[:space:]]*$/, "", line)
        cmd = cmd line " "
        next
      }
      scan(cmd line, start)
      cmd = ""
    }
    END {
      if (cmd != "") scan(cmd, start)
      printf "%d %d\n", waits, bad
    }
  ' "$1"
}

# Walks src's tracked scripts; fails on a bad wait.
scan_all() {
  local script_list script result waits bad scripts=0 waits_seen=0
  if ! script_list="$(git ls-files 'src/*.sh' | sort)"; then
    fail "could not list the repository's shell scripts"
  fi
  [ -n "${script_list}" ] || fail "the repository has no shell scripts under src"
  grep -Fxq 'src/apps/valkey/scripts/set-config.sh' <<<"${script_list}" ||
    fail "the scan must cover app scripts, not only src/scripts"
  while IFS= read -r script; do
    [ -n "${script}" ] || continue
    scripts=$((scripts + 1))
    result="$(scan_script "${script}")"
    waits="${result%% *}"
    bad="${result##* }"
    [ "${bad}" = "0" ] ||
      fail "${script}:${bad}: the label-based pod wait must exclude completed and failed Job pods"
    waits_seen=$((waits_seen + waits))
  done <<<"${script_list}"
  [ "${scripts}" -gt 0 ] || fail "the scan found no shell scripts"
  [ "${waits_seen}" -gt 0 ] ||
    fail "the label-based pod wait scan found no waits; the pattern is stale"
  [ "$(scan_script src/apps/valkey/scripts/set-config.sh)" = "1 0" ] ||
    fail "the scan must count the valkey pod wait and find its selector"
}

echo "    - validating label-based pod waits exclude completed Job pods"

scan_all

# A script listing that fails, or comes back empty, must fail the scan.
if ( git() { return 128; }; scan_all ) >/dev/null 2>&1; then
  fail "a failed script listing must fail the scan"
fi
if ( git() { return 0; }; scan_all ) >/dev/null 2>&1; then
  fail "an empty script listing must fail the scan"
fi

# A wait without the selector must fail, even beside a selector in another
# command or in a comment: prove the scan can fail.
fixture="$(mktemp)"
trap 'rm -f "${fixture}"' EXIT
check_fails() { # <what>
  local result waits bad
  result="$(scan_script "${fixture}")"
  waits="${result%% *}"
  bad="${result##* }"
  [ "${waits}" -gt 0 ] && [ "${bad}" != "0" ] ||
    fail "the scan must reject a ${1}"
}

printf '%s\n' \
  'kubectl wait --for=delete pod \' \
  '  -l app.kubernetes.io/name=sites --timeout=120s' >"${fixture}"
check_fails "label-based pod wait without the phase selector"

printf '%s\n' \
  'kubectl wait --for=delete pod -l app.kubernetes.io/name=sites --timeout=120s' \
  "kubectl wait --for=delete pod -l app.kubernetes.io/name=inbuxa ${selector} --timeout=120s" \
  >"${fixture}"
check_fails "selector-less wait above a wait that carries the selector"

printf '%s\n' \
  'kubectl wait --for=delete pod -l app.kubernetes.io/name=sites --timeout=120s' \
  "  # TODO: add ${selector}" >"${fixture}"
check_fails "selector-less wait above a comment naming the selector"

printf '%s\n' \
  "kubectl wait --for=delete pod -l app.kubernetes.io/name=sites --timeout=120s  # TODO: ${selector}" \
  >"${fixture}"
check_fails "selector-less wait whose trailing comment names the selector"

printf '%s\n' \
  'kubectl wait --for=delete pod \' \
  '  -l app.kubernetes.io/name=sites \' \
  "  # ${selector}" >"${fixture}"
check_fails "selector-less continued wait whose commented line names the selector"

printf '%s\n' \
  "kubectl wait --for=delete pod -l app=old; kubectl wait --for=delete pod -l app=new ${selector}" \
  >"${fixture}"
check_fails "selector-less wait before a selected wait on the same line"

echo "    - every label-based pod wait excludes completed Job pods"
