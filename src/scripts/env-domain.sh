#!/usr/bin/env bash
# Prints the domain an environment serves on: the one declaration the Makefile,
# load-env.sh and the remote-environment scripts all ask.
#
# Usage: env-domain.sh <environment> [platform-name]
set -u

env="${1:-}"
name="${2:-${PLATFORM_NAME:-talos-cloud}}"

case "$env" in
  local) printf '%s.local\n' "$name" ;;
  demo | staging | prod)
    # The remote environments all serve their records from the fixed
    # talos-cloud.eu zone, so a renamed platform has no domain there.
    if [ "$name" != "talos-cloud" ]; then
      printf 'env-domain.sh: remote environments are fixed on the talos-cloud.eu zone; PLATFORM_NAME must be talos-cloud (got: %s)\n' "$name" >&2
      exit 1
    fi
    case "$env" in
      demo) printf 'demo.talos-cloud.eu\n' ;;
      staging) printf 'stg.talos-cloud.eu\n' ;;
      prod) printf 'talos-cloud.eu\n' ;;
    esac
    ;;
  *)
    printf 'env-domain.sh: unknown environment: %s (local, demo, staging, prod)\n' "$env" >&2
    exit 1
    ;;
esac
