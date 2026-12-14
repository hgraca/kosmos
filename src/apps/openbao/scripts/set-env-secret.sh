#!/usr/bin/env bash
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"

if [ ! -f ".env" ]; then
    echo "Missing .env file" >&2
    exit 1
fi

# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_file .env || exit 1

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic openbao-env --from-env-file=".env" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added .env as OpenBao injection secret"
