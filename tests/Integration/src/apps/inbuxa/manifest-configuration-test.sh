#!/usr/bin/env bash
# Inbuxa is the platform's mail server for staging and prod: raw manifests
# around the server binary (not its Kubernetes chart), a seed run before the
# server starts, its own database and Hetzner bucket, the mail ports the
# firewall already opens, and DNS/ACME through the environment's Hetzner DNS
# credential. The seeder provisions the member mailboxes.

set -euo pipefail

fail() {
  echo "INBUXA MANIFEST TEST FAILED: $1" >&2
  exit 1
}

APP="src/apps/inbuxa"
DEPLOY="$APP/k8s/inbuxa.yaml"
CONFIG="$APP/k8s/config.yaml"
POLICY="$APP/k8s/network-policy.yaml"
SEED_OVERLAY="gitops/remote-template/manifests/talos-cloud/inbuxa/seed.json"
KUSTOMIZATION="gitops/remote-template/manifests/talos-cloud/inbuxa/kustomization.yaml"

for f in "$APP/ENVIRONMENTS" "$DEPLOY" "$CONFIG" "$POLICY" "$SEED_OVERLAY" "$KUSTOMIZATION" \
  "$APP/README.md" gitops/remote-template/NOTES.md; do
  [ -f "$f" ] || fail "missing $f"
done

echo "    - validating the Inbuxa mail server manifests"

echo "      - checking it runs only where the shared environments are"
available() { # <env>
  (TALOS_CLOUD_ENV="$1" bash -c '. src/scripts/app-applies.sh && inbuxa_available') </dev/null
}
for env in local demo; do
  if available "$env"; then
    fail "inbuxa must not run in $env"
  fi
done
for env in staging prod; do
  available "$env" || fail "inbuxa must run in $env"
done

echo "      - checking the deployment is one pinned, hardened server"
grep -Fq 'image: ghcr.io/inbuxa/inbuxa-server@sha256:' "$DEPLOY" ||
  fail "the server image must be pinned by digest"
grep -Fq 'kind: Deployment' "$DEPLOY" || fail "the server runs as a Deployment"
grep -Fq 'replicas: 1' "$DEPLOY" || fail "one server pod holds the store without a coordinator"
grep -Fq 'type: Recreate' "$DEPLOY" || fail "the single pod is recreated, never overlapped"
for check in 'runAsNonRoot: true' 'allowPrivilegeEscalation: false' 'readOnlyRootFilesystem: true' \
  'seccompProfile:' 'drop:' 'net.ipv4.ip_unprivileged_port_start'; do
  grep -Fq "$check" "$DEPLOY" || fail "missing hardening setting: $check"
done
grep -Fq 'automountServiceAccountToken: false' "$DEPLOY" ||
  fail "the server never talks to the Kubernetes API"
for probe in 'path: /healthz/live' 'path: /healthz/ready' 'startupProbe:' 'readinessProbe:' 'livenessProbe:'; do
  grep -Fq "$probe" "$DEPLOY" || fail "the deployment must carry $probe"
done
grep -Fq 'INBUXA_HTTP_BASIC_AUTH' "$DEPLOY" &&
  grep -Fq 'value: all' "$DEPLOY" ||
  fail "the seeder authenticates to the admin API with the administrator's password"
grep -Fq 'INBUXA_LISTENER_PORTS' "$DEPLOY" ||
  fail "the listeners must be declared for a new store"
grep -Fq 'smtp=25,submissions=465,imaps=993,pop3s=off,sieve=off,https=off,http=8080' "$DEPLOY" ||
  fail "the listeners must be the mail ports the firewall opens plus the in-cluster HTTP API"

echo "      - checking the seed runs before the server on a new store"
grep -Fq 'initContainers:' "$DEPLOY" || fail "the seed runs as an init container"
seed_block="$(awk '/- name: seed/,/- name: inbuxa/' "$DEPLOY")"
grep -Fq -- '--seed' <<<"$seed_block" || fail "the seed container must run --seed"
grep -Fq '/etc/inbuxa/seed/seed.json' <<<"$seed_block" ||
  fail "the seed container reads the rendered seed"
grep -Fq 'inbuxa-seed' <<<"$seed_block" ||
  fail "the seed container mounts the seed secrets only where it runs"

echo "      - checking the data store, blob store and coordinator settings"
grep -Fq '"@type":"PostgreSql"' "$CONFIG" || fail "the data store must be PostgreSQL"
grep -Fq '"host":"postgresql"' "$CONFIG" ||
  fail "the data store must be the shared PostgreSQL instance"
grep -Fq '"database":"inbuxa"' "$CONFIG" || fail "the data store must be the inbuxa database"
grep -Fq '"authSecret":{"@type":"File","filePath":"/etc/inbuxa/secrets/pg-password"}' "$CONFIG" ||
  fail "the database password must be a File reference, never a value"
grep -Fq 'pg-password' "$DEPLOY" || fail "the pod must mount the database password"
seed_domain="$(jq -r '.methodCalls[0][1].create.dns."@type"' "$SEED_OVERLAY")"
[ "$seed_domain" = "Hetzner" ] || fail "DNS management must use the Hetzner Cloud DNS API"
jq -e '.methodCalls[0][1].create.dns.secret["@type"] == "File" and
  .methodCalls[0][1].create.dns.secret.filePath == "/etc/inbuxa/secrets/dns-token"' \
  "$SEED_OVERLAY" >/dev/null || fail "the DNS credential must be a File reference"
seed_acme="$(jq -r '.methodCalls[1][1].create.acme.challengeType' "$SEED_OVERLAY")"
[ "$seed_acme" = "Dns01" ] || fail "the mail certificate must be ordered over DNS-01"
seed_domain_name="$(jq -r '.methodCalls[2][1].create.d.name' "$SEED_OVERLAY")"
[ "$seed_domain_name" = "demo.talos-cloud.eu" ] ||
  fail "the seed template must carry the demo domain for the renderer"
jq -e '.methodCalls[2][1].create.d.certificateManagement."@type" == "Automatic" and
  .methodCalls[2][1].create.d.certificateManagement.acmeProviderId == "#acme" and
  .methodCalls[2][1].create.d.certificateManagement.subjectAlternativeNames["mail.demo.talos-cloud.eu"] == true' \
  "$SEED_OVERLAY" >/dev/null || fail "the domain must manage mail.<domain>'s certificate automatically"
jq -e '.methodCalls[2][1].create.d.dnsManagement."@type" == "Automatic" and
  .methodCalls[2][1].create.d.dnsManagement.dnsServerId == "#dns" and
  (.methodCalls[2][1].create.d.dnsManagement.publishRecords
    | (.mx == true and .spf == true and .dkim == true and .dmarc == true))' \
  "$SEED_OVERLAY" >/dev/null ||
  fail "the domain must publish MX, SPF, DKIM and DMARC through its DNS server"
# Nothing serves HTTPS on mail.<domain> yet (no Ingress/443), so the records
# that advertise web endpoints stay unpublished.
jq -e '.methodCalls[2][1].create.d.dnsManagement.publishRecords
  | ((.srv // false) == false and (.mtaSts // false) == false and
     (.autoConfig // false) == false and (.autoConfigLegacy // false) == false and
     (.autoDiscover // false) == false)' "$SEED_OVERLAY" >/dev/null ||
  fail "records for an HTTPS front that does not exist must not be published"
jq -e '.methodCalls[2][1].create.d.reportAddressUri == "mailto:no-reply@demo.talos-cloud.eu"' \
  "$SEED_OVERLAY" >/dev/null ||
  fail "DMARC/TLS reports must go to a mailbox that exists"
jq -e '.methodCalls[2][1].create.d.dkimManagement."@type" == "Automatic"' "$SEED_OVERLAY" >/dev/null ||
  fail "DKIM keys must be managed automatically"
jq -e '.methodCalls[3][1].update.singleton
  | (.defaultHostname == "mail.demo.talos-cloud.eu" and
     .mailExchangers["0"].hostname == "mail.demo.talos-cloud.eu")' "$SEED_OVERLAY" >/dev/null ||
  fail "the default hostname and MX must name mail.<domain>"
[ "$(jq -r '.methodCalls[4][1].update.singleton["@type"]' "$SEED_OVERLAY")" = "S3" ] ||
  fail "the blob store must be S3"
[ "$(jq -r '.methodCalls[4][1].update.singleton.bucket' "$SEED_OVERLAY")" = "talos-cloud-demo-inbuxa-blobs" ] ||
  fail "the blob store must be the environment's inbuxa-blobs bucket"
[ "$(jq -r '.methodCalls[4][1].update.singleton.region.customEndpoint' "$SEED_OVERLAY")" = "https://nbg1.your-objectstorage.com" ] ||
  fail "the blob store must point at Hetzner Object Storage"
jq -e '.methodCalls[5][1].update.singleton."@type" == "Disabled"' "$SEED_OVERLAY" >/dev/null ||
  fail "one server pod runs with the coordinator disabled (no NATS)"
jq -e '.methodCalls[6][1].create
  | (.["admin"].roles."@type" == "Admin" and .noreply.roles."@type" == "User" and
     .noreply.credentials["0"].secret["$file"] == "/etc/inbuxa/seed-secrets/sender-password")' \
  "$SEED_OVERLAY" >/dev/null ||
  fail "the seed must create the administrator and the no-reply sender"
grep -Fq 'seed.json=seed.json' "$KUSTOMIZATION" || fail "the overlay must render the seed ConfigMap"
grep -Fq 'secret-generator.yaml' "$KUSTOMIZATION" || fail "the overlay must generate its SOPS secrets"

echo "      - checking the bounce through the renderer"
for env in staging prod; do
  domain="$(bash src/scripts/env-domain.sh "$env")"
  rendered="gitops/$env/manifests/talos-cloud/inbuxa/seed.json"
  [ -f "$rendered" ] || fail "gitops/$env must carry the inbuxa overlay"
  jq -e --arg domain "$domain" --arg mail "mail.$domain" \
    '.methodCalls[2][1].create.d.name == $domain and
     .methodCalls[2][1].create.d.certificateManagement.subjectAlternativeNames[$mail] == true and
     .methodCalls[3][1].update.singleton.defaultHostname == $mail' \
    "$rendered" >/dev/null || fail "$env's rendered seed must name its own domain and mail host"
  bucket="$(jq -r '.methodCalls[4][1].update.singleton.bucket' "$rendered")"
  [ "$bucket" = "talos-cloud-${env}-inbuxa-blobs" ] ||
    fail "$env must write blobs to talos-cloud-${env}-inbuxa-blobs (got $bucket)"
  grep -Fq "value: https://mail.$domain" "gitops/$env/manifests/talos-cloud/inbuxa/env-patch.yaml" ||
    fail "$env must publish mail.$domain as the server's public URL"
done

echo "      - checking the services and firewall ports"
grep -Fq 'kind: Service' "$DEPLOY" || fail "missing Services"
grep -Fq 'name: inbuxa-mail' "$DEPLOY" || fail "the mail LoadBalancer service must exist"
grep -Fq 'type: LoadBalancer' "$DEPLOY" || fail "the mail service must be a LoadBalancer"
grep -Fq 'externalTrafficPolicy: Local' "$DEPLOY" ||
  fail "the mail service must keep each client's address"
for port in 25 465 993; do
  grep -Eq "containerPort: $port([^0-9]|$)" "$DEPLOY" || fail "the server must expose container port $port"
  grep -Eq "^      port: $port$" "$DEPLOY" || fail "the mail service must expose port $port"
done
grep -Fq 'containerPort: 8080' "$DEPLOY" || fail "the server must expose its JMAP/admin HTTP port"
if grep -Eq 'kind: Ingress' "$APP"/k8s/*.yaml; then
  fail "the JMAP/admin HTTP listener has no public consumer yet: no Ingress route"
fi
grep -Fq 'local.profile.mail ? toset(["25", "465", "587", "993"])' src/platform/tofu/env/infra/main.tf ||
  fail "the firewall must already open the mail ports"
grep -Fq 'hcloud_rdns" "mail"' src/platform/tofu/env/infra/main.tf ||
  fail "the primary IP's reverse DNS must be the mail host"
grep -Fq 'dns_ptr       = "mail.${var.public_domain}"' src/platform/tofu/env/infra/main.tf ||
  fail "the PTR must name mail.<domain>"
grep -Fq 'contains(["staging", "prod"], var.environment)' src/platform/tofu/env/s3/variables.tf ||
  fail "the inbuxa-blobs bucket comes from the environment's S3 root"
grep -Fq 'inbuxa-blobs = "${local.prefix}-inbuxa-blobs"' src/platform/tofu/env/s3/main.tf ||
  fail "the S3 root owns talos-cloud-<env>-inbuxa-blobs"
grep -Fqi 'port 25' "$APP/README.md" && grep -Fqi 'Hetzner' "$APP/README.md" ||
  fail "the README must document Hetzner's port-25 unblocking step"

echo "      - checking PostgreSQL admits and provisions the inbuxa consumer"
grep -Fq 'INBUXA' src/apps/postgresql/scripts/bootstrap.sh ||
  fail "the local bootstrap must provision the inbuxa database and role"
grep -Fq 'inbuxa_available' src/apps/postgresql/scripts/bootstrap.sh &&
  grep -Fq 'active_consumers' src/apps/postgresql/scripts/bootstrap.sh ||
  fail "the local bootstrap must skip the inbuxa database where inbuxa does not run"
grep -Fq 'INBUXA' gitops/demo/manifests/talos-cloud/postgresql/consumer-init.sh ||
  fail "the GitOps consumer init must provision the inbuxa database and role"
grep -Fq 'INBUXA_POSTGRESQL_' .env.dist ||
  fail ".env.dist must declare the inbuxa database credentials"
pg_policy="$(awk '/name: postgresql-allow-postgres-from-clients/,/^---/' src/apps/postgresql/k8s/network-policy.yaml)"
grep -Fq -- '- inbuxa' <<<"$pg_policy" ||
  fail "PostgreSQL must admit the inbuxa pods"

echo "      - checking the network policy reaches the mail server"
for policy in inbuxa-default-deny inbuxa-allow-ingress inbuxa-allow-egress \
  inbuxa-allow-keycloak-smtp-egress inbuxa-allow-forgejo-smtp-egress \
  inbuxa-allow-nextcloud-mail-egress inbuxa-allow-sites-smtp-egress \
  inbuxa-allow-sites-importer-smtp-egress inbuxa-allow-seeder-egress; do
  grep -Fq "name: $policy" "$POLICY" || fail "missing $policy"
done
ingress_block="$(awk '/name: inbuxa-allow-ingress/,/^---/' "$POLICY")"
for port in 25 465 993 8080; do
  grep -Eq "port: $port$" <<<"$ingress_block" || fail "inbuxa ingress must open port $port"
done
grep -Fq 'app.kubernetes.io/name: seeder' <<<"$ingress_block" ||
  fail "the admin API must be reachable by the seeder"
seeder_egress="$(awk '/name: inbuxa-allow-seeder-egress/,/^---/' "$POLICY")"
grep -Fq 'app.kubernetes.io/name: seeder' <<<"$seeder_egress" &&
  grep -Fq 'app.kubernetes.io/name: inbuxa' <<<"$seeder_egress" &&
  grep -Fq 'port: 8080' <<<"$seeder_egress" ||
  fail "the seeder's egress must reach the inbuxa admin API on 8080"
# Kustomize does not run envsubst: the base carries no placeholders, and the
# overlay supplies the environment's host and node address.
if grep -rn '\${' "$APP/k8s" >/dev/null 2>&1; then
  fail "the inbuxa base manifests must carry no envsubst placeholders"
fi
grep -Fq '10.200.0.12/32' "gitops/remote-template/manifests/talos-cloud/inbuxa/network-policy-patch.yaml" ||
  fail "the remote overlay must add the kubelet's node address on 8080"
grep -Fq 'INBUXA_PUBLIC_URL' "gitops/remote-template/manifests/talos-cloud/inbuxa/env-patch.yaml" ||
  fail "the remote overlay must set the environment's public URL"
grep -Fq 'port: 5432' "$POLICY" || fail "inbuxa must reach PostgreSQL"
grep -Fq 'port: 25' "$POLICY" || fail "inbuxa must reach other servers on 25 for outbound mail"
grep -Fq 'port: 443' "$POLICY" || fail "inbuxa must reach its object store and ACME/DNS APIs"
# Sender allowances name the inbuxa pods and keep internal ranges out of the
# public fallback the node's public mail address needs.
grep -Fq 'except:' "$POLICY" ||
  fail "sender egress must not reach internal or link-local ranges on 465"
grep -Fq '169.254.0.0/16' "$POLICY" ||
  fail "sender egress must exclude the link-local range"
egress_block="$(awk '/name: inbuxa-allow-egress/,/^---/' "$POLICY")"
grep -Fq 'ipBlock:' <<<"$egress_block" && grep -Fq 'except:' <<<"$egress_block" ||
  fail "inbuxa's public egress must exclude internal and link-local ranges"
for env in staging prod; do
  grep -Fq '10.200.0.12/32' "gitops/$env/manifests/talos-cloud/inbuxa/network-policy-patch.yaml" ||
    fail "$env must patch the probe source to the pinned node address"
done

echo "      - checking the seeder provisions and removes the mailboxes"
grep -Fq 'COPY src/apps/inbuxa' src/apps/seeder/Dockerfile ||
  fail "the seeder image must carry the inbuxa ENVIRONMENTS marker"
grep -Fq 'inbuxa_ensure_accounts' src/scripts/seed-platform.sh ||
  fail "the seeder must create member mailboxes"
grep -Fq 'inbuxa_delete_account' src/scripts/seed-platform.sh ||
  fail "the seeder must delete a member's mailbox with their account"
delete_line="$(grep -n 'inbuxa_delete_account "\${deletion_login}"' src/scripts/seed-platform.sh | head -1 | cut -d: -f1)"
keycloak_line="$(grep -n 'keycloak_delete_user "\${deletion_login}"' src/scripts/seed-platform.sh | head -1 | cut -d: -f1)"
[ "${delete_line:-0}" -gt 0 ] && [ "$delete_line" -lt "${keycloak_line:-0}" ] ||
  fail "the mailbox must go before the Keycloak user (the last deletion step)"
grep -Fq 'INBUXA_ADMIN_PASSWORD' src/apps/seeder/scripts/set-secrets.sh ||
  fail "the seeder's secret must carry the Inbuxa admin credential"
grep -Fq 'INBUXA_MAIL_DERIVATION_KEY' src/apps/seeder/scripts/set-secrets.sh ||
  fail "the seeder's secret must carry the mailbox password derivation key"
if grep -Fq 'INBUXA_MAIL_PASSWORD' src/apps/seeder/scripts/set-secrets.sh; then
  fail "the seeder's secret must not carry a shared mailbox password"
fi

echo "    - Inbuxa manifests are valid"
