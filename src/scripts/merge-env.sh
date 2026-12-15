#!/usr/bin/env bash
# Print .env.dist with .env overrides.
# Usage: merge-env.sh [dist] [env]
set -euo pipefail

DIST="${1:-.env.dist}"
ENV_FILE="${2:-.env}"

if [ ! -f "$DIST" ] || [ ! -r "$DIST" ]; then
    echo "ERROR: .env.dist cannot be read: ${DIST}" >&2
    exit 1
fi
files=("$DIST")
if [ -e "$ENV_FILE" ]; then
    if [ ! -f "$ENV_FILE" ] || [ ! -r "$ENV_FILE" ]; then
        echo "ERROR: .env cannot be read: ${ENV_FILE}" >&2
        exit 1
    fi
    files+=("$ENV_FILE")
fi

if ! merged="$(awk '
    /^[[:space:]]*$/ || /^[[:space:]]*#/ { next }
    {
        line = $0
        sub(/\r$/, "", line)
        sub(/^[[:space:]]*export[[:space:]]+/, "", line)
        eq = index(line, "=")
        if (eq == 0) next
        key = substr(line, 1, eq - 1)
        value = substr(line, eq + 1)
        if (!(key in seen)) {
            order[++count] = key
            seen[key] = 1
        }
        values[key] = value
    }
    END {
        for (i = 1; i <= count; i++) print order[i] "=" values[order[i]]
    }
' "${files[@]}")"; then
    echo "ERROR: could not merge the environment files" >&2
    exit 1
fi

while IFS= read -r line; do
    [ -n "$line" ] || continue
    key="${line%%=*}"
    if [ -n "${!key+x}" ]; then
        printf '%s=%s\n' "$key" "${!key}"
    else
        printf '%s\n' "$line"
    fi
done <<<"$merged"
