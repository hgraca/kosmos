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
PROXY="$APP/k8s/mail-proxy.yaml"
PROXY_CFG="$APP/config/haproxy.cfg"
CONFIG="$APP/k8s/config.yaml"
POLICY="$APP/k8s/network-policy.yaml"
OVERLAY="gitops/remote-template/manifests/talos-cloud/inbuxa"
SEED_OVERLAY="$OVERLAY/seed.json"
KUSTOMIZATION="$OVERLAY/kustomization.yaml"
INGRESS="$OVERLAY/ingress.yaml"
NETWORK_PATCH="$OVERLAY/network-policy-patch.yaml"
PROXY_OVERLAY="gitops/remote-template/manifests/kube-system/inbuxa-mail-proxy/kustomization.yaml"

for f in "$APP/ENVIRONMENTS" "$DEPLOY" "$PROXY" "$PROXY_CFG" "$CONFIG" "$POLICY" "$SEED_OVERLAY" \
  "$KUSTOMIZATION" "$INGRESS" "$NETWORK_PATCH" "$PROXY_OVERLAY" "$APP/README.md" \
  gitops/remote-template/NOTES.md; do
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
  grep -Fq 'value: dav' "$DEPLOY" ||
  fail "HTTP Basic must stay on DAV only; JMAP and /api take bearer tokens"
if grep -Fq 'value: all' "$DEPLOY"; then
  fail "INBUXA_HTTP_BASIC_AUTH=all would put the admin password on public HTTP"
fi
forwarded_env="$(awk '/name: INBUXA_HTTP_USE_FORWARDED/,/value:/' "$DEPLOY")"
grep -Fq 'value: "true"' <<<"$forwarded_env" ||
  fail "the server must take the visitor from X-Forwarded-For: bans must name the client, never Traefik"
grep -Fq 'INBUXA_LISTENER_PORTS' "$DEPLOY" ||
  fail "the listeners must be declared for a new store"
grep -Fq 'smtp=25,submissions=465,imaps=993,pop3s=995,sieve=off,https=off,http=8080' "$DEPLOY" ||
  fail "the listeners must be the mail ports the firewall opens plus the in-cluster HTTP API"
grep -Fq 'INBUXA_MAIL_PROXY_LISTENERS' "$DEPLOY" &&
  grep -Fq 'smtp=10025,submissions=10465,imaps=10993,pop3s=10995' "$DEPLOY" ||
  fail "the server must open PROXY-aware copies of the mail listeners"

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
    | (.mx == true and .dkim == true and .dmarc == true and (.spf // false) == false))' \
  "$SEED_OVERLAY" >/dev/null ||
  fail "the domain must publish MX, DKIM and DMARC; the infra root owns the apex TXT rrset (SPF)"
jq -e '.methodCalls[2][1].create.d.dnsManagement.publishRecords
  | (.tlsRpt == true and .srv == true and .mtaSts == true and
     .autoConfig == true and .autoConfigLegacy == true and .autoDiscover == true)' \
  "$SEED_OVERLAY" >/dev/null ||
  fail "the HTTPS front must publish TLS-RPT, SRV, MTA-STS, autoconfig and autodiscover records"
if grep -Fq '"enforce"' "$SEED_OVERLAY"; then
  fail "MTA-STS must stay at its default testing mode"
fi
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
jq -e '
  .methodCalls[2][1].create.d
  | (.directoryId // null) == null
' "$SEED_OVERLAY" >/dev/null ||
  fail "a new store must start on the internal directory; the operator switch turns OIDC on"
jq -e '
  .methodCalls[6][1].create.seeder
  | ."@type" == "User" and .name == "service-account-inbuxa-seeder"
    and .domainId == "#d" and .roles."@type" == "Admin"
    and ((.credentials // {}) | length) == 0
' "$SEED_OVERLAY" >/dev/null ||
  fail "the seed must pre-create the seeder service-account mailbox with Admin and no password"
jq -e '
  [.methodCalls[] | select(.[0] == "x:Directory/set") | .[1].create.keycloak]
  | length == 1 and .[0]."@type" == "Oidc"
    and (.[0].description | length > 0)
    and .[0].issuerUrl == "https://auth.demo.talos-cloud.eu/realms/talos-cloud"
    and .[0].requireAudience == "inbuxa"
    and .[0].requireScopes == {"openid": true, "email": true}
    and .[0].claimUsername == "preferred_username"
    and .[0].usernameDomain == "demo.talos-cloud.eu"
    and .[0].claimName == "name" and .[0].claimGroups == "groups"
' "$SEED_OVERLAY" >/dev/null ||
  fail "the seed must create the Keycloak OIDC directory with the audience, scopes and claims"
jq -e '
  (.methodCalls | any(.[]; .[0] == "x:Http/set" and
    .[1].update.singleton.useXForwarded == true))
  and ([.methodCalls[] | select(.[0] == "x:AllowedIp/set")
        | .[1].create[] | .address] | index("10.42.0.0/16") != null)
' "$SEED_OVERLAY" >/dev/null ||
  fail "the seed must enable HTTP useXForwarded and allow the pod network 10.42.0.0/16"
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
  jq -e '
    (.methodCalls | any(.[]; .[0] == "x:Http/set" and
      .[1].update.singleton.useXForwarded == true))
    and ([.methodCalls[] | select(.[0] == "x:AllowedIp/set")
          | .[1].create[] | .address] | index("10.42.0.0/16") != null)
  ' "$rendered" >/dev/null ||
    fail "$env's rendered seed must enable HTTP useXForwarded and allow the pod network 10.42.0.0/16"
  jq -e '.methodCalls[2][1].create.d.dnsManagement.publishRecords | (.spf // false) == false' \
    "$rendered" >/dev/null ||
    fail "$env's rendered seed must not publish SPF: the infra root owns the apex TXT rrset"
  jq -e --arg domain "$domain" '
    [.methodCalls[] | select(.[0] == "x:Directory/set") | .[1].create.keycloak][0]
    | .issuerUrl == "https://auth.\($domain)/realms/talos-cloud"
      and .usernameDomain == $domain
  ' "$rendered" >/dev/null ||
    fail "$env's rendered seed must point the OIDC directory at its own Keycloak realm and domain"
  jq -e --arg domain "$domain" '
    .methodCalls[6][1].create.seeder.name == "service-account-inbuxa-seeder"
    and .methodCalls[6][1].create.seeder.roles."@type" == "Admin"
  ' "$rendered" >/dev/null ||
    fail "$env's rendered seed must carry the seeder service-account mailbox"
  grep -Fq "value: https://mail.$domain" "gitops/$env/manifests/talos-cloud/inbuxa/env-patch.yaml" ||
    fail "$env must publish mail.$domain as the server's public URL"
  grep -Fq 'INBUXA_MAIL_PROXY_TRUSTED_NETWORKS' "gitops/$env/manifests/talos-cloud/inbuxa/env-patch.yaml" &&
    grep -Fq '10.200.0.12/32' "gitops/$env/manifests/talos-cloud/inbuxa/env-patch.yaml" ||
    fail "$env must trust only the node's pinned address for PROXY headers"
  grep -Fq "name: INBUXA_ADMIN_URL" "gitops/$env/manifests/talos-cloud/inbuxa/env-patch.yaml" ||
    fail "$env must register the inbuxa-admin client the seeder signs in with"
  grep -Fq "value: https://mail-admin.$domain" "gitops/$env/manifests/talos-cloud/inbuxa/env-patch.yaml" ||
    fail "$env must point the inbuxa-admin client at the console host"
  for host in mail mta-sts autoconfig autodiscover ua-auto-config; do
    grep -Fq "host: $host.$domain" "gitops/$env/manifests/talos-cloud/inbuxa/ingress.yaml" ||
      fail "$env must route $host.$domain to the inbuxa HTTPS front"
  done
  if grep -Fq 'traefik.ingress.kubernetes.io/router.tls' "gitops/$env/manifests/talos-cloud/inbuxa/ingress.yaml"; then
    fail "$env must not pin router.tls, so Traefik uses the wildcard certificate"
  fi
  [ -f "gitops/$env/manifests/kube-system/inbuxa-mail-proxy/kustomization.yaml" ] ||
    fail "$env must carry the hostNetwork mail proxy overlay"
  grep -Fq 'src/apps/inbuxa/k8s/mail-proxy.yaml' \
    "gitops/$env/manifests/kube-system/inbuxa-mail-proxy/kustomization.yaml" ||
    fail "$env's proxy overlay must build from the app manifest"
  grep -Fq 'configMapGenerator:' "gitops/$env/manifests/kube-system/inbuxa-mail-proxy/kustomization.yaml" &&
    grep -Fq 'src/apps/inbuxa/config/haproxy.cfg' \
      "gitops/$env/manifests/kube-system/inbuxa-mail-proxy/kustomization.yaml" ||
    fail "$env's proxy overlay must hash-generate the HAProxy config"
  for port in 10025 10465 10993 10995; do
    grep -Fq "port: $port" "gitops/$env/manifests/talos-cloud/inbuxa/network-policy-patch.yaml" ||
      fail "$env must admit proxy listener port $port"
  done
  grep -Fq 'src/apps/inbuxa/k8s/network-policy.yaml' \
    "gitops/$env/manifests/talos-cloud/inbuxa/kustomization.yaml" ||
    fail "$env must include the base NetworkPolicy that carries the seeder egress allowance"
done

echo "      - checking the services, edge proxy and firewall ports"
grep -Fq 'kind: Service' "$DEPLOY" || fail "missing Services"
grep -Fq 'name: inbuxa-mail-headless' "$DEPLOY" || fail "the headless mail Service must exist"
if grep -Eq '^  name: inbuxa-mail$' "$DEPLOY"; then
  fail "the old inbuxa-mail ClusterIP must be replaced, not mutated to headless in place"
fi
grep -Fq 'type: ClusterIP' "$DEPLOY" || fail "the mail Service must be an internal ClusterIP"
if grep -Fq 'type: LoadBalancer' "$DEPLOY" || grep -Fq 'externalTrafficPolicy:' "$DEPLOY"; then
  fail "the mail Service must not use k3s ServiceLB, which SNATs mail clients"
fi
mail_service="$(awk '/name: inbuxa-mail-headless/,/^---/' "$DEPLOY")"
grep -Fq 'clusterIP: None' <<<"$mail_service" ||
  fail "the mail Service must be headless so HAProxy dials the pod IP directly"
for mapping in "25:10025" "465:10465" "993:10993" "995:10995"; do
  container_port="${mapping%%:*}"
  target="${mapping##*:}"
  grep -Eq "containerPort: $container_port([^0-9]|$)" "$DEPLOY" ||
    fail "the server must expose container port $container_port"
  grep -Eq "containerPort: $target([^0-9]|$)" "$DEPLOY" ||
    fail "the server must expose its PROXY-aware container port $target"
  grep -Eq "^      port: $target$" <<<"$mail_service" ||
    fail "the headless mail Service must expose proxy listener port $target"
  grep -Eq "^      targetPort: $target$" <<<"$mail_service" ||
    fail "mail Service port $target must target the same PROXY-aware listener port"
done
grep -Fq 'containerPort: 8080' "$DEPLOY" || fail "the server must expose its JMAP/admin HTTP port"
inbuxa_http_service="$(awk '/^# JMAP, the admin API and the health probes/,/^---/' "$DEPLOY")"
if grep -Fq 'publishNotReadyAddresses' <<<"$inbuxa_http_service"; then
  fail "the public inbuxa Service must stay readiness-gated for Traefik"
fi
admin_service="$(awk '/name: inbuxa-admin-api/,/^---/' "$DEPLOY")"
grep -Fq 'clusterIP: None' <<<"$admin_service" &&
  grep -Fq 'publishNotReadyAddresses: true' <<<"$admin_service" ||
  fail "the seeder's inbuxa-admin-api Service must publish the pod before readiness"
grep -Eq '^      port: 8080$' <<<"$admin_service" ||
  fail "the inbuxa-admin-api Service must expose the admin HTTP port"

echo "      - checking the hostNetwork PROXY protocol edge proxy"
grep -Eq 'image: docker\.io/library/haproxy:[^ ]+@sha256:[0-9a-f]{64}' "$PROXY" ||
  fail "the mail proxy image must be pinned by digest"
grep -Fq 'hostNetwork: true' "$PROXY" || fail "the mail proxy must bind the node's ports"
grep -Fq 'dnsPolicy: ClusterFirstWithHostNet' "$PROXY" ||
  fail "the hostNetwork proxy must resolve cluster Service names"
grep -Fq 'namespace: kube-system' "$PROXY" &&
  grep -Fq 'namespace: kube-system' "$PROXY_OVERLAY" ||
  fail "the hostNetwork proxy belongs in kube-system, outside PodSecurity baseline"
grep -Fq 'src/apps/inbuxa/k8s/mail-proxy.yaml' "$PROXY_OVERLAY" ||
  fail "the proxy overlay must build from the app manifest"
grep -Fq 'configMapGenerator:' "$PROXY_OVERLAY" &&
  grep -Fq 'haproxy.cfg=../../../../../src/apps/inbuxa/config/haproxy.cfg' "$PROXY_OVERLAY" ||
  fail "the proxy overlay must hash-generate its HAProxy config"
if grep -Fq 'disableNameSuffixHash: true' "$PROXY_OVERLAY"; then
  fail "the proxy ConfigMap must keep its content-hash suffix so changes roll"
fi
if grep -Fq 'subPath:' "$PROXY"; then
  fail "the proxy config must mount as a directory, never a subPath"
fi
for check in 'allowPrivilegeEscalation: false' \
  'readOnlyRootFilesystem: true' 'seccompProfile:' 'drop:' 'NET_BIND_SERVICE'; do
  grep -Fq "$check" "$PROXY" || fail "the mail proxy is missing $check"
done
grep -Fq 'runAsUser: 0' "$PROXY" ||
  fail "the proxy must run as root for NET_BIND_SERVICE to take effect"
if grep -Fq 'sysctls:' "$PROXY"; then
  fail "a hostNetwork pod gets no net.* sysctls: the port floor cannot come from one"
fi
grep -Fq 'automountServiceAccountToken: false' "$PROXY" ||
  fail "the mail proxy never needs a Kubernetes API token"
for mapping in "25:10025" "465:10465" "993:10993" "995:10995"; do
  port="${mapping%%:*}"
  target="${mapping##*:}"
  grep -Fq "bind 0.0.0.0:$port" "$PROXY_CFG" ||
    fail "the mail proxy must bind port $port on the node"
  grep -Fq "inbuxa-mail-headless.talos-cloud.svc.cluster.local:$target source 10.200.0.12 send-proxy-v2 resolvers kube init-addr last,libc,none" "$PROXY_CFG" ||
    fail "the mail proxy must forward port $port to the headless inbuxa-mail-headless proxy listener $target with PROXY v2, source 10.200.0.12 and DNS re-resolution"
done
grep -Fq 'resolvers kube' "$PROXY_CFG" &&
  grep -Fq 'parse-resolv-conf' "$PROXY_CFG" ||
  fail "the mail proxy must resolve the headless Service through kube-dns from /etc/resolv.conf"
if grep -Eq 'kind: Ingress' "$APP"/k8s/*.yaml; then
  fail "the HTTPS front lives in the remote overlay, not the base manifests"
fi
echo "      - checking the HTTPS front serves the five mail web names"
grep -Fq 'ingress.yaml' "$KUSTOMIZATION" || fail "the overlay must render the Ingress"
grep -Fq 'kind: Ingress' "$INGRESS" || fail "the overlay must declare an Ingress"
grep -Fq 'ingressClassName: traefik' "$INGRESS" || fail "the Ingress must use the Traefik controller"
if grep -Fq 'traefik.ingress.kubernetes.io/router.entrypoints' "$INGRESS" ||
  grep -Fq 'traefik.ingress.kubernetes.io/router.tls' "$INGRESS"; then
  fail "the Ingress must not pin entrypoints/TLS, so it uses the wildcard certificate"
fi
grep -Fq 'traefik.ingress.kubernetes.io/router.middlewares: talos-cloud-security-headers@kubernetescrd' "$INGRESS" ||
  fail "the Ingress must apply the platform security headers"
grep -Fq 'name: inbuxa' "$INGRESS" && grep -Fq 'number: 8080' "$INGRESS" ||
  fail "the Ingress must route to the inbuxa Service on 8080"
for host in mail mta-sts autoconfig autodiscover ua-auto-config; do
  grep -Fq "host: $host.demo.talos-cloud.eu" "$INGRESS" ||
    fail "the overlay must route $host.<domain> to the inbuxa Service"
done
grep -Fq 'local.profile.mail ? toset(["25", "465", "993", "995"])' src/platform/tofu/env/infra/main.tf ||
  fail "the firewall must already open the mail ports"
grep -Fq 'resource "hcloud_zone_rrset" "txt"' src/platform/tofu/env/infra/main.tf &&
  grep -Fq 'conflicting_txt_rrsets' src/platform/tofu/env/infra/main.tf &&
  grep -Fq 'to = hcloud_zone_rrset.txt[each.key]' src/platform/tofu/env/infra/main.tf &&
  grep -Fq 'v=spf1 mx -all' src/platform/tofu/env/infra/main.tf &&
  grep -Fq 'google-site-verification=ig8aJbzle_qyMCqPhn9pz86FcSaqa59_8oXyfac9CWY' src/platform/tofu/env/infra/main.tf ||
  fail "the infra root must own the mail TXT rrsets (SPF and the Google verification) with a conflict guard and adopt existing sets"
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
for port in 10025 10465 10993 10995; do
  if grep -Eq "port: $port$" <<<"$ingress_block"; then
    fail "the base ingress must not open PROXY listener port $port without the overlay's node restriction"
  fi
done
grep -Eq "port: 8080$" <<<"$ingress_block" || fail "inbuxa ingress must open port 8080"
for port in 25 465 993 995; do
  if grep -Eq "port: $port$" <<<"$ingress_block"; then
    fail "inbuxa ingress must not open the pre-proxy port $port directly"
  fi
done
overlay_ingress="$(awk '/name: inbuxa-allow-ingress/,/^---/' \
  gitops/remote-template/manifests/talos-cloud/inbuxa/network-policy-patch.yaml)"
for port in 10025 10465 10993 10995; do
  grep -Eq "port: $port$" <<<"$overlay_ingress" ||
    fail "the remote overlay must allow proxy port $port"
done
grep -Fq 'cidr: 10.200.0.12/32' <<<"$overlay_ingress" ||
  fail "the remote overlay must restrict the PROXY listeners to the node address"
grep -Fq 'src/apps/inbuxa/k8s/network-policy.yaml' "$KUSTOMIZATION" ||
  fail "the overlay must render the base NetworkPolicy so the environment patch narrows it"
grep -Fq 'app.kubernetes.io/name: seeder' <<<"$ingress_block" ||
  fail "the admin API must be reachable by the seeder"
grep -Fq 'kubernetes.io/metadata.name: traefik' <<<"$ingress_block" &&
  grep -Fq 'app.kubernetes.io/name: traefik' <<<"$ingress_block" ||
  fail "the HTTPS front must admit Traefik pods on 8080"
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
grep -Fq '10.200.0.12/32' "$NETWORK_PATCH" ||
  fail "the remote overlay must add the node address for the proxy and kubelet"
grep -Fq 'kubernetes.io/metadata.name: traefik' "$NETWORK_PATCH" &&
  grep -Fq 'app.kubernetes.io/name: traefik' "$NETWORK_PATCH" ||
  fail "the remote overlay must admit Traefik pods on 8080"
grep -Fq 'INBUXA_PUBLIC_URL' "gitops/remote-template/manifests/talos-cloud/inbuxa/env-patch.yaml" ||
  fail "the remote overlay must set the environment's public URL"
grep -Fq 'INBUXA_MAIL_PROXY_TRUSTED_NETWORKS' "gitops/remote-template/manifests/talos-cloud/inbuxa/env-patch.yaml" &&
  grep -Fq '10.200.0.12/32' "gitops/remote-template/manifests/talos-cloud/inbuxa/env-patch.yaml" ||
  fail "the remote overlay must trust only the node address for PROXY headers"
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
grep -Fq 'kubernetes.io/metadata.name: traefik' <<<"$egress_block" &&
  grep -Fq 'app.kubernetes.io/name: traefik' <<<"$egress_block" &&
  grep -Fq 'svccontroller.k3s.cattle.io/svcname: traefik' <<<"$egress_block" &&
  grep -Fq 'port: 8443' <<<"$egress_block" ||
  fail "inbuxa must reach the Keycloak issuer through Traefik and its k3s serviceLB pod"
for env in staging prod; do
  grep -Fq '10.200.0.12/32' "gitops/$env/manifests/talos-cloud/inbuxa/network-policy-patch.yaml" ||
    fail "$env must patch the probe source to the pinned node address"
  grep -Fq 'kubernetes.io/metadata.name: traefik' "gitops/$env/manifests/talos-cloud/inbuxa/network-policy-patch.yaml" ||
    fail "$env must admit Traefik pods to the inbuxa HTTPS front on 8080"
  grep -Fq 'namespace: traefik' "gitops/$env/apps/traefik.yaml" ||
    fail "$env must deploy Traefik in the traefik namespace the policy selects"
done

echo "      - checking the seeder provisions and removes the mailboxes"
grep -Fq 'COPY src/apps/inbuxa' src/apps/seeder/Dockerfile ||
  fail "the seeder image must carry the inbuxa ENVIRONMENTS marker"
grep -Fq 'inbuxa_ensure_accounts' src/scripts/seed-platform.sh ||
  fail "the seeder must create member mailboxes"
grep -Fq 'inbuxa_reconcile_domain_records' src/scripts/seed-platform.sh ||
  fail "the seeder must reconcile publishRecords on already-seeded stores"
reconcile_domain_block="$(awk '/^inbuxa_reconcile_domain\(\)/,/^}/' src/scripts/seed-platform.sh)"
grep -Fq 'inbuxa_reconcile_domain_records "${domain_id}"' <<<"$reconcile_domain_block" ||
  fail "the seeder must reconcile the domain records on every pass"
grep -Fq 'inbuxa_reconcile_http_forwarded' src/scripts/seed-platform.sh &&
  grep -Fq 'x:Http/set' src/scripts/seed-platform.sh &&
  grep -Fq 'useXForwarded: true' src/scripts/seed-platform.sh ||
  fail "the seeder must reconcile HTTP useXForwarded on already-seeded stores"
grep -Fq 'inbuxa_reconcile_allowed_ip' src/scripts/seed-platform.sh &&
  grep -Fq 'x:AllowedIp/set' src/scripts/seed-platform.sh &&
  grep -Fq '10.42.0.0/16' src/scripts/seed-platform.sh ||
  fail "the seeder must reconcile the allowed pod network on already-seeded stores"
grep -Fq 'inbuxa_reconcile_http_forwarded;' <<<"$reconcile_domain_block" &&
  grep -Fq 'inbuxa_reconcile_allowed_ip "10.42.0.0/16"' <<<"$reconcile_domain_block" ||
  fail "the seeder reconcile pass must apply the HTTP header and pod-network allowlist"
grep -Fq 'inbuxa_reconcile_pop3s_listener' src/scripts/seed-platform.sh &&
  grep -Fq 'x:NetworkListener/set' src/scripts/seed-platform.sh &&
  grep -Fq '"name": "pop3s"' src/scripts/seed-platform.sh &&
  grep -Fq '"bind": {"[::]:995": true}' src/scripts/seed-platform.sh ||
  fail "the seeder must add the pop3s listener to a store seeded without one"
grep -Fq 'inbuxa_reconcile_pop3s_listener;' <<<"$reconcile_domain_block" ||
  fail "the seeder reconcile pass must apply the pop3s listener"
mailboxes_block="$(awk '/^echo "==> Inbuxa mailboxes"/,/^# --- 14\\./' src/scripts/seed-platform.sh)"
reconcile_line="$(grep -n 'if ! inbuxa_reconcile_domain;' <<<"$mailboxes_block" | head -1 | cut -d: -f1)"
accounts_line="$(grep -n 'if ! inbuxa_ensure_accounts;' <<<"$mailboxes_block" | head -1 | cut -d: -f1)"
[ -n "${reconcile_line:-}" ] && [ -n "${accounts_line:-}" ] && [ "$reconcile_line" -lt "$accounts_line" ] ||
  fail "domain reconciliation must run before the mailbox reconcile"
grep -Fq '"dnsManagement/publishRecords": $records' src/scripts/seed-platform.sh ||
  fail "the seeder must reconcile the domain's publishRecords over the admin API"
reconcile_block="$(awk '/^inbuxa_publish_records\(\)/,/^}/' src/scripts/seed-platform.sh)"
for record in dkim mx dmarc tlsRpt srv mtaSts autoConfig autoConfigLegacy autoDiscover; do
  grep -Fq "${record}: true" <<<"$reconcile_block" ||
    fail "the seeder must reconcile the $record record flag"
done
if grep -Fq 'spf: true' <<<"$reconcile_block"; then
  fail "the seeder must not reconcile SPF: the infra root owns the apex TXT rrset"
fi
grep -Fq 'inbuxa_delete_account' src/scripts/seed-platform.sh ||
  fail "the seeder must delete a member's mailbox with their account"
delete_line="$(grep -n 'inbuxa_delete_account "\${deletion_login}"' src/scripts/seed-platform.sh | head -1 | cut -d: -f1)"
keycloak_line="$(grep -n 'keycloak_delete_user "\${deletion_login}"' src/scripts/seed-platform.sh | head -1 | cut -d: -f1)"
[ "${delete_line:-0}" -gt 0 ] && [ "$delete_line" -lt "${keycloak_line:-0}" ] ||
  fail "the mailbox must go before the Keycloak user (the last deletion step)"
grep -Fq 'redirect="https://mail-admin.${TALOS_CLOUD_DOMAIN}/oauth/callback"' src/scripts/seed-platform.sh ||
  fail "the seeder must use the console host as its OAuth redirect"
grep -Fq 'inbuxa_sign_in' src/scripts/seed-platform.sh &&
  grep -Fq 'INBUXA_URL}/api/auth' src/scripts/seed-platform.sh &&
  grep -Fq '.client_code' src/scripts/seed-platform.sh &&
  grep -Fq 'INBUXA_URL}/auth/token' src/scripts/seed-platform.sh &&
  grep -Fq 'Authorization: Bearer %s' src/scripts/seed-platform.sh ||
  fail "the seeder must sign in for a bearer token instead of using HTTP Basic"
grep -Fq 'http://inbuxa-admin-api:8080' src/scripts/seed-platform.sh ||
  fail "the seeder must reach the admin API through the pod-publishing inbuxa-admin-api Service"
grep -Fq 'http://inbuxa:8080' src/scripts/seed-platform.sh &&
  grep -Fq 'http://inbuxa-admin:8080' src/scripts/seed-platform.sh &&
  grep -Fq 'INBUXA_URL="http://inbuxa-admin-api:8080"' src/scripts/seed-platform.sh ||
  fail "the seeder must map legacy URLs to the inbuxa-admin-api Service"
if grep -Fq 'Authorization: Basic %s' src/scripts/seed-platform.sh; then
  fail "the seeder must not send the administrator password as HTTP Basic"
fi
grep -Fq 'INBUXA_ADMIN_PASSWORD' src/apps/seeder/scripts/set-secrets.sh ||
  fail "the seeder's secret must carry the Inbuxa admin credential"
if grep -Eq 'INBUXA_MAIL_DERIVATION_KEY|INBUXA_MAIL_PASSWORD' src/apps/seeder/scripts/set-secrets.sh; then
  fail "the seeder's secret must not carry a mailbox password or derivation key"
fi
grep -Fq 'inbuxa_app_password_id' src/scripts/seed-platform.sh &&
  grep -Fq 'x:AppPassword/set' src/scripts/seed-platform.sh ||
  fail "the seeder must reconcile Inbuxa app passwords"

echo "    - Inbuxa manifests are valid"
