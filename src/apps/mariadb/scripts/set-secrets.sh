#!/usr/bin/env bash
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"

root_password="${MARIADB_ROOT_PASSWORD:-${WORDPRESS_DB_ROOT_PASSWORD:-}}"
if [ -z "$root_password" ]; then
    echo "MARIADB_ROOT_PASSWORD (or WORDPRESS_DB_ROOT_PASSWORD) must be set in .env" >&2
    exit 1
fi

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" create secret generic mariadb-root-credentials --from-literal=root-password="$root_password" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
echo "Added MariaDB root credentials as a secret"
