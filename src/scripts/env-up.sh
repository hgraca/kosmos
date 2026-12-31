#!/usr/bin/env bash
# Brings a remote environment up: provisions its Hetzner server with OpenTofu
# (or starts a stopped one), imports the images, bootstraps Argo CD and waits
# for the GitOps root application to sync.
set -euo pipefail

# shellcheck source=src/scripts/env-common.sh
. "$(dirname "${BASH_SOURCE[0]}")/env-common.sh"

env_require_env

env_require_token HCLOUD_TOKEN "${HCLOUD_TOKEN:-}" || exit 1
dns_var="$(env_var_name DNS_TOKEN)"
env_require_token "$dns_var" "$(env_var DNS_TOKEN)" || exit 1
env_require_token ARGOCD_REPO_TOKEN "${ARGOCD_REPO_TOKEN:-}" || exit 1
ssh_pub_var="$(env_var_name SSH_PUBLIC_KEY_FILE)"
ssh_key_var="$(env_var_name SSH_PRIVATE_KEY_FILE)"
sops_key_var="$(env_var_name SOPS_AGE_KEY_FILE)"
: "${!ssh_pub_var:?${ssh_pub_var} is required (see .env.dist)}"
: "${!ssh_key_var:?${ssh_key_var} is required (see .env.dist)}"
: "${!sops_key_var:?${sops_key_var} is required (see .env.dist)}"
operator_cidrs_hcl="$(env_operator_cidrs_hcl)" || exit 1
# staging and prod also need their S3 key pair: refuse before any infrastructure
# is created, so a missing key never leaves a half-built environment behind.
if env_has_s3; then
  env_require_s3_credentials || exit 1
fi

for tool in tofu kubectl ssh scp git; do
  command -v "$tool" >/dev/null 2>&1 || {
    printf 'ERROR: %s is not installed\n' "$tool" >&2
    exit 1
  }
done

# The ApplicationSet generates one Application per overlay at the tracked
# revision, prefixed with its namespace. The revision is resolved here, before
# anything is provisioned: the readiness check below waits for exactly these
# names, and must never report success without knowing them.
env_revision="${TALOS_CLOUD_ENV_REVISION:-main}"
env_commit=""
if git -C "$env_repo_root" fetch --quiet origin "$env_revision" 2>/dev/null; then
  env_commit="$(git -C "$env_repo_root" rev-parse --verify --quiet 'FETCH_HEAD^{commit}' || true)"
fi
if [ -z "$env_commit" ]; then
  env_commit="$(git -C "$env_repo_root" rev-parse --verify --quiet "${env_revision}^{commit}" || true)"
fi
if [ -z "$env_commit" ]; then
  printf 'ERROR: cannot resolve the tracked revision %s in %s; the readiness check cannot know which Applications to expect\n' \
    "$env_revision" "$env_repo_root" >&2
  exit 1
fi
checkout_commit="$(git -C "$env_repo_root" rev-parse --verify --quiet HEAD || true)"
if [ -n "$checkout_commit" ] && [ "$checkout_commit" != "$env_commit" ]; then
  printf 'ERROR: this checkout is at %s but %s tracks %s (%s); check out that revision first (the images are built from the checkout)\n' \
    "${checkout_commit:0:12}" "$env_name" "$env_revision" "${env_commit:0:12}" >&2
  exit 1
fi
if [ -n "$(git -C "$env_repo_root" status --porcelain)" ]; then
  printf 'ERROR: the checkout has uncommitted or untracked changes; the images are built from it while Argo CD runs %s, so commit or clean them first:\n' \
    "$env_revision" >&2
  git -C "$env_repo_root" status --short >&2
  exit 1
fi
expected_apps="$(git -C "$env_repo_root" ls-tree -r --name-only "$env_commit" \
  -- "gitops/$env_name/manifests" | awk -F/ 'NF >= 6 { print $4 "-" $5 }' | sort -u)"

ssh_public_key_file="$(env_expand_path "$(env_var SSH_PUBLIC_KEY_FILE)")"
ssh_private_key_file="$(env_expand_path "$(env_var SSH_PRIVATE_KEY_FILE)")"
sops_age_key_file="$(env_expand_path "$(env_var SOPS_AGE_KEY_FILE)")"
for f in "$ssh_public_key_file" "$ssh_private_key_file" "$sops_age_key_file"; do
  [ -r "$f" ] || {
    printf 'ERROR: cannot read %s\n' "$f" >&2
    exit 1
  }
done

INFRA="$env_tofu_dir/infra"
ARGOCD="$env_tofu_dir/argocd"

printf '\n==> Provisioning the %s server (OpenTofu infra)\n' "$env_name"
env_tofu_init infra
TF_VAR_environment="$env_name" \
  TF_VAR_platform_name="${PLATFORM_NAME:-talos-cloud}" \
  TF_VAR_domain="$env_zone" \
  TF_VAR_public_domain="$env_domain" \
  TF_VAR_operator_cidrs="[${operator_cidrs_hcl}]" \
  TF_VAR_ssh_public_key="$(cat "$ssh_public_key_file")" \
  TF_VAR_ssh_private_key_path="$ssh_private_key_file" \
  TF_VAR_kubeconfig_path="$env_kubeconfig" \
  env_tofu infra apply -input=false -auto-approve

server_id="$(env_tofu_output infra server_id)"
server_ip="$(env_tofu_output infra server_ipv4)"
if [ -z "$server_id" ] || [ -z "$server_ip" ]; then
  printf 'ERROR: the infra state has no server; the apply did not converge\n' >&2
  exit 1
fi

# A stopped environment (make down-<env>) keeps its server, address and disk;
# up starts it again and waits until k3s answers.
status="$(env_hcloud_server_status "$server_id" || true)"
if [ "$status" != "running" ]; then
  printf '\n==> Starting the %s server (was: %s)\n' "$env_name" "${status:-unknown}"
  env_hcloud_server_action "$server_id" poweron ||
    { printf 'ERROR: could not start server %s\n' "$server_id" >&2; exit 1; }
  env_hcloud_wait_status "$server_id" running 120 ||
    { printf 'ERROR: server %s did not start\n' "$server_id" >&2; exit 1; }
fi
for _ in $(seq 1 60); do
  kubectl --kubeconfig "$env_kubeconfig" get nodes >/dev/null 2>&1 && break
  sleep 5
done
kubectl --kubeconfig "$env_kubeconfig" get nodes >/dev/null 2>&1 || {
  printf 'ERROR: the k3s API on %s did not answer\n' "$server_ip" >&2
  exit 1
}

if env_has_s3; then
  printf '\n==> Applying the %s Hetzner Object Storage buckets\n' "$env_name"
  env_s3_tofu apply
fi

# The demo has no data volume, so its Traefik ACME state lives only on the
# server's root disk; restoring the copy a previous purge saved keeps its
# certificates instead of re-issuing them. Environments with a volume keep
# acme.json on it across a rebuild.
if [ "$env_name" = "demo" ] && [ -f "$env_acme_file" ]; then
  if env_acme_valid "$env_acme_file"; then
    printf '\n==> Restoring the saved ACME state\n'
    known_hosts="${env_kubeconfig}.known_hosts"
    scp -q -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$known_hosts" \
      -i "$ssh_private_key_file" "$env_acme_file" \
      "root@${server_ip}:/var/lib/talos-cloud/storage/traefik/acme.json"
    ssh -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$known_hosts" \
      -i "$ssh_private_key_file" "root@${server_ip}" \
      'chown 65532:65532 /var/lib/talos-cloud/storage/traefik/acme.json && chmod 600 /var/lib/talos-cloud/storage/traefik/acme.json'
  else
    printf 'WARN: the saved ACME state at %s is not valid JSON; requesting fresh certificates\n' \
      "$env_acme_file" >&2
  fi
fi

# The apps reference locally built images and the box has no registry, so they
# are imported before Argo CD starts syncing — after a sync they would only
# sit in ImagePullBackOff.
printf '\n==> Building and importing the %s images\n' "$env_name"
TALOS_CLOUD_ENV="$env_name" "$env_repo_root/src/scripts/env-images.sh"

repo_url="$(env_repo_url)" || {
  printf 'ERROR: cannot read the repository URL from git remote origin\n' >&2
  exit 1
}

printf '\n==> Bootstrapping Argo CD (OpenTofu argocd)\n'
mkdir -p "$(dirname "$env_kubeconfig")"
env_tofu_init argocd
TF_VAR_environment="$env_name" \
  TF_VAR_kubeconfig_path="$env_kubeconfig" \
  TF_VAR_hetzner_dns_token="$(env_var DNS_TOKEN)" \
  TF_VAR_repo_token="$ARGOCD_REPO_TOKEN" \
  TF_VAR_repo_url="$repo_url" \
  TF_VAR_revision="$env_revision" \
  env_tofu argocd apply -input=false -auto-approve

# The fence goes in before the SOPS age key, with this cluster's ranges.
node_cidr="$(env_node_cidr)" || {
  printf 'ERROR: cannot read the node address from the infra cloud-init template\n' >&2
  exit 1
}
printf '\n==> Applying the argocd egress fence\n'
TALOS_CLOUD_NODE_CIDR="$node_cidr" \
  TALOS_CLOUD_EDGE_CIDR="$node_cidr" \
  TALOS_CLOUD_TRAEFIK_NAMESPACE=traefik \
  KUBECONFIG_PATH="$env_kubeconfig" \
  "$env_repo_root/src/apps/argocd/scripts/apply-bootstrap-fence.sh"

# KSOPS in the repo-server reads the age private key from this secret. It is
# written here, not by OpenTofu: a Kubernetes secret's data lands in the
# state file, and the key must not.
printf '\n==> Handing the SOPS age key to the cluster\n'
kubectl --kubeconfig "$env_kubeconfig" -n argocd create secret generic sops-age \
  --from-file=keys.txt="$sops_age_key_file" --dry-run=client -o yaml |
  kubectl --kubeconfig "$env_kubeconfig" apply -f -

printf '\n==> Waiting for the GitOps Applications to sync\n'
for _ in $(seq 1 180); do
  # Every Application, not just the root: the root only holds the app-of-apps
  # children, so a generated application can still be Pending or Degraded.
  apps="$(kubectl --kubeconfig "$env_kubeconfig" -n argocd get applications \
    -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.sync.status}{" "}{.status.health.status}{"\n"}{end}' 2>/dev/null || true)"
  missing=""
  while IFS= read -r app; do
    [ -n "$app" ] || continue
    if ! printf '%s\n' "$apps" | awk '{ print $1 }' | grep -qxF "$app"; then
      missing="$missing $app"
    fi
  done <<<"$expected_apps"
  if [ -n "$apps" ] && [ -z "$missing" ] && printf '%s\n' "$apps" |
    awk 'NF == 0 { next } NF < 3 || $2 != "Synced" || $3 != "Healthy" { bad = 1 } END { exit bad }'; then
    printf 'Argo CD applications are Synced and Healthy on %s: %s\n' "$env_domain" \
      "$(printf '%s\n' "$apps" | awk 'NF { printf "%s%s", sep, $1; sep = ", " }')"
    exit 0
  fi
  sleep 5
done

printf 'ERROR: Argo CD applications did not all report Synced/Healthy in time; inspect with:\n  kubectl --kubeconfig %s -n argocd get applications\n' "$env_kubeconfig" >&2
exit 1
