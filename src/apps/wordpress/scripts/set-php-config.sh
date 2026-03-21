#!/usr/bin/env bash
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"

if [ ! -f ".ai/tmp/wordpress/php/kosmos.ini" ]; then
    echo "Missing WordPress PHP settings file at .ai/tmp/wordpress/php/kosmos.ini" >&2
    exit 1
fi

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create configmap wordpress-php-config --from-file=kosmos.ini=".ai/tmp/wordpress/php/kosmos.ini" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added WordPress PHP settings as a configmap"
