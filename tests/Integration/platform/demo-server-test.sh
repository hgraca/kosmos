#!/usr/bin/env bash
# The demo stack's contracts: OpenTofu provisions the Hetzner server and
# bootstraps Argo CD; the GitOps path reconciles Argo CD and Traefik; the
# Makefile exposes up-demo/purge-demo and couples the issuer to the domain.

set -euo pipefail

fail() {
  echo "DEMO SERVER TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the demo OpenTofu + Argo CD contracts"

MAKEFILE="Makefile"
INFRA="src/platform/tofu/env/infra"
ARGOCD="src/platform/tofu/env/argocd"
GITOPS="gitops/demo/apps"
ARGOCD_OVERLAY="gitops/demo/manifests/argocd/argocd"
DOMAIN="demo.talos-cloud.eu"

for f in \
  "$INFRA/versions.tf" "$INFRA/variables.tf" "$INFRA/main.tf" "$INFRA/outputs.tf" \
  "$INFRA/cloud-init.yaml.tftpl" \
  "$ARGOCD/versions.tf" "$ARGOCD/variables.tf" "$ARGOCD/main.tf" "$ARGOCD/outputs.tf" \
  "$GITOPS/traefik.yaml" "$ARGOCD_OVERLAY/kustomization.yaml" \
  "$ARGOCD_OVERLAY/helmchart-values.yaml" "$ARGOCD_OVERLAY/secret-generator.yaml" \
  "$ARGOCD_OVERLAY/argocd-oidc.sops.yaml" "$ARGOCD_OVERLAY/theme/tokens.css" \
  ".sops.yaml" \
  "src/platform/tofu/env/README.md" "gitops/demo/README.md"; do
  [ -f "$f" ] || fail "missing $f"
done

for s in src/scripts/env-up.sh src/scripts/env-purge.sh src/scripts/demo-sops.sh \
  src/scripts/demo-keycloak-realm.sh src/scripts/demo-forgejo-config.sh \
  src/scripts/env-images.sh; do
  [ -x "$s" ] || fail "$s must be executable"
done

if command -v tofu >/dev/null 2>&1; then
  tofu fmt -check -recursive src/platform/tofu/env >/dev/null ||
    fail "OpenTofu configuration is not formatted"
fi

echo "      - checking the infra root provisions the agreed server and firewall"
# Each environment's shape lives in the profiles table: demo is the ephemeral
# cpx32, staging a protected cpx32, prod a protected cpx42.
python3 - "$INFRA/main.tf" <<'PY' || fail "the per-environment profiles must match the agreed shape"
import re, sys
text = open(sys.argv[1]).read()
def block(name):
    m = re.search(r'\b' + name + r'\s*=\s*\{(.*?)\n    \}', text, re.S)
    assert m, f"missing profile {name}"
    return m.group(1)
demo, staging, prod = block('demo'), block('staging'), block('prod')
assert 'cpx32' in demo and 'cpx32' in staging and 'cpx42' in prod
assert 'backups           = false' in demo and 'delete_protection = false' in demo
assert 'backups           = true' in staging and 'delete_protection = true' in staging
assert 'backups           = true' in prod and 'delete_protection = true' in prod
assert 'mail              = false' in demo and 'mail              = true' in staging and 'mail              = true' in prod
assert 'volume            = false' in demo and 'volume            = true' in staging and 'volume            = true' in prod
assert '["demo", "*.demo"]' in demo
assert '["stg", "*.stg", "mail.stg"]' in staging
assert '["@", "*", "mail"]' in prod
def txt(profile):
    m = re.search(r'txt_rrsets\s*=\s*\{(.*?)\n      \}', profile, re.S)
    return m.group(1) if m else ''
demo_txt, staging_txt, prod_txt = txt(demo), txt(staging), txt(prod)
assert demo_txt == '', 'demo runs no mail server and must own no TXT rrset'
assert re.search(r'\bstg\s*=', staging_txt) and 'v=spf1 mx -all' in staging_txt
assert '"@"' not in staging_txt and 'google-site-verification' not in staging_txt
assert '"@"' in prod_txt and 'v=spf1 mx -all' in prod_txt
assert 'google-site-verification=ig8aJbzle_qyMCqPhn9pz86FcSaqa59_8oXyfac9CWY' in prod_txt
assert 'stg' not in prod_txt
PY
grep -Eq 'k3s_channel must be' "$INFRA/variables.tf" ||
  fail "k3s_channel must be validated before it enters cloud-init"

# Per-rule: SSH and the k3s API only from operator_cidrs; 80/443 public.
if ! awk '
  /rule \{/ { inrule = 1; block = "" }
  inrule { block = block $0 "\n" }
  inrule && /^  \}/ {
    if (block ~ /port[[:space:]]*=[[:space:]]*"(22|6443)"/ &&
        block !~ /source_ips[[:space:]]*=[[:space:]]*var\.operator_cidrs/) exit 1
    if (block ~ /port[[:space:]]*=[[:space:]]*"(80|443)"/ &&
        block !~ /0\.0\.0\.0\/0/) exit 1
    inrule = 0
  }
' "$INFRA/main.tf"; then
  fail "SSH and the k3s API must be limited to operator_cidrs, 80/443 public"
fi
for port in 22 6443 80 443; do
  grep -Eq "port[[:space:]]*=[[:space:]]*\"$port\"" "$INFRA/main.tf" ||
    fail "firewall rule for port $port is missing"
done
grep -Fq 'local.profile.mail ? toset(["25", "465", "993", "995"])' "$INFRA/main.tf" ||
  fail "the mail ports must open only in the environments with mail"

grep -Fq -- '- traefik' "$INFRA/cloud-init.yaml.tftpl" ||
  fail "cloud-init must disable the bundled Traefik"
grep -Fq 'get.k3s.io' "$INFRA/cloud-init.yaml.tftpl" ||
  fail "cloud-init must install k3s"
grep -Fq 'node-ip: 10.200.0.12' "$INFRA/cloud-init.yaml.tftpl" ||
  fail "cloud-init must pin the node address policies name"
grep -Fq 'talos-node-address.service' "$INFRA/cloud-init.yaml.tftpl" ||
  fail "cloud-init must keep the stable node address across reboots"
grep -Fq 'ip addr replace 10.200.0.12/32 dev talos0' "$INFRA/cloud-init.yaml.tftpl" ||
  fail "cloud-init must assign the stable node address to its own interface"
grep -Fq 'scsi-0HC_Volume_' "$INFRA/cloud-init.yaml.tftpl" ||
  fail "cloud-init must mount the data volume when one exists"
grep -Fq "blkid \"\$dev\"" "$INFRA/cloud-init.yaml.tftpl" ||
  fail "cloud-init must format the volume only when it is blank (rebuild keeps data)"
# The volume is attached by a separate resource after the server exists: the
# mount is a systemd unit that k3s requires and that waits long enough for the
# attachment, not a bounded wait inside runcmd whose failure skips k3s.
grep -Fq 'talos-storage-volume.service' "$INFRA/cloud-init.yaml.tftpl" ||
  fail "cloud-init must mount the data volume through a systemd unit"
grep -Fq 'Requires=talos-storage-volume.service' "$INFRA/cloud-init.yaml.tftpl" ||
  fail "k3s must require the storage volume mount"
grep -Fq 'systemctl enable --now talos-storage-volume.service' "$INFRA/cloud-init.yaml.tftpl" ||
  fail "cloud-init must start the storage volume unit before k3s"
grep -Fq 'i" -lt 900' "$INFRA/cloud-init.yaml.tftpl" ||
  fail "the volume wait must outlast a slow Hetzner attachment"
# Every hostPath the overlays mount must be created, volume or not.
for path in $(grep -rhoE '/var/lib/talos-cloud/storage/[a-z0-9/-]+' gitops/demo/manifests | sort -u); do
  rel="${path#/var/lib/talos-cloud/storage/}"
  [ "$(grep -c "/var/lib/talos-cloud/storage/${rel}" "$INFRA/cloud-init.yaml.tftpl")" -ge 2 ] ||
    fail "cloud-init must create ${path} for both the volume and the demo"
done
if grep -Fq 'ignore_changes = [user_data]' "$INFRA/main.tf"; then
  fail "a cloud-init change must replace the ephemeral server"
fi
if grep -Fq 'set -o pipefail' "$INFRA/cloud-init.yaml.tftpl"; then
  fail "cloud-init runcmd runs under /bin/sh (dash): pipefail is rejected"
fi
# The kubeconfig fetch must outlast the volume wait and depend on the attach.
grep -Fq 'seq 1 420' "$INFRA/main.tf" ||
  fail "the kubeconfig fetch must wait longer than the cloud-init volume wait"
grep -Fq 'depends_on = [hcloud_server.this, hcloud_volume_attachment.storage]' "$INFRA/main.tf" ||
  fail "the kubeconfig fetch must depend on the volume attachment"

grep -Fq 'data "hcloud_zone" "this"' "$INFRA/main.tf" ||
  fail "the DNS zone must be looked up in Hetzner Cloud DNS"
grep -Fq 'for_each = toset(local.profile.dns_records)' "$INFRA/main.tf" ||
  fail "the DNS records must follow the environment's record names"
[ "$(grep -c 'hcloud_primary_ip.this.ip_address' "$INFRA/main.tf")" -ge 3 ] ||
  fail "server, DNS and kubeconfig must share the reserved primary IP"
grep -Fq 'data "hcloud_zone_rrsets" "all"' "$INFRA/main.tf" ||
  fail "existing DNS records must be read before replacing the rrsets"
grep -Fq 'conflicting_a_rrsets' "$INFRA/main.tf" ||
  fail "existing environment A records must be guarded against overwriting"

grep -Fq 'environment = {' "$INFRA/main.tf" ||
  fail "kubeconfig fetch inputs must travel as provisioner environment values"
grep -Fq 'KUBECONFIG_PATH' "$INFRA/main.tf" ||
  fail "the kubeconfig path must be passed as an environment value"
if grep -Fq 'UserKnownHostsFile=/dev/null' "$INFRA/main.tf"; then
  fail "the SSH host key must be pinned, not accepted fresh on every retry"
fi

echo "      - checking the argocd root bootstraps Argo CD and the root Application"
grep -Fq 'src/apps/argocd/k8s/helmchart.yaml' "$ARGOCD/main.tf" ||
  fail "the argocd root must bootstrap from the app module's HelmChart CR"
grep -Fq 'removed {' "$ARGOCD/main.tf" ||
  fail "the argocd root must drop the old helm_release without uninstalling it"
grep -Eq 'name[[:space:]]*=[[:space:]]*"traefik-hetzner-dns"' "$ARGOCD/main.tf" ||
  fail "the Traefik ACME DNS token secret is missing"
grep -Eq 'HETZNER_API_TOKEN[[:space:]]*=[[:space:]]*var\.hetzner_dns_token' "$ARGOCD/main.tf" ||
  fail "the Traefik secret must carry the dedicated DNS token"
if grep -Fq 'HCLOUD_TOKEN' "$ARGOCD/main.tf" "$ARGOCD/variables.tf"; then
  fail "the provisioning token must never reach the cluster"
fi
grep -Eq '"argocd\.argoproj\.io/secret-type"[[:space:]]*=[[:space:]]*"repository"' "$ARGOCD/main.tf" ||
  fail "the repository read secret is missing"
grep -Eq 'name[[:space:]]*=[[:space:]]*"talos-cloud-\$\{var\.environment\}-root"' "$ARGOCD/main.tf" ||
  fail "the root Application must be named per environment"
grep -Eq 'path[[:space:]]*=[[:space:]]*var\.apps_path' "$ARGOCD/main.tf" ||
  fail "the root Application must read the app-of-apps path variable"

echo "      - checking the GitOps applications"
grep -Fq 'src/apps/argocd/k8s/helmchart.yaml' "$ARGOCD_OVERLAY/kustomization.yaml" ||
  fail "the Argocd overlay must build from the app module's HelmChart CR"
grep -Fq "value: argocd.$DOMAIN" "$ARGOCD_OVERLAY/kustomization.yaml" ||
  fail "the Argo CD overlay must publish Argo CD on argocd.$DOMAIN"
grep -Fq 'ingressClassName: traefik' src/apps/argocd/k8s/ingress.yaml ||
  fail "the Argo CD ingress must use the traefik ingress class"
grep -Fq "issuer: https://auth.$DOMAIN/realms/talos-cloud" "$ARGOCD_OVERLAY/helmchart-values.yaml" ||
  fail "the Argo CD overlay must point OIDC at the environment's issuer"
grep -Fq 'g, talos-cloud-admins, role:admin' "$ARGOCD_OVERLAY/helmchart-values.yaml" ||
  fail "the Argo CD RBAC must grant admin to talos-cloud-admins only"
grep -Fq 'policy.default: ""' "$ARGOCD_OVERLAY/helmchart-values.yaml" ||
  fail "the Argo CD RBAC must deny by default"
grep -Fq 'chart: traefik' "$GITOPS/traefik.yaml" ||
  fail "traefik.yaml must reconcile the Traefik Helm chart"
grep -Fq 'provider: hetzner' "$GITOPS/traefik.yaml" ||
  fail "Traefik ACME must use the Hetzner DNS-01 provider"
grep -Fq 'certificatesResolvers:' "$GITOPS/traefik.yaml" ||
  fail "Traefik must declare the hetzner ACME resolver"
if grep -Fq 'certResolver:' "$GITOPS/traefik.yaml"; then
  fail "the websecure entrypoint must not resolve a cert per router"
fi
grep -Fq 'existingClaim: traefik-data' "$GITOPS/traefik.yaml" ||
  fail "Traefik data must use the pinned traefik-data claim"
grep -Fq 'traefik-hetzner-dns' "$GITOPS/traefik.yaml" ||
  fail "Traefik must read its DNS token from the traefik-hetzner-dns secret"
grep -Fq 'chmod 600 /data/acme.json' "$GITOPS/traefik.yaml" ||
  fail "Traefik's ACME file must be created with mode 0600"
if grep -Fq 'chown' "$GITOPS/traefik.yaml"; then
  fail "the non-root init container cannot chown the ACME file"
fi
if grep -Fq 'resources-finalizer.argocd.argoproj.io' "$GITOPS/traefik.yaml" "$ARGOCD/main.tf"; then
  fail "teardown must not cascade-delete through Argo CD finalizers"
fi

argo_version="$(sed -nE 's/^[[:space:]]*version:[[:space:]]*([0-9]+\.[0-9]+\.[0-9]+)$/\1/p' \
  src/apps/argocd/k8s/helmchart.yaml | head -1)"
[ -n "$argo_version" ] || fail "the argo-cd chart version must be pinned in the app module"
grep -Fq "argo-cd-$argo_version.tgz" src/apps/argocd/k8s/helmchart.yaml ||
  fail "the HelmChart URL and version must name the same argo-cd release"

echo "      - checking the SOPS secret plumbing and the PostgreSQL overlay"
grep -Fq 'ApplicationSet' "$ARGOCD/main.tf" ||
  fail "the argocd root must create the manifests ApplicationSet"
grep -Fq 'gitops/${var.environment}/manifests/*/*' "$ARGOCD/main.tf" ||
  fail "the ApplicationSet must discover gitops/<env>/manifests/<namespace>/<app>"
grep -Fq '{{index .path.segments 3}}-{{index .path.segments 4}}' "$ARGOCD/main.tf" ||
  fail "the generated Application name must carry the namespace prefix"
grep -Fq 'src/platform/k8s/namespace.yaml' "$ARGOCD/main.tf" ||
  fail "the argocd root must apply the shared namespace baseline"
grep -Fq 'depends_on = [kubectl_manifest.namespace]' "$ARGOCD/main.tf" ||
  fail "the quota and LimitRange must wait for the Namespace"
grep -Fq 'kubectl_manifest.namespace_policy' "$ARGOCD/main.tf" ||
  fail "the root application and ApplicationSet must wait for the baseline"
if grep -Fq 'CreateNamespace=true' "$ARGOCD/main.tf"; then
  fail "the ApplicationSet must not create the namespace the baseline owns"
fi
grep -Eq 'revision[[:space:]]*=[[:space:]]*var\.revision' "$ARGOCD/main.tf" ||
  fail "the ApplicationSet generator must follow the selected revision"
grep -Eq 'targetRevision[[:space:]]*=[[:space:]]*var\.revision' "$ARGOCD/main.tf" ||
  fail "the generated Applications must follow the selected revision"
grep -Fq 'viaductoss/ksops' "$ARGOCD_OVERLAY/helmchart-values.yaml" ||
  fail "the repo-server must install KSOPS to decrypt the SOPS secrets"
grep -Fq 'runAsUser: 65532' "$ARGOCD_OVERLAY/helmchart-values.yaml" ||
  fail "the KSOPS init container must pin a numeric uid for runAsNonRoot"
grep -Fq -- '--enable-alpha-plugins --enable-exec' "$ARGOCD_OVERLAY/helmchart-values.yaml" ||
  fail "kustomize must be run with the plugin flags KSOPS needs"
grep -Fq -- '--load-restrictor LoadRestrictionsNone' "$ARGOCD_OVERLAY/helmchart-values.yaml" ||
  fail "kustomize must read the base manifests outside the overlay directory"
grep -Fq 'SOPS_AGE_KEY_FILE' "$ARGOCD_OVERLAY/helmchart-values.yaml" ||
  fail "the repo-server must read the age key from the sops-age secret"
grep -Fq 'name: sops-age' "$ARGOCD_OVERLAY/helmchart-values.yaml" ||
  fail "the repo-server must mount the sops-age secret"
if grep -Fq '"sops_age"' "$ARGOCD/main.tf" "$ARGOCD/variables.tf"; then
  fail "the age key must stay out of OpenTofu state (it is written by up-demo)"
fi
grep -Fq 'create secret generic sops-age' src/scripts/env-up.sh ||
  fail "up-demo must write the sops-age secret itself"
grep -Fq 'TALOS_CLOUD_DEMO_SOPS_AGE_KEY_FILE' .env.dist ||
  fail ".env.dist must document TALOS_CLOUD_DEMO_SOPS_AGE_KEY_FILE"
grep -Fq "  %s: '%s'" src/scripts/demo-sops.sh ||
  fail "demo-sops.sh must quote the secret values as YAML strings"
grep -Fq 'age:' .sops.yaml ||
  fail ".sops.yaml must carry the age recipient"
grep -Fq 'encrypted_regex' .sops.yaml ||
  fail ".sops.yaml must encrypt only data and stringData"

PG="gitops/demo/manifests/talos-cloud/postgresql"
for f in "$PG/kustomization.yaml" "$PG/secret-generator.yaml" "$PG/data-path.yaml" \
  "$PG/postgresql-credentials.sops.yaml"; do
  [ -f "$f" ] || fail "missing $f"
done
if printf 'k=v\n' | src/scripts/demo-sops.sh "$PG" -bad >/dev/null 2>&1; then
  fail "demo-sops.sh must refuse a secret name with a leading hyphen"
fi
if printf 'k=v\n' | src/scripts/demo-sops.sh "$PG" bad- >/dev/null 2>&1; then
  fail "demo-sops.sh must refuse a secret name with a trailing hyphen"
fi
long_label="$(printf 'a%.0s' $(seq 1 64))"
if printf 'k=v\n' | src/scripts/demo-sops.sh "$PG" "$long_label" >/dev/null 2>&1; then
  fail "demo-sops.sh must refuse a secret name label longer than 63 characters"
fi
grep -Fq 'get applications' src/scripts/env-up.sh ||
  fail "up-demo must wait for every generated Application, not only the root"
grep -Fq 'ls-tree' src/scripts/env-up.sh ||
  fail "up-demo must derive the expected Applications from the tracked revision"
grep -Fq 'FETCH_HEAD' src/scripts/env-up.sh ||
  fail "up-demo must resolve the revision from the fetched remote commit"
grep -Fq 'cannot resolve the tracked revision' src/scripts/env-up.sh ||
  fail "up-demo must refuse an unresolvable tracked revision"
grep -Fq 'src/apps/postgresql/k8s/' "$PG/kustomization.yaml" ||
  fail "the PostgreSQL overlay must build from the src/apps base"
grep -Fq 'postgresql-credentials.sops.yaml' "$PG/secret-generator.yaml" ||
  fail "the PostgreSQL overlay must generate its credential from the SOPS file"
grep -Fq 'ENC[AES256_GCM' "$PG/postgresql-credentials.sops.yaml" ||
  fail "the PostgreSQL credential must be SOPS-encrypted"
if grep -Eq 'password: [A-Za-z0-9+/=]{8,}$' "$PG/postgresql-credentials.sops.yaml"; then
  fail "the PostgreSQL credential holds a plaintext password"
fi
grep -Fq '/var/lib/talos-cloud/storage/databases/postgresql' "$PG/data-path.yaml" ||
  fail "the PostgreSQL PV must point at the demo data path"
grep -Fq '/var/lib/talos-cloud/storage/databases/postgresql' "$INFRA/cloud-init.yaml.tftpl" ||
  fail "cloud-init must create the demo data directories"

echo "      - checking the Keycloak overlay and the consumer databases"
KC_OVERLAY="gitops/demo/manifests/talos-cloud/keycloak"
for f in "$KC_OVERLAY/kustomization.yaml" "$KC_OVERLAY/secret-generator.yaml" \
  "$KC_OVERLAY/issuer-env.yaml" "$KC_OVERLAY/theme/tokens.css" \
  "$KC_OVERLAY/keycloak-db-credentials.sops.yaml" \
  "$KC_OVERLAY/keycloak-bootstrap-credentials.sops.yaml" \
  "$KC_OVERLAY/keycloak-realm.sops.yaml"; do
  [ -f "$f" ] || fail "missing $f"
done
grep -Fq 'src/apps/keycloak/k8s/' "$KC_OVERLAY/kustomization.yaml" ||
  fail "the Keycloak overlay must build from the src/apps base"
grep -Fq 'KC_HOSTNAME' "$KC_OVERLAY/issuer-env.yaml" ||
  fail "the Keycloak overlay must set the issuer hostname"
grep -Fq 'auth.demo.talos-cloud.eu' "$KC_OVERLAY/issuer-env.yaml" ||
  fail "the Keycloak issuer must be auth.demo.talos-cloud.eu"
grep -Fq '~1router.tls' "$KC_OVERLAY/kustomization.yaml" ||
  fail "the Keycloak Ingress must drop the pinning annotations for ACME"
grep -Fq 'disableNameSuffixHash: true' "$KC_OVERLAY/kustomization.yaml" ||
  fail "the theme ConfigMap name must stay keycloak-theme"
grep -Fq 'ENC[AES256_GCM' "$KC_OVERLAY/keycloak-realm.sops.yaml" ||
  fail "the Keycloak realm must be SOPS-encrypted"
grep -Fq 'name: keycloak-realm' "$KC_OVERLAY/keycloak-realm.sops.yaml" ||
  fail "the realm ConfigMap must be named keycloak-realm"
grep -Fq 'postgresql-consumers.sops.yaml' "$PG/secret-generator.yaml" ||
  fail "the PostgreSQL overlay must generate the consumer credentials"
grep -Fq 'ENC[AES256_GCM' "$PG/postgresql-consumers.sops.yaml" ||
  fail "the consumer credentials must be SOPS-encrypted"
grep -Fq 'docker-entrypoint-initdb.d' "$PG/consumer-init-patch.yaml" ||
  fail "the consumer databases must be created by the entrypoint init"
grep -Fq 'postgresql-consumer-init' "$PG/kustomization.yaml" ||
  fail "the PostgreSQL overlay must carry the consumer init ConfigMap"
grep -Fq 'is incomplete' "$PG/consumer-init.sh" ||
  fail "a consumer with only some variables set must be an error"
grep -Fq 'ALTER ROLE' "$PG/consumer-init.sh" ||
  fail "the consumer script must converge an existing role's password"
grep -Fq 'ALTER DATABASE' "$PG/consumer-init.sh" ||
  fail "the consumer script must converge an existing database's owner"
grep -Fq 'reconcile-job.yaml' "$PG/kustomization.yaml" ||
  fail "the PostgreSQL overlay must reconcile consumers on existing data"
grep -Fq 'PostSync' "$PG/reconcile-job.yaml" ||
  fail "the consumer reconciliation must run after the sync"
grep -Fq 'PGHOST' "$PG/reconcile-job.yaml" ||
  fail "the reconciliation Job must reach the postgresql service"
grep -Fq 'allow-reconcile.yaml' "$PG/kustomization.yaml" ||
  fail "the PostgreSQL overlay must admit the reconciliation Job"
grep -Fq "s/'/''/g" "$PG/consumer-init.sh" ||
  fail "the consumer init must escape apostrophes in passwords"
grep -Fq 'TALOS_CLOUD_ENV="$env_name" PLATFORM_DOMAIN="$domain" src/apps/keycloak/scripts/render-realm.sh' \
  src/scripts/demo-keycloak-realm.sh ||
  fail "the realm render must pass the environment's domain to render-realm.sh"
grep -Fq '  realm.json: |' src/scripts/demo-keycloak-realm.sh ||
  fail "the demo realm ConfigMap must use the realm.json key the seeder reads"
if grep -Fq 'gsub(' src/scripts/demo-keycloak-realm.sh; then
  fail "the realm render must not rewrite the domain after rendering"
fi
grep -Fq 'TALOS_CLOUD_ENV="$env_name" PLATFORM_DOMAIN="$domain" src/apps/forgejo/scripts/render-config.sh' \
  src/scripts/demo-forgejo-config.sh ||
  fail "the forgejo render must pass the environment's domain to render-config.sh"
for app in postgresql keycloak forgejo garage; do
  grep -Fq 'namespace: talos-cloud' "gitops/demo/manifests/talos-cloud/${app}/kustomization.yaml" ||
    fail "the ${app} overlay must set the namespace for the templated base manifests"
done
for sops_file in gitops/demo/manifests/*/*/*.sops.yaml; do
  [ -f "$sops_file" ] || fail "no SOPS manifests found under gitops/demo/manifests"
  ns="${sops_file#gitops/demo/manifests/}"
  ns="${ns%%/*}"
  value="$(awk '$1 == "namespace:" {print $2; exit}' "$sops_file")"
  [ "$value" = "$ns" ] || fail "${sops_file} must carry the ${ns} namespace"
done
grep -Fq 'load-env.sh' src/scripts/demo-keycloak-realm.sh ||
  fail "the realm render must load the operator environment itself"
grep -Fq 'expected_domain="$(bash src/scripts/env-domain.sh "$env_name" "${PLATFORM_NAME:-talos-cloud}")"' \
  src/scripts/demo-keycloak-realm.sh ||
  fail "the realm render must derive the environment's domain from env-domain.sh"
grep -Fq 'export TALOS_CLOUD_ENV="$env_name" PLATFORM_DOMAIN="$expected_domain"' \
  src/scripts/demo-keycloak-realm.sh ||
  fail "the realm render must derive the logins under the environment's domain"
if TALOS_CLOUD_ENV=preview src/scripts/demo-keycloak-realm.sh "$KC_OVERLAY" >/dev/null 2>&1; then
  fail "demo-keycloak-realm.sh must refuse an unknown TALOS_CLOUD_ENV"
fi
if grep -Fq 'require_policy_password' src/scripts/demo-keycloak-realm.sh; then
  fail "demo-keycloak-realm.sh must not precheck a password policy the demo realm does not carry"
fi
grep -Fq 'local | demo)' src/apps/keycloak/scripts/render-realm.sh ||
  fail "the realm render must seed the demo passwords as their usernames"
grep -Fq 'TALOS_CLOUD_ENV" = "demo"' src/apps/keycloak/scripts/realm-attributes.sh ||
  fail "the demo realm must carry no password policy"
grep -Fq 'allow-traefik.yaml' "$KC_OVERLAY/kustomization.yaml" ||
  fail "the Keycloak overlay must admit the demo Traefik namespace"
grep -Fq 'kubernetes.io/metadata.name: traefik' "$KC_OVERLAY/allow-traefik.yaml" ||
  fail "the Keycloak ingress policy must select the traefik namespace"

echo "      - checking the Forgejo overlay"
FJ="gitops/demo/manifests/talos-cloud/forgejo"
for f in "$FJ/kustomization.yaml" "$FJ/secret-generator.yaml" "$FJ/mkcert-ca.yaml" \
  "$FJ/storage-path.yaml" "$FJ/allow-traefik.yaml" "$FJ/register-oidc-job.yaml" \
  "$FJ/config-hash.yaml" "$FJ/security-headers.yaml" "$FJ/login-redirect.yaml" \
  "$FJ/theme/tokens.css" "$FJ/forgejo-config.sops.yaml" \
  "$FJ/forgejo-db-credentials.sops.yaml" "$FJ/forgejo-oidc-client.sops.yaml"; do
  [ -f "$f" ] || fail "missing $f"
done
grep -Eq 'router\.middlewares: talos-cloud-security-headers@kubernetescrd,talos-cloud-forgejo-login-redirect@kubernetescrd[[:space:]]*$' src/apps/forgejo/k8s/ingress.yaml ||
  fail "the Forgejo Ingress must carry exactly the security headers and the sign-in redirect"
grep -Fq -- '- login-redirect.yaml' "$FJ/kustomization.yaml" ||
  fail "the Forgejo overlay must declare the sign-in redirect Middleware"
grep -Fq 'kind: Middleware' "$FJ/login-redirect.yaml" ||
  fail "the demo sign-in redirect must be a Traefik Middleware"
grep -Fq 'name: forgejo-login-redirect' "$FJ/login-redirect.yaml" ||
  fail "the demo middleware must be named forgejo-login-redirect"
grep -Fq 'namespace: talos-cloud' "$FJ/login-redirect.yaml" ||
  fail "the demo middleware must live in talos-cloud"
grep -Fq 'permanent: false' "$FJ/login-redirect.yaml" ||
  fail "the demo sign-in redirect must not be cached permanently"
grep -Fq 'git\.demo\.talos-cloud\.eu/user/login' "$FJ/login-redirect.yaml" ||
  fail "the demo redirect regex must match the forge's demo sign-in route"
grep -Fq '(\?.*)?$' "$FJ/login-redirect.yaml" ||
  fail "the demo redirect regex must capture the query so redirect_to survives"
grep -Fq 'https://git.demo.talos-cloud.eu/user/oauth2/TalosCloud$1' "$FJ/login-redirect.yaml" ||
  fail "the demo redirect must target the TalosCloud OIDC source and carry the query"
grep -Fq 'config-hash.yaml' "$FJ/kustomization.yaml" ||
  fail "the Forgejo Deployment must carry the app.ini hash annotation"
grep -Fq 'src/apps/forgejo/k8s/' "$FJ/kustomization.yaml" ||
  fail "the Forgejo overlay must build from the src/apps base"
grep -Fq 'git.demo.talos-cloud.eu' "$FJ/kustomization.yaml" ||
  fail "the Forgejo Ingress must serve git.demo.talos-cloud.eu"
grep -Fq 'value: ClusterIP' "$FJ/kustomization.yaml" ||
  fail "the Forgejo Service must not claim the node SSH port in the demo"
[ "$(grep -c 'svccontroller.k3s.cattle.io/svcname: traefik' "$FJ/allow-traefik.yaml" || true)" -eq 1 ] ||
  fail "the Forgejo issuer egress must admit the svclb Traefik pod"
if grep -Fq '~1router.middlewares' "$FJ/kustomization.yaml"; then
  fail "the Forgejo overlay must inherit the base middleware list, not override it"
fi
grep -Fq 'ENC[AES256_GCM' "$FJ/forgejo-config.sops.yaml" ||
  fail "the Forgejo config must be SOPS-encrypted"
grep -Fq 'ENC[AES256_GCM' "$FJ/forgejo-oidc-client.sops.yaml" ||
  fail "the Forgejo OIDC client secret must be SOPS-encrypted"
grep -Fq 'auto-discover-url' "$FJ/register-oidc-job.yaml" ||
  fail "the registration Job must point at the issuer discovery"
grep -Fq 'update-oauth' "$FJ/register-oidc-job.yaml" ||
  fail "the registration Job must converge an existing OAuth source"
grep -Fq 'TALOS_CLOUD_ENV="$env_name" PLATFORM_DOMAIN="$domain" src/apps/forgejo/scripts/render-config.sh' \
  src/scripts/demo-forgejo-config.sh ||
  fail "the Forgejo config render must pass the environment's domain to render-config"
if grep -Fq "s/talos-cloud" src/scripts/demo-forgejo-config.sh; then
  fail "the Forgejo config render must not rewrite the domain after rendering"
fi
grep -Fq 'load-env.sh' src/scripts/demo-forgejo-config.sh ||
  fail "the Forgejo config render must load the operator environment"
if TALOS_CLOUD_ENV=preview src/scripts/demo-forgejo-config.sh "$FJ" >/dev/null 2>&1; then
  fail "demo-forgejo-config.sh must refuse an unknown TALOS_CLOUD_ENV"
fi

echo "      - checking the realm and forgejo renders succeed for demo and staging"
# A stub sops writes the plaintext through, so the success path runs without the
# operator key; the .env.dist placeholders are replaced with real-looking
# values because both renders refuse CHANGE_ME outside local.
stub_bin="$(mktemp -d)"
cat > "$stub_bin/sops" <<'SH'
#!/usr/bin/env bash
for last; do :; done
cat "$last"
SH
chmod +x "$stub_bin/sops"
run_render() { # <env> <script> <out-dir>
  local env="$1" script="$2" out_dir="$3"
  (
    set -a
    # shellcheck disable=SC1091  # the checkout's own template
    . ./.env.dist
    set +a
    local v
    for v in $(env | sed -n 's/^\([A-Z0-9_]*\)=CHANGE_ME.*/\1/p'); do
      export "$v=test-$v"
    done
    unset TALOS_CLOUD_PUBLIC_DOMAIN PLATFORM_DOMAIN TALOS_CLOUD_ISSUER TALOS_CLOUD_NAMESPACE \
      KEYCLOAK_REALM_ADMIN_USERNAME KEYCLOAK_USER_USERNAME KEYCLOAK_USER2_USERNAME K3D_CLUSTER
    export TALOS_CLOUD_ENV="$env" PATH="$stub_bin:$PATH"
    bash "src/scripts/$script" "$out_dir"
  ) >/dev/null 2>&1
}
for env in demo staging; do
  render_domain="$(bash src/scripts/env-domain.sh "$env")"
  realm_dir="$(mktemp -d)"
  run_render "$env" demo-keycloak-realm.sh "$realm_dir" ||
    fail "demo-keycloak-realm.sh must render the $env realm"
  grep -Fq "@$render_domain" "$realm_dir/keycloak-realm.sops.yaml" ||
    fail "the $env realm logins must carry @$render_domain"
  grep -Fq "https://git.$render_domain/user/oauth2/*" "$realm_dir/keycloak-realm.sops.yaml" ||
    fail "the $env realm redirect URIs must use git.$render_domain"
  forgejo_dir="$(mktemp -d)"
  run_render "$env" demo-forgejo-config.sh "$forgejo_dir" ||
    fail "demo-forgejo-config.sh must render the $env forgejo config"
  grep -Fq "git.$render_domain" "$forgejo_dir/forgejo-config.sops.yaml" ||
    fail "the $env forgejo config must carry git.$render_domain"
done

echo "      - checking the Garage overlay"
GA="gitops/demo/manifests/talos-cloud/garage"
for f in "$GA/kustomization.yaml" "$GA/secret-generator.yaml" "$GA/config-patch.yaml" \
  "$GA/allow-seed.yaml" "$GA/bootstrap-service.yaml" "$GA/seed-job.yaml" \
  "$GA/garage-credentials.sops.yaml"; do
  [ -f "$f" ] || fail "missing $f"
done
grep -Fq 'src/apps/garage/k8s/' "$GA/kustomization.yaml" ||
  fail "the Garage overlay must build from the src/apps base"
grep -Fq 's3.demo.talos-cloud.eu' "$GA/config-patch.yaml" ||
  fail "the Garage config must carry the demo S3 domain"
GW="gitops/demo/manifests/talos-cloud/s3-gateway"
for f in "$GW/kustomization.yaml" "$GW/env-patch.yaml" "$GW/allow-traefik.yaml"; do
  [ -f "$f" ] || fail "missing $f"
done
grep -Fq 's3.demo.talos-cloud.eu' "$GW/kustomization.yaml" ||
  fail "the S3 gateway Ingress must serve s3.demo.talos-cloud.eu"
grep -Fq 'value: demo' "$GW/env-patch.yaml" ||
  fail "the S3 gateway must run the demo environment (Garage backend)"
if find "$GW" -name '*.sops.yaml' | grep -q .; then
  fail "the demo gateway must not carry the Hetzner credential secret"
fi
grep -Fq 's3-gateway-hetzner.sops.yaml' \
  gitops/remote-template/manifests/talos-cloud/s3-gateway-hetzner/secret-generator.yaml ||
  fail "the remote-only overlay must generate the Hetzner gateway secret"
grep -Fq 'ENC[AES256_GCM' "$GA/garage-credentials.sops.yaml" ||
  fail "the Garage credentials must be SOPS-encrypted"
grep -Fq 'ApplyClusterLayout' "$GA/seed-job.yaml" ||
  fail "the Garage seed Job must apply the cluster layout"
grep -Fq 'Force=true' "$GA/seed-job.yaml" ||
  fail "the Garage seed Job must be recreated when its immutable spec changes"
if grep -Fq 'hook: PostSync' "$GA/seed-job.yaml"; then
  fail "the Garage seed Job must not be a PostSync hook (unready until seeded)"
fi
grep -Fq 'publishNotReadyAddresses' "$GA/bootstrap-service.yaml" ||
  fail "the Garage bootstrap Service must publish the unready pod for the seed"
if grep -Fq 'publishNotReadyAddresses' "$GA/kustomization.yaml"; then
  fail "the public garage Service must not publish unready pods"
fi
grep -Fq 'garage-bootstrap' "$GA/seed-job.yaml" ||
  fail "the Garage seed Job must use the bootstrap Service"
if grep -Eq '^[[:space:]]*root_domain[[:space:]]*=' "$GA/config-patch.yaml"; then
  fail "the demo garage.toml must stay path-style (no root_domain)"
fi

echo "      - checking the Sites overlay"
SI="gitops/demo/manifests/talos-cloud/sites"
for f in "$SI/kustomization.yaml" "$SI/secret-generator.yaml" "$SI/sites-env.yaml" \
  "$SI/sync-env.yaml" "$SI/sessions-env.yaml" \
  "$SI/sites-core-db.sops.yaml" \
  "$SI/sites-usage.sops.yaml" "$SI/sites-social.sops.yaml" \
  "$SI/sites-import.sops.yaml"; do
  [ -f "$f" ] || fail "missing $f"
done
grep -Fq 'src/apps/sites/k8s/' "$SI/kustomization.yaml" ||
  fail "the Sites overlay must build from the src/apps base"
grep -Fq 'https://git.demo.talos-cloud.eu' "$SI/sites-env.yaml" ||
  fail "the Sites portal must reach the demo forge"
grep -Fq 'value: demo.talos-cloud.eu' "$SI/sites-env.yaml" ||
  fail "the Sites portal must serve the demo domain"
grep -Fq 'value: https://auth.demo.talos-cloud.eu/realms/talos-cloud' "$SI/sites-env.yaml" ||
  fail "the Sites portal must trust the demo issuer"
grep -Fq 'value: demo.talos-cloud.eu,www.demo.talos-cloud.eu' "$SI/sites-env.yaml" ||
  fail "the Sites platform hosts must name the demo domain"
grep -Fq 'talos-cloud-admin@demo.talos-cloud.eu' "$SI/sites-env.yaml" ||
  fail "the Sites portal must know the demo realm admin login"
grep -Fq 'value: talos-cloud-admins' "$SI/sites-env.yaml" ||
  fail "the Sites portal must use the renamed admin group"
grep -Fq '$patch: delete' "$SI/sites-env.yaml" ||
  fail "the Sites portal must drop the mkcert trust mount"
grep -Fq '/var/lib/talos-cloud/storage/sites' "$SI/kustomization.yaml" ||
  fail "the Sites data volume must live under the demo storage root"
grep -Fq '/var/lib/talos-cloud/storage/sites-sessions' "$SI/kustomization.yaml" ||
  fail "the Sites sessions volume must live under the demo storage root"
grep -Fq '10.42.0.0/16' "$SI/kustomization.yaml" ||
  fail "the Sites policy patches must use the k3s pod CIDR"
grep -Fq '10.43.0.0/16' "$SI/kustomization.yaml" ||
  fail "the Sites policy patches must use the k3s service CIDR"
grep -Fq 'value: traefik' "$SI/kustomization.yaml" ||
  fail "the Sites policy patches must point at the demo Traefik namespace"
grep -Fq 'src/apps/sites/k8s/importer.yaml' "$SI/kustomization.yaml" ||
  fail "the Sites overlay must deploy the importer"
grep -Fq 'src/apps/sites/k8s/importer-rbac.yaml' "$SI/kustomization.yaml" ||
  fail "the Sites overlay must deploy the importer RBAC"
grep -Fq 'app.kubernetes.io/name: traefik' "$SI/kustomization.yaml" ||
  fail "the Sites policy patches must select Traefik by its name label"
if grep -B1 -F 'podSelector/matchLabels/app.kubernetes.io~1instance' \
  "$SI/kustomization.yaml" | grep -Fq 'op: replace'; then
  fail "the Sites policy patches must not replace the Traefik instance label"
fi
if grep -Fq 'app.kubernetes.io/instance' "$SI/kustomization.yaml"; then
  fail "the Sites egress peer must not carry the stale Traefik instance label"
fi
grep -Fq '/spec/egress/2/to' "$SI/kustomization.yaml" ||
  fail "the Sites Keycloak egress must go through the demo Traefik"
grep -Fq '/spec/egress/4/to/0/podSelector' "$SI/kustomization.yaml" ||
  fail "the Sites forge egress must select the Traefik pod, not the namespace"
grep -Fq '/spec/egress/0/to/0/podSelector' "$SI/kustomization.yaml" ||
  fail "the Sites sync egress must select the Traefik pod, not the namespace"
svclb_peers="$(grep -c 'svccontroller.k3s.cattle.io/svcname: traefik' "$SI/kustomization.yaml" || true)"
[ "$svclb_peers" -eq 4 ] ||
  fail "the Sites Traefik egress peers must each admit the svclb Traefik pod"
if grep -Fq '91.99.51.240' "$SI/kustomization.yaml"; then
  fail "the Sites policy patches must not pin a per-run server address"
fi
grep -Fq '10.200.0.12/32' "$SI/kustomization.yaml" ||
  fail "the Sites sync API egress must admit only the stable node address"
grep -Fq 'NODE_EXTRA_CA_CERTS' src/apps/sites/sync.js ||
  fail "the builder Job must mount the mkcert CA only where it exists"
for s in sites-core-db sites-usage sites-social sites-import; do
  grep -Fq "${s}.sops.yaml" "$SI/secret-generator.yaml" ||
    fail "the Sites overlay must generate the ${s} secret"
  grep -Fq 'ENC[AES256_GCM' "$SI/${s}.sops.yaml" ||
    fail "${s} must be SOPS-encrypted"
done
if grep -Fq 'sites-mail' "$SI/secret-generator.yaml" || [ -f "$SI/sites-mail.sops.yaml" ]; then
  fail "sites-mail is seeder-owned; Argo must not revert it from SOPS"
fi

echo "      - checking the seeder overlay"
SD="gitops/demo/manifests/talos-cloud/seeder"
for f in "$SD/kustomization.yaml" "$SD/secret-generator.yaml" "$SD/mkcert-ca.yaml" \
  "$SD/seeder-env.sops.yaml"; do
  [ -f "$f" ] || fail "missing $f"
done
grep -Fq 'src/apps/seeder/k8s/cronjob.yaml' "$SD/kustomization.yaml" ||
  fail "the seeder overlay must build from the src/apps base"
grep -Fq 'src/apps/seeder/k8s/rbac.yaml' "$SD/kustomization.yaml" ||
  fail "the seeder overlay must carry the base RBAC"
grep -Fq 'SSL_CERT_FILE' "$SD/mkcert-ca.yaml" ||
  fail "the seeder must drop the mkcert CA environment in the demo"
grep -Fq 'seeder-policy.yaml' "$SD/kustomization.yaml" ||
  fail "the seeder overlay must fence the reconcile Job's egress"
grep -Fq 'app.kubernetes.io/name: seeder' "$SD/seeder-policy.yaml" ||
  fail "the seeder policy must select the seeder pods"
grep -Fq 'app.kubernetes.io/name: traefik' "$SD/seeder-policy.yaml" ||
  fail "the seeder policy must admit the demo Traefik pods"
if grep -Fq 'app.kubernetes.io/instance' "$SD/seeder-policy.yaml"; then
  fail "the seeder policy must not select Traefik by its stale instance label"
fi
[ "$(grep -c 'svccontroller.k3s.cattle.io/svcname: traefik' "$SD/seeder-policy.yaml" || true)" -eq 1 ] ||
  fail "the seeder policy must admit the svclb Traefik pod for public hostnames"
grep -Fq 'ENC[AES256_GCM' "$SD/seeder-env.sops.yaml" ||
  fail "seeder-env must be SOPS-encrypted"
grep -Fq 'if [ "${TALOS_CLOUD_ENV:-local}" = "local" ]' src/scripts/seed-platform.sh ||
  fail "the seeded sites ingress must pin mkcert TLS only locally"

echo "      - checking the Nextcloud overlay"
NCO="gitops/demo/manifests/talos-cloud/nextcloud"
for f in "$NCO/kustomization.yaml" "$NCO/secret-generator.yaml" \
  "$NCO/helmchart-values.yaml" "$NCO/bootstrap-rbac.yaml" "$NCO/bootstrap-job.yaml" \
  "$NCO/nextcloud-credentials.sops.yaml" "$NCO/nextcloud-db-credentials.sops.yaml" \
  "$NCO/nextcloud-oidc-client.sops.yaml"; do
  [ -f "$f" ] || fail "missing $f"
done
grep -Fq 'src/apps/nextcloud/k8s/helmchart.yaml' "$NCO/kustomization.yaml" ||
  fail "the Nextcloud overlay must build from the src/apps base"
if grep -Eq '^namespace:' "$NCO/kustomization.yaml"; then
  fail "the Nextcloud kustomization must not rewrite the HelmChart namespace"
fi
grep -Fq 'cloud.demo.talos-cloud.eu' "$NCO/helmchart-values.yaml" ||
  fail "the Nextcloud chart values must carry the demo host"
grep -Fq "overwrite.cli.url" "$NCO/helmchart-values.yaml" ||
  fail "the Nextcloud chart values must keep the instance URL config"
if grep -Eq 'REDIS_HOST|valkey' "$NCO/helmchart-values.yaml"; then
  fail "the Nextcloud demo values must not reference the absent Valkey"
fi
grep -Fq 'value: traefik' "$NCO/kustomization.yaml" ||
  fail "the Nextcloud policy patches must point at the demo Traefik namespace"
[ "$(grep -c 'svccontroller.k3s.cattle.io/svcname: traefik' "$NCO/kustomization.yaml" || true)" -eq 1 ] ||
  fail "the Nextcloud issuer egress must admit the svclb Traefik pod"
if grep -B1 -F 'podSelector/matchLabels/app.kubernetes.io~1instance' \
  "$NCO/kustomization.yaml" | grep -Fq 'op: replace'; then
  fail "the Nextcloud policy patches must not replace the Traefik instance label"
fi
if grep -Fq 'app.kubernetes.io/instance' "$NCO/kustomization.yaml"; then
  fail "the Nextcloud egress peer must not carry the stale Traefik instance label"
fi
grep -Fq '10.42.0.0/16' "$NCO/kustomization.yaml" ||
  fail "the Nextcloud policy patches must use the k3s pod CIDR"
if grep -Fq '91.99.51.240' "$NCO/kustomization.yaml"; then
  fail "the Nextcloud policy patches must not pin a per-run server address"
fi
if ! grep -B1 -F 'path: /spec/egress/0' "$NCO/kustomization.yaml" |
  grep -Fq 'op: remove'; then
  fail "the Nextcloud IMAP policy must drop the local smtp4dev egress rule"
fi
grep -Fq 'Force=true' "$NCO/bootstrap-job.yaml" ||
  fail "the Nextcloud bootstrap Job must be recreated when its template changes"
grep -Fq '/app/src/apps/nextcloud/scripts/bootstrap.sh' "$NCO/bootstrap-job.yaml" ||
  fail "the Nextcloud bootstrap Job must run the bootstrap script"
grep -Fq '/app/src/apps/nextcloud/scripts/seed.sh' "$NCO/bootstrap-job.yaml" ||
  fail "the Nextcloud bootstrap Job must run the seed script"
grep -Fq 'app.kubernetes.io/component: nextcloud-bootstrap' "$NCO/bootstrap-job.yaml" ||
  fail "the Nextcloud bootstrap Job must stay out of the app's NetworkPolicies"
grep -Fq 'bootstrap-policy.yaml' "$NCO/kustomization.yaml" ||
  fail "the Nextcloud overlay must fence the bootstrap Job's egress"
grep -Fq 'app.kubernetes.io/component: nextcloud-bootstrap' "$NCO/bootstrap-policy.yaml" ||
  fail "the bootstrap policy must select the bootstrap Job pod"
grep -Fq 'policyTypes:' "$NCO/bootstrap-policy.yaml" ||
  fail "the bootstrap policy must restrict egress"
grep -Fq 'resourceNames:' "$NCO/bootstrap-rbac.yaml" ||
  fail "the bootstrap Role must scope its secret and configmap access by name"
grep -Fq 'nextcloud-credentials' "$NCO/bootstrap-rbac.yaml" ||
  fail "the bootstrap Role must allow only the nextcloud-credentials secret"
if grep -Eq '^ *app\.kubernetes\.io/name: nextcloud$' "$NCO/bootstrap-job.yaml"; then
  fail "the Nextcloud bootstrap Job must not carry the app name label"
fi
grep -Fq 'src/apps/nextcloud/scripts/bootstrap.sh' src/apps/seeder/Dockerfile ||
  fail "the seeder image must carry the Nextcloud bootstrap script"
grep -Fq 'src/apps/nextcloud/scripts/seed.sh' src/apps/seeder/Dockerfile ||
  fail "the seeder image must carry the Nextcloud seed script"
grep -Fq 'if [ -f .kube/config ]; then KUBECTL=(kubectl --kubeconfig ".kube/config"); fi' \
  src/apps/nextcloud/scripts/bootstrap.sh ||
  fail "the Nextcloud bootstrap must reach the cluster in-cluster too"
grep -Fq 'TALOS_CLOUD_ENV:-local}" = "demo"' src/apps/nextcloud/scripts/seed.sh ||
  fail "the Nextcloud seed must skip the demo's absent servers"
for s in nextcloud-credentials nextcloud-db-credentials nextcloud-oidc-client; do
  grep -Fq "${s}.sops.yaml" "$NCO/secret-generator.yaml" ||
    fail "the Nextcloud overlay must generate the ${s} secret"
  grep -Fq 'ENC[AES256_GCM' "$NCO/${s}.sops.yaml" ||
    fail "${s} must be SOPS-encrypted"
done

echo "      - checking the demo overlays carry no template placeholders"
if grep -rnE '\$\{(TALOS_CLOUD|PLATFORM_|PUBLIC_|KEYCLOAK_REALM_ADMIN)[A-Z_]*' \
  gitops/demo/manifests --include='*.yaml' --exclude='*.sops.yaml' |
  grep -vqE ':[0-9]+:[[:space:]]*#'; then
  fail "an overlay still carries an envsubst placeholder kustomize cannot render"
fi
for app in postgresql keycloak forgejo garage sites nextcloud; do
  grep -Fq 'src/apps/' "gitops/demo/manifests/talos-cloud/${app}/kustomization.yaml" ||
    fail "the ${app} overlay must build from the src/apps base"
done
for f in gitops/demo/manifests/talos-cloud/sites/kustomization.yaml \
  gitops/demo/manifests/talos-cloud/seeder/seeder-policy.yaml \
  gitops/demo/manifests/talos-cloud/nextcloud/bootstrap-policy.yaml; do
  grep -Fq '10.200.0.12/32' "$f" ||
    fail "$f must admit the stable node address cloud-init assigns"
done

echo "      - checking the wildcard certificate and Traefik data volume"
TR="gitops/demo/manifests/talos-cloud/traefik"
for f in "$TR/kustomization.yaml" "$TR/acme-bootstrap.yaml" "$TR/storage.yaml"; do
  [ -f "$f" ] || fail "missing $f"
done
grep -Fq 'kind: IngressRoute' "$TR/acme-bootstrap.yaml" ||
  fail "the wildcard bootstrap must be an IngressRoute"
grep -Fq 'name: acme-wildcard' "$TR/acme-bootstrap.yaml" ||
  fail "the bootstrap must declare the wildcard router"
grep -Fq 'name: acme-apex' "$TR/acme-bootstrap.yaml" ||
  fail "the bootstrap must declare the apex router"
grep -Fq 'certResolver: hetzner' "$TR/acme-bootstrap.yaml" ||
  fail "the wildcard router must name the hetzner certResolver"
grep -Fq 'certResolver: hetzner-tls' "$TR/acme-bootstrap.yaml" ||
  fail "the apex router must use the TLS-ALPN resolver"
grep -Fq 'main: demo.talos-cloud.eu' "$TR/acme-bootstrap.yaml" ||
  fail "the apex certificate must name the apex as main"
grep -Fq 'main: "*.demo.talos-cloud.eu"' "$TR/acme-bootstrap.yaml" ||
  fail "the wildcard certificate must name the wildcard as main"
grep -Fq 'hetzner-tls' "$GITOPS/traefik.yaml" ||
  fail "Traefik must declare the TLS-ALPN resolver for the apex"
grep -Fq 'hetzner-tls.acme.tlschallenge=true' "$GITOPS/traefik.yaml" ||
  fail "the apex resolver must use TLS-ALPN-01"
grep -Fq 'acme-bootstrap.yaml' "$TR/kustomization.yaml" ||
  fail "the traefik overlay must include the bootstrap router"
grep -Fq 'storage.yaml' "$TR/kustomization.yaml" ||
  fail "the traefik overlay must include the data volume"
grep -Eq '^  name: traefik-data$' "$TR/storage.yaml" ||
  fail "the traefik data claim must be named traefik-data"
grep -Fq '/var/lib/talos-cloud/storage/traefik' "$TR/storage.yaml" ||
  fail "the traefik data volume must live under the demo storage root"
grep -Fq 'chown 65532:65532 /var/lib/talos-cloud/storage/traefik' "$INFRA/cloud-init.yaml.tftpl" ||
  fail "cloud-init must hand the traefik data dir to the Traefik user"

echo "      - checking the ACME state save and restore"
grep -Fq 'acme.json' src/scripts/env-up.sh ||
  fail "up-demo must restore the saved ACME state"
grep -Fq 'env_acme_valid' src/scripts/env-common.sh src/scripts/env-up.sh src/scripts/env-purge.sh ||
  fail "the ACME state must be JSON-validated on save and restore"
grep -Fq 'StrictHostKeyChecking=yes' src/scripts/env-up.sh ||
  fail "up-demo must verify the server host key when restoring the ACME state"
up_acme_line="$(grep -n 'Restoring the saved ACME state' src/scripts/env-up.sh | head -1 | cut -d: -f1)"
up_argocd_line="$(grep -n 'env_tofu argocd apply' src/scripts/env-up.sh | head -1 | cut -d: -f1)"
[ "${up_acme_line:-0}" -gt 0 ] || fail "up-demo must restore the ACME state"
[ "$up_acme_line" -lt "${up_argocd_line:-0}" ] ||
  fail "up-demo must restore the ACME state before Argo CD starts Traefik"
grep -Fq 'acme.json' src/scripts/env-purge.sh ||
  fail "purge-demo must save the ACME state before teardown"
grep -Fq '/var/lib/talos-cloud/storage/traefik/acme.json' src/scripts/env-purge.sh ||
  fail "purge-demo must read the ACME state from the Traefik data dir"
down_acme_line="$(grep -n 'Saving the ACME state' src/scripts/env-purge.sh | head -1 | cut -d: -f1)"
down_destroy_line="$(grep -n 'env_tofu argocd destroy' src/scripts/env-purge.sh | head -1 | cut -d: -f1)"
[ "${down_acme_line:-0}" -gt 0 ] || fail "purge-demo must save the ACME state"
[ "$down_acme_line" -lt "${down_destroy_line:-0}" ] ||
  fail "purge-demo must save the ACME state before destroying the stack"

echo "      - checking the demo images path"
grep -Fq 'k3s ctr images import -' src/scripts/env-images.sh ||
  fail "images-demo must import into the server's containerd over SSH"
grep -Fq 'StrictHostKeyChecking=yes' src/scripts/env-images.sh ||
  fail "images-demo must verify the recorded server host key"
grep -Fq 'DOCKER_DEFAULT_PLATFORM=linux/amd64' src/scripts/env-images.sh ||
  fail "images-demo must build for the server's amd64 architecture"
grep -Fq 'rollout restart' src/scripts/env-images.sh ||
  fail "images-demo must roll the deployments after re-importing"
grep -Fq 'does not match the image the %s manifests reference' src/scripts/env-images.sh ||
  fail "images-demo must refuse image tag overrides the manifests ignore"
grep -Fq 'check out that revision first' src/scripts/env-up.sh ||
  fail "up-demo must refuse a checkout that differs from the tracked revision"
grep -Fq 'status --porcelain' src/scripts/env-up.sh ||
  fail "up-demo must refuse a dirty checkout before building images"
grep -Fq '${env_kubeconfig}.known_hosts' src/scripts/env-images.sh ||
  fail "images-demo must pin the host key the kubeconfig fetch recorded"
grep -Fq 'env_tofu_output infra server_ipv4' src/scripts/env-images.sh ||
  fail "images-demo must read the server address from the infra state"
grep -Fq 'build-image.sh --no-import' src/scripts/env-images.sh ||
  fail "images-demo must build through each app's build-image script"
for image in 'talos-cloud-sites:local' 'talos-cloud-seeder:local' \
  'docker.io/library/talos-cloud-nextcloud:35-apache' \
  'docker.io/library/talos-cloud-inbuxa-admin:27.1-rc.32'; do
  grep -Fq "$image" src/scripts/env-images.sh ||
    fail "images-demo must build and import ${image}"
done
if grep -Fq 'k3d image import' src/scripts/env-images.sh; then
  fail "images-demo must not import into the local k3d cluster"
fi
for app in sites seeder nextcloud inbuxa-admin; do
  grep -Fq -- '--no-import)' "src/apps/${app}/scripts/build-image.sh" ||
    fail "${app}'s build-image.sh must accept --no-import"
done
grep -Fq 'talos-cloud-sites:local' src/apps/sites/k8s/sites.yaml ||
  fail "the sites manifest must reference the image images-demo builds"
grep -Fq 'talos-cloud-seeder:local' src/apps/seeder/k8s/cronjob.yaml ||
  fail "the seeder CronJob must reference the image images-demo builds"
grep -Fq 'repository: library/talos-cloud-nextcloud' src/apps/nextcloud/k8s/helmchart.yaml ||
  fail "the Nextcloud chart must reference the image images-demo builds"
grep -Fq 'if [ -s /tmp/platform-build/talos-cloud-rootCA.crt ]' src/apps/nextcloud/Dockerfile ||
  fail "the Nextcloud image must install a CA only when the build supplied one"
grep -Fq 'rm -f "${BUILD_DIR}/talos-cloud-rootCA.crt"' src/apps/nextcloud/scripts/build-image.sh ||
  fail "the Nextcloud no-import build must drop a stale local CA"
images_line="$(grep -n 'src/scripts/env-images.sh' src/scripts/env-up.sh | head -1 | cut -d: -f1)"
argocd_line="$(grep -n 'env_tofu argocd apply' src/scripts/env-up.sh | head -1 | cut -d: -f1)"
[ "${images_line:-0}" -gt 0 ] || fail "up-demo must build and import the demo images"
[ "${argocd_line:-0}" -gt 0 ] || fail "up-demo must still bootstrap Argo CD"
[ "$images_line" -lt "$argocd_line" ] ||
  fail "up-demo must import the images before Argo CD starts syncing"

echo "      - checking the Makefile entrypoints and issuer domain coupling"
target_body() {
  local target="$1"
  awk -v target="$target" '
    BEGIN { in_target = 0 }
    $0 ~ "^" target ":" { in_target = 1; next }
    in_target == 1 && /^[[:alnum:]_.-]+:/ { exit }
    in_target == 1 { print }
  ' "$MAKEFILE"
}

grep -Fq 'REMOTE_ENVS := demo staging prod' "$MAKEFILE" ||
  fail "the Makefile must declare demo, staging and prod as the remote environments"
grep -Fq 'REMOTE_TARGETS := $(foreach env,$(REMOTE_ENVS),up-$(env) down-$(env) purge-$(env) reset-$(env) rebuild-$(env) images-$(env))' "$MAKEFILE" ||
  fail "PROJECT_TARGETS must list every remote lifecycle target"
# The recipes are generated from one table; ask make for the exact command
# each target would run, so a swap between verbs fails here.
for pair in up:env-up down:env-down purge:env-purge rebuild:env-rebuild images:env-images; do
  verb="${pair%%:*}" script="${pair#*:}"
  for env in demo staging prod; do
    printed="$(make -n "$verb-$env" 2>/dev/null | head -1)"
    [ "$printed" = "TALOS_CLOUD_ENV=$env src/scripts/$script.sh" ] ||
      fail "$verb-$env must call src/scripts/$script.sh with TALOS_CLOUD_ENV=$env (got: $printed)"
  done
done
grep -Fq 'reset-$(1): ; $(MAKE) purge-$(1) && $(MAKE) up-$(1)' "$MAKEFILE" ||
  fail "reset-<env> must be purge followed by up"
grep -Fq 'rebuild: down' "$MAKEFILE" ||
  fail "the local rebuild must keep the storage data (stop, delete, up)"
grep -Fq 'env_require_token HCLOUD_TOKEN' src/scripts/env-up.sh ||
  fail "up-<env> must refuse a placeholder Hetzner token"
grep -Fq 'env_var_name DNS_TOKEN' src/scripts/env-up.sh ||
  fail "up-<env> must require the environment's dedicated Traefik DNS token"
grep -Fq 'seq 1 180' src/scripts/env-up.sh ||
  fail "up-<env> must give a cold cluster longer than five minutes to sync"

if ! make -s TALOS_CLOUD_ENV=demo \
    TALOS_CLOUD_ISSUER="https://auth.$DOMAIN/realms/talos-cloud" \
    --eval='p: ; @:' p >/dev/null 2>&1; then
  fail "the demo environment must accept an issuer under $DOMAIN"
fi
if make -s TALOS_CLOUD_ENV=demo \
    TALOS_CLOUD_ISSUER='https://auth.talos-cloud.local/realms/talos-cloud' \
    --eval='p: ; @:' p >/dev/null 2>&1; then
  fail "the demo environment must reject a talos-cloud.local issuer"
fi
if make -s TALOS_CLOUD_ENV=demo PLATFORM_DOMAIN='demo.example.com' \
    TALOS_CLOUD_ISSUER='https://auth.demo.example.com/realms/talos-cloud' \
    --eval='p: ; @:' p >/dev/null 2>&1; then
  fail "the demo must refuse a PLATFORM_DOMAIN other than $DOMAIN"
fi
if ! make -s TALOS_CLOUD_ENV=local \
    TALOS_CLOUD_ISSUER='https://auth.talos-cloud.local/realms/talos-cloud' \
    --eval='p: ; @:' p >/dev/null 2>&1; then
  fail "the local environment must still accept a talos-cloud.local issuer"
fi
if make -s TALOS_CLOUD_ENV=local \
    TALOS_CLOUD_ISSUER="https://auth.$DOMAIN/realms/talos-cloud" \
    --eval='p: ; @:' p >/dev/null 2>&1; then
  fail "the local environment must reject the public demo domain"
fi

for bad in 'qa' 'unknown'; do
  if make -s TALOS_CLOUD_ENV="$bad" \
      --eval='p: ; @:' p >/dev/null 2>&1; then
    fail "the Makefile must reject an unknown TALOS_CLOUD_ENV: ${bad}"
  fi
done
# An empty value is the default environment, as it is in the scripts.
empty_env="$(make -s TALOS_CLOUD_ENV= --eval='p: ; @printf "%s" "$(PLATFORM_DOMAIN)"' p)"
[ "$empty_env" = "talos-cloud.local" ] ||
  fail "an empty TALOS_CLOUD_ENV must default to local (got: $empty_env)"

# The environment reaches a shell lookup: a quote or a Make function in it must
# be refused, never executed.
pwn="$(mktemp -u "${TMPDIR:-/tmp}/talos-cloud-domain.XXXXXX")"
if make -s TALOS_CLOUD_ENV="demo'; touch ${pwn}; echo '" \
    --eval='p: ; @:' p >/dev/null 2>&1; then
  fail "the Makefile must reject a shell quote in TALOS_CLOUD_ENV"
fi
if [ -e "$pwn" ]; then
  rm -f "$pwn"
  fail "the Makefile must not let a shell quote in TALOS_CLOUD_ENV run"
fi
if make -s "TALOS_CLOUD_ENV=\$(shell touch ${pwn})" \
    --eval='p: ; @:' p >/dev/null 2>&1; then
  fail "the Makefile must reject a Make function in TALOS_CLOUD_ENV"
fi
if [ -e "$pwn" ]; then
  rm -f "$pwn"
  fail "the Makefile must not evaluate a function embedded in TALOS_CLOUD_ENV"
fi

echo "      - checking the demo script guards"
valid_hcl="$(TALOS_CLOUD_ENV=demo TALOS_CLOUD_DEMO_OPERATOR_CIDRS='203.0.113.4/32 2001:db8::1/128' \
  bash -c '. src/scripts/env-common.sh; env_operator_cidrs_hcl')" || exit 1
[ "$valid_hcl" = '"203.0.113.4/32","2001:db8::1/128"' ] ||
  fail "valid operator CIDRs must render as an HCL string list: $valid_hcl"
if TALOS_CLOUD_ENV=demo TALOS_CLOUD_DEMO_OPERATOR_CIDRS='203.0.113.4/32","0.0.0.0/0' \
    bash -c '. src/scripts/env-common.sh; env_operator_cidrs_hcl' >/dev/null 2>&1; then
  fail "a crafted operator CIDR must be rejected before building HCL"
fi
for bad_cidr in '999.999.999.999/32' '10.0.0.1/99' '2001:db8::1/999' '1.2.3.4/' '2001:db8::1/' '1:2:3:4:5:6:7:8:9'; do
  if TALOS_CLOUD_ENV=demo TALOS_CLOUD_DEMO_OPERATOR_CIDRS="$bad_cidr" \
      bash -c '. src/scripts/env-common.sh; env_operator_cidrs_hcl' >/dev/null 2>&1; then
    fail "an out-of-range operator CIDR must be rejected: $bad_cidr"
  fi
done
grep -Fq '"${env_kubeconfig}.known_hosts"' src/scripts/env-purge.sh ||
  fail "teardown must remove the kubeconfig known_hosts companion"
if grep -Fq 'destroyed_any' src/scripts/env-purge.sh; then
  fail "teardown must not report success from argocd destruction alone"
fi
grep -Fq 'infra_destroyed' src/scripts/env-purge.sh ||
  fail "teardown must track infrastructure destruction separately"
grep -Fq 'plan -input=false' src/scripts/env-purge.sh ||
  fail "teardown must verify the DNS records before destroying them"
grep -Fq 'refusing to delete records' src/scripts/env-purge.sh ||
  fail "teardown must refuse to delete DNS records it does not own"
argocd_required="$(awk '
  /^variable "/ { name=$2; gsub(/"/, "", name); block=name; has_default=0; next }
  block != "" && /^}/ {
    if (has_default == 0) print block
    block=""
    next
  }
  block != "" && /default[[:space:]]*=/ { has_default=1 }
' "$ARGOCD/variables.tf")"
[ -n "$argocd_required" ] ||
  fail "cannot read the argocd root's required variables"
for var in $argocd_required; do
  grep -Fq "TF_VAR_$var" src/scripts/env-purge.sh ||
    fail "purge-demo must set TF_VAR_$var for the argocd destroy"
done

echo "      - checking the environment template and ignore rules"
grep -Fq 'HCLOUD_TOKEN=CHANGE_ME_HCLOUD_TOKEN' .env.dist ||
  fail ".env.dist must declare the Hetzner token placeholder"
grep -Fq 'TALOS_CLOUD_DEMO_DNS_TOKEN=CHANGE_ME_TALOS_CLOUD_DEMO_DNS_TOKEN' .env.dist ||
  fail ".env.dist must declare the dedicated DNS token placeholder"
grep -Fq 'ARGOCD_REPO_TOKEN=CHANGE_ME_ARGOCD_REPO_TOKEN' .env.dist ||
  fail ".env.dist must declare the repository token placeholder"
grep -Fq 'TALOS_CLOUD_DEMO_OPERATOR_CIDRS=' .env.dist ||
  fail ".env.dist must declare the operator CIDR list"
grep -Fq 'src/platform/tofu/**/*.tfstate' .gitignore ||
  fail "OpenTofu local state must be gitignored"
