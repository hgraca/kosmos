#!/usr/bin/env bash
# Applies the argocd egress fence before the bootstrap writes the SOPS age key:
# the DNS filter, the allowlisted egress proxy and the namespace policies.
# The GitOps overlay re-applies the same objects with the environment's patches.
#
# Idempotent. Reads KUBECONFIG_PATH, the TALOS_CLOUD_* address ranges (local
# defaults; the remote bootstraps pass theirs) and FENCE_ROLLOUT_TIMEOUT.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
KUBECONFIG_PATH="${KUBECONFIG_PATH:-$ROOT/.kube/config}"
KUBECTL=(kubectl --kubeconfig "$KUBECONFIG_PATH")
CHART="$ROOT/src/apps/argocd/k8s/helmchart.yaml"
PROXY_URL='argocd-egress-proxy.argocd.svc.cluster.local:3128'

: "${TALOS_CLOUD_CLUSTER_CIDR:=10.42.0.0/16}"
: "${TALOS_CLOUD_SERVICE_CIDR:=10.43.0.0/16}"
: "${TALOS_CLOUD_API_CIDR:=10.43.0.1/32}"
: "${TALOS_CLOUD_NODE_CIDR:=172.31.0.0/16}"
: "${TALOS_CLOUD_EDGE_CIDR:=198.18.0.0/15}"
: "${TALOS_CLOUD_DNS_FILTER_IP:=10.43.254.53}"
: "${TALOS_CLOUD_TRAEFIK_NAMESPACE:=kube-system}"
: "${FENCE_ROLLOUT_TIMEOUT:=180}"
export TALOS_CLOUD_CLUSTER_CIDR TALOS_CLOUD_SERVICE_CIDR TALOS_CLOUD_API_CIDR \
    TALOS_CLOUD_NODE_CIDR TALOS_CLOUD_EDGE_CIDR TALOS_CLOUD_DNS_FILTER_IP \
    TALOS_CLOUD_TRAEFIK_NAMESPACE

PLACEHOLDERS='$TALOS_CLOUD_CLUSTER_CIDR $TALOS_CLOUD_SERVICE_CIDR $TALOS_CLOUD_API_CIDR $TALOS_CLOUD_NODE_CIDR $TALOS_CLOUD_EDGE_CIDR $TALOS_CLOUD_DNS_FILTER_IP $TALOS_CLOUD_TRAEFIK_NAMESPACE'

fail() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

# The bootstrap chart values are applied as-is; a moved filter address must
# reach them, or the fenced pods would query an address the Service does not hold.
chart_ip="$(awk '
  /^      dnsConfig:/ { f = 1; next }
  f && /^          - / { print $2; exit }
  f && /^      [a-z]/ { exit }
' "$CHART")"
[ "$chart_ip" = "$TALOS_CLOUD_DNS_FILTER_IP" ] ||
    fail "bootstrap chart nameserver ${chart_ip} differs from TALOS_CLOUD_DNS_FILTER_IP=${TALOS_CLOUD_DNS_FILTER_IP}"

[ -f "$KUBECONFIG_PATH" ] || fail "no kubeconfig at $KUBECONFIG_PATH"
command -v kubectl >/dev/null 2>&1 || fail "kubectl is required"
command -v envsubst >/dev/null 2>&1 || fail "envsubst is required"

section_of() { # <helm values> <top-level key>
    awk -v key="$2" '
        $0 ~ "^" key ":" { f = 1; next }
        f && /^[A-Za-z]/ { exit }
        f { print }
    ' <<<"$1"
}

fenced_section() { # <section>: each proxy variable once, NO_PROXY complete
    awk -v url="http://$PROXY_URL" -v list="HTTP_PROXY http_proxy HTTPS_PROXY https_proxy NO_PROXY no_proxy" '
        BEGIN { n = split(list, want, " "); bad = 0; seen = " " }
        /- name: (HTTP_PROXY|http_proxy|HTTPS_PROXY|https_proxy)[ \t]*$/ {
            name = $3
            if (seen ~ (" " name " ")) bad = 1
            seen = seen name " "
            if ((getline v) <= 0) { bad = 1; next }
            sub(/^[ \t]*value:[ \t]*/, "", v); gsub(/"/, "", v)
            if (v != url) bad = 1
            next
        }
        /- name: (NO_PROXY|no_proxy)[ \t]*$/ {
            name = $3
            if (seen ~ (" " name " ")) bad = 1
            seen = seen name " "
            if ((getline v) <= 0) { bad = 1; next }
            if (v !~ /10\.43\.0\.1/ || v !~ /argo-cd-repo-server/) bad = 1
            next
        }
        END {
            for (i = 1; i <= n; i++) {
                if (seen !~ (" " want[i] " ")) bad = 1
            }
            exit bad ? 1 : 0
        }
    ' <<<"$1"
}

fenced_values() { # <helm values>
    local key section
    for key in repoServer applicationSet; do
        section="$(section_of "$1" "$key")"
        grep -Fq 'dnsPolicy: None' <<<"$section" &&
            grep -Fq -- "- $TALOS_CLOUD_DNS_FILTER_IP" <<<"$section" &&
            fenced_section "$section" || return 1
    done
}

fenced_workload() { # <policy|nameserver|NAME=value ...>
    local rest="$1" item name value seen=" " wanted
    case "$rest" in
        "None|$TALOS_CLOUD_DNS_FILTER_IP|"*) ;;
        *) return 1 ;;
    esac
    rest="${rest#*|*|}"
    for item in $rest; do
        name="${item%%=*}"
        value="${item#*=}"
        case "$name" in
            HTTP_PROXY | http_proxy | HTTPS_PROXY | https_proxy)
                [[ "$seen" == *" $name "* ]] && return 1
                seen="$seen$name "
                [ "$value" = "http://$PROXY_URL" ] || return 1
                ;;
            NO_PROXY | no_proxy)
                [[ "$seen" == *" $name "* ]] && return 1
                seen="$seen$name "
                [[ "$value" == *10.43.0.1* && "$value" == *argo-cd-repo-server* ]] || return 1
                ;;
        esac
    done
    for wanted in HTTP_PROXY http_proxy HTTPS_PROXY https_proxy NO_PROXY no_proxy; do
        [[ "$seen" == *" $wanted "* ]] || return 1
    done
}

values="$("${KUBECTL[@]}" -n kube-system get helmchart.helm.cattle.io argo-cd \
    -o jsonpath='{.spec.valuesContent}' 2>/dev/null || true)"

# A new cluster, and an old one that still carries pre-fence values or no CR
# at all, get the fenced bootstrap values: the default-deny policy would
# strand a repo-server that lacks them.
if [ -z "$values" ] || ! fenced_values "$values"; then
    printf '==> Applying the fenced bootstrap chart values\n'
    "${KUBECTL[@]}" apply -f "$CHART" >/dev/null ||
        fail "could not apply the bootstrap chart values"
fi

# Wait for the chart to roll the fenced template and its pods: the policy cuts
# off anything still running unfenced.
for pair in argo-cd-repo-server:argocd-repo-server \
    argo-cd-applicationset-controller:argocd-applicationset-controller; do
    dep="${pair%%:*}"
    label="${pair#*:}"
    deadline=$(( $(date +%s) + FENCE_ROLLOUT_TIMEOUT ))
    while :; do
        if ! template="$("${KUBECTL[@]}" -n argocd get deployment "$dep" \
            -o jsonpath='{.spec.template.spec.dnsPolicy}|{.spec.template.spec.dnsConfig.nameservers[0]}|{range .spec.template.spec.containers[*].env[*]}{.name}={.value} {end}' \
            2>&1)"; then
            case "$template" in
                *NotFound* | *"not found"*) break ;; # not installed yet; starts fenced
                *) fail "could not read deployment ${dep}: ${template}" ;;
            esac
        fi
        if ! fenced_workload "$template"; then
            [ "$(date +%s)" -lt "$deadline" ] ||
                fail "$dep runs an unfenced pod template; refusing to apply the default-deny policy"
            sleep 5
            continue
        fi
        if ! pods="$("${KUBECTL[@]}" -n argocd get pods -l "app.kubernetes.io/name=$label" \
            -o jsonpath='{range .items[*]}{.spec.dnsPolicy}|{.spec.dnsConfig.nameservers[0]}|{range .spec.containers[*].env[*]}{.name}={.value} {end};{end}' \
            2>&1)"; then
            fail "could not list the ${dep} pods: ${pods}"
        fi
        unfenced=""
        rest="$pods"
        while [ -n "$rest" ]; do
            pod="${rest%%;*}"
            rest="${rest#*;}"
            if [ -n "$pod" ] && ! fenced_workload "$pod"; then
                unfenced=yes
            fi
        done
        [ -z "$unfenced" ] && break
        [ "$(date +%s)" -lt "$deadline" ] ||
            fail "$dep still has pods on an unfenced template; refusing to apply the default-deny policy"
        sleep 5
    done
done

"${KUBECTL[@]}" create namespace argocd --dry-run=client -o yaml |
    "${KUBECTL[@]}" apply -f - >/dev/null

# Filter and proxy first, policy last: the policy names both.
for manifest in dns-filter.yaml egress-proxy.yaml network-policy.yaml; do
    envsubst "$PLACEHOLDERS" < "$ROOT/src/apps/argocd/k8s/$manifest" |
        "${KUBECTL[@]}" apply -f - >/dev/null ||
        fail "could not apply the bootstrap fence manifest $manifest"
done

printf '==> Applied the argocd bootstrap fence\n'
