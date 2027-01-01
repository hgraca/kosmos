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
grep -Fq 'kubernetes.io/metadata.name: ${TALOS_CLOUD_TRAEFIK_NAMESPACE}' <<<"$doc" ||
  fail "the Traefik ingress rule must name the overlay-resolved Traefik namespace"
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
  argocd-allow-redis-egress argocd-allow-callers-to-repo-server \
  argocd-allow-issuer-egress argocd-allow-api-egress \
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

echo "      - checking the unused dex server stays disabled"
for f in \
  src/apps/argocd/k8s/helmchart.yaml \
  gitops/local/manifests/argocd/argocd/helmchart-values.yaml \
  gitops/demo/manifests/argocd/argocd/helmchart-values.yaml \
  gitops/staging/manifests/argocd/argocd/helmchart-values.yaml \
  gitops/prod/manifests/argocd/argocd/helmchart-values.yaml; do
  awk '/^    dex:/{f=1;next} f && /^    [A-Za-z]/{exit} f' "$f" |
    grep -Fq 'enabled: false' ||
    fail "$f must disable the unused dex server"
done
if grep -Fq 'argocd-dex-server' "$POLICY"; then
  fail "the namespace policy must not open edges for the disabled dex server"
fi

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
if grep -Fq 'cache_dir null' "$PROXY"; then
  fail "Squid 7 rejects the null cache type and ignores the line"
fi
grep -Fq 'cache deny all' "$PROXY" ||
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
echo "      - checking the bootstrap chart values carry the same fence"
BOOTSTRAP_CHART="src/apps/argocd/k8s/helmchart.yaml"
filter_ip="$(awk '
  /name: argocd-dns-filter/ { t = 1; next }
  t && /path: "\/spec\/clusterIP"/ { f = 1; next }
  f && /value: "/ { gsub(/[^0-9.]/, "", $0); print; exit }
' gitops/local/manifests/argocd/argocd/kustomization.yaml)"
[ -n "$filter_ip" ] || fail "the local overlay must patch the DNS filter Service clusterIP"
grep -Fq "TALOS_CLOUD_DNS_FILTER_IP ?= ${filter_ip}" Makefile ||
  fail "the Makefile filter address must match the overlay's"
grep -Fq "TALOS_CLOUD_DNS_FILTER_IP:=${filter_ip}" src/apps/argocd/scripts/apply-bootstrap-fence.sh ||
  fail "the bootstrap fence default must match the overlay's filter address"
fence_block() { # <file> <section key>: the dnsConfig + proxy env block
  awk -v key="$2" '
    $0 ~ "^    " key ":" { f = 1; next }
    f && /^    [A-Za-z][A-Za-z0-9]*:/ { exit }
    f { print }
  ' "$1" | awk '
    /^      dnsPolicy:/ { k = 1 }
    k { print }
    /- name: no_proxy/ { n = 1; next }
    n && /value: "/ { exit }
  '
}
for section_key in repoServer applicationSet; do
  block="$(fence_block "$BOOTSTRAP_CHART" "$section_key")"
  [ -n "$block" ] || fail "the bootstrap chart values have no $section_key fence block"
  grep -Fq 'dnsPolicy: None' <<<"$block" ||
    fail "the bootstrap $section_key must drop ClusterFirst to query the DNS filter"
  grep -Fq "$filter_ip" <<<"$block" ||
    fail "the bootstrap $section_key must query the DNS filter at ${filter_ip}"
  for env_name in HTTP_PROXY http_proxy HTTPS_PROXY https_proxy NO_PROXY no_proxy; do
    grep -Fq "name: ${env_name}" <<<"$block" ||
      fail "the bootstrap $section_key must set ${env_name}, or the fenced pod cannot fetch the repo"
  done
  [ "$(grep -Fc 'value: http://argocd-egress-proxy.argocd.svc.cluster.local:3128' <<<"$block")" -eq 4 ] ||
    fail "the bootstrap $section_key proxy URLs must all point at the egress proxy"
  [ "$(grep -Fc '10.43.0.1' <<<"$block")" -eq 2 ] ||
    fail "the bootstrap $section_key NO_PROXY must include the API Service address"
  [ "$(grep -Fc 'argo-cd-repo-server' <<<"$block")" -eq 2 ] ||
    fail "the bootstrap $section_key NO_PROXY must exclude the repo-server name"
  for env in local demo staging prod; do
    overlay_block="$(fence_block "gitops/$env/manifests/argocd/argocd/helmchart-values.yaml" "$section_key")"
    [ "$overlay_block" = "$block" ] ||
      fail "$env $section_key fence block drifted from the bootstrap chart values"
  done
done
grep -Fq 'name: sops-age' "$BOOTSTRAP_CHART" &&
  grep -Fq 'SOPS_AGE_KEY_FILE' "$BOOTSTRAP_CHART" ||
  fail "the bootstrap repo-server must keep the SOPS age key mount, now inside the fence"

echo "      - checking every overlay carries the policy and resolves its ranges"
for env in local demo staging prod; do
  overlay="gitops/$env/manifests/argocd/argocd"
  grep -Fq 'src/apps/argocd/k8s/network-policy.yaml' "$overlay/kustomization.yaml" ||
    fail "$env argocd overlay must deploy the namespace NetworkPolicy"
done
for placeholder in TALOS_CLOUD_SERVICE_CIDR TALOS_CLOUD_API_CIDR TALOS_CLOUD_NODE_CIDR \
  TALOS_CLOUD_EDGE_CIDR TALOS_CLOUD_CLUSTER_CIDR TALOS_CLOUD_TRAEFIK_NAMESPACE; do
  grep -Fq "\${${placeholder}}" "$POLICY" ||
    fail "the base policy must carry the ${placeholder} placeholder"
done
# Both Traefik rules take their namespace from the overlay, never a literal.
policy_patch() { # <kustomization> <policy name>: that policy's patch block only
  awk -v name="$2" '
    BEGIN { RS = "\n  - target:" }
    $0 ~ ("name: " name "(\n|$)") { print }
  ' "$1"
}
for env in local demo staging prod; do
  kfile="gitops/$env/manifests/argocd/argocd/kustomization.yaml"
  if [ "$env" = local ]; then
    traefik_ns=kube-system
    issuer_pointer='/spec/egress/0/to/0/namespaceSelector/matchLabels/kubernetes.io~1metadata.name'
  else
    traefik_ns=traefik
    issuer_pointer='/spec/egress/0/to'
  fi
  ingress_patch="$(policy_patch "$kfile" argocd-allow-ingress-from-traefik)"
  grep -Fq 'path: "/spec/ingress/0/from/0/namespaceSelector/matchLabels/kubernetes.io~1metadata.name"' <<<"$ingress_patch" &&
    grep -Fq "value: ${traefik_ns}" <<<"$ingress_patch" ||
    fail "$env overlay must resolve the Traefik ingress rule to ${traefik_ns}"
  issuer_patch="$(policy_patch "$kfile" argocd-allow-issuer-egress)"
  grep -Fq "path: \"${issuer_pointer}\"" <<<"$issuer_patch" &&
    grep -Fq "${traefik_ns}" <<<"$issuer_patch" ||
    fail "$env overlay must resolve the Traefik issuer egress rule to ${traefik_ns}"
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

echo "      - checking the bootstrap applies the fence with the cluster's own ranges"
FENCE="src/apps/argocd/scripts/apply-bootstrap-fence.sh"
[ -x "$FENCE" ] || fail "missing or not executable: $FENCE"
for manifest in dns-filter.yaml egress-proxy.yaml network-policy.yaml; do
  grep -Fq "$manifest" "$FENCE" ||
    fail "the bootstrap fence must apply $manifest"
done
grep -Fq 'src/apps/argocd/k8s/' "$FENCE" ||
  fail "the bootstrap fence must apply the base manifests"
if out="$(TALOS_CLOUD_DNS_FILTER_IP=10.99.0.53 KUBECONFIG_PATH=/nonexistent "$FENCE" 2>&1)"; then
  fail "the fence must refuse a filter address the bootstrap chart does not query"
fi
grep -Fq 'bootstrap chart nameserver' <<<"$out" ||
  fail "the fence must name the mismatched bootstrap chart nameserver: ${out}"
for placeholder in TALOS_CLOUD_CLUSTER_CIDR TALOS_CLOUD_SERVICE_CIDR TALOS_CLOUD_API_CIDR \
  TALOS_CLOUD_NODE_CIDR TALOS_CLOUD_EDGE_CIDR TALOS_CLOUD_DNS_FILTER_IP \
  TALOS_CLOUD_TRAEFIK_NAMESPACE; do
  grep -Fq "$placeholder" "$FENCE" ||
    fail "the bootstrap fence must render ${placeholder}"
done
grep -Fq 'envsubst' "$FENCE" ||
  fail "the bootstrap fence must render the placeholders with envsubst"
for bootstrap in src/scripts/local-bootstrap.sh src/scripts/env-up.sh; do
  fence_line="$(grep -n -m1 'apply-bootstrap-fence.sh' "$bootstrap" | cut -d: -f1 || true)"
  key_line="$(grep -n -m1 'create secret generic sops-age' "$bootstrap" | cut -d: -f1 || true)"
  [ -n "$fence_line" ] || fail "$bootstrap must apply the argocd bootstrap fence"
  [ -n "$key_line" ] || fail "$bootstrap must write the sops-age secret"
  [ "$fence_line" -lt "$key_line" ] ||
    fail "$bootstrap must apply the fence before handing Argo CD the SOPS key"
done
chart_line="$(grep -n -m1 'apply -f "$ROOT/src/apps/argocd/k8s/helmchart.yaml"' src/scripts/local-bootstrap.sh |
  cut -d: -f1 || true)"
fence_line="$(grep -n -m1 'apply-bootstrap-fence.sh' src/scripts/local-bootstrap.sh | cut -d: -f1 || true)"
repo_line="$(grep -n -m1 'repo-talos-cloud' src/scripts/local-bootstrap.sh | cut -d: -f1 || true)"
[ -n "$chart_line" ] && [ "$chart_line" -lt "$fence_line" ] && [ "$fence_line" -lt "$repo_line" ] ||
  fail "local-bootstrap must install the chart values before the fence and the fence before the repo credential"
tofu_main="src/platform/tofu/env/argocd/main.tf"
grep -Fq 'resource "terraform_data" "argocd_fence"' "$tofu_main" ||
  fail "the tofu root must apply the fence as its own resource"
grep -Fq 'triggers_replace = timestamp()' "$tofu_main" ||
  fail "the fence resource must rerun on every tofu apply"
grep -Fq 'env_node_cidr' "$tofu_main" &&
  grep -Fq 'TALOS_CLOUD_TRAEFIK_NAMESPACE=traefik' "$tofu_main" ||
  fail "the tofu fence call must pass the remote node range and traefik namespace"
[ "$(grep -Ec 'depends_on = .*terraform_data.argocd_fence' "$tofu_main")" -eq 3 ] ||
  fail "the repo credential, root Application and ApplicationSet must depend on the fence"
# The fence refuses chart values that carry no dnsConfig/proxy, so a pre-fence
# cluster is not stranded by the default-deny policy.
fakebin="$(mktemp -d)"
kcfg="$(mktemp)"
cat > "$fakebin/kubectl" <<'FAKE'
#!/usr/bin/env bash
case " $* " in
  *" get helmchart.helm.cattle.io argo-cd "*) printf '%s' "${FAKE_CHART_VALUES:-}"; exit 0 ;;
  *" get deployment argo-cd-repo-server "*|*" get deployment argo-cd-applicationset-controller "*)
    if [ -n "${FAKE_DEPLOYMENT_TPL+x}" ]; then printf '%s' "$FAKE_DEPLOYMENT_TPL"; exit 0; fi
    if [ -n "${FAKE_DEPLOYMENT_ERR:-}" ]; then printf '%s\n' "$FAKE_DEPLOYMENT_ERR" >&2; exit 1; fi
    printf 'Error from server (NotFound): deployments.apps not found\n' >&2; exit 1 ;;
  *" get pods "*)
    if [ -n "${FAKE_PODS_ERR:-}" ]; then printf '%s\n' "$FAKE_PODS_ERR" >&2; exit 1; fi
    printf '%s' "${FAKE_PODS_TPL:-}"; exit 0 ;;
esac
cat >/dev/null 2>&1 || true
exit 0
FAKE
chmod +x "$fakebin/kubectl"
fenced_section='dnsPolicy: None
  dnsConfig:
    nameservers:
      - 10.43.254.53
  env:
    - name: HTTP_PROXY
      value: http://argocd-egress-proxy.argocd.svc.cluster.local:3128
    - name: http_proxy
      value: http://argocd-egress-proxy.argocd.svc.cluster.local:3128
    - name: HTTPS_PROXY
      value: http://argocd-egress-proxy.argocd.svc.cluster.local:3128
    - name: https_proxy
      value: http://argocd-egress-proxy.argocd.svc.cluster.local:3128
    - name: NO_PROXY
      value: ".svc,.svc.cluster.local,localhost,127.0.0.1,10.43.0.1,argo-cd-repo-server,argo-cd-server"
    - name: no_proxy
      value: ".svc,.svc.cluster.local,localhost,127.0.0.1,10.43.0.1,argo-cd-repo-server,argo-cd-server"
'
fenced_values="repoServer:
  $fenced_section""applicationSet:
  $fenced_section"
proxy_url='http://argocd-egress-proxy.argocd.svc.cluster.local:3128'
noproxy_csv='.svc,.svc.cluster.local,localhost,127.0.0.1,10.43.0.1,argo-cd-repo-server,argo-cd-server'
fenced_tpl="None|10.43.254.53|SOPS_AGE_KEY_FILE=/sops-age/keys.txt HTTP_PROXY=$proxy_url http_proxy=$proxy_url HTTPS_PROXY=$proxy_url https_proxy=$proxy_url NO_PROXY=$noproxy_csv no_proxy=$noproxy_csv "
PATH="$fakebin:$PATH" FAKE_CHART_VALUES="$fenced_values" KUBECONFIG_PATH="$kcfg" "$FENCE" >/dev/null 2>&1 ||
  fail "the fence must accept fenced chart values with no deployment rolled out yet"
PATH="$fakebin:$PATH" FAKE_CHART_VALUES="$fenced_values" FAKE_DEPLOYMENT_TPL="$fenced_tpl" \
  KUBECONFIG_PATH="$kcfg" "$FENCE" >/dev/null 2>&1 ||
  fail "the fence must accept fenced deployment templates"
PATH="$fakebin:$PATH" FAKE_CHART_VALUES="$fenced_values" FAKE_DEPLOYMENT_TPL="$fenced_tpl" \
  FAKE_PODS_TPL="$fenced_tpl;" KUBECONFIG_PATH="$kcfg" "$FENCE" >/dev/null 2>&1 ||
  fail "the fence must accept fenced pods"
if out="$(PATH="$fakebin:$PATH" FAKE_CHART_VALUES="$fenced_values" \
  FAKE_DEPLOYMENT_TPL='ClusterFirst||HTTP_PROXY=http://wrong:3128 ' FENCE_ROLLOUT_TIMEOUT=0 \
  KUBECONFIG_PATH="$kcfg" "$FENCE" 2>&1)"; then
  fail "the fence must refuse a pod template rolled out without the fence"
fi
grep -Fq 'runs an unfenced pod template' <<<"$out" ||
  fail "the fence must name the unfenced deployment template: ${out}"
if out="$(PATH="$fakebin:$PATH" FAKE_CHART_VALUES="$fenced_values" \
  FAKE_DEPLOYMENT_TPL="$fenced_tpl" FAKE_PODS_TPL="ClusterFirst||HTTP_PROXY=$proxy_url ;" \
  FENCE_ROLLOUT_TIMEOUT=0 KUBECONFIG_PATH="$kcfg" "$FENCE" 2>&1)"; then
  fail "the fence must refuse pods still running an unfenced template"
fi
grep -Fq 'pods on an unfenced template' <<<"$out" ||
  fail "the fence must name the unfenced pods: ${out}"
if out="$(PATH="$fakebin:$PATH" FAKE_CHART_VALUES="$fenced_values" \
  FAKE_DEPLOYMENT_ERR='Error from server (Forbidden): deployments is forbidden' \
  KUBECONFIG_PATH="$kcfg" "$FENCE" 2>&1)"; then
  fail "the fence must fail closed when it cannot read the deployment"
fi
grep -Fq 'could not read deployment' <<<"$out" ||
  fail "the fence must name the failed deployment read: ${out}"
if out="$(PATH="$fakebin:$PATH" FAKE_CHART_VALUES="$fenced_values" \
  FAKE_DEPLOYMENT_TPL="$fenced_tpl" \
  FAKE_PODS_ERR='Error from server (Forbidden): pods is forbidden' \
  KUBECONFIG_PATH="$kcfg" "$FENCE" 2>&1)"; then
  fail "the fence must fail closed when it cannot list the pods"
fi
grep -Fq 'could not list the' <<<"$out" ||
  fail "the fence must name the failed pod listing: ${out}"
out="$(PATH="$fakebin:$PATH" \
  FAKE_CHART_VALUES="${fenced_values/http:\/\/argocd-egress-proxy.argocd.svc.cluster.local:3128/http:\/\/wrong:3128}" \
  KUBECONFIG_PATH="$kcfg" "$FENCE" 2>&1)" || true
grep -Fq 'Applying the fenced bootstrap chart values' <<<"$out" ||
  fail "the fence must treat a malformed proxy value as unfenced: ${out}"
out="$(PATH="$fakebin:$PATH" \
  FAKE_CHART_VALUES="${fenced_values/- name: https_proxy/- name: HTTPS_PROXY}" \
  KUBECONFIG_PATH="$kcfg" "$FENCE" 2>&1)" || true
grep -Fq 'Applying the fenced bootstrap chart values' <<<"$out" ||
  fail "the fence must treat a duplicated proxy variable as unfenced: ${out}"
out="$(PATH="$fakebin:$PATH" FAKE_CHART_VALUES='repoServer:
  dnsPolicy: None' KUBECONFIG_PATH="$kcfg" "$FENCE" 2>&1)" || true
grep -Fq 'Applying the fenced bootstrap chart values' <<<"$out" ||
  fail "the fence must reapply the bootstrap chart values when partially unfenced: ${out}"
out="$(PATH="$fakebin:$PATH" FAKE_CHART_VALUES='' KUBECONFIG_PATH="$kcfg" "$FENCE" 2>&1)" || true
grep -Fq 'Applying the fenced bootstrap chart values' <<<"$out" ||
  fail "the fence must apply the bootstrap chart values when the CR is absent: ${out}"
rm -r "$fakebin"
rm -f "$kcfg"
remote_node="$(TALOS_CLOUD_ENV=demo bash -c '. src/scripts/env-common.sh && env_node_cidr')" || true
[ "$remote_node" = "10.200.0.12/32" ] ||
  fail "env_node_cidr must read the infra node address (got '${remote_node}')"
awk '/^env_node_cidr\(\)/,/^}/' src/scripts/env-common.sh | grep -Fq 'env_valid_cidr' ||
  fail "env_node_cidr must validate the address it derives"
grep -Fq 'node-ip: 10.200.0.12' src/platform/tofu/env/infra/cloud-init.yaml.tftpl ||
  fail "the cloud-init template must pin the node address env_node_cidr reads"
grep -Fq 'env_node_cidr' src/scripts/env-up.sh &&
  grep -Fq 'TALOS_CLOUD_NODE_CIDR="$node_cidr"' src/scripts/env-up.sh &&
  grep -Fq 'TALOS_CLOUD_EDGE_CIDR="$node_cidr"' src/scripts/env-up.sh &&
  grep -Fq 'TALOS_CLOUD_TRAEFIK_NAMESPACE=traefik' src/scripts/env-up.sh ||
  fail "env-up must pass the remote node range and traefik namespace to the fence"
rendered="$(TALOS_CLOUD_NODE_CIDR="$remote_node" TALOS_CLOUD_EDGE_CIDR="$remote_node" \
  TALOS_CLOUD_TRAEFIK_NAMESPACE=traefik \
  envsubst '$TALOS_CLOUD_CLUSTER_CIDR $TALOS_CLOUD_SERVICE_CIDR $TALOS_CLOUD_API_CIDR $TALOS_CLOUD_NODE_CIDR $TALOS_CLOUD_EDGE_CIDR $TALOS_CLOUD_DNS_FILTER_IP $TALOS_CLOUD_TRAEFIK_NAMESPACE' \
  < "$POLICY")"
grep -Fq "cidr: ${remote_node}" <<<"$rendered" &&
  grep -Fq "kubernetes.io/metadata.name: traefik" <<<"$rendered" ||
  fail "the remote fence render must admit the remote node and Traefik namespace"
for env in demo staging prod; do
  overlay="gitops/$env/manifests/argocd/argocd/kustomization.yaml"
  grep -Fq "cidr: ${remote_node}" "$overlay" &&
    grep -Fq 'value: traefik' "$overlay" ||
    fail "$env overlay must patch the fence to the remote node and traefik namespace"
done

echo "    - the argocd namespace NetworkPolicy is valid"
