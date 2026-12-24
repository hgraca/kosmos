# Maps routing

The OSRM routing engine behind the Nextcloud Maps app: directions for car,
bicycle and foot over the Netherlands OpenStreetMap extract, on our own
infrastructure.

    https://routing.talos-cloud.local/route/v1/car/...
    https://routing.talos-cloud.local/route/v1/bicycle/...
    https://routing.talos-cloud.local/route/v1/foot/...

It is a second process, not a Nextcloud app: the browser calls OSRM directly
(the Maps app allows the configured routing URL's origin in its CSP), and the
drive's seed points `osrmCarURL`, `osrmBikeURL` and `osrmFootURL` at the shared
base `https://routing.talos-cloud.local/route/v1`. The plugin appends the profile and
coordinates, which is why the Ingress routes one path per profile.

## How it is deployed

Raw manifests — the upstream project publishes an image and no chart:

| File                      | What it carries                                             |
| ------------------------- | ----------------------------------------------------------- |
| `k8s/workload.yaml`       | one Deployment and Service per profile (car, bicycle, foot) |
| `k8s/storage.yaml`        | a hostPath PV under `storage/maps-routing` and its claim    |
| `k8s/ingress.yaml`        | `routing.talos-cloud.local` with one route path per profile |
| `k8s/network-policy.yaml` | deny-all, the ingress in; no egress                         |

`ghcr.io/project-osrm/osrm-backend:v26.11.0-debian` is pinned by tag and digest.
The pod mounts the volume read-only, runs as an unprivileged user with a
read-only root filesystem, and never parses OpenStreetMap data — that happens
once on the host.

## The data

`scripts/build-data.sh` obtains the Geofabrik Netherlands extract
(`netherlands-latest.osm.pbf`, checked against its rotating md5 sidecar and
retried as a pair if the snapshot rotates mid-download) and, per profile, runs
`osrm-extract`, `osrm-partition` and `osrm-customize` in the pinned image.
Each extract version builds into
`storage/maps-routing/graphs/<checksum>/<profile>/`, and the pods read through
the `current` symlink, which is swapped atomically only once a complete,
readable graph exists — the stamp is written after the `chmod` that makes the
graph readable by the unprivileged pod. A host lock serialises concurrent
applies so two never write the same data at once. `scripts/set-config.sh` runs
the build before the manifests are applied (the apply loop's config hook), and
`scripts/bootstrap.sh` waits for the three pods; a rebuilt graph leaves a
marker the bootstrap uses to roll the deployments onto the new files.

The source extract is a cached OpenStreetMap snapshot; Geofabrik rotates its
dated files, so the URL uses `netherlands-latest.osm.pbf`. Delete the cached
`storage/maps-routing/netherlands-latest.osm.pbf` to pick up a newer snapshot.
The downloaded extract is hashed to key the build directory, which rebuilds the
profiles and swaps the symlink; superseded graph versions and cached extracts
are removed after the swap. Delete a profile directory to force a rebuild of the
same extract.

## The three routes

Each Maps setting carries the same base URL; OSRM answers under the profile
segment the plugin adds:

| Maps setting  | URL                                          |
| ------------- | -------------------------------------------- |
| `osrmCarURL`  | `https://routing.talos-cloud.local/route/v1` |
| `osrmBikeURL` | `https://routing.talos-cloud.local/route/v1` |
| `osrmFootURL` | `https://routing.talos-cloud.local/route/v1` |

`scripts/seed.sh` (in `src/apps/nextcloud`) sets the three URLs and pins
`osrmDEMO=0`, so the Maps app never falls back to the public demo server.
