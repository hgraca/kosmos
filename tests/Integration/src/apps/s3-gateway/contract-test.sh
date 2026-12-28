#!/usr/bin/env bash
# The S3 gateway's wiring: the public data path, the in-cluster administration
# API, the state volume, the backend credentials and the network fence.

set -euo pipefail

fail() {
  echo "S3 GATEWAY CONTRACT TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the S3 gateway contract"

ROOT="src/apps/s3-gateway"
for f in \
  "$ROOT/README.md" "$ROOT/Dockerfile" "$ROOT/package.json" \
  "$ROOT/gateway.js" "$ROOT/config.js" "$ROOT/store.js" "$ROOT/admin.js" \
  "$ROOT/admin-cli.js" "$ROOT/s3proxy.js" "$ROOT/upstream.js" "$ROOT/sigv4.js" \
  "$ROOT/k8s/deployment.yaml" "$ROOT/k8s/ingress.yaml" "$ROOT/k8s/network-policy.yaml" \
  "$ROOT/k8s/storage.yaml" "$ROOT/scripts/build-image.sh" "$ROOT/scripts/set-config.sh" \
  "$ROOT/config/bucket-quotas.json"; do
  [ -f "$f" ] || fail "missing $f"
done
for script in "$ROOT"/scripts/*.sh; do bash -n "$script" || fail "$script does not parse"; done
for script in "$ROOT"/*.js; do node --check "$script" || fail "$script does not parse"; done

echo "      - checking the public route is the S3 data path only"
grep -Eq 'host:[[:space:]]*s3\.\$\{PLATFORM_DOMAIN\}' "$ROOT/k8s/ingress.yaml" ||
  fail "the gateway must route s3.<domain>"
grep -Eq 'number:[[:space:]]*9000' "$ROOT/k8s/ingress.yaml" ||
  fail "the Ingress must target the S3 data port 9000"
if grep -Eq 'number:[[:space:]]*9001' "$ROOT/k8s/ingress.yaml"; then
  fail "the administration port must never be routed publicly"
fi

echo "      - checking the administration API and the state volume"
grep -Fq 'containerPort: 9001' "$ROOT/k8s/deployment.yaml" ||
  fail "the deployment must expose the administration port in-cluster"
grep -Fq 'claimName: s3-gateway-state-pvc' "$ROOT/k8s/deployment.yaml" ||
  fail "the deployment must mount its state volume"
grep -Fq 'name: s3-gateway-state-pvc' "$ROOT/k8s/storage.yaml" ||
  fail "the state PVC must exist"
grep -Fq 'storage/databases/s3-gateway' "$ROOT/k8s/storage.yaml" ||
  fail "the state volume must live under the databases path on the node"

echo "      - checking the backend credentials are the gateway's own"
grep -Fq 'name: s3-gateway' "$ROOT/k8s/deployment.yaml" ||
  fail "the gateway must read its administration token Secret"
grep -Fq 'name: s3-gateway-hetzner' "$ROOT/k8s/deployment.yaml" ||
  fail "the staging/prod backend key must come from the s3-gateway-hetzner Secret"
for key in access-key secret-key endpoint region; do
  grep -Fq "key: $key" "$ROOT/k8s/deployment.yaml" ||
    fail "the Hetzner backend $key must come from the s3-gateway-hetzner Secret"
done
grep -Fq 'name: garage-credentials' "$ROOT/k8s/deployment.yaml" ||
  fail "the local/demo Garage admin token must be declared for the garage backend"
grep -Fq 's3-gateway-bucket-quotas' "$ROOT/k8s/deployment.yaml" ||
  fail "the quota policy ConfigMap must be mounted"
if grep -A3 'name: s3-gateway-bucket-quotas' "$ROOT/k8s/deployment.yaml" | grep -Fq 'optional: true'; then
  fail "the gateway must not start without its quota policy"
fi

echo "      - checking the network fence"
grep -Fq 'name: s3-gateway-default-deny' "$ROOT/k8s/network-policy.yaml" ||
  fail "the gateway needs a default-deny policy"
grep -Fq 'app.kubernetes.io/name: sites-storage' "$ROOT/k8s/network-policy.yaml" ||
  fail "the storage service must reach the administration API"
grep -Fq 'port: 9001' "$ROOT/k8s/network-policy.yaml" ||
  fail "the administration API port must be admitted to the storage service"
if grep -Fq 'port: 443' "$ROOT/k8s/network-policy.yaml"; then
  fail "the shared gateway policy must not grant internet-wide 443 egress"
fi
grep -Fq 'port: 443' gitops/remote-template/manifests/talos-cloud/s3-gateway-hetzner/network-policy.yaml ||
  fail "the remote-only gateway policy must allow Hetzner Object Storage over TLS"
grep -Fq 'app.kubernetes.io/name: s3-gateway' gitops/remote-template/manifests/talos-cloud/s3-gateway-hetzner/network-policy.yaml ||
  fail "the Hetzner egress allowance must select the gateway pods"
grep -Fq 'app.kubernetes.io/name: garage' "$ROOT/k8s/network-policy.yaml" ||
  fail "the gateway needs egress to Garage in local/demo"

echo "      - checking the image ships with the environment's images"
grep -Fq 'talos-cloud-s3-gateway:local' "$ROOT/k8s/deployment.yaml" ||
  fail "the deployment must reference the imported local image"
grep -Fq 'src/apps/s3-gateway/scripts/build-image.sh --no-import' src/scripts/env-images.sh ||
  fail "env-images.sh must build the gateway image"
grep -Fq 'S3_GATEWAY_IMAGE' src/scripts/env-images.sh ||
  fail "env-images.sh must pin the gateway image override"

echo "      - checking the quota policy is the one every producer reads"
[ "$(jq -r '.default.maxSize' "$ROOT/config/bucket-quotas.json")" = "10737418240" ] ||
  fail "the default bucket quota must be 10 GiB"

echo "      - checking the GitOps overlay carries the environment switch"
grep -Fq 'value: demo' gitops/demo/manifests/talos-cloud/s3-gateway/env-patch.yaml ||
  fail "the demo overlay must name demo so the renderer can switch it per environment"
grep -Fq 'apps/v1' gitops/demo/manifests/talos-cloud/s3-gateway/env-patch.yaml ||
  fail "the environment patch must target the gateway Deployment"

echo "    - S3 gateway contract is valid"
