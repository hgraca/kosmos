#!/usr/bin/env bash
# The argocd namespace is default-deny: the chart's NetworkPolicies are
# disabled and this module's policy file owns every allowed edge, so the
# repo-server that holds the SOPS age key has no Kubernetes API egress.

set -euo pipefail

fail() {
  echo "ARGOCD NETWORK POLICY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the argocd namespace NetworkPolicy"

POLICY="src/apps/argocd/k8s/network-policy.yaml"
[ -f "$POLICY" ] || fail "missing $POLICY"

policy_doc() { # <name>
  awk -v name="$1" '
    BEGIN { RS = "\n---\n" }
    $0 ~ "name: " name "(\n|$)" { print }
  ' "$POLICY"
}

echo "      - checking the namespace default-deny denies both directions"
doc="$(policy_doc argocd-default-deny)"
[ -n "$doc" ] || fail "missing argocd-default-deny"
grep -Fq 'podSelector: {}' <<<"$doc" ||
  fail "the default-deny must select every pod in the namespace"
grep -Fq 'Ingress' <<<"$doc" && grep -Fq 'Egress' <<<"$doc" ||
  fail "the default-deny must deny Ingress and Egress"
if grep -Eq '^[[:space:]]*(ingress|egress):' <<<"$doc"; then
  fail "the default-deny must carry no allow rule"
fi

echo "      - checking the Traefik and theme-proxy edges"
doc="$(policy_doc argocd-allow-ingress-from-traefik)"
[ -n "$doc" ] || fail "missing argocd-allow-ingress-from-traefik"
grep -Fq 'component: theme-proxy' <<<"$doc" ||
  fail "Traefik must reach the theme proxy"
grep -Fq 'kubernetes.io/metadata.name: kube-system' <<<"$doc" ||
  fail "Traefik runs in kube-system locally"
grep -Fq 'app.kubernetes.io/name: traefik' <<<"$doc" ||
  fail "only the Traefik pod may reach the theme proxy"
grep -Fq 'port: 8080' <<<"$doc" || fail "the theme proxy listens on 8080"

doc="$(policy_doc argocd-allow-theme-proxy-egress)"
[ -n "$doc" ] || fail "missing argocd-allow-theme-proxy-egress"
grep -Fq 'app.kubernetes.io/name: argocd-server' <<<"$doc" ||
  fail "the theme proxy must reach the server"
grep -Fq 'port: 8080' <<<"$doc" || fail "the server listens on 8080"

doc="$(policy_doc argocd-allow-server-ingress)"
[ -n "$doc" ] || fail "missing argocd-allow-server-ingress"
grep -Fq 'component: theme-proxy' <<<"$doc" ||
  fail "the server must accept ingress from the theme proxy"

echo "      - checking the internal component edges"
doc="$(policy_doc argocd-allow-repo-server-ingress)"
for component in argocd-server argocd-application-controller \
  argocd-notifications-controller argocd-applicationset-controller; do
  grep -Fq "$component" <<<"$doc" || fail "repo-server must accept callers from $component"
done
grep -Fq 'port: 8081' <<<"$doc" || fail "repo-server listens on 8081"

doc="$(policy_doc argocd-allow-redis-ingress)"
for component in argocd-server argocd-repo-server argocd-application-controller; do
  grep -Fq "$component" <<<"$doc" || fail "redis must accept callers from $component"
done
grep -Fq 'port: 6379' <<<"$doc" || fail "redis listens on 6379"

doc="$(policy_doc argocd-allow-redis-egress)"
grep -Fq 'argocd-server' <<<"$doc" && grep -Fq 'argocd-repo-server' <<<"$doc" &&
  grep -Fq 'argocd-application-controller' <<<"$doc" ||
  fail "the three Redis consumers must be allowed out to Redis"
grep -Fq 'port: 6379' <<<"$doc" || fail "Redis egress must name 6379"

doc="$(policy_doc argocd-allow-callers-to-repo-server)"
for component in argocd-server argocd-application-controller \
  argocd-notifications-controller argocd-applicationset-controller; do
  grep -Fq "$component" <<<"$doc" || fail "$component must be allowed out to repo-server"
done
grep -Fq 'port: 8081' <<<"$doc" || fail "repo-server egress must name 8081"

echo "      - checking the API, issuer and egress-proxy edges"
doc="$(policy_doc argocd-allow-api-egress)"
for component in argocd-server argocd-application-controller \
  argocd-applicationset-controller argocd-notifications-controller \
  argocd-redis-secret-init; do
  grep -Fq "$component" <<<"$doc" || fail "$component must be allowed to reach the API"
done
if grep -Fq 'argocd-repo-server' <<<"$doc"; then
  fail "the repo-server must not reach the Kubernetes API"
fi
grep -Fq '${TALOS_CLOUD_API_CIDR}' <<<"$doc" &&
  grep -Fq 'TALOS_CLOUD_NODE_CIDR' <<<"$doc" &&
  grep -Fq 'TALOS_CLOUD_EDGE_CIDR' <<<"$doc" ||
  fail "the API egress must target the API Service address and node path"
if grep -Fq 'TALOS_CLOUD_SERVICE_CIDR' <<<"$doc"; then
  fail "the API egress must not admit every service in the cluster range"
fi
grep -Fq 'port: 443' <<<"$doc" && grep -Fq 'port: 6443' <<<"$doc" ||
  fail "the API egress must allow 443 and 6443"

doc="$(policy_doc argocd-allow-issuer-egress)"
grep -Fq 'argocd-server' <<<"$doc" ||
  fail "the server must reach the Keycloak issuer"
grep -Fq 'app.kubernetes.io/name: traefik' <<<"$doc" ||
  fail "the issuer is reached through Traefik"
grep -Fq 'port: 443' <<<"$doc" || fail "the issuer is reached on 443"

doc="$(policy_doc argocd-allow-egress-proxy-clients)"
grep -Fq 'argocd-repo-server' <<<"$doc" &&
  grep -Fq 'argocd-applicationset-controller' <<<"$doc" ||
  fail "the repo-server and applicationset-controller must reach the egress proxy"
grep -Fq 'app.kubernetes.io/name: argocd' <<<"$doc" &&
  grep -Fq 'component: egress-proxy' <<<"$doc" && grep -Fq 'port: 3128' <<<"$doc" ||
  fail "their egress must target the egress proxy on 3128"
if grep -Fq '0.0.0.0/0' <<<"$doc" || grep -Fq 'port: 443' <<<"$doc"; then
  fail "the repo-server and applicationset-controller must not reach public hosts directly"
fi

doc="$(policy_doc argocd-allow-egress-proxy-ingress)"
grep -Fq 'app.kubernetes.io/name: argocd' <<<"$doc" &&
  grep -Fq 'component: egress-proxy' <<<"$doc" ||
  fail "the ingress rule must select the egress proxy"
grep -Fq 'argocd-repo-server' <<<"$doc" &&
  grep -Fq 'argocd-applicationset-controller' <<<"$doc" &&
  grep -Fq 'port: 3128' <<<"$doc" ||
  fail "only the repo-server and applicationset-controller may reach the proxy"

doc="$(policy_doc argocd-allow-egress-proxy-egress)"
grep -Fq 'app.kubernetes.io/name: argocd' <<<"$doc" &&
  grep -Fq 'component: egress-proxy' <<<"$doc" ||
  fail "the egress rule must select the egress proxy"
grep -Fq 'port: 443' <<<"$doc" || fail "the proxy reaches the approved hosts on 443"
grep -Fq 'TALOS_CLOUD_CLUSTER_CIDR' <<<"$doc" &&
  grep -Fq 'TALOS_CLOUD_SERVICE_CIDR' <<<"$doc" &&
  grep -Fq 'TALOS_CLOUD_NODE_CIDR' <<<"$doc" &&
  grep -Fq 'TALOS_CLOUD_EDGE_CIDR' <<<"$doc" ||
  fail "the proxy egress must exclude the cluster, service and node ranges"

doc="$(policy_doc argocd-allow-dns-egress)"
grep -Fq 'k8s-app: kube-dns' <<<"$doc" && grep -Fq 'app.kubernetes.io/name: coredns' <<<"$doc" ||
  fail "the other pods must resolve names through the cluster DNS"
grep -Fq 'port: 53' <<<"$doc" || fail "DNS egress must name 53"
grep -Fq 'operator: NotIn' <<<"$doc" &&
  grep -Fq 'argocd-repo-server' <<<"$doc" &&
  grep -Fq 'argocd-applicationset-controller' <<<"$doc" ||
  fail "the repo-server and applicationset-controller must not reach the cluster DNS"

doc="$(policy_doc argocd-allow-dns-filter-clients)"
grep -Fq 'argocd-repo-server' <<<"$doc" &&
  grep -Fq 'argocd-applicationset-controller' <<<"$doc" ||
  fail "the repo-server and applicationset-controller must resolve through the DNS filter"
grep -Fq 'component: dns-filter' <<<"$doc" && grep -Fq 'port: 53' <<<"$doc" ||
  fail "their DNS egress must target the DNS filter on 53"

doc="$(policy_doc argocd-allow-dns-filter-ingress)"
grep -Fq 'component: dns-filter' <<<"$doc" ||
  fail "the ingress rule must select the DNS filter"
grep -Fq 'argocd-repo-server' <<<"$doc" &&
  grep -Fq 'argocd-applicationset-controller' <<<"$doc" &&
  grep -Fq 'port: 53' <<<"$doc" ||
  fail "only the repo-server and applicationset-controller may query the DNS filter"

echo "      - checking no policy admits every pod or every namespace"
for name in argocd-allow-ingress-from-traefik argocd-allow-theme-proxy-egress \
  argocd-allow-server-ingress argocd-allow-repo-server-ingress argocd-allow-redis-ingress \
  argocd-allow-dex-ingress argocd-allow-redis-egress argocd-allow-callers-to-repo-server \
  argocd-allow-dex-egress argocd-allow-issuer-egress argocd-allow-api-egress \
  argocd-allow-egress-proxy-clients argocd-allow-egress-proxy-ingress \
  argocd-allow-egress-proxy-egress argocd-allow-dns-filter-clients \
  argocd-allow-dns-filter-ingress; do
  doc="$(policy_doc "$name")"
  [ -n "$doc" ] || fail "missing $name"
  if grep -Fq 'podSelector: {}' <<<"$doc"; then
    fail "$name must not admit every pod in the namespace"
  fi
  if grep -Fq 'namespaceSelector: {}' <<<"$doc"; then
    fail "$name must not admit every namespace"
  fi
done
doc="$(policy_doc argocd-allow-dns-egress)"
awk '/^  podSelector:/{f=1} f{print} f && /^  policyTypes:/{exit}' <<<"$doc" |
  grep -Fq 'operator: NotIn' &&
  grep -Fq 'argocd-repo-server' <<<"$doc" &&
  grep -Fq 'argocd-applicationset-controller' <<<"$doc" ||
  fail "DNS egress must select every pod except the repo-server and applicationset-controller"
if grep -Fq 'namespaceSelector' <<<"$(policy_doc argocd-allow-server-ingress)"; then
  fail "the server ingress must admit only the theme proxy"
fi

echo "      - checking the chart's own NetworkPolicies are disabled only by overlays"
for f in \
  src/apps/argocd/k8s/helmchart.yaml \
  gitops/local/manifests/argocd/argocd/helmchart-values.yaml \
  gitops/demo/manifests/argocd/argocd/helmchart-values.yaml; do
  [ -f "$f" ] || fail "missing $f"
  grep -Fq 'fullnameOverride: argo-cd' "$f" ||
    fail "$f must pin the chart fullname so argo-cd-server resolves"
done
if grep -Fq 'create: false' src/apps/argocd/k8s/helmchart.yaml; then
  fail "the bootstrap chart values must keep the chart's policies until GitOps"
fi
for f in \
  gitops/local/manifests/argocd/argocd/helmchart-values.yaml \
  gitops/demo/manifests/argocd/argocd/helmchart-values.yaml \
  gitops/staging/manifests/argocd/argocd/helmchart-values.yaml \
  gitops/prod/manifests/argocd/argocd/helmchart-values.yaml; do
  grep -Fq 'networkPolicy:' "$f" && grep -Fq 'create: false' "$f" ||
    fail "$f must disable the chart's per-component NetworkPolicies"
done

echo "      - checking the egress proxy allowlist and wiring"
PROXY="src/apps/argocd/k8s/egress-proxy.yaml"
[ -f "$PROXY" ] || fail "missing $PROXY"
grep -Fq 'acl allowed_hosts dstdomain .github.com .githubusercontent.com traefik.github.io' "$PROXY" ||
  fail "the proxy allowlist must name only the Git and Helm hosts"
grep -Fq 'acl CONNECT method CONNECT' "$PROXY" ||
  fail "the proxy must define the CONNECT method ACL"
grep -Fq 'acl allowed_ports port 443' "$PROXY" ||
  fail "the proxy must allow CONNECT on 443 only"
grep -Fq 'http_access allow CONNECT allowed_hosts allowed_ports' "$PROXY" ||
  fail "the proxy must allow CONNECT to the allowlisted hosts"
grep -Fq 'http_access deny all' "$PROXY" ||
  fail "the proxy must deny every other destination"
if grep -Fq 'http_access allow all' "$PROXY"; then
  fail "the proxy must not allow every destination"
fi
grep -Fq 'cache_dir null /tmp' "$PROXY" ||
  fail "the proxy must not need a writable cache directory"
grep -Eq 'image: ubuntu/squid:7\.2-26\.04@sha256:[0-9a-f]{64}' "$PROXY" ||
  fail "the proxy image must be pinned by tag and digest"
for line in 'runAsNonRoot: true' 'readOnlyRootFilesystem: true' \
  'allowPrivilegeEscalation: false' 'automountServiceAccountToken: false' \
  'containerPort: 3128' 'port: 3128'; do
  grep -Fq "$line" "$PROXY" || fail "the proxy manifest is missing $line"
done
proxy_labels="$(awk '
  /^kind: Deployment/ { d = 1 }
  d && /^  template:/ { t = 1; next }
  t && /^      labels:/ { l = 1; next }
  l && /^        / { print; next }
  l { exit }
' "$PROXY")"
grep -Fq 'app.kubernetes.io/name: argocd' <<<"$proxy_labels" &&
  grep -Fq 'app.kubernetes.io/component: egress-proxy' <<<"$proxy_labels" ||
  fail "the proxy pod labels must match the policy and Service selectors"
service_selector="$(awk '
  /^kind: Service/ { s = 1 }
  s && /^  selector:/ { l = 1; next }
  l && /^    / { print; next }
  l { exit }
' "$PROXY")"
[ "$(sed 's/^ *//' <<<"$proxy_labels" | sort)" = "$(sed 's/^ *//' <<<"$service_selector" | sort)" ] ||
  fail "the proxy Service selector must match the Deployment pod labels"
config_hash="$(awk '
  /^  squid\.conf: \|/ { f = 1; next }
  f && /^    / { sub(/^    /, ""); print; next }
  f { exit }
' "$PROXY" | sha256sum | cut -c1-16)"
grep -Fq "talos-cloud-config-hash: \"${config_hash}\"" "$PROXY" ||
  fail "the proxy Deployment config hash must match squid.conf, or allowlist edits never roll it"
for env in local demo staging prod; do
  overlay="gitops/$env/manifests/argocd/argocd"
  grep -Fq 'src/apps/argocd/k8s/egress-proxy.yaml' "$overlay/kustomization.yaml" ||
    fail "$env argocd overlay must deploy the egress proxy"
  values="$overlay/helmchart-values.yaml"
  for section_key in repoServer applicationSet; do
    section="$(awk -v key="$section_key" '
      $0 ~ "^    " key ":" { f = 1; next }
      f && /^    [A-Za-z][A-Za-z0-9]*:/ { exit }
      f { print }
    ' "$values")"
    [ -n "$section" ] || fail "$env helmchart values has no $section_key section"
    for env_name in HTTP_PROXY http_proxy HTTPS_PROXY https_proxy NO_PROXY no_proxy; do
      grep -Fq "name: ${env_name}" <<<"$section" ||
        fail "$env $section_key must set ${env_name}"
    done
    grep -Fq 'argocd-egress-proxy.argocd.svc.cluster.local:3128' <<<"$section" ||
      fail "$env $section_key must point at the egress proxy"
    [ "$(grep -Fc '10.43.0.1' <<<"$section")" -eq 2 ] ||
      fail "$env $section_key NO_PROXY must include the API Service address"
    [ "$(grep -Fc 'argo-cd-repo-server' <<<"$section")" -eq 2 ] ||
      fail "$env $section_key NO_PROXY must exclude the repo-server name"
  done
done
if grep -Fq 'HTTPS_PROXY' src/apps/argocd/k8s/helmchart.yaml; then
  fail "the bootstrap chart values must not point at a proxy that does not exist yet"
fi

echo "      - checking every overlay carries the policy and resolves its ranges"
for env in local demo staging prod; do
  overlay="gitops/$env/manifests/argocd/argocd"
  grep -Fq 'src/apps/argocd/k8s/network-policy.yaml' "$overlay/kustomization.yaml" ||
    fail "$env argocd overlay must deploy the namespace NetworkPolicy"
done
for placeholder in TALOS_CLOUD_SERVICE_CIDR TALOS_CLOUD_API_CIDR TALOS_CLOUD_NODE_CIDR \
  TALOS_CLOUD_EDGE_CIDR TALOS_CLOUD_CLUSTER_CIDR; do
  grep -Fq "\${${placeholder}}" "$POLICY" ||
    fail "the base policy must carry the ${placeholder} placeholder"
done
for env in local demo; do
  kfile="gitops/$env/manifests/argocd/argocd/kustomization.yaml"
  for identity in 'name: argocd-allow-api-egress' 'name: argocd-allow-egress-proxy-egress'; do
    grep -Fq "$identity" "$kfile" || fail "$env overlay must patch $identity"
  done
  for pointer in \
    'path: "/spec/egress/0/to/0/ipBlock/cidr"' \
    'path: "/spec/egress/0/to/0/ipBlock/except/0"' \
    'path: "/spec/egress/0/to/0/ipBlock/except/1"' \
    'path: "/spec/egress/0/to/0/ipBlock/except/2"' \
    'path: "/spec/egress/0/to/0/ipBlock/except/3"'; do
    grep -Fq "$pointer" "$kfile" || fail "$env overlay must patch $pointer"
  done
done
local_k="gitops/local/manifests/argocd/argocd/kustomization.yaml"
grep -Fq 'path: "/spec/egress/1/to/0/ipBlock/cidr"' "$local_k" &&
  grep -Fq 'value: "172.31.0.0/16"' "$local_k" &&
  grep -Fq 'path: "/spec/egress/1/to/1/ipBlock/cidr"' "$local_k" &&
  grep -Fq 'value: "198.18.0.0/15"' "$local_k" &&
  grep -Fq 'value: "10.43.0.1/32"' "$local_k" &&
  grep -Fq 'value: "10.43.0.0/16"' "$local_k" &&
  grep -Fq 'value: "10.42.0.0/16"' "$local_k" ||
  fail "the local overlay must resolve every API and git egress CIDR"
demo_k="gitops/demo/manifests/argocd/argocd/kustomization.yaml"
grep -Fq 'path: "/spec/ingress/0/from/0/namespaceSelector/matchLabels/kubernetes.io~1metadata.name"' "$demo_k" &&
  grep -Fq 'value: traefik' "$demo_k" ||
  fail "the demo overlay must point the Traefik ingress rule at the traefik namespace"
grep -Fq 'name: argocd-allow-issuer-egress' "$demo_k" &&
  grep -Fq 'path: "/spec/egress/0/to"' "$demo_k" &&
  grep -Fq 'svccontroller.k3s.cattle.io/svcname: traefik' "$demo_k" ||
  fail "the demo overlay must admit the serviceLB in front of Traefik"
grep -Fq 'path: "/spec/egress/1/to"' "$demo_k" &&
  grep -Fq 'cidr: 10.200.0.12/32' "$demo_k" &&
  grep -Fq 'value: "10.43.0.1/32"' "$demo_k" &&
  grep -Fq 'value: "10.43.0.0/16"' "$demo_k" &&
  grep -Fq 'value: "10.42.0.0/16"' "$demo_k" ||
  fail "the demo overlay must resolve every API and git egress CIDR"
grep -Fq 'value: "10.43.0.1/32"' gitops/staging/manifests/argocd/argocd/kustomization.yaml &&
  grep -Fq 'cidr: 10.200.0.12/32' gitops/staging/manifests/argocd/argocd/kustomization.yaml &&
  grep -Fq 'value: "10.43.0.1/32"' gitops/prod/manifests/argocd/argocd/kustomization.yaml &&
  grep -Fq 'cidr: 10.200.0.12/32' gitops/prod/manifests/argocd/argocd/kustomization.yaml ||
  fail "staging and prod must render the demo overlay's CIDR patches"

echo "      - checking the DNS filter resolver and its wiring"
DNS_FILTER="src/apps/argocd/k8s/dns-filter.yaml"
[ -f "$DNS_FILTER" ] || fail "missing $DNS_FILTER"
grep -Fq 'cluster.local:53 {' "$DNS_FILTER" ||
  fail "the DNS filter must serve cluster.local in its own block"
grep -Fq 'forward . /etc/resolv.conf' "$DNS_FILTER" ||
  fail "cluster.local must forward to the cluster resolver"
# template sorts before forward in CoreDNS, so it must stay in the "." block
awk '/^    \.:53 \{/{d=1} d{print} /^    \}/{if(d)exit}' "$DNS_FILTER" |
  grep -Fq 'template ANY ANY .' ||
  fail "the NXDOMAIN default must live in the zone-\".\" block, not swallow cluster.local"
grep -Fq 'rcode NXDOMAIN' "$DNS_FILTER" ||
  fail "every name outside cluster.local must be NXDOMAIN"
grep -Fq 'clusterIP: ${TALOS_CLOUD_DNS_FILTER_IP}' "$DNS_FILTER" ||
  fail "the DNS filter Service must take its address from the TALOS_CLOUD_DNS_FILTER_IP placeholder"
grep -Fq 'TALOS_CLOUD_DNS_FILTER_IP ?=' Makefile &&
  grep -Fq 'TALOS_CLOUD_DNS_FILTER_IP=' .env.dist ||
  fail "the filter address must be a named range in the Makefile and documented in .env.dist"
grep -Eq 'image: coredns/coredns:1\.15\.0@sha256:[0-9a-f]{64}' "$DNS_FILTER" ||
  fail "the DNS filter image must be pinned by tag and digest"
for line in 'runAsNonRoot: true' 'readOnlyRootFilesystem: true' \
  'allowPrivilegeEscalation: false' 'automountServiceAccountToken: false' \
  'containerPort: 53' 'port: 53'; do
  grep -Fq "$line" "$DNS_FILTER" || fail "the DNS filter manifest is missing $line"
done
filter_labels="$(awk '
  /^kind: Deployment/ { d = 1 }
  d && /^  template:/ { t = 1; next }
  t && /^      labels:/ { l = 1; next }
  l && /^        / { print; next }
  l { exit }
' "$DNS_FILTER")"
filter_selector="$(awk '
  /^kind: Service/ { s = 1 }
  s && /^  selector:/ { l = 1; next }
  l && /^    / { print; next }
  l { exit }
' "$DNS_FILTER")"
[ "$(sed 's/^ *//' <<<"$filter_labels" | sort)" = "$(sed 's/^ *//' <<<"$filter_selector" | sort)" ] ||
  fail "the DNS filter Service selector must match the Deployment pod labels"
filter_hash="$(awk '
  /^  Corefile: \|/ { f = 1; next }
  f && /^    / { sub(/^    /, ""); print; next }
  f { exit }
' "$DNS_FILTER" | sha256sum | cut -c1-16)"
grep -Fq "talos-cloud-config-hash: \"${filter_hash}\"" "$DNS_FILTER" ||
  fail "the DNS filter Deployment config hash must match Corefile, or config edits never roll it"
for env in local demo staging prod; do
  overlay="gitops/$env/manifests/argocd/argocd"
  grep -Fq 'src/apps/argocd/k8s/dns-filter.yaml' "$overlay/kustomization.yaml" ||
    fail "$env argocd overlay must deploy the DNS filter"
  filter_ip="$(awk '
    /name: argocd-dns-filter/ { t = 1; next }
    t && /path: "\/spec\/clusterIP"/ { f = 1; next }
    f && /value: "/ { gsub(/[^0-9.]/, "", $0); print; exit }
  ' "$overlay/kustomization.yaml")"
  [ -n "$filter_ip" ] ||
    fail "$env argocd overlay must patch the DNS filter Service's clusterIP"
  values="$overlay/helmchart-values.yaml"
  for section_key in repoServer applicationSet; do
    section="$(awk -v key="$section_key" '
      $0 ~ "^    " key ":" { f = 1; next }
      f && /^    [A-Za-z][A-Za-z0-9]*:/ { exit }
      f { print }
    ' "$values")"
    grep -Fq 'dnsPolicy: None' <<<"$section" ||
      fail "$env $section_key must drop ClusterFirst to use dnsConfig"
    grep -Fq "$filter_ip" <<<"$section" ||
      fail "$env $section_key must query the DNS filter address ${filter_ip} the Service holds"
    grep -Fq 'cluster.local' <<<"$section" ||
      fail "$env $section_key must keep the cluster search domain"
  done
done

echo "    - the argocd namespace NetworkPolicy is valid"
