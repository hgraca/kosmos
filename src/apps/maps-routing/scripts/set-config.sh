#!/usr/bin/env bash
# Builds the routing data before the manifests are applied: the PV expects the
# directory to exist and the engines must never start without their graphs.
set -euo pipefail

fail() {
    echo "Maps routing config: $*" >&2
    exit 1
}

src/apps/maps-routing/scripts/build-data.sh || fail "could not build the routing data"
