#!/usr/bin/env bash
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

# Validate the merged file, not the environment.
merged_env="$(mktemp)"
trap 'rm -f "$merged_env"' EXIT
bash src/scripts/merge-env.sh >"$merged_env" || exit 1
# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_file "$merged_env" ".env merged over .env.dist" || exit 1

# shellcheck source=src/scripts/wait-for-workload.sh
. src/scripts/wait-for-workload.sh
wait_for_workload "$TALOS_CLOUD_NAMESPACE" statefulset openbao || {
    echo "OpenBao statefulset did not appear" >&2
    exit 1
}

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" delete pod openbao-0 --ignore-not-found=true >/dev/null
kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" rollout status statefulset/openbao --timeout=300s >/dev/null

pod_name=""
for i in {1..120}; do
    pod_names="$(kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" get pods -l app.kubernetes.io/name=openbao --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.metadata.name}{" "}{end}')"
    pod_name="${pod_names%% *}"
    if [ -n "$pod_name" ]; then break; fi
    sleep 2
done

if [ -z "$pod_name" ]; then
    echo "OpenBao running pod not found" >&2
    exit 1
fi

status_json="$(kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" exec "$pod_name" -- sh -lc 'BAO_ADDR=http://127.0.0.1:8200 bao status -format=json 2>/dev/null || true')"
if printf '%s' "$status_json" | grep -Eq '"initialized"[[:space:]]*:[[:space:]]*false'; then
    init_json="$(kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" exec "$pod_name" -- sh -lc 'BAO_ADDR=http://127.0.0.1:8200 bao operator init -key-shares=1 -key-threshold=1 -format=json')"
    unseal_key="$(INIT_JSON="$init_json" python -c 'import json,os;print(json.loads(os.environ["INIT_JSON"])["unseal_keys_b64"][0])')"
    root_token="$(INIT_JSON="$init_json" python -c 'import json,os;print(json.loads(os.environ["INIT_JSON"])["root_token"])')"
    kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" create secret generic openbao-bootstrap --from-literal=unseal-key="$unseal_key" --from-literal=root-token="$root_token" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f - >/dev/null
    status_json='{"sealed":true}'
fi

unseal_key="$(kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" get secret openbao-bootstrap -o jsonpath='{.data.unseal-key}' 2>/dev/null | base64 -d || true)"
root_token="$(kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" get secret openbao-bootstrap -o jsonpath='{.data.root-token}' 2>/dev/null | base64 -d || true)"

if [ -z "$unseal_key" ] || [ -z "$root_token" ]; then
    echo "Missing OpenBao bootstrap credentials" >&2
    exit 1
fi

if printf '%s' "$status_json" | grep -Eq '"sealed"[[:space:]]*:[[:space:]]*true'; then
    kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" exec "$pod_name" -- sh -lc "BAO_ADDR=http://127.0.0.1:8200 bao operator unseal '$unseal_key' >/dev/null"
fi

kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" exec "$pod_name" -- sh -lc "BAO_ADDR=http://127.0.0.1:8200 BAO_TOKEN='$root_token' bao secrets list -format=json | grep -q '"kv/"' || BAO_ADDR=http://127.0.0.1:8200 BAO_TOKEN='$root_token' bao secrets enable -path=kv kv-v2 >/dev/null"
kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" cp "$merged_env" "$pod_name:/tmp/talos-cloud-openbao.env" >/dev/null
kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" exec "$pod_name" -- env BAO_ADDR=http://127.0.0.1:8200 BAO_TOKEN="$root_token" sh -lc 'set -euo pipefail; while IFS= read -r line; do case "$line" in ""|\#*) continue ;; esac; key="${line%%=*}"; value="${line#*=}"; bao kv put "kv/talos-cloud/env/$key" value="$value" >/dev/null; done < /tmp/talos-cloud-openbao.env'

existing_keys_json="$(kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" exec "$pod_name" -- env BAO_ADDR=http://127.0.0.1:8200 BAO_TOKEN="$root_token" sh -lc 'bao kv list -format=json kv/talos-cloud/env 2>/dev/null || printf "[]"')"
desired_keys_json="$(MERGED_ENV="$merged_env" python -c 'import json, os; keys=[]; f=open(os.environ["MERGED_ENV"], encoding="utf-8"); [keys.append((line.strip().split("=", 1)[0])) for line in f if line.strip() and not line.strip().startswith("#") and "=" in line]; print(json.dumps(keys))')"
stale_keys="$(EXISTING_KEYS_JSON="$existing_keys_json" DESIRED_KEYS_JSON="$desired_keys_json" python -c 'import json, os; existing=set(json.loads(os.environ.get("EXISTING_KEYS_JSON", "[]") or "[]")); desired=set(json.loads(os.environ.get("DESIRED_KEYS_JSON", "[]") or "[]")); print("\n".join(sorted(existing-desired)))')"

if [ -n "$stale_keys" ]; then
    while IFS= read -r stale_key; do
        [ -n "$stale_key" ] || continue
        kubectl --kubeconfig ".kube/config" -n "$TALOS_CLOUD_NAMESPACE" exec "$pod_name" -- env BAO_ADDR=http://127.0.0.1:8200 BAO_TOKEN="$root_token" bao kv metadata delete "kv/talos-cloud/env/$stale_key" >/dev/null || true
    done <<< "$stale_keys"
fi

echo "Loaded the merged .env environment into OpenBao and synced service injection secret"
