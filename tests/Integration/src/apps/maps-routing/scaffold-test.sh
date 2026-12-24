#!/usr/bin/env bash
# shellcheck disable=SC2016  # manifest and script variables are matched literally

set -euo pipefail

fail() {
  echo "MAPS ROUTING SCAFFOLD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the self-hosted OSRM routing app"

for file in \
  src/apps/maps-routing/README.md \
  src/apps/maps-routing/k8s/workload.yaml \
  src/apps/maps-routing/k8s/storage.yaml \
  src/apps/maps-routing/k8s/ingress.yaml \
  src/apps/maps-routing/k8s/network-policy.yaml; do
  [ -f "$file" ] || fail "missing $file"
done
for script in build-data.sh set-config.sh bootstrap.sh; do
  [ -x "src/apps/maps-routing/scripts/$script" ] ||
    fail "src/apps/maps-routing/scripts/$script must be executable"
done

WORKLOAD="src/apps/maps-routing/k8s/workload.yaml"
BUILD="src/apps/maps-routing/scripts/build-data.sh"

echo "      - checking the OSRM image is pinned by digest everywhere"
image_re='ghcr\.io/project-osrm/osrm-backend:v26\.11\.0-debian@sha256:[0-9a-f]{64}'
[ "$(grep -cE "image: ${image_re}" "$WORKLOAD")" -eq 3 ] ||
  fail "one Deployment per profile must all run the pinned OSRM image"
grep -Eq "^OSRM_IMAGE=\"${image_re}\"$" "$BUILD" ||
  fail "the host data build must run the same pinned OSRM image"

echo "      - checking one engine per profile is served and routed"
for profile in car bicycle foot; do
  grep -Fq "name: maps-routing-${profile}" "$WORKLOAD" ||
    fail "missing the ${profile} Service/Deployment"
  grep -Fq "claimName: maps-routing-data-pvc" "$WORKLOAD" ||
    fail "the deployments must mount the data claim"
  grep -Eq "path: /route/v1/${profile}" src/apps/maps-routing/k8s/ingress.yaml ||
    fail "the ingress must route /route/v1/${profile}"
done
grep -Fq 'host: routing.${PLATFORM_DOMAIN}' src/apps/maps-routing/k8s/ingress.yaml ||
  fail "the engines answer on routing.talos-cloud.local"
grep -Fq 'talos-cloud-security-headers@kubernetescrd' src/apps/maps-routing/k8s/ingress.yaml ||
  fail "the routing ingress carries the platform security headers"
grep -Fq 'readOnly: true' "$WORKLOAD" ||
  fail "the engine pods only read the data volume"
[ "$(grep -c -- '- --mmap=1' "$WORKLOAD")" -eq 3 ] ||
  fail "every engine must map its graphs (--mmap=1) to fit the memory limit"
[ "$(grep -c -- '/data/current/' "$WORKLOAD")" -eq 3 ] ||
  fail "every engine must read through the atomically swapped current link"
grep -Fq 'seccompProfile:' "$WORKLOAD" || fail "the workload needs a seccomp profile"
grep -Fq 'runAsNonRoot: true' "$WORKLOAD" || fail "the workload must run as non-root"

echo "      - checking the data volume lives on the project storage"
STORAGE="src/apps/maps-routing/k8s/storage.yaml"
grep -Fq 'path: "${TALOS_CLOUD_PROJECT_ROOT}/storage/maps-routing"' "$STORAGE" ||
  fail "the PV must point at the project's storage volume"
grep -Fq 'type: Directory' "$STORAGE" ||
  fail "the PV must require the data directory the pre-manifest build creates"
grep -Fq 'kind: PersistentVolumeClaim' "$STORAGE" ||
  fail "the manifests must declare the data claim"
grep -Fq 'not writable' "$BUILD" ||
  fail "the build must report a non-writable data directory"

echo "      - checking the routing app is fenced to the ingress"
POLICY="src/apps/maps-routing/k8s/network-policy.yaml"
grep -Fq 'name: maps-routing-default-deny' "$POLICY" ||
  fail "the policy must deny by default"
grep -Fq 'app.kubernetes.io/name: traefik' "$POLICY" ||
  fail "only the ingress controller may reach the engines"
if grep -Eq '^[[:space:]]*egress:' "$POLICY"; then
  fail "the engines need no egress; an allowance is an unused door"
fi

echo "      - checking the host data build is content-addressed and idempotent"
grep -Fq 'EXTRACT="netherlands-latest.osm.pbf"' "$BUILD" ||
  fail "the extract must be the latest Geofabrik Netherlands snapshot"
grep -Fq 'https://download.geofabrik.de/europe/netherlands/${EXTRACT}' "$BUILD" ||
  fail "the extract must come from the Geofabrik Netherlands directory"
if grep -Fq 'EXTRACT_SHA256=' "$BUILD"; then
  fail "the extract must not pin a rotating Geofabrik snapshot digest"
fi
grep -Fq 'sha256sum "${DATA_DIR}/${EXTRACT}"' "$BUILD" ||
  fail "the extract must be hashed to version its routing graph"
grep -Fq '${EXTRACT_URL}.md5' "$BUILD" ||
  fail "the download must be checked against the Geofabrik md5 sidecar"
grep -Fq 'for attempt in 1 2 3; do' "$BUILD" ||
  fail "a rotating extract must be retried as a pair with its md5 sidecar"
grep -Fq 'for stale in "${DATA_DIR}"/*.osm.pbf; do' "$BUILD" ||
  fail "stale cached extracts must be pruned"
grep -Fq 'for profile in car bicycle foot; do' "$BUILD" ||
  fail "the build must produce the car, bicycle and foot graphs"
if ! grep -Fq 'osrm-extract' "$BUILD" || ! grep -Fq 'osrm-partition' "$BUILD" ||
  ! grep -Fq 'osrm-customize' "$BUILD"; then
  fail "the build must run the OSRM MLD pipeline"
fi
grep -Fq 'chmod -R a+rX' "$BUILD" ||
  fail "the graphs must be readable by the unprivileged pod"
grep -Fq 'netherlands.osrm.mldgr' "$BUILD" ||
  fail "a built profile must be recognised and skipped on re-apply"
if ! grep -Fq 'netherlands.osm.sha256' "$BUILD" || ! grep -Fq 'netherlands.osrm.fileIndex' "$BUILD"; then
  fail "the skip must be keyed on the extract checksum and the readable graph"
fi
if ! grep -Fq 'version="${extract_sha256:0:12}"' "$BUILD"; then
  fail "the graph version must come from the downloaded extract's checksum"
fi
grep -Fq 'flock' "$BUILD" ||
  fail "the host build must serialise concurrent applies"
grep -Fq 'graphs/' "$BUILD" ||
  fail "each extract version must build in its own directory"
grep -Fq 'readlink' "$BUILD" ||
  fail "the current graph link must be swapped atomically"
grep -Fq '.rebuilt' "$BUILD" ||
  fail "a rebuilt graph must mark the deployments for restart"

echo "      - checking the pre-manifest hook builds and the bootstrap waits"
SET_CONFIG="src/apps/maps-routing/scripts/set-config.sh"
grep -Fq 'build-data.sh' "$SET_CONFIG" ||
  fail "the pre-manifest config hook must build the data"
BOOTSTRAP="src/apps/maps-routing/scripts/bootstrap.sh"
if grep -Fq 'build-data.sh' "$BOOTSTRAP"; then
  fail "the bootstrap must only wait: the data is built before the manifests"
fi
grep -Fq '.rebuilt' "$BOOTSTRAP" ||
  fail "the bootstrap must restart the engines after a rebuild"
grep -Fq 'rollout restart' "$BOOTSTRAP" ||
  fail "the bootstrap must roll the deployments onto rebuilt graphs"
for profile in car bicycle foot; do
  grep -Fq "maps-routing-\${profile}" "$BOOTSTRAP" ||
    fail "the bootstrap must wait for the ${profile} deployment"
done

echo "    - the self-hosted OSRM routing app is valid"
