#!/usr/bin/env bash
# Brings up the ephemeral Hetzner demo: provisions the server with OpenTofu,
# bootstraps Argo CD, then waits for the GitOps root application to sync.
set -euo pipefail

# shellcheck source=src/scripts/demo-common.sh
. "$(dirname "${BASH_SOURCE[0]}")/demo-common.sh"

demo_require_demo_env

demo_require_token HCLOUD_TOKEN "${HCLOUD_TOKEN:-}" || exit 1
demo_require_token TALOS_CLOUD_DEMO_DNS_TOKEN "${TALOS_CLOUD_DEMO_DNS_TOKEN:-}" || exit 1
demo_require_token ARGOCD_REPO_TOKEN "${ARGOCD_REPO_TOKEN:-}" || exit 1
: "${TALOS_CLOUD_DEMO_SSH_PUBLIC_KEY_FILE:?TALOS_CLOUD_DEMO_SSH_PUBLIC_KEY_FILE is required (see .env.dist)}"
: "${TALOS_CLOUD_DEMO_SSH_PRIVATE_KEY_FILE:?TALOS_CLOUD_DEMO_SSH_PRIVATE_KEY_FILE is required (see .env.dist)}"
: "${TALOS_CLOUD_DEMO_SOPS_AGE_KEY_FILE:?TALOS_CLOUD_DEMO_SOPS_AGE_KEY_FILE is required (see .env.dist)}"
operator_cidrs_hcl="$(demo_operator_cidrs_hcl)" || exit 1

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
# Fetch the selected revision first: Argo CD reads the remote, so a stale local
# branch must not be what the expected list is computed from. The fetched
# commit lives in FETCH_HEAD (fetching a branch does not move a local ref).
demo_revision="${TALOS_CLOUD_DEMO_REVISION:-main}"
demo_commit=""
if git -C "$demo_repo_root" fetch --quiet origin "$demo_revision" 2>/dev/null; then
  demo_commit="$(git -C "$demo_repo_root" rev-parse --verify --quiet 'FETCH_HEAD^{commit}' || true)"
fi
if [ -z "$demo_commit" ]; then
  # No remote ref matched (a local-only tag, a commit already present, an
  # offline run): fall back to the local ref and verify it resolves.
  demo_commit="$(git -C "$demo_repo_root" rev-parse --verify --quiet "${demo_revision}^{commit}" || true)"
fi
if [ -z "$demo_commit" ]; then
  printf 'ERROR: cannot resolve the tracked revision %s in %s; the readiness check cannot know which Applications to expect\n' \
    "$demo_revision" "$demo_repo_root" >&2
  exit 1
fi
# The images are built from this checkout while Argo CD runs the tracked
# revision; a mismatch would boot binaries and manifests of different commits.
checkout_commit="$(git -C "$demo_repo_root" rev-parse --verify --quiet HEAD || true)"
if [ -n "$checkout_commit" ] && [ "$checkout_commit" != "$demo_commit" ]; then
  printf 'ERROR: this checkout is at %s but the demo tracks %s (%s); check out that revision first (the images are built from the checkout)\n' \
    "${checkout_commit:0:12}" "$demo_revision" "${demo_commit:0:12}" >&2
  exit 1
fi
if [ -n "$(git -C "$demo_repo_root" status --porcelain)" ]; then
  printf 'ERROR: the checkout has uncommitted or untracked changes; the images are built from it while Argo CD runs %s, so commit or clean them first:\n' \
    "$demo_revision" >&2
  git -C "$demo_repo_root" status --short >&2
  exit 1
fi
expected_apps="$(git -C "$demo_repo_root" ls-tree -r --name-only "$demo_commit" \
  -- gitops/demo/manifests | awk -F/ 'NF >= 6 { print $4 "-" $5 }' | sort -u)"

ssh_public_key_file="$(demo_expand_path "$TALOS_CLOUD_DEMO_SSH_PUBLIC_KEY_FILE")"
ssh_private_key_file="$(demo_expand_path "$TALOS_CLOUD_DEMO_SSH_PRIVATE_KEY_FILE")"
sops_age_key_file="$(demo_expand_path "$TALOS_CLOUD_DEMO_SOPS_AGE_KEY_FILE")"
[ -r "$ssh_public_key_file" ] || {
  printf 'ERROR: cannot read the SSH public key at %s\n' "$ssh_public_key_file" >&2
  exit 1
}
[ -r "$ssh_private_key_file" ] || {
  printf 'ERROR: cannot read the SSH private key at %s\n' "$ssh_private_key_file" >&2
  exit 1
}
[ -r "$sops_age_key_file" ] || {
  printf 'ERROR: cannot read the SOPS age key at %s\n' "$sops_age_key_file" >&2
  exit 1
}

printf '\n==> Provisioning the demo server (OpenTofu infra)\n'
tofu -chdir="$demo_tofu_dir/infra" init -input=false
TF_VAR_domain="$demo_domain" \
  TF_VAR_operator_cidrs="[${operator_cidrs_hcl}]" \
  TF_VAR_ssh_public_key="$(cat "$ssh_public_key_file")" \
  TF_VAR_ssh_private_key_path="$ssh_private_key_file" \
  TF_VAR_kubeconfig_path="$demo_kubeconfig" \
  tofu -chdir="$demo_tofu_dir/infra" apply -input=false -auto-approve

# Traefik's ACME state lives on the server's hostPath. Restoring the copy a
# previous teardown saved keeps its certificates instead of re-issuing them;
# it must be in place before Argo CD starts the Traefik release.
if [ -f "$demo_acme_file" ]; then
  if demo_acme_valid "$demo_acme_file"; then
    printf '\n==> Restoring the saved ACME state\n'
    server_ip="$(tofu -chdir="$demo_tofu_dir/infra" output -raw server_ipv4)"
    known_hosts="${demo_kubeconfig}.known_hosts"
    scp -q -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$known_hosts" \
      -i "$ssh_private_key_file" "$demo_acme_file" \
      "root@${server_ip}:/var/lib/talos-cloud/storage/traefik/acme.json"
    ssh -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$known_hosts" \
      -i "$ssh_private_key_file" "root@${server_ip}" \
      'chown 65532:65532 /var/lib/talos-cloud/storage/traefik/acme.json && chmod 600 /var/lib/talos-cloud/storage/traefik/acme.json'
  else
    printf 'WARN: the saved ACME state at %s is not valid JSON; requesting fresh certificates\n' \
      "$demo_acme_file" >&2
  fi
fi

# The apps reference locally built images and the box has no registry, so they
# are imported before Argo CD starts syncing — after a sync they would only
# sit in ImagePullBackOff.
printf '\n==> Building and importing the demo images\n'
"$demo_repo_root/src/scripts/demo-images.sh"

repo_url="$(demo_repo_url)" || {
  printf 'ERROR: cannot read the repository URL from git remote origin\n' >&2
  exit 1
}

printf '\n==> Bootstrapping Argo CD (OpenTofu argocd)\n'
mkdir -p "$(dirname "$demo_kubeconfig")"
tofu -chdir="$demo_tofu_dir/argocd" init -input=false
TF_VAR_kubeconfig_path="$demo_kubeconfig" \
  TF_VAR_hetzner_dns_token="$TALOS_CLOUD_DEMO_DNS_TOKEN" \
  TF_VAR_repo_token="$ARGOCD_REPO_TOKEN" \
  TF_VAR_repo_url="$repo_url" \
  TF_VAR_revision="$demo_revision" \
  tofu -chdir="$demo_tofu_dir/argocd" apply -input=false -auto-approve

# KSOPS in the repo-server reads the age private key from this secret. It is
# written here, not by OpenTofu: a Kubernetes secret's data lands in the
# state file, and the key must not.
printf '\n==> Handing the SOPS age key to the cluster\n'
kubectl --kubeconfig "$demo_kubeconfig" -n argocd create secret generic sops-age \
  --from-file=keys.txt="$sops_age_key_file" --dry-run=client -o yaml |
  kubectl --kubeconfig "$demo_kubeconfig" apply -f -

printf '\n==> Waiting for the GitOps Applications to sync\n'
for _ in $(seq 1 180); do
  # Every Application, not just the root: the root only holds the app-of-apps
  # children, so a generated application can still be Pending or Degraded.
  apps="$(kubectl --kubeconfig "$demo_kubeconfig" -n argocd get applications \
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
    printf 'Argo CD applications are Synced and Healthy on %s: %s\n' "$demo_domain" \
      "$(printf '%s\n' "$apps" | awk 'NF { printf "%s%s", sep, $1; sep = ", " }')"
    exit 0
  fi
  sleep 5
done

printf 'ERROR: Argo CD applications did not all report Synced/Healthy in time; inspect with:\n  kubectl --kubeconfig %s -n argocd get applications\n' "$demo_kubeconfig" >&2
exit 1
