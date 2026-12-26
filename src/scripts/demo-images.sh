#!/usr/bin/env bash
# Builds the images the demo manifests reference and imports them into the
# Hetzner server's containerd. The demo has no registry: the images travel as
# docker-saved tarballs streamed over SSH to `k3s ctr images import`.
set -euo pipefail

# shellcheck source=src/scripts/demo-common.sh
. "$(dirname "${BASH_SOURCE[0]}")/demo-common.sh"

demo_require_demo_env

: "${TALOS_CLOUD_DEMO_SSH_PRIVATE_KEY_FILE:?TALOS_CLOUD_DEMO_SSH_PRIVATE_KEY_FILE is required (see .env.dist)}"
ssh_key="$(demo_expand_path "$TALOS_CLOUD_DEMO_SSH_PRIVATE_KEY_FILE")"
[ -r "$ssh_key" ] || {
  printf 'ERROR: cannot read the SSH private key at %s\n' "$ssh_key" >&2
  exit 1
}

for tool in tofu docker ssh kubectl; do
  command -v "$tool" >/dev/null 2>&1 || {
    printf 'ERROR: %s is not installed\n' "$tool" >&2
    exit 1
  }
done

server_ip="$(tofu -chdir="$demo_tofu_dir/infra" output -raw server_ipv4 2>/dev/null || true)"
if [ -z "$server_ip" ]; then
  printf 'ERROR: no demo server in the infra state; run make demo-up first\n' >&2
  exit 1
fi

# The host-key record the infra root's kubeconfig fetch wrote: the upload
# verifies against it and refuses rather than trusting a new key.
known_hosts="${demo_kubeconfig}.known_hosts"
[ -s "$known_hosts" ] || {
  printf 'ERROR: no recorded server host key at %s; run make demo-up first\n' "$known_hosts" >&2
  exit 1
}
ssh_opts=(
  -i "$ssh_key"
  -o StrictHostKeyChecking=yes
  -o UserKnownHostsFile="$known_hosts"
)

sites_image="talos-cloud-sites:local"
importer_image="talos-cloud-importer:local"
seeder_image="talos-cloud-seeder:local"
nextcloud_image="docker.io/library/talos-cloud-nextcloud:35-apache"
# The manifests reference these tags; an override would import an image the
# pods never ask for, so only the exact value is accepted.
for override in "SITES_IMAGE:$sites_image" "SITES_IMPORTER_IMAGE:$importer_image" \
  "SEEDER_IMAGE:$seeder_image" "NEXTCLOUD_IMAGE:$nextcloud_image"; do
  name="${override%%:*}"
  expected="${override#*:}"
  if [ -n "${!name:-}" ] && [ "${!name}" != "$expected" ]; then
    printf 'ERROR: %s=%s does not match the image the demo manifests reference: %s\n' \
      "$name" "${!name}" "$expected" >&2
    exit 1
  fi
done
export SITES_IMAGE="$sites_image" SITES_IMPORTER_IMAGE="$importer_image"
export SEEDER_IMAGE="$seeder_image" NEXTCLOUD_IMAGE="$nextcloud_image"
images=("$sites_image" "$importer_image" "$seeder_image" "$nextcloud_image")

cd "$demo_repo_root"

# The server is amd64 and the images embed amd64 binaries; build for it
# whatever the operator's host is.
export DOCKER_DEFAULT_PLATFORM=linux/amd64

printf '\n==> Building the demo images\n'
src/apps/sites/scripts/build-image.sh --no-import
src/apps/seeder/scripts/build-image.sh --no-import
src/apps/nextcloud/scripts/build-image.sh --no-import

for image in "${images[@]}"; do
  printf '\n==> Importing %s into the demo server\n' "$image"
  docker save "$image" | gzip | ssh "${ssh_opts[@]}" "root@${server_ip}" 'k3s ctr images import -'
done

printf '\n==> Verifying the demo server holds every image\n'
remote_images="$(ssh "${ssh_opts[@]}" "root@${server_ip}" 'k3s ctr images ls -q')"
for image in "${images[@]}"; do
  qualified="$image"
  case "$image" in
    */*) ;;
    *) qualified="docker.io/library/${image}" ;;
  esac
  if ! printf '%s\n' "$remote_images" | grep -qxF "$image" &&
    ! printf '%s\n' "$remote_images" | grep -qxF "$qualified"; then
    printf 'ERROR: %s is not in the server image store after import\n' "$image" >&2
    exit 1
  fi
done

# Re-importing a tag leaves running pods on the old bytes; roll the
# deployments that use these images and let Argo re-run the bootstrap Job.
[ -r "$demo_kubeconfig" ] || {
  printf 'ERROR: no demo kubeconfig at %s; run make demo-up first\n' "$demo_kubeconfig" >&2
  exit 1
}
kube=(kubectl --kubeconfig "$demo_kubeconfig")
namespace="${TALOS_CLOUD_NAMESPACE:-talos-cloud}"
for deployment in sites sites-sessions sites-storage sites-sync sites-importer nextcloud; do
  if "${kube[@]}" -n "$namespace" get deployment "$deployment" >/dev/null 2>&1; then
    "${kube[@]}" -n "$namespace" rollout restart "deployment/$deployment" >/dev/null
  fi
done
if "${kube[@]}" -n "$namespace" get job nextcloud-bootstrap >/dev/null 2>&1; then
  "${kube[@]}" -n "$namespace" delete job nextcloud-bootstrap >/dev/null
fi

printf 'Imported %d images into %s\n' "${#images[@]}" "$server_ip"
