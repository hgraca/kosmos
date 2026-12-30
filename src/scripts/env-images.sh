#!/usr/bin/env bash
# Builds the images the environment's manifests reference and imports them into
# the Hetzner server's containerd. There is no registry: the images travel as
# docker-saved tarballs streamed over SSH to `k3s ctr images import`.
set -euo pipefail

# shellcheck source=src/scripts/env-common.sh
. "$(dirname "${BASH_SOURCE[0]}")/env-common.sh"

env_require_env

ssh_key_var="$(env_var_name SSH_PRIVATE_KEY_FILE)"
: "${!ssh_key_var:?${ssh_key_var} is required (see .env.dist)}"
ssh_key="$(env_expand_path "${!ssh_key_var}")"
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

server_ip="$(env_tofu_output infra server_ipv4)"
if [ -z "$server_ip" ]; then
  printf 'ERROR: no %s server in the infra state; run make up-%s first\n' "$env_name" "$env_name" >&2
  exit 1
fi

# The host-key record the infra root's kubeconfig fetch wrote: the upload
# verifies against it and refuses rather than trusting a new key.
known_hosts="${env_kubeconfig}.known_hosts"
[ -s "$known_hosts" ] || {
  printf 'ERROR: no recorded server host key at %s; run make up-%s first\n' "$known_hosts" "$env_name" >&2
  exit 1
}
ssh_opts=(
  -i "$ssh_key"
  -o StrictHostKeyChecking=yes
  -o UserKnownHostsFile="$known_hosts"
)

sites_image="talos-cloud-sites:local"
importer_image="talos-cloud-importer:local"
gateway_image="talos-cloud-s3-gateway:local"
seeder_image="talos-cloud-seeder:local"
nextcloud_image="docker.io/library/talos-cloud-nextcloud:35-apache"
inbuxa_admin_image="docker.io/library/talos-cloud-inbuxa-admin:27.1-rc.32"
# The manifests reference these tags; an override would import an image the
# pods never ask for, so only the exact value is accepted.
for override in "SITES_IMAGE:$sites_image" "SITES_IMPORTER_IMAGE:$importer_image" \
  "S3_GATEWAY_IMAGE:$gateway_image" "SEEDER_IMAGE:$seeder_image" "NEXTCLOUD_IMAGE:$nextcloud_image" \
  "INBUXA_ADMIN_IMAGE:$inbuxa_admin_image"; do
  name="${override%%:*}"
  expected="${override#*:}"
  if [ -n "${!name:-}" ] && [ "${!name}" != "$expected" ]; then
    printf 'ERROR: %s=%s does not match the image the %s manifests reference: %s\n' \
      "$name" "${!name}" "$env_name" "$expected" >&2
    exit 1
  fi
done
export SITES_IMAGE="$sites_image" SITES_IMPORTER_IMAGE="$importer_image"
export S3_GATEWAY_IMAGE="$gateway_image" SEEDER_IMAGE="$seeder_image" NEXTCLOUD_IMAGE="$nextcloud_image"
export INBUXA_ADMIN_IMAGE="$inbuxa_admin_image"
images=("$sites_image" "$importer_image" "$gateway_image" "$seeder_image" "$nextcloud_image" "$inbuxa_admin_image")

cd "$env_repo_root"

# The server is amd64 and the images embed amd64 binaries; build for it
# whatever the operator's host is.
export DOCKER_DEFAULT_PLATFORM=linux/amd64

printf '\n==> Building the %s images\n' "$env_name"
src/apps/sites/scripts/build-image.sh --no-import
src/apps/s3-gateway/scripts/build-image.sh --no-import
src/apps/seeder/scripts/build-image.sh --no-import
src/apps/nextcloud/scripts/build-image.sh --no-import
src/apps/inbuxa-admin/scripts/build-image.sh --no-import

for image in "${images[@]}"; do
  printf '\n==> Importing %s into the %s server\n' "$image" "$env_name"
  docker save "$image" | gzip | ssh "${ssh_opts[@]}" "root@${server_ip}" 'k3s ctr images import -'
done

printf '\n==> Verifying the %s server holds every image\n' "$env_name"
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
[ -r "$env_kubeconfig" ] || {
  printf 'ERROR: no %s kubeconfig at %s; run make up-%s first\n' "$env_name" "$env_kubeconfig" "$env_name" >&2
  exit 1
}
kube=(kubectl --kubeconfig "$env_kubeconfig")
namespace="${TALOS_CLOUD_NAMESPACE:-talos-cloud}"
for deployment in sites sites-sessions sites-storage sites-sync sites-importer s3-gateway nextcloud inbuxa-admin; do
  if "${kube[@]}" -n "$namespace" get deployment "$deployment" >/dev/null 2>&1; then
    "${kube[@]}" -n "$namespace" rollout restart "deployment/$deployment" >/dev/null
  fi
done
if "${kube[@]}" -n "$namespace" get job nextcloud-bootstrap >/dev/null 2>&1; then
  "${kube[@]}" -n "$namespace" delete job nextcloud-bootstrap >/dev/null
fi

printf 'Imported %d images into %s\n' "${#images[@]}" "$server_ip"
