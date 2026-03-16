#!/usr/bin/env bash
set -euo pipefail

# shellcheck disable=SC1091
source .env

K3D_IMAGE="ghcr.io/k3d-io/k3d@sha256:1b65ac8f10952b43643f795a13a41be8222f465d1b7108e2594c57bdd514c09b"
KUBECONFIG_PATH="${STORAGE_PATH}/k3s/kubeconfig/config.yaml"

authentik_exec() {
  docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
    kubectl --kubeconfig /kubeconfig -n authentik exec deploy/authentik-server -- "$@"
}

nextcloud_redirect_uri="https%3A%2F%2Fnextcloud.kosmos.local%2Fapps%2Fsociallogin%2Fcustom_oidc%2Fauthentik"
forgejo_redirect_uri="https%3A%2F%2Fforgejo.kosmos.local%2Fuser%2Foauth2%2Fauthentik%2Fcallback"
openbao_redirect_uri="https%3A%2F%2Fopenbao.kosmos.local%2Fsso-callback"

if [ -z "${KOSMOS_SSO_USER:-}" ]; then
  echo "ERROR: KOSMOS_SSO_USER must be set."
  exit 1
fi

for discovery_url in \
  "https://authentik.kosmos.local/application/o/kosmos-forgejo/.well-known/openid-configuration" \
  "https://authentik.kosmos.local/application/o/kosmos-nextcloud/.well-known/openid-configuration" \
  "https://authentik.kosmos.local/application/o/kosmos-minio/.well-known/openid-configuration" \
  "https://authentik.kosmos.local/application/o/kosmos-openbao/.well-known/openid-configuration" \
  "https://authentik.kosmos.local/application/o/kosmos-wordpress/.well-known/openid-configuration"; do
  code=$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --location --connect-timeout 5 --max-time 15 "${discovery_url}")
  if [ "${code}" -ne 200 ]; then
    echo "ERROR: ${discovery_url} failed with HTTP ${code}"
    exit 1
  fi
done

FORGEJO_POD="$(docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig get pod -n forgejo -l app=forgejo -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"

if [[ -n "${FORGEJO_POD}" ]]; then
  if ! docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
    kubectl --kubeconfig /kubeconfig exec -n forgejo "${FORGEJO_POD}" -- \
    forgejo admin auth list --config /var/lib/gitea/custom/conf/app.ini | awk -F'\t' 'NR>1 && $2=="authentik"{found=1} END{exit found?0:1}'; then
    echo "ERROR: Forgejo is missing the Authentik OIDC source."
    exit 1
  fi
fi

NC_APP_POD="$(docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig get pod -n nextcloud -l app=nextcloud,role=app -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"

if [[ -n "${NC_APP_POD}" ]]; then
  if ! docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
    kubectl --kubeconfig /kubeconfig exec -n nextcloud "${NC_APP_POD}" -- \
    php occ config:app:get sociallogin custom_providers | grep -q '"name":"authentik"'; then
    echo "ERROR: Nextcloud Social Login is missing the Authentik OIDC provider."
    exit 1
  fi
fi

if ! authentik_exec ak shell -c "from authentik.core.models import User; import os,sys; sys.exit(0 if User.objects.filter(username=os.environ['KOSMOS_SSO_USER']).exists() else 1)" >/dev/null; then
  echo "ERROR: Authentik default SSO user is missing."
  exit 1
fi

if ! authentik_exec ak shell -c "from authentik.core.models import Application; import sys; sys.exit(0 if Application.objects.filter(slug='kosmos-openbao').exists() else 1)" >/dev/null; then
  echo "ERROR: Authentik OpenBao application is missing."
  exit 1
fi

if ! authentik_exec ak shell -c "from authentik.core.models import Application; import sys; sys.exit(0 if Application.objects.filter(slug='kosmos-wordpress-admin').exists() else 1)" >/dev/null; then
  echo "ERROR: Authentik WordPress Admin application is missing."
  exit 1
fi

if ! authentik_exec ak shell -c "from authentik.core.models import Application; import sys; sys.exit(0 if Application.objects.filter(slug='kosmos-wordpress').exists() else 1)" >/dev/null; then
  echo "ERROR: Authentik WordPress OIDC application is missing."
  exit 1
fi

if ! authentik_exec ak shell -c "from authentik.core.models import Application; import sys; app=Application.objects.filter(slug='kosmos-wordpress').first(); sys.exit(0 if app and app.meta_launch_url == 'https://www.kosmos.local' else 1)" >/dev/null; then
  echo "ERROR: Authentik WordPress application launch URL is not the frontpage."
  exit 1
fi

if ! authentik_exec ak shell -c "from authentik.core.models import Application; import sys; app=Application.objects.filter(slug='kosmos-wordpress-admin').first(); sys.exit(0 if app and app.meta_launch_url == 'https://www.kosmos.local/wp-admin/' else 1)" >/dev/null; then
  echo "ERROR: Authentik WordPress Admin application launch URL changed unexpectedly."
  exit 1
fi

if ! authentik_exec ak shell -c "from authentik.providers.oauth2.models import OAuth2Provider; import sys; provider=OAuth2Provider.objects.filter(name='kosmos-wordpress-provider').first(); expected='https://www.kosmos.local/wp-admin/admin-ajax.php?action=openid-connect-authorize'; uris=(provider.redirect_uris if provider else []); normalized=[(item.get('url') if isinstance(item, dict) else getattr(item, 'url', None)) for item in uris]; sys.exit(0 if provider and expected in normalized else 1)" >/dev/null; then
  echo "ERROR: Authentik WordPress OIDC provider redirect URI is missing or incorrect."
  exit 1
fi

if ! authentik_exec ak shell -c "from authentik.outposts.models import Outpost; import sys; outpost=Outpost.objects.get(name='authentik Embedded Outpost'); sys.exit(0 if outpost.providers.filter(name='kosmos-wordpress-admin-proxy-provider').exists() else 1)" >/dev/null; then
  echo "ERROR: Authentik embedded outpost is missing the WordPress proxy provider."
  exit 1
fi

WP_POD="$(docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
  kubectl --kubeconfig /kubeconfig get pod -n wordpress -l app=wordpress -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"

if [[ -n "${WP_POD}" ]]; then
  if ! docker run --rm --network host --add-host localhost2:127.0.0.1 -v "${KUBECONFIG_PATH}:/kubeconfig:ro" "${K3D_IMAGE}" \
    kubectl --kubeconfig /kubeconfig exec -n wordpress "${WP_POD}" \
    -e EXPECTED_AUTHENTIK_WORDPRESS_CLIENT_ID="${AUTHENTIK_WORDPRESS_CLIENT_ID}" -- php -r '
require "/var/www/html/wp-load.php";
require_once ABSPATH . "wp-admin/includes/plugin.php";
$settings = get_option("openid_connect_generic_settings", []);
if (!is_array($settings)) {
  fwrite(STDERR, "settings missing\n");
  exit(1);
}
if (!is_plugin_active("daggerhart-openid-connect-generic/openid-connect-generic.php")) {
  fwrite(STDERR, "plugin inactive\n");
  exit(1);
}
$expected = [
  "client_id" => (string) getenv("EXPECTED_AUTHENTIK_WORDPRESS_CLIENT_ID"),
  "endpoint_login" => "https://authentik.kosmos.local/application/o/authorize/",
  "endpoint_token" => "https://authentik.kosmos.local/application/o/token/",
  "endpoint_userinfo" => "https://authentik.kosmos.local/application/o/userinfo/",
  "issuer" => "https://authentik.kosmos.local/application/o/kosmos-wordpress/",
  "endpoint_end_session" => "https://authentik.kosmos.local/application/o/kosmos-wordpress/end-session/",
];
foreach ($expected as $key => $value) {
  if (($settings[$key] ?? "") !== $value) {
    fwrite(STDERR, "wordpress oidc mismatch: {$key}\n");
    exit(1);
  }
}
' >/dev/null; then
    echo "ERROR: WordPress OpenID Connect Generic plugin is not configured for Authentik."
    exit 1
  fi
fi

openbao_status_code=$(curl --silent --show-error --insecure --output /dev/null --write-out "%{http_code}" --connect-timeout 5 --max-time 15 "https://openbao.kosmos.local/v1/sys/health")
if [ "${openbao_status_code}" -ne 200 ]; then
  echo "ERROR: OpenBao health endpoint failed with HTTP ${openbao_status_code}"
  exit 1
fi

openbao_launch_location=$(curl --silent --show-error --insecure --head "https://openbao.kosmos.local/sso-login" | tr -d '\r' | awk 'tolower($1)=="location:"{print $2; exit}')
if [ -z "${openbao_launch_location}" ]; then
  echo "ERROR: OpenBao SSO launcher endpoint did not return a redirect location."
  exit 1
fi
if [[ "${openbao_launch_location}" != https://authentik.kosmos.local/application/o/authorize/* ]]; then
  echo "ERROR: OpenBao SSO launcher did not redirect to Authentik authorize URL."
  echo "Location: ${openbao_launch_location}"
  exit 1
fi
if [[ "${openbao_launch_location}" != *"redirect_uri=${openbao_redirect_uri}"* ]]; then
  echo "ERROR: OpenBao SSO launcher redirect_uri is not the expected callback."
  echo "Location: ${openbao_launch_location}"
  exit 1
fi

nextcloud_location=$(curl --silent --show-error --insecure --head "https://nextcloud.kosmos.local/apps/sociallogin/custom_oidc/authentik" | tr -d '\r' | awk 'tolower($1)=="location:"{print $2; exit}')
if [ -z "${nextcloud_location}" ]; then
  echo "ERROR: Nextcloud SSO endpoint did not return a redirect location."
  exit 1
fi
if [[ "${nextcloud_location}" != https://authentik.kosmos.local/application/o/authorize/* ]]; then
  echo "ERROR: Nextcloud SSO did not redirect to public Authentik authorize URL."
  echo "Location: ${nextcloud_location}"
  exit 1
fi
if [[ "${nextcloud_location}" != *"redirect_uri=${nextcloud_redirect_uri}"* ]]; then
  echo "ERROR: Nextcloud SSO redirect_uri is not the expected callback."
  echo "Location: ${nextcloud_location}"
  exit 1
fi

forgejo_location=$(curl --silent --show-error --insecure --head "https://forgejo.kosmos.local/user/oauth2/authentik" | tr -d '\r' | awk 'tolower($1)=="location:"{print $2; exit}')
if [ -z "${forgejo_location}" ]; then
  echo "ERROR: Forgejo SSO endpoint did not return a redirect location."
  exit 1
fi
if [[ "${forgejo_location}" != https://authentik.kosmos.local/application/o/authorize/* ]]; then
  echo "ERROR: Forgejo SSO did not redirect to public Authentik authorize URL."
  echo "Location: ${forgejo_location}"
  exit 1
fi
if [[ "${forgejo_location}" != *"redirect_uri=${forgejo_redirect_uri}"* ]]; then
  echo "ERROR: Forgejo SSO redirect_uri is not the expected callback."
  echo "Location: ${forgejo_location}"
  exit 1
fi

nextcloud_body=$(mktemp)
nextcloud_code=$(curl --silent --show-error --insecure --location --connect-timeout 5 --max-time 15 --output "${nextcloud_body}" --write-out "%{http_code}" "https://nextcloud.kosmos.local/apps/sociallogin/custom_oidc/authentik")
if [ "${nextcloud_code}" -ge 400 ]; then
  echo "ERROR: Nextcloud SSO login flow returned HTTP ${nextcloud_code}"
  rm -f "${nextcloud_body}"
  exit 1
fi
if grep -qi "missing, invalid, or mismatching redirection URI" "${nextcloud_body}"; then
  echo "ERROR: Nextcloud SSO flow failed with redirect_uri mismatch."
  rm -f "${nextcloud_body}"
  exit 1
fi
rm -f "${nextcloud_body}"

forgejo_body=$(mktemp)
forgejo_code=$(curl --silent --show-error --insecure --location --connect-timeout 5 --max-time 15 --output "${forgejo_body}" --write-out "%{http_code}" "https://forgejo.kosmos.local/user/oauth2/authentik")
if [ "${forgejo_code}" -ge 400 ]; then
  echo "ERROR: Forgejo SSO login flow returned HTTP ${forgejo_code}"
  rm -f "${forgejo_body}"
  exit 1
fi
if grep -qi "missing, invalid, or mismatching redirection URI" "${forgejo_body}"; then
  echo "ERROR: Forgejo SSO flow failed with redirect_uri mismatch."
  rm -f "${forgejo_body}"
  exit 1
fi
rm -f "${forgejo_body}"

minio_login_json=$(curl --silent --show-error --insecure --connect-timeout 5 --max-time 15 "https://minio.kosmos.local/api/v1/login")
minio_login_unescaped=$(printf '%s' "${minio_login_json}" | sed 's#\\/#/#g')
if ! printf '%s' "${minio_login_unescaped}" | grep -Eq '"loginStrategy":"redirect(-service-account)?"'; then
  echo "ERROR: MinIO is not exposing an SSO login strategy."
  echo "MinIO /api/v1/login payload: ${minio_login_json}"
  exit 1
fi

minio_authorize_url=$(printf '%s' "${minio_login_unescaped}" | grep -oE 'https://authentik\.kosmos\.local/application/o/authorize[^"]+' | head -n1)
if [ -z "${minio_authorize_url}" ]; then
  echo "ERROR: MinIO login payload does not include an Authentik authorize URL."
  echo "MinIO /api/v1/login payload: ${minio_login_json}"
  exit 1
fi
if [[ "${minio_authorize_url}" != *"redirect_uri=https%3A%2F%2Fminio.kosmos.local%2Foauth_callback"* ]]; then
  echo "ERROR: MinIO SSO redirect_uri is not the expected callback."
  echo "Authorize URL: ${minio_authorize_url}"
  exit 1
fi

minio_launch_location=$(curl --silent --show-error --insecure --head "https://minio.kosmos.local/sso-login" | tr -d '\r' | awk 'tolower($1)=="location:"{print $2; exit}')
if [ -z "${minio_launch_location}" ]; then
  echo "ERROR: MinIO SSO launcher endpoint did not return a redirect location."
  exit 1
fi
if [[ "${minio_launch_location}" != https://authentik.kosmos.local/application/o/authorize/* ]]; then
  echo "ERROR: MinIO SSO launcher did not redirect to Authentik authorize URL."
  echo "Location: ${minio_launch_location}"
  exit 1
fi
if [[ "${minio_launch_location}" != *"redirect_uri=https%3A%2F%2Fminio.kosmos.local%2Foauth_callback"* ]]; then
  echo "ERROR: MinIO SSO launcher redirect_uri is not the expected callback."
  echo "Location: ${minio_launch_location}"
  exit 1
fi

minio_body=$(mktemp)
minio_code=$(curl --silent --show-error --insecure --location --connect-timeout 5 --max-time 15 --output "${minio_body}" --write-out "%{http_code}" "${minio_authorize_url}")
if [ "${minio_code}" -ge 400 ]; then
  echo "ERROR: MinIO SSO login flow returned HTTP ${minio_code}"
  rm -f "${minio_body}"
  exit 1
fi
if grep -qi "missing, invalid, or mismatching redirection URI" "${minio_body}"; then
  echo "ERROR: MinIO SSO flow failed with redirect_uri mismatch."
  rm -f "${minio_body}"
  exit 1
fi
rm -f "${minio_body}"

minio_idp_resolution=$(authentik_exec getent hosts minio.kosmos.local | awk 'NR==1{print $1}')
if [ -z "${minio_idp_resolution}" ]; then
  echo "ERROR: Authentik cannot resolve minio.kosmos.local."
  exit 1
fi
if [ "${minio_idp_resolution}" = "127.0.0.2" ] || [ "${minio_idp_resolution}" = "::1" ]; then
  echo "ERROR: Authentik resolves minio.kosmos.local to loopback (${minio_idp_resolution}), which breaks MinIO SSO callback delivery."
  exit 1
fi
if ! authentik_exec python -c "import ssl,urllib.request; ctx=ssl._create_unverified_context(); r=urllib.request.urlopen('https://minio.kosmos.local', timeout=5, context=ctx); raise SystemExit(0 if r.status in (200,302,307,308) else 1)"; then
  echo "ERROR: Authentik cannot reach https://minio.kosmos.local (MinIO SSO callback target)."
  exit 1
fi

minio_sts_body=$(mktemp)
minio_sts_code=$(curl --silent --show-error --insecure --connect-timeout 5 --max-time 15 --output "${minio_sts_body}" --write-out "%{http_code}" "https://minio-api.kosmos.local/?Action=AssumeRoleWithWebIdentity&Version=2011-06-15&WebIdentityToken=invalid")
if [ "${minio_sts_code}" -lt 400 ]; then
  echo "ERROR: MinIO STS endpoint unexpectedly returned HTTP ${minio_sts_code} for invalid web identity token."
  rm -f "${minio_sts_body}"
  exit 1
fi
if grep -qi "<html" "${minio_sts_body}"; then
  echo "ERROR: MinIO STS endpoint returned HTML instead of XML (console and API routes are mixed)."
  rm -f "${minio_sts_body}"
  exit 1
fi
if ! grep -q "<Error>" "${minio_sts_body}"; then
  echo "ERROR: MinIO STS endpoint did not return expected XML error payload."
  rm -f "${minio_sts_body}"
  exit 1
fi
rm -f "${minio_sts_body}"

echo "OK: Authentik SSO bootstrap is configured for Forgejo, Nextcloud, MinIO, OpenBao, WordPress, and WordPress Admin."
