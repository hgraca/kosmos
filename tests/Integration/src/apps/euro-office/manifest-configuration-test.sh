#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "EURO-OFFICE MANIFEST TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the euro-office workload"

WORKLOAD="src/apps/euro-office/k8s/workload.yaml"
[ -f "$WORKLOAD" ] || fail "missing $WORKLOAD"
workload="$(cat "$WORKLOAD")"

echo "      - checking the image is pinned to a version and a digest"
grep -Fq 'image: ghcr.io/euro-office/documentserver:v' <<<"$workload" ||
  fail "the document server runs the vendor's image, pinned by version tag"
grep -Eq 'image: ghcr.io/euro-office/documentserver:v[0-9.]+@sha256:[0-9a-f]{64}' <<<"$workload" ||
  fail "a tag can be repointed upstream without a commit; the digest cannot"
if grep -Eq 'documentserver:(latest|nightly|latest-dev)' <<<"$workload"; then
  fail "a floating tag is not a pin"
fi
grep -Fq 'imagePullPolicy: IfNotPresent' <<<"$workload" ||
  fail "the image is pinned, so it is not pulled again on every start"

echo "      - checking the JWT is on, and its secret comes from a Secret"
grep -A1 'name: JWT_ENABLED' <<<"$workload" | grep -Fq 'value: "true"' ||
  fail "an unauthenticated document server is an open editor"
jwt_env="$(awk '/- name: JWT_SECRET/{f=1;next} f && /- name:/{exit} f' <<<"$workload")"
grep -Fq 'name: euro-office-credentials' <<<"$jwt_env" ||
  fail "the secret is the module's own Secret, written by set-secrets"
grep -Fq 'key: jwt-secret' <<<"$jwt_env" || fail "the JWT secret key has one name on both sides"
if grep -Fq 'value:' <<<"$jwt_env"; then
  fail "the JWT secret must never be a literal in the manifest"
fi
# The connector signs into a header, and both sides must name it: left to two
# defaults that happen to agree, a newer release could move one of them.
grep -A1 'name: JWT_HEADER' <<<"$workload" | grep -Fq 'value: Authorization' ||
  fail "the header the JWT travels in must be pinned on the server side"

echo "      - checking the surfaces that must stay shut"
grep -A1 'name: EXAMPLE_ENABLED' <<<"$workload" | grep -Fq 'value: "false"' ||
  fail "the bundled example app has no access control"
grep -A1 'name: ADMINPANEL_ENABLED' <<<"$workload" | grep -Fq 'value: "false"' ||
  fail "the administration panel must not start on a public instance"

echo "      - checking the server may fetch the drive's files"
# Every document is fetched from the Nextcloud Service, which is a cluster
# address the server's request filter refuses unless told otherwise.
grep -A1 'name: ALLOW_PRIVATE_IP_ADDRESS' <<<"$workload" | grep -Fq 'value: "true"' ||
  fail "the document server fetches files from a private address"

echo "      - checking the database is the shared one, not the bundled one"
grep -A1 'name: DB_TYPE' <<<"$workload" | grep -Fq 'value: postgres' ||
  fail "the image's own PostgreSQL cannot survive a fresh volume; the shared instance is used"
grep -A1 'name: DB_HOST' <<<"$workload" | grep -Fq 'value: postgresql' ||
  fail "the database host is the shared PostgreSQL Service"
grep -A1 'name: DB_PORT' <<<"$workload" | grep -Fq 'value: "5432"' ||
  fail "the shared PostgreSQL listens on 5432"
for env in DB_NAME DB_USER DB_PWD; do
  grep -Fq "name: $env" <<<"$workload" || fail "the database needs $env"
done
if grep -Fq '/var/lib/postgresql' <<<"$workload"; then
  fail "the bundled datadir is not mounted: an external database is configured instead"
fi

echo "      - checking the probes read the server's own health endpoint"
grep -Fq 'path: /healthcheck' <<<"$workload" || fail "the image documents /healthcheck as readiness"
grep -Fq 'startupProbe' <<<"$workload" ||
  fail "the first start regenerates the font cache; without a probe it restarts mid-way"

echo "      - checking the startup budget increases at each level"
# The probe restarts the pod, the bootstrap gives up on it, and the rollout
# deadline fails the deployment: each must wait longer than the one below it.
probe_budget="$(awk '/startupProbe:/{f=1} f && /periodSeconds:/{split($0,a," "); p=a[2]} f && /failureThreshold:/{split($0,a," "); print p * a[2]; exit}' <<<"$workload")"
bootstrap_timeout="$(grep -oE 'rollout status deployment/euro-office --timeout=[0-9]+s' src/apps/euro-office/scripts/bootstrap.sh | grep -oE '[0-9]+')"
progress_deadline="$(grep -E 'progressDeadlineSeconds:' <<<"$workload" | grep -oE '[0-9]+')"
[ -n "$probe_budget" ] && [ -n "$bootstrap_timeout" ] && [ -n "$progress_deadline" ] ||
  fail "the three budgets must all be readable"
[ "$probe_budget" -lt "$bootstrap_timeout" ] ||
  fail "the bootstrap must wait longer than the startup probe it is waiting on"
[ "$bootstrap_timeout" -lt "$progress_deadline" ] ||
  fail "the rollout deadline must outlast the bootstrap's wait"

echo "      - checking the container fits the namespace ceiling"
# The LimitRange rejects a container above 2Gi outright, and the CPU limit is
# pinned where the quota decision was made: two cores for the editors.
limits_block="$(sed -n '/^[[:space:]]*resources:/,/^[[:space:]]*securityContext:/p' <<<"$workload")"
grep -Fq 'memory: 2Gi' <<<"$limits_block" ||
  fail "2Gi is the LimitRange's per-container maximum"
grep -Fq 'cpu: 2000m' <<<"$limits_block" ||
  fail "the editors want two cores; the namespace quota was sized for exactly that"
if grep -Eq 'memory: ([3-9][0-9]*|1[0-9]+)Gi' <<<"$limits_block"; then
  fail "anything above the LimitRange maximum is rejected by the API, not scheduled"
fi

echo "      - checking the volume is claimed, and nothing hides the shipped configuration"
grep -Fq 'claimName: euro-office-data-pvc' <<<"$workload" || fail "the workload must use the module's claim"
if grep -Fq 'mountPath: /etc/euro-office' <<<"$workload"; then
  fail "an empty mount hides the shipped configuration and the server does not start"
fi
grep -Fq 'mountPath: /var/lib/euro-office/documentserver' <<<"$workload" ||
  fail "the open-document cache is the data worth keeping"
grep -Fq 'mountPath: /var/www/euro-office/Data' <<<"$workload" ||
  fail "the runtime state holds secrets generated at first start"

echo "      - checking the claim and the volume agree"
grep -Fq 'storageClassName: manual' src/apps/euro-office/k8s/storage.yaml ||
  fail "the module's PV is a static hostPath one"
grep -Fq 'persistentVolumeReclaimPolicy: Retain' src/apps/euro-office/k8s/storage.yaml ||
  fail "the drive's data survives its claim"
grep -Fq 'path: "${TALOS_CLOUD_PROJECT_ROOT}/storage/euro-office"' src/apps/euro-office/k8s/storage.yaml ||
  fail "the PV lives under the project's own storage directory"

echo "      - checking the editor is served on the platform's hostname"
INGRESS="src/apps/euro-office/k8s/ingress.yaml"
grep -Fq 'host: office.${PLATFORM_DOMAIN}' "$INGRESS" ||
  fail "the document server answers at office.talos-cloud.local"
backend="$(sed -n '/backend:/,$p' "$INGRESS")"
grep -Fq 'name: euro-office' <<<"$backend" ||
  fail "the route's backend must be the module's Service"
grep -Fq 'number: 80' <<<"$backend" ||
  fail "the backend port is the container's 80"
grep -Fq 'traefik.ingress.kubernetes.io/router.entrypoints: websecure' "$INGRESS" ||
  fail "the route is TLS-only, like every other host"

echo "    - the euro-office workload is valid"
