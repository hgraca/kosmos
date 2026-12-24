#!/usr/bin/env bash
# Builds the OSRM MLD routing graphs the app serves, for the Netherlands.
#
# The extract and graphs are too large for an image, so they live in the
# platform storage volume and are built once on the host. The pods only load
# the finished graphs.
set -euo pipefail

OSRM_IMAGE="ghcr.io/project-osrm/osrm-backend:v26.11.0-debian@sha256:e1929ae2818226284d7ef007329098a30851c11528ab3712bc9c8d68da78278b"
EXTRACT="netherlands-latest.osm.pbf"
EXTRACT_URL="https://download.geofabrik.de/europe/netherlands/${EXTRACT}"

fail() {
    echo "Maps routing build: $*" >&2
    exit 1
}

common_dir="$(git rev-parse --git-common-dir)"
case "$common_dir" in
    /*) ;;
    *) common_dir="$(cd "$common_dir" && pwd)" ;;
esac
ROOT="${TALOS_CLOUD_PROJECT_ROOT:-$(dirname "$common_dir")}"
DATA_DIR="${ROOT}/storage/maps-routing"
mkdir -p "$DATA_DIR"
if [ ! -w "$DATA_DIR" ]; then
    fail "${DATA_DIR} is not writable by $(id -un) — fix its ownership before applying"
fi
# Two applies must never write the same data at once: the lock serialises the
# download, the graph build and the version swap.
exec 9>"${DATA_DIR}/.build.lock"
flock -w 1800 9 || fail "timed out waiting for another routing data build"

if [ ! -f "${DATA_DIR}/${EXTRACT}" ]; then
    echo "Downloading ${EXTRACT} from Geofabrik"
    part="${DATA_DIR}/${EXTRACT}.part"
    for attempt in 1 2 3; do
        curl -fSL --retry 3 --retry-delay 2 -o "$part" "$EXTRACT_URL" ||
            { rm -f "$part"; fail "could not download ${EXTRACT}"; }
        curl -fSL --retry 3 --retry-delay 2 -o "${part}.md5" "${EXTRACT_URL}.md5" ||
            { rm -f "$part" "${part}.md5"; fail "could not download ${EXTRACT}.md5"; }
        expected_md5="$(awk 'NR == 1 {print $1}' "${part}.md5")"
        rm -f "${part}.md5"
        actual_md5="$(md5sum "$part" | cut -d' ' -f1)"
        if [[ "$expected_md5" =~ ^[0-9a-f]{32}$ ]] && [ "$actual_md5" = "$expected_md5" ]; then
            break
        fi
        rm -f "$part"
        [ "$attempt" -lt 3 ] ||
            fail "${EXTRACT} did not match its md5 sidecar after ${attempt} attempts — retry the download"
    done
    mv "$part" "${DATA_DIR}/${EXTRACT}"
fi
extract_sha256="$(sha256sum "${DATA_DIR}/${EXTRACT}" | cut -d' ' -f1)"

# Each extract version builds into its own directory; the pods read through the
# `current` symlink, swapped atomically after the complete graph is readable.
version="${extract_sha256:0:12}"
graph_root="${DATA_DIR}/graphs/${version}"
rebuilt=0
for profile in car bicycle foot; do
    out_dir="${graph_root}/${profile}"
    if [ -f "${out_dir}/netherlands.osrm.mldgr" ] &&
        [ "$(cat "${out_dir}/netherlands.osm.sha256" 2>/dev/null)" = "$extract_sha256" ] &&
        [ -r "${out_dir}/netherlands.osrm.fileIndex" ]; then
        echo "Routing graph ${profile} already built"
        continue
    fi
    build_dir="${out_dir}.tmp"
    rm -rf "$build_dir"
    mkdir -p "$build_dir"
    ln -f "${DATA_DIR}/${EXTRACT}" "${build_dir}/netherlands.osm.pbf"
    echo "Building the ${profile} routing graph"
    # osrm-customize writes fileIndex 0600 as root; the pod runs unprivileged.
    docker run --rm -v "${DATA_DIR}:/data" "$OSRM_IMAGE" sh -c \
        "osrm-extract -p /opt/${profile}.lua /data/graphs/${version}/${profile}.tmp/netherlands.osm.pbf \
            && osrm-partition /data/graphs/${version}/${profile}.tmp/netherlands.osrm \
            && osrm-customize /data/graphs/${version}/${profile}.tmp/netherlands.osrm \
            && chmod -R a+rX /data/graphs/${version}/${profile}.tmp" ||
        fail "could not build the ${profile} routing graph"
    rm -f "${build_dir}/netherlands.osm.pbf"
    printf '%s\n' "$extract_sha256" > "${build_dir}/netherlands.osm.sha256"
    rm -rf "$out_dir"
    mv "$build_dir" "$out_dir"
    rebuilt=1
done

target="graphs/${version}"
if [ "$(readlink "${DATA_DIR}/current" 2>/dev/null || true)" != "$target" ]; then
    ln -sfn "$target" "${DATA_DIR}/current.new"
    mv -Tf "${DATA_DIR}/current.new" "${DATA_DIR}/current"
    rebuilt=1
fi
for dir in "${DATA_DIR}"/graphs/*; do
    [ -d "$dir" ] || continue
    [ "$(basename "$dir")" = "$version" ] && continue
    rm -rf "$dir"
done
for stale in "${DATA_DIR}"/*.osm.pbf; do
    [ -f "$stale" ] || continue
    [ "$(basename "$stale")" = "$EXTRACT" ] && continue
    rm -f "$stale"
done
if [ "$rebuilt" -eq 1 ]; then
    : > "${DATA_DIR}/.rebuilt"
fi

echo "Maps routing data is ready in ${DATA_DIR}"
