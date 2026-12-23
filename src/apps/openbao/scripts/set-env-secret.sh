#!/usr/bin/env bash
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-${PLATFORM_NAME:-kosmos}}"

merged_env="$(mktemp)"
trap 'rm -f "$merged_env"' EXIT
bash src/scripts/merge-env.sh >"$merged_env" || exit 1

# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_file "$merged_env" ".env merged over .env.dist" || exit 1

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic openbao-env --from-env-file="$merged_env" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added the merged .env environment as OpenBao injection secret"
