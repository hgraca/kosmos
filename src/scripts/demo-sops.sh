#!/usr/bin/env bash
# Writes a SOPS-encrypted Kubernetes Secret into a demo overlay.
#
# The values are read from stdin as KEY=VALUE lines, never from arguments, so
# the plaintext stays out of shell history and process listings. The plaintext
# lives only in a temporary file: the creation rule in .sops.yaml encrypts
# data/stringData and leaves the rest of the manifest readable, and KSOPS in
# the Argo CD repo-server decrypts it again (the age private key is the
# cluster's, never git's).
#
# Usage: demo-sops.sh <overlay-dir> <secret-name> < values.env
# Needs `sops` on PATH; the recipient comes from .sops.yaml at the repo root.
set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: demo-sops.sh <overlay-dir> <secret-name> < values.env" >&2
    exit 1
fi

dir="$1"
name="$2"

# A Secret name is a DNS-1123 subdomain: lowercase alphanumerics with '-' or
# '.' inside, starting and ending on an alphanumeric, at most 253 characters in
# total and 63 per dot-separated label.
if [ "${#name}" -gt 253 ] ||
    ! printf '%s\n' "$name" |
    grep -Eq '^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$'; then
    echo "demo-sops.sh: invalid secret name: $name" >&2
    exit 1
fi
IFS=. read -r -a labels <<<"$name"
for label in "${labels[@]}"; do
    if [ "${#label}" -gt 63 ]; then
        echo "demo-sops.sh: secret name label longer than 63 characters: $label" >&2
        exit 1
    fi
done

if [ ! -d "$dir" ]; then
    echo "No overlay directory at $dir" >&2
    exit 1
fi

if [ -t 0 ]; then
    echo "demo-sops.sh reads KEY=VALUE lines on stdin: demo-sops.sh $dir $name < values.env" >&2
    exit 1
fi

command -v sops >/dev/null 2>&1 || {
    echo "demo-sops.sh needs sops on PATH" >&2
    exit 1
}

plain="$(mktemp "${TMPDIR:-/tmp}/talos-cloud-plain.XXXXXX.yaml")"
tmp_out="$(mktemp "${TMPDIR:-/tmp}/talos-cloud-sops.XXXXXX.yaml")"
trap 'rm -f "$plain" "$tmp_out"' EXIT

{
    printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: %s\n' "$name"
    printf '  namespace: %s\ntype: Opaque\nstringData:\n' "${TALOS_CLOUD_NAMESPACE:-talos-cloud}"
    count=0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "" | '#'*) continue ;;
        esac
        key="${line%%=*}"
        if [ "$key" = "$line" ]; then
            echo "demo-sops.sh: expected KEY=VALUE, got a line without =" >&2
            exit 1
        fi
        value="${line#*=}"
        if ! printf '%s\n' "$key" | grep -Eq '^[A-Za-z0-9_.-]+$'; then
            echo "demo-sops.sh: invalid secret key: ${key}" >&2
            exit 1
        fi
        # Single-quoted, so YAML keeps any value a string; the only character
        # that needs escaping in a single-quoted scalar is the quote itself.
        printf "  %s: '%s'\n" "$key" "${value//\'/\'\'}"
        count=$((count + 1))
    done
    if [ "$count" -eq 0 ]; then
        echo "demo-sops.sh: no KEY=VALUE lines on stdin" >&2
        exit 1
    fi
} > "$plain"

out="$dir/$name.sops.yaml"
sops --encrypt --filename-override "$out" --input-type yaml --output-type yaml "$plain" > "$tmp_out"
mv "$tmp_out" "$out"
printf 'encrypted %s\n' "$out"
