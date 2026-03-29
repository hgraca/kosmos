#!/usr/bin/env bash
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"

if [ -x "src/apps/wordpress/scripts/refresh-artifacts.sh" ]; then
    FORCE=0 src/apps/wordpress/scripts/refresh-artifacts.sh
fi

if [ ! -f "src/apps/wordpress/bootstrap/seed-wordpress.php" ]; then
    echo "Missing WordPress seed script at src/apps/wordpress/bootstrap/seed-wordpress.php" >&2
    exit 1
fi
if [ ! -f "src/apps/wordpress/bootstrap/repair-db.php" ]; then
    echo "Missing WordPress DB repair script at src/apps/wordpress/bootstrap/repair-db.php" >&2
    exit 1
fi
if [ ! -d ".ai/tmp/wordpress/bootstrap/seed-content" ]; then
    echo "Missing WordPress seed content at .ai/tmp/wordpress/bootstrap/seed-content" >&2
    exit 1
fi
if [ ! -f "src/apps/wordpress/artifacts/wp-cli.phar" ]; then
    echo "Missing WordPress artifact at src/apps/wordpress/artifacts/wp-cli.phar" >&2
    exit 1
fi
if [ ! -f "src/apps/wordpress/artifacts/saas-software-technology.0.8.8.zip" ]; then
    echo "Missing WordPress artifact at src/apps/wordpress/artifacts/saas-software-technology.0.8.8.zip" >&2
    exit 1
fi
if [ ! -f "src/apps/wordpress/artifacts/login-logout-menu.1.5.2.zip" ]; then
    echo "Missing WordPress artifact at src/apps/wordpress/artifacts/login-logout-menu.1.5.2.zip" >&2
    exit 1
fi
if [ ! -f "src/apps/wordpress/artifacts/daggerhart-openid-connect-generic.3.11.3.zip" ]; then
    echo "Missing WordPress artifact at src/apps/wordpress/artifacts/daggerhart-openid-connect-generic.3.11.3.zip" >&2
    exit 1
fi

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" rollout status statefulset/mariadb --timeout=300s >/dev/null
kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" wait --for=condition=Ready pod/mariadb-0 --timeout=180s >/dev/null

# Wait for the WordPress rollout to complete so the seed runs against the latest pod,
# which has already executed all initContainers (including fix-permissions).
kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" rollout status deployment/wordpress --timeout=300s >/dev/null

pod_name=""
for i in {1..120}; do
    pod_names="$(kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" get pods -l app.kubernetes.io/name=wordpress --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.metadata.name}{" "}{end}')"
    pod_name="${pod_names%% *}"
    if [ -n "$pod_name" ]; then
        break
    fi
    sleep 2
done
if [ -z "$pod_name" ]; then
    echo "WordPress running pod not found for seeding" >&2
    exit 1
fi

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" exec "$pod_name" -- mkdir -p /tmp/kosmos-seed

# Append the mkcert root CA to WordPress's own ca-bundle.crt so that wp_remote_post()
# (which explicitly sets CURLOPT_CAINFO to that bundle) can trust our self-signed TLS cert.
# This is idempotent: we check for the mkcert marker before appending.
MKCERT_CA_BUNDLE="/var/www/html/wp-includes/certificates/ca-bundle.crt"
MKCERT_CA_PEM="/etc/ssl/certs/mkcert-rootCA.pem"
MKCERT_MARKER="mkcert development CA"
if kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" exec "$pod_name" -- \
    grep -q "$MKCERT_MARKER" "$MKCERT_CA_BUNDLE" 2>/dev/null; then
    echo "mkcert CA already present in WordPress ca-bundle.crt (idempotent)"
else
    kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" exec "$pod_name" -- \
        sh -c "cat '$MKCERT_CA_PEM' >> '$MKCERT_CA_BUNDLE'"
    echo "Appended mkcert CA to WordPress ca-bundle.crt"
fi

kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" cp "src/apps/wordpress/bootstrap/seed-wordpress.php" "$pod_name:/tmp/kosmos-seed/seed-wordpress.php"
kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" cp "src/apps/wordpress/bootstrap/repair-db.php" "$pod_name:/tmp/kosmos-seed/repair-db.php"
kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" cp ".ai/tmp/wordpress/bootstrap/seed-content" "$pod_name:/tmp/kosmos-seed/seed-content"
kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" cp "src/apps/wordpress/artifacts" "$pod_name:/tmp/kosmos-seed/artifacts"
kubectl --kubeconfig ".kube/config" -n "$KOSMOS_NAMESPACE" exec "$pod_name" -- env     WORDPRESS_ADMIN_EMAIL="${WORDPRESS_ADMIN_EMAIL}"     WORDPRESS_ADMIN_PASSWORD="${WORDPRESS_ADMIN_PASSWORD}"     WORDPRESS_ADMIN_USER="${WORDPRESS_ADMIN_USER}"     WORDPRESS_DB_HOST="mariadb:3306"     WORDPRESS_DB_NAME="${WORDPRESS_DB_NAME}"     WORDPRESS_DB_PASSWORD="${WORDPRESS_DB_PASSWORD}"     WORDPRESS_DB_USER="${WORDPRESS_DB_USER}"     WORDPRESS_SITE_TITLE="${WORDPRESS_SITE_TITLE:-Kosmos}"     WORDPRESS_SITE_URL="https://www.kosmos.local"     bash -lc 'set -euo pipefail; wp_cli=/tmp/kosmos-seed/artifacts/wp-cli.phar; if [ ! -f "$wp_cli" ]; then printf "Missing WordPress CLI artifact at %s\n" "$wp_cli" >&2; exit 1; fi; chmod +x "$wp_cli"; wp_cmd() { php "$wp_cli" --allow-root --path=/var/www/html "$@"; }; if ! wp_cmd core is-installed >/dev/null 2>&1; then php /tmp/kosmos-seed/repair-db.php; wp_cmd core install --url="${WORDPRESS_SITE_URL}" --title="${WORDPRESS_SITE_TITLE}" --admin_user="${WORDPRESS_ADMIN_USER}" --admin_password="${WORDPRESS_ADMIN_PASSWORD}" --admin_email="${WORDPRESS_ADMIN_EMAIL}" --skip-email; fi; php /tmp/kosmos-seed/seed-wordpress.php'
