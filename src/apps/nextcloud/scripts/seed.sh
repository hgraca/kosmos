#!/usr/bin/env bash
# Converges the instance: the OIDC provider, the theme, and the defaults a new
# account starts from.
#
# Everything here is idempotent and runs on every apply — the realm import is the
# only thing in this platform that runs once, and this is the counterweight to it.
# `occ` runs as www-data because Nextcloud writes with that uid: running it as
# root leaves config and data files the web server cannot touch afterwards.
set -euo pipefail

TALOS_CLOUD_NAMESPACE="${TALOS_CLOUD_NAMESPACE:-${PLATFORM_NAME:-talos-cloud}}"
PLATFORM_DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"
# A workstation reaches the cluster through the checkout's kubeconfig; the
# in-cluster Job that runs this reaches it through its ServiceAccount.
KUBECTL=(kubectl)
if [ -f .kube/config ]; then KUBECTL=(kubectl --kubeconfig ".kube/config"); fi
ISSUER="${TALOS_CLOUD_ISSUER:?TALOS_CLOUD_ISSUER must be set (see .env.dist)}"
DISCOVERY="${ISSUER%/}/.well-known/openid-configuration"
CLIENT_ID="${NEXTCLOUD_OIDC_CLIENT_ID:-nextcloud}"
CLIENT_SECRET="${NEXTCLOUD_OIDC_CLIENT_SECRET:?NEXTCLOUD_OIDC_CLIENT_SECRET must be set (see .env.dist)}"
THEME_APP="talos_cloud_theme"
BRAND="src/design-system/assets/brand"

fail() {
    echo "Nextcloud seed: $*" >&2
    exit 1
}

# shellcheck source=src/scripts/template-secrets.sh
. src/scripts/template-secrets.sh
refuse_template_secret NEXTCLOUD_OIDC_CLIENT_SECRET || exit 1
# shellcheck source=src/scripts/app-applies.sh
. src/scripts/app-applies.sh

"${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/nextcloud --timeout=600s >/dev/null ||
    fail "nextcloud did not become ready"

# Config files are mounted, and a mount reaches a running pod minutes late — long
# after this script would have used them. The deployment carries the hash of the
# config it started with, and a changed hash rolls it, the way the keycloak app
# rolls on its theme.
config_hash="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get configmap nextcloud-config -o json |
    jq -S -c '.data' | sha256sum | cut -c1-16)"
running_hash="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get deployment nextcloud \
    -o jsonpath='{.spec.template.metadata.annotations.talos-cloud-config-hash}' 2>/dev/null || true)"
if [ "$config_hash" != "$running_hash" ]; then
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" patch deployment nextcloud --type merge -p \
        "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"talos-cloud-config-hash\":\"${config_hash}\"}}}}}" >/dev/null
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" rollout status deployment/nextcloud --timeout=600s >/dev/null ||
        fail "nextcloud did not restart with its new configuration"
fi

occ() {
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i deployment/nextcloud -- \
        runuser -u www-data -- php /var/www/html/occ "$@"
}

# A list command read on a fresh boot can answer empty while the app settles;
# retry until it prints valid JSON.
occ_json() {
    local out err detail
    err="$(mktemp)"
    for _ in $(seq 1 30); do
        out="$(occ "$@" 2>"$err" || true)"
        if jq -e . >/dev/null 2>&1 <<<"$out"; then
            rm -f "$err"
            printf '%s' "$out"
            return 0
        fi
        sleep 2
    done
    detail="$(tail -n 1 "$err" 2>/dev/null || true)"
    rm -f "$err"
    fail "could not read the Nextcloud state: occ $*${detail:+: $detail}"
}

# Returns 0 when the app is enabled, so a re-apply does not print an error for
# the state it wants anyway.
app_enabled() {
    local apps
    apps="$(occ_json app:list --output=json)" || return 1
    jq -e --arg a "$1" '.enabled | has($a)' >/dev/null 2>&1 <<<"$apps"
}

echo "==> Enabling the OIDC backend, the groupware, the extensions and the theme"
for app in user_oidc files_external calendar contacts mail user_migration "$THEME_APP" eurooffice external announcementcenter notes tasks deck forms polls collectives tables cospend appointments passwords music news workflowengine groupfolders files_accesscontrol previewgenerator unroundedcorners maps drawio memories fulltextsearch files_fulltextsearch fulltextsearch_pgsql libresign whiteboard spreed; do
    # The demo carries no server for these, so they stay off there.
    if [ "${TALOS_CLOUD_ENV:-local}" = "demo" ]; then
        case "$app" in
        eurooffice | maps | drawio | whiteboard | spreed)
            echo "    skipped ${app} (no server in the demo)"
            continue
            ;;
        esac
    fi
    if app_enabled "$app"; then
        echo "    current ${app}"
    else
        occ app:enable "$app" >/dev/null || fail "could not enable ${app}"
        echo "    enabled ${app}"
    fi
done

# Nextcloud's onboarding splash carries its own ads;
# every member signs in to Talos Cloud instead.
if app_enabled firstrunwizard; then
    occ app:disable firstrunwizard >/dev/null || fail "could not disable the first-run wizard"
    echo "    disabled firstrunwizard"
fi

# Personal external mounts stay off: the drive's mount is the platform's, not a
# member-created connection to arbitrary hosts. Pin both settings rather than
# relying on the app's defaults.
occ config:app:set files_external allow_user_mounting --type=boolean --value=false >/dev/null ||
    fail "could not pin user external storage off"
occ config:app:set files_external user_mounting_backends --type=string --value="" >/dev/null ||
    fail "could not clear the user mounting backends"

echo "==> Pointing the sign-in at the platform's identity"
# `--mapping-uid=preferred_username` is deliberate: the realm's username is the
# address Talos Cloud issued, and it is the login everywhere in the platform. The
# alternative — a claim carrying the local part — would be absent for exactly the
# people who sign up, which is the flow this must not break.
occ user_oidc:provider talos-cloud \
    --clientid="$CLIENT_ID" \
    --clientsecret="$CLIENT_SECRET" \
    --discoveryuri="$DISCOVERY" \
    --mapping-uid=preferred_username \
    --mapping-display-name=name \
    --mapping-email=email \
    --mapping-groups=groups \
    --group-provisioning=1 \
    --unique-uid=0 >/dev/null || fail "could not configure the OIDC provider"

# With a single provider the login form is skipped entirely; the local password
# form stays reachable only through ?direct=1, which is the break-glass path if
# the provider is unreachable.
occ config:app:set user_oidc allow_multiple_user_backends --type=string --value=0 >/dev/null ||
    fail "could not make the provider the only door"

echo "==> Dressing the instance"
occ theming:config name "Talos" >/dev/null || fail "could not set the instance name"
occ theming:config url "https://${PLATFORM_DOMAIN}" >/dev/null || fail "could not set the instance URL"
occ theming:config slogan "The European Cloud" >/dev/null || fail "could not set the slogan"
# The palette is the token sheet's job; the theming app would only compete with
# it, so the user-facing picker that writes those colours is switched off.
occ theming:config disable-user-theming yes >/dev/null || fail "could not pin the theme"

# The theming app reads the image from the server's own filesystem, so the asset
# is streamed into the pod and applied from there.
for asset in logo:lockup/talos-cloud-logo.svg favicon:icon/favicon.svg; do
    key="${asset%%:*}"
    path="${asset#*:}"
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" exec -i deployment/nextcloud -- \
        sh -c "cat > /tmp/talos-cloud-${key}" < "${BRAND}/${path}" ||
        fail "could not copy the ${key}"
    occ theming:config "$key" "/tmp/talos-cloud-${key}" >/dev/null || fail "could not set the ${key}"
done

echo "==> Setting the dashboard layout"
# Upcoming events on the left and Important mail on the right: two columns.
occ config:app:set dashboard layout --value=calendar,mail >/dev/null ||
    fail "could not set the dashboard layout"

echo "==> Provisioning every member's Talos Cloud mail account"
# Members may add their own IMAP accounts;
# the Talos Cloud account is the platform's.
occ config:app:set mail allow_new_mail_accounts --type=boolean --value=true >/dev/null ||
    fail "could not allow members to add their own mail accounts"
mail_provisioning_host=""
mail_provisioning_imap_port=""
mail_provisioning_smtp_port=""
mail_provisioning_ssl_mode=""
mail_master_password="talos-cloud"
provision_mail=no
if smtp4dev_available; then
    provision_mail=yes
    mail_provisioning_host="smtp4dev"
    mail_provisioning_imap_port=1143
    mail_provisioning_smtp_port=1025
    mail_provisioning_ssl_mode="none"
elif inbuxa_available; then
    provision_mail=yes
    mail_provisioning_host="mail.${PLATFORM_DOMAIN}"
    mail_provisioning_imap_port=993
    mail_provisioning_smtp_port=465
    mail_provisioning_ssl_mode="ssl"
    mail_master_password="${INBUXA_MAIL_PASSWORD:-}"
    if [ -z "${mail_master_password}" ] || [[ "${mail_master_password}" == CHANGE_ME* ]]; then
        fail "INBUXA_MAIL_PASSWORD must be set for the Talos Cloud mail provisioning"
    fi
fi
if [ "${provision_mail}" = yes ]; then
    provisioning_args=(
        --provisioning-domain='*'
        --email-template='%USERID%'
        --imap-user='%USERID%'
        --imap-host="${mail_provisioning_host}"
        --imap-port="${mail_provisioning_imap_port}"
        --imap-ssl-mode="${mail_provisioning_ssl_mode}"
        --smtp-user='%USERID%'
        --smtp-host="${mail_provisioning_host}"
        --smtp-port="${mail_provisioning_smtp_port}"
        --smtp-ssl-mode="${mail_provisioning_ssl_mode}"
        --no-sieve
        --master-password
        --master-user=''
        --no-ldap-aliases
    )
    provisionings="$(occ_json mail:provisioning:list --json)"
    wildcard_count="$(jq '[.[] | select(.provisioningDomain == "*")] | length' <<<"$provisionings")" ||
        fail "could not inspect the mail provisioning configuration"
    if [ "$wildcard_count" -gt 1 ]; then
        fail "multiple wildcard mail provisioning configurations exist; refusing to pick one"
    fi
    provisioning_id="$(jq -r 'map(select(.provisioningDomain == "*")) | .[0].id // empty' <<<"$provisionings")"
    if [ -z "$provisioning_id" ]; then
        printf '%s\n' "${mail_master_password}" | occ mail:provisioning:create "${provisioning_args[@]}" >/dev/null ||
            fail "could not create the Talos Cloud mail provisioning configuration"
        echo "    configured the Talos Cloud mail provisioning"
    elif ! jq -e \
        --arg host "${mail_provisioning_host}" \
        --argjson imap_port "${mail_provisioning_imap_port}" \
        --argjson smtp_port "${mail_provisioning_smtp_port}" \
        --arg ssl_mode "${mail_provisioning_ssl_mode}" '
        map(select(.provisioningDomain == "*")) | .[0] |
        .emailTemplate == "%USERID%" and .imapUser == "%USERID%" and .smtpUser == "%USERID%" and
        .imapHost == $host and .imapPort == $imap_port and .imapSslMode == $ssl_mode and
        .smtpHost == $host and .smtpPort == $smtp_port and .smtpSslMode == $ssl_mode and
        .masterPasswordEnabled == true and .masterPassword != null and
        .sieveEnabled == false and (.masterUser // "") == "" and
        .ldapAliasesProvisioning == false' \
        <<<"$provisionings" >/dev/null 2>&1; then
        printf '%s\n' "${mail_master_password}" | occ mail:provisioning:update "$provisioning_id" "${provisioning_args[@]}" >/dev/null ||
            fail "could not update the Talos Cloud mail provisioning configuration"
        echo "    updated the Talos Cloud mail provisioning"
    fi
fi

echo "==> Setting what a new account starts from"
# One value: the bucket quota policy, which the seed and storage service apply to
# Garage buckets as well. Nextcloud's default quota keeps the local home in step;
# the mounted drive itself is bounded by its Garage bucket quota.
quotas_file="src/apps/s3-gateway/config/bucket-quotas.json"
[ -f "$quotas_file" ] || fail "missing the bucket quota policy: ${quotas_file}"
quota_bytes="$(jq -r '.default.maxSize // empty' "$quotas_file")"
if ! [[ "$quota_bytes" =~ ^[0-9]+$ ]] || [ "$quota_bytes" -le 0 ]; then
    fail "${quotas_file}: default.maxSize must be a positive number of bytes"
fi
occ config:app:set files default_quota --value="$quota_bytes" >/dev/null ||
    fail "could not set the default quota"

echo "==> Configuring the extensions"
# Group folders stay on the local volume, so their
# default quota follows the platform policy.
occ config:system:set groupfolders.quota.default --value="$quota_bytes" --type=integer >/dev/null ||
    fail "could not set the default group folder quota"

# Previews pre-generate through cron at the sizes
# the files, photos and activity apps request.
occ background:cron >/dev/null || fail "could not pin the cron background job mode"
occ config:app:set previewgenerator squareSizes --value="64 256" >/dev/null ||
    fail "could not set the square preview sizes"
occ config:app:set previewgenerator fillWidthHeightSizes --value="256 4096" >/dev/null ||
    fail "could not set the aspect-ratio preview sizes"
occ config:app:set previewgenerator widthSizes --value="" >/dev/null ||
    fail "could not skip the width previews"
occ config:app:set previewgenerator heightSizes --value="" >/dev/null ||
    fail "could not skip the height previews"
occ config:app:set previewgenerator coverWidthHeightSizes --value="" >/dev/null ||
    fail "could not skip the cover previews"
occ config:app:set previewgenerator job_disabled --value=false --type=boolean >/dev/null ||
    fail "could not keep the preview background job enabled"
occ config:app:set previewgenerator job_max_execution_time --value=300 --type=integer >/dev/null ||
    fail "could not cap the preview background job"

# Maps and Diagramming point at servers the demo does not carry.
if [ "${TALOS_CLOUD_ENV:-local}" != "demo" ]; then
    # Maps routes through the self-hosted OSRM engines: the plugin appends the
    # profile and coordinates to the same base URL for all three. The public demo
    # and the (inert in 1.8.0) MapLibre style URL stay off.
    MAPS_ROUTING="https://routing.${PLATFORM_DOMAIN}/route/v1"
    for key in osrmCarURL osrmBikeURL osrmFootURL; do
        occ config:app:set maps "$key" --value="$MAPS_ROUTING" >/dev/null ||
            fail "could not point Maps at the self-hosted routing engine"
    done
    occ config:app:set maps osrmDEMO --value=0 >/dev/null ||
        fail "could not disable the public OSRM demo server"
    occ config:app:set maps maplibreStreetStyleURL --value="" >/dev/null ||
        fail "could not leave the unused MapLibre style setting empty"

    # Diagramming frames the self-hosted editor, offline: no remote operations.
    occ config:app:set drawio DrawioUrl --value="https://drawio.${PLATFORM_DOMAIN}" >/dev/null ||
        fail "could not point Diagramming at the self-hosted editor"
    occ config:app:set drawio DrawioOffline --value=yes >/dev/null ||
        fail "could not pin the diagrams.net editor offline"
fi

echo "==> Selecting the PostgreSQL full text search platform"
# The member drive is an external S3 mount and group folders are a separate
# source; both are opt-in in the files provider and default to off.
occ fulltextsearch:configure '{"search_platform":"OCA\\FullTextSearch_PgSql\\Platform\\PostgreSQLPlatform"}' >/dev/null ||
    fail "could not select the PostgreSQL full text search platform"
occ fulltextsearch_pgsql:configure '{"language":"english"}' >/dev/null ||
    fail "could not pin the full text search language"
occ files_fulltextsearch:configure '{"files_external":1,"files_group_folders":true}' >/dev/null ||
    fail "could not index the drive and group folders in full text search"

echo "==> Pointing LibreSign at the pinned binaries and its signing CA"
# The helper binaries are baked into the image and match the signed hashes the
# app ships, so no setup command downloads anything at apply time.
occ config:app:set libresign java_path --value=/usr/share/talos-cloud/libresign/x86_64/linux/java/jdk-21.0.8+9-jre/bin/java >/dev/null ||
    fail "could not set the LibreSign Java path"
occ config:app:set libresign pdftk_path --value=/usr/share/talos-cloud/libresign/x86_64/pdftk/pdftk.jar >/dev/null ||
    fail "could not set the LibreSign PDFtk path"
occ config:app:set libresign jsignpdf_path --value=/usr/share/talos-cloud/libresign/x86_64/jsignpdf/jsignpdf-3.1.0 >/dev/null ||
    fail "could not set the LibreSign JSignPdf path"
# The root CA signs every document; regenerating it on each apply would orphan
# every signature made before.
if [ -z "$(occ config:app:get libresign rootCert 2>/dev/null || true)" ]; then
    occ libresign:configure:openssl --cn="Talos Cloud LibreSign Root CA" --o="Talos Cloud" --c="PT" >/dev/null ||
        fail "could not generate the LibreSign root certificate"
fi

# Whiteboard, Talk and the office connector are configured only where their
# app's credentials exist: the demo has none of them, and staging and prod are
# rendered from the demo overlay set, so neither do they.
has_secret() {
    "${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret "$1" >/dev/null 2>&1
}
if has_secret whiteboard-credentials; then
echo "==> Pointing Whiteboard at its collaboration server"
whiteboard_jwt_raw="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret whiteboard-credentials \
    --ignore-not-found -o jsonpath='{.data.jwt-secret}')" ||
    fail "could not read whiteboard-credentials"
[ -n "$whiteboard_jwt_raw" ] ||
    fail "whiteboard-credentials is missing; apply the whiteboard app first"
whiteboard_jwt="$(printf '%s' "$whiteboard_jwt_raw" | base64 -d)"
occ config:app:set whiteboard collabBackendUrl --value="https://whiteboard.${PLATFORM_DOMAIN}" >/dev/null ||
    fail "could not point Whiteboard at its collaboration server"
occ config:app:set whiteboard jwt_secret_key --value="$whiteboard_jwt" --sensitive >/dev/null ||
    fail "could not share Whiteboard's JWT secret"

fi
if has_secret talk-credentials; then
echo "==> Pointing Talk at its signaling server, TURN and STUN"
TALK_SIGNALING_URL="wss://signaling.${PLATFORM_DOMAIN}"
TALK_TURN_SERVER="signaling.${PLATFORM_DOMAIN}:3478"
talk_signaling_raw="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret talk-credentials \
    --ignore-not-found -o jsonpath='{.data.signaling-secret}')" ||
    fail "could not read talk-credentials"
[ -n "$talk_signaling_raw" ] ||
    fail "talk-credentials is missing; apply the talk app first"
talk_signaling_secret="$(printf '%s' "$talk_signaling_raw" | base64 -d)"
talk_turn_raw="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret talk-credentials \
    -o jsonpath='{.data.turn-secret}')" || fail "could not read the Talk TURN secret"
talk_turn_secret="$(printf '%s' "$talk_turn_raw" | base64 -d)"
signaling_list="$(occ_json talk:signaling:list --output=json)"
if ! jq -e --arg server "$TALK_SIGNALING_URL" --arg secret "$talk_signaling_secret" \
    '.secret == $secret and ((.servers // []) | map(.server)) == [$server]' \
    <<<"$signaling_list" >/dev/null 2>&1; then
    # Replace the whole configuration: a stale signaling server left from an
    # earlier setup would stay beside ours and leave client routing ambiguous.
    while IFS= read -r server; do
        [ -n "$server" ] || continue
        occ talk:signaling:delete "$server" >/dev/null ||
            fail "could not clear the stored Talk signaling server"
    done < <(jq -r '.servers[]?.server' <<<"$signaling_list" 2>/dev/null || true)
    occ talk:signaling:add "$TALK_SIGNALING_URL" "$talk_signaling_secret" >/dev/null ||
        fail "could not point Talk at the signaling server"
fi
turn_list="$(occ_json talk:turn:list --output=json)"
if ! jq -e --arg server "$TALK_TURN_SERVER" --arg secret "$talk_turn_secret" \
    'length == 1 and .[0].schemes == "turn" and .[0].server == $server and .[0].protocols == "udp" and .[0].secret == $secret' \
    <<<"$turn_list" >/dev/null 2>&1; then
    # Remove every stored TURN entry, whatever its scheme or protocols, so
    # stale transports and duplicates cannot survive the convergence.
    while IFS=$'\t' read -r schemes server protocols; do
        [ -n "$server" ] || continue
        occ talk:turn:delete "$schemes" "$server" "$protocols" >/dev/null ||
            fail "could not clear the stored Talk TURN server"
    done < <(jq -r '.[]? | [.schemes, .server, .protocols] | @tsv' <<<"$turn_list" 2>/dev/null || true)
    occ talk:turn:add turn "$TALK_TURN_SERVER" udp --secret="$talk_turn_secret" >/dev/null ||
        fail "could not point Talk at the TURN server"
fi
stun_list="$(occ_json talk:stun:list --output=json)"
if ! jq -e --arg server "$TALK_TURN_SERVER" '. == [$server]' <<<"$stun_list" >/dev/null 2>&1; then
    # The upstream default is a public host; the platform serves its own.
    while IFS= read -r server; do
        [ -n "$server" ] || continue
        occ talk:stun:delete "$server" >/dev/null ||
            fail "could not clear the stored Talk STUN server"
    done < <(jq -r '.[]?' <<<"$stun_list" 2>/dev/null || true)
    occ talk:stun:add "$TALK_TURN_SERVER" >/dev/null ||
        fail "could not point Talk at the platform's STUN server"
fi

fi
if has_secret euro-office-credentials; then
echo "==> Pointing the office connector at the document server"
# Three addresses, and none of them is the others: the browser loads the editor
# from the public host, Nextcloud checks the server through the cluster Service,
# and the server fetches and saves files through the drive's Service. Setting
# only the first is what makes an editor that never loads.
OFFICE_PUBLIC="https://office.${PLATFORM_DOMAIN}/"
OFFICE_INTERNAL="http://euro-office/"
STORAGE_INTERNAL="http://nextcloud:8080/"
office_jwt_raw="$("${KUBECTL[@]}" -n "$TALOS_CLOUD_NAMESPACE" get secret euro-office-credentials \
    --ignore-not-found -o jsonpath='{.data.jwt-secret}')" ||
    fail "could not read euro-office-credentials"
[ -n "$office_jwt_raw" ] ||
    fail "euro-office-credentials is missing; apply the euro-office app first"
office_jwt="$(printf '%s' "$office_jwt_raw" | base64 -d)"

occ config:app:set eurooffice DocumentServerUrl --value="$OFFICE_PUBLIC" >/dev/null ||
    fail "could not set the office address"
occ config:app:set eurooffice DocumentServerInternalUrl --value="$OFFICE_INTERNAL" >/dev/null ||
    fail "could not set the office's in-cluster address"
occ config:app:set eurooffice StorageUrl --value="$STORAGE_INTERNAL" >/dev/null ||
    fail "could not tell the office where the drive is"
# The same secret the document server reads, marked sensitive so `config:list`
# and the support report do not hand it out.
occ config:app:set eurooffice jwt_secret --value="$office_jwt" --sensitive >/dev/null ||
    fail "could not share the office's JWT secret"
# The header is pinned on both sides instead of relying on two defaults that
# happen to agree; a mismatch rejects every document request.
occ config:app:set eurooffice jwt_header --value=Authorization >/dev/null ||
    fail "could not set the header the JWT travels in"

# A configured address is not a working editor. The check fetches an empty
# document through StorageUrl and converts it, which is the whole chain. On a
# fresh boot the drive may not answer the office server yet; give it a minute.
check_ok=0
for _ in $(seq 1 30); do
    if check_output="$(occ eurooffice:documentserver --check 2>&1)"; then
        check_ok=1
        break
    fi
    sleep 2
done
[ "$check_ok" -eq 1 ] ||
    fail "the office document server is not reachable from the drive: ${check_output}"
fi

echo "Nextcloud is wired to ${ISSUER}"
