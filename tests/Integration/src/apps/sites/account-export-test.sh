#!/usr/bin/env bash
# The account data export: the page control, the portal queue, the seeder that
# builds the archive and the Nextcloud slice that supplies the drive export and
# the IMAP mailbox.

set -euo pipefail

fail() {
  echo "ACCOUNT EXPORT TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the account data export"

PAGE="src/apps/sites/platform/src/pages/account.astro"
SERVER="src/apps/sites/server.js"
MODULE="src/apps/sites/export.js"
UNIT="src/apps/sites/test/export.test.js"
SITES_MANIFEST="src/apps/sites/k8s/sites.yaml"
SITES_DOCKERFILE="src/apps/sites/Dockerfile"
SEEDER_SCRIPT="src/scripts/export-accounts.sh"
SEED_PLATFORM="src/scripts/seed-platform.sh"
SEEDER_DOCKERFILE="src/apps/seeder/Dockerfile"
CRONJOB="src/apps/seeder/k8s/cronjob.yaml"
NC_DOCKERFILE="src/apps/nextcloud/Dockerfile"
NC_SEED="src/apps/nextcloud/scripts/seed.sh"
NC_CHART="src/apps/nextcloud/k8s/helmchart.yaml"
MAIL_EXPORT="src/apps/nextcloud/app/export/mail_export.py"
MAIL_CONFIG="src/apps/nextcloud/app/export/mail_config.php"
MAIL_TEST="src/apps/nextcloud/app/export/test_mail_export.py"

for file in "$PAGE" "$SERVER" "$MODULE" "$UNIT" "$SITES_MANIFEST" "$SITES_DOCKERFILE" \
  "$SEEDER_SCRIPT" "$SEED_PLATFORM" "$SEEDER_DOCKERFILE" "$CRONJOB" \
  "$NC_DOCKERFILE" "$NC_SEED" "$NC_CHART" "$MAIL_EXPORT" "$MAIL_CONFIG" "$MAIL_TEST"; do
  [ -f "$file" ] || fail "missing $file"
done

echo "      - checking the account page has the control at the bottom"
if ! grep -Fq 'data-export-button' "$PAGE"; then
  fail "the account page must offer the export button"
fi
if ! grep -Fq 'Download your data' "$PAGE"; then
  fail "the export button must say what it downloads"
fi
if ! grep -Fq 'data-export-download' "$PAGE"; then
  fail "the account page must offer the ready archive for download"
fi
if ! grep -Fq "'/account/export'" "$PAGE"; then
  fail "the page must ask the portal for the export, never another host"
fi
if ! grep -Fq "href=\"/account/export/download\"" "$PAGE"; then
  fail "the download control must point at the portal download route"
fi
if ! grep -Fq 'setInterval' "$PAGE"; then
  fail "the page must poll while the archive is being prepared"
fi
if grep -Fq '<button' "$PAGE"; then
  fail "the export control must come from the Button component"
fi
panel_line="$(grep -n 'data-account-panel' "$PAGE" | head -1 | cut -d: -f1)"
second_line="$(grep -n 'data-second-factor-note' "$PAGE" | head -1 | cut -d: -f1)"
export_line="$(grep -n 'data-export-section' "$PAGE" | head -1 | cut -d: -f1)"
card_end="$(awk -v start="${export_line}" 'NR > start && /<\/Card>/ {print NR; exit}' "$PAGE")"
[ -n "${panel_line}" ] && [ -n "${second_line}" ] && [ -n "${export_line}" ] && [ -n "${card_end}" ] ||
  fail "the export section anchors are missing"
if [ "${panel_line}" -ge "${export_line}" ] || [ "${second_line}" -ge "${export_line}" ] ||
  [ "${export_line}" -ge "${card_end}" ]; then
  fail "the export section must follow the second factor inside the hidden panel"
fi
if ! grep -Fq 'data-export-section hidden' "$PAGE"; then
  fail "the export section must start hidden until the session allows it"
fi
if ! grep -Fq 'session.export === true' "$PAGE"; then
  fail "the page must show the export section only when the server enables it"
fi

echo "      - checking the portal serves the export lifecycle"
if ! grep -Fq "url.pathname === '/account/export' && req.method === 'POST'" "$SERVER"; then
  fail "the portal must accept POST /account/export"
fi
if ! grep -Fq "url.pathname === '/account/export' && req.method === 'GET'" "$SERVER"; then
  fail "the portal must answer GET /account/export"
fi
if ! grep -Fq "url.pathname === '/account/export/download' && req.method === 'GET'" "$SERVER"; then
  fail "the portal must answer GET /account/export/download"
fi
grep -Fq 'EXPORT_ON = Boolean(EXPORT_DIR) && PLATFORM_REF === '\''HEAD'\''' "$SERVER" ||
  fail "the export must be gated off on preview instances"
grep -Fq 'sessionAnswer(session, process.env.TALOS_CLOUD_ENV, EXPORT_ON, IMPORT_ON)' "$SERVER" ||
  fail "the session answer must carry the export gate"
grep -Fq 'exportDownloadToken' "$SERVER" ||
  fail "the destructive download must require a signed download token"
grep -Fq 'url.searchParams.get('\''token'\'')' "$SERVER" ||
  fail "the download route must read the token"
grep -Fq 'sameSecret(offered, token)' "$SERVER" ||
  fail "the download route must verify the token in constant time"
grep -Fq 'exportDownloadToken(slug, subject, state.requestId, state.readyAt)' "$SERVER" ||
  fail "the download token must bind the request and ready archive"
grep -Fq 'export:${slug}:${subject}:${requestId}:${readyAt}' "$SERVER" ||
  fail "the download token must bind the account subject and request"
grep -Fq "session.sub || ''" "$SERVER" ||
  fail "the export routes must scope requests by account subject"
grep -Fq 'the export could not be queued' "$SERVER" ||
  fail "a failed queue write must answer a retryable error"
for marker in "require('./export')" 'trustedWriteOrigin(req, host)' 'sessionFor(req)' 'slugFor(session.login)' \
  "content-disposition" "attachment; filename=" "claimExport"; do
  grep -Fq "$marker" "$SERVER" || fail "the portal export routes must carry $marker"
done
if grep -Fq "require('./export')" "$SERVER"; then :; else
  fail "the portal must load the shared export queue module"
fi
grep -Fq 'export.js' "$SITES_DOCKERFILE" || fail "the sites image must carry the export module"
grep -Fq 'name: EXPORT_DIR' "$SITES_MANIFEST" || fail "the sites Deployment must point at the export directory"
grep -Fq 'value: /data/export' "$SITES_MANIFEST" || fail "the sites Deployment must name /data/export"

echo "      - checking the seeder builds every part of the archive"
grep -Fq 'process_account_exports' "$SEED_PLATFORM" || fail "the seed must run the export queue"
# The pass can run past the admin token's lifetime; the token is minted again
# before the exports, or a 401 reads as a missing account in the realm.
if ! grep -Fq 'kadmin_token() {' "$SEED_PLATFORM"; then
  fail "the seed must mint the admin token through one function"
fi
renew_line="$(grep -n 'KADMIN_TOKEN="$(kadmin_token)"' "$SEED_PLATFORM" | sed -n '2p' | cut -d: -f1 || true)"
exports_line="$(grep -n '^process_account_exports$' "$SEED_PLATFORM" | tail -1 | cut -d: -f1 || true)"
[ -n "${renew_line}" ] && [ -n "${exports_line}" ] && [ "${renew_line}" -lt "${exports_line}" ] ||
  fail "the seed must renew the admin token before the exports"
grep -Fq 'export-accounts.sh' "$SEED_PLATFORM" || fail "the seed must source the export script"
grep -Fq 'export-accounts.sh' "$SEEDER_DOCKERFILE" || fail "the seeder image must copy the export script"
grep -Fq 'name: EXPORT_DIR' "$CRONJOB" || fail "the seeder CronJob must point at the export directory"
grep -Fq 'value: /data/export' "$CRONJOB" || fail "the seeder CronJob must name /data/export"
for tool in 'zip' 'unzip' 'aws-cli'; do
  grep -Fq "$tool" "$SEEDER_DOCKERFILE" || fail "the seeder image needs $tool for the archive"
done
for marker in 'export_account_json' 'account.json' 'website.bundle' 'user:export' '--types=' 'mail_config.php' \
  'mail_export.py' 'export_storage_list' 'ListKeysInfo' 'todateiso8601' \
  'export_cleanup_storage_keys' 'export_cleanup_nextcloud_tmp' 'aws --endpoint-url' 's3 sync' 'zip -q -r'; do
  grep -Fq -- "$marker" "$SEEDER_SCRIPT" || fail "the export builder must carry $marker"
done
grep -Fq 'php /usr/share/talos-cloud/export/mail_config.php "$user" > "$config"' "$SEEDER_SCRIPT" ||
  fail "the exporter must capture the config read before Python starts"
grep -Fq 'python3 /usr/share/talos-cloud/export/mail_export.py "$tmp" < "$config"' "$SEEDER_SCRIPT" ||
  fail "the exporter must run Python without a masking pipeline"
grep -Fq 'talos-cloud-export-' "$SEEDER_SCRIPT" ||
  fail "temporary storage keys must carry the exporter's own prefix"
if grep -Fq 'EXPORT_STORAGE_KEY_NAME' "$SEEDER_SCRIPT"; then
  fail "cleanup must not resolve a temporary key by its non-unique name"
fi
grep -Fq 'keys_dir' "$SEEDER_SCRIPT" ||
  fail "created temporary key IDs must be recorded for cleanup"
grep -Fq 'current_id' "$SEEDER_SCRIPT" ||
  fail "the seeder must re-check request ownership before publishing"
grep -Fq 'export_active_request_id' "$SEEDER_SCRIPT" &&
  grep -Fq 'current_active' "$SEEDER_SCRIPT" ||
  fail "the seeder must build only the newest request per slug and recheck it"
grep -Fq 'results/${request_id}.json' "$SEEDER_SCRIPT" ||
  fail "seeder results must be keyed by the immutable request id"
grep -Fq 'the account does not match the export request' "$SEEDER_SCRIPT" ||
  fail "the seeder must verify the realm subject before exporting"
grep -Fq 'belongs to a replaced account' "$SEEDER_SCRIPT" ||
  fail "a stale build must discard an archive for a replaced account"
grep -Fq 'export_budget' "$SEEDER_SCRIPT" ||
  fail "the exporter must enforce a bounded export size"
grep -Fq 'EXPORT_MAX_BYTES' "$CRONJOB" ||
  fail "the CronJob must set the export size limit"
grep -Fq 'export_archive_room' "$SEEDER_SCRIPT" ||
  fail "the archive must check shared space before publishing"
grep -Fq 'export_archive_lock' "$SEEDER_SCRIPT" &&
  grep -Fq 'exec 9>"${1}/.archive-space.lock"' "$SEEDER_SCRIPT" &&
  grep -Fq 'export_archive_lock "$(dirname "$(dirname "${archive}")")"' "$SEEDER_SCRIPT" &&
  grep -Fq 'flock 9' "$SEEDER_SCRIPT" ||
  fail "the archive's room check and copy must hold the export dir's lock the backup download shares"
# export_dir is ${EXPORT_DIR}: the lock is <export_dir>/.archive-space.lock,
# the same file backup-requests.sh opens as ${EXPORT_DIR}/.archive-space.lock.
grep -Fq 'local export_dir="${EXPORT_DIR:-}"' "$SEEDER_SCRIPT" &&
  grep -Fq 'local archive="${export_dir}/archives/${slug}-${request_id}.zip"' "$SEEDER_SCRIPT" ||
  fail "the export archive lives under ${EXPORT_DIR}/archives"
if grep -Fq 'flock -w' "$SEEDER_SCRIPT"; then
  fail "the seeder image's BusyBox flock has no -w"
fi
grep -Fq 'FROM alpine' "$SEEDER_DOCKERFILE" ||
  fail "the seeder image is Alpine, whose BusyBox provides flock"
grep -Fq 'mktemp -d "/tmp/talos-cloud-export-' "$SEEDER_SCRIPT" ||
  fail "staging must live in the bounded pod temp directory"
grep -Fq 'umask 077' "$SEEDER_SCRIPT" ||
  fail "export temp credentials and messages must be owner-only"
grep -Fq 'sizeLimit: 3Gi' "$CRONJOB" ||
  fail "the CronJob must bound its temp directory"
grep -Fq 'sharedInbox' "$MAIL_CONFIG" ||
  fail "the mail config must flag the shared local inbox"
grep -Fq "str_starts_with(\$host, 'smtp4dev.')" "$MAIL_CONFIG" ||
  fail "the shared inbox must match normalized smtp4dev aliases"
grep -Fq 'belongs_to' "$MAIL_EXPORT" ||
  fail "the mail exporter must filter the shared inbox to the member"
grep -Fq 'export_valid_login' "$SEEDER_SCRIPT" ||
  fail "the seeder must reject logins the platform cannot serve"
grep -Fq 'validExportLogin' "$SERVER" ||
  fail "the portal must reject logins the platform cannot serve"
grep -Fq 'platform-lock' src/apps/seeder/README.md ||
  fail "the seeder README must state the lease serialises export work"
account_block="$(awk '/^export_account_json\(\)/,/^}/' "$SEEDER_SCRIPT")"
if grep -Eqi 'password|credential|totp|secret' <<<"${account_block}"; then
  fail "account.json must not carry passwords, credentials, TOTP or secrets"
fi
echo "      - checking the portal and the seeder agree on the slug rule"
slug_cases=(user1 ada-lovelace ../etc a--b "$(printf 'a%.0s' $(seq 1 58))" "$(printf 'a%.0s' $(seq 1 59))")
for slug in "${slug_cases[@]}"; do
  js="$(node -e 'const {validSlug}=require("./src/apps/sites/export"); process.stdout.write(String(validSlug(process.argv[1])))' "$slug")"
  if bash -c '. src/scripts/export-accounts.sh; export_valid_slug "$1"' _ "$slug"; then sh=true; else sh=false; fi
  [ "${js}" = "${sh}" ] || fail "slug validators disagree for '${slug}' (js=${js}, sh=${sh})"
done
login_cases=(user1@talos-cloud.local ada.lovelace@talos-cloud.local a/../b@talos-cloud.local Ada@talos-cloud.local a@talos-cloud.local)
for login in "${login_cases[@]}"; do
  js="$(node -e 'const {validLogin}=require("./src/apps/sites/export"); process.stdout.write(String(validLogin(process.argv[1])))' "$login")"
  if bash -c '. src/scripts/export-accounts.sh; export_valid_login "$1"' _ "$login"; then sh=true; else sh=false; fi
  [ "${js}" = "${sh}" ] || fail "login validators disagree for '${login}' (js=${js}, sh=${sh})"
done
if grep -Eq 'nc_types=.*tables|nc_types=.*mail_account' "$SEEDER_SCRIPT"; then
  fail "the Nextcloud export must leave out tables and mail_account"
fi
if grep -Fq 'smtp4dev' "$SEEDER_SCRIPT"; then
  fail "the export must reach the mailbox over IMAP, never smtp4dev's own interface"
fi
grep -Fq 'gateway_admin() {' "$SEED_PLATFORM" ||
  fail "the seeder's storage helper must run the gateway administration call through kubectl exec"
grep -Fq 'admin-cli.js' "$SEED_PLATFORM" ||
  fail "the seeder must call the gateway's administration CLI"
grep -Fq 'export_fail "could not prepare the export directory' "$SEEDER_SCRIPT" ||
  fail "the export queue must report a missing shared volume with export_fail"
NC_POLICY="src/apps/nextcloud/k8s/network-policy.yaml"
imap_egress="$(awk 'BEGIN{RS="---"} /name:[[:space:]]*nextcloud-allow-imap-egress/ {print}' "$NC_POLICY")"
[ -n "$imap_egress" ] || fail "the Nextcloud pod needs IMAP egress for the mailbox export"
grep -Fq 'port: 143' <<<"$imap_egress" || fail "IMAP egress must allow port 143"
grep -Fq 'port: 993' <<<"$imap_egress" || fail "IMAP egress must allow port 993"
grep -Fq 'port: 1143' <<<"$imap_egress" || fail "IMAP egress must reach the local smtp4dev inbox"
grep -Fq 'app.kubernetes.io/name: smtp4dev' <<<"$imap_egress" ||
  fail "the smtp4dev egress must select the dev inbox"
grep -Fq 'ipBlock:' <<<"$imap_egress" || fail "IMAP egress must be limited to external addresses"
for cidr in TALOS_CLOUD_CLUSTER_CIDR TALOS_CLOUD_SERVICE_CIDR TALOS_CLOUD_NODE_CIDR TALOS_CLOUD_EDGE_CIDR \
  10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 127.0.0.0/8 169.254.0.0/16 100.64.0.0/10 \
  '::/0' 'fc00::/7' 'fe80::/10'; do
  grep -Fq "${cidr}" <<<"$imap_egress" || fail "IMAP egress must exclude ${cidr}"
done
grep -Fq 'claimArchive' src/apps/sites/export.js || fail "the export archive must be claimed atomically"
grep -Fq '.downloading' "$SEEDER_SCRIPT" || fail "stale claimed archives must be cleaned"
grep -Fq -- '-ge 3600' "$SEEDER_SCRIPT" ||
  fail "the cleanup must not delete an archive while it is streaming"
if ! grep -Fq 'now_ms="$(( $(date +%s) * 1000 ))"' "$SEEDER_SCRIPT"; then
  fail "the seeder must write readyAt in milliseconds, the portal's unit"
fi
GATEWAY_POLICY="src/apps/s3-gateway/k8s/network-policy.yaml"
[ -f "$GATEWAY_POLICY" ] || fail "missing $GATEWAY_POLICY"
grep -Fq 'app.kubernetes.io/name: seeder' "$GATEWAY_POLICY" ||
  fail "the gateway policy must admit the seeder's export reads"
grep -Fq 'port: 9000' "$GATEWAY_POLICY" ||
  fail "the seeder reads objects over the gateway's S3 data port"
if grep -Fq 'smtp4dev' "$MAIL_EXPORT"; then
  fail "the mail exporter must speak IMAP to whatever server the account names"
fi

echo "      - checking the Nextcloud slice is baked in"
grep -Fq 'user_migration-v10.5.0' "$NC_DOCKERFILE" || fail "the image must pin user_migration 10.5.0"
grep -Eq '^[[:space:]]*user_migration\) sha=bb06784c5c9aa5117382df61109e15b4b7d5d8c401fc741cfca258ff7c57137a' "$NC_DOCKERFILE" ||
  fail "user_migration must be pinned to its sha256 digest"
grep -Fq 'app/export/mail_config.php' "$NC_DOCKERFILE" || fail "the image must carry the mail config reader"
grep -Fq 'app/export/mail_export.py' "$NC_DOCKERFILE" || fail "the image must carry the IMAP exporter"
grep -Fq 'python3' "$NC_DOCKERFILE" || fail "the image must carry python3 for the exporter"
grep -Eq 'for app in .*user_migration' "$NC_CHART" || fail "the chart hook must copy user_migration onto the instance"
grep -Eq 'for app in .*user_migration' "$NC_SEED" || fail "the seed must enable user_migration"
if grep -Fq 'data_request' "$NC_DOCKERFILE" || grep -Fq 'data_request' "$NC_SEED"; then
  fail "data_request must not be installed: it only emails admins"
fi
grep -Fq 'Tables data is therefore not included' src/apps/nextcloud/README.md ||
  fail "the Nextcloud README must state the tables export limitation"
grep -Fq 'exclusions:' "$SEEDER_SCRIPT" && grep -Fq 'nextcloud/tables' "$SEEDER_SCRIPT" ||
  fail "the export manifest must record the nextcloud/tables exclusion and reason"
grep -Fq 'nextcloud-tables.zip' docs/legal/dsar-procedure.md &&
  grep -Fq 'occ tables:list <login>' docs/legal/dsar-procedure.md &&
  grep -Fq 'verified privacy channel' docs/legal/dsar-procedure.md ||
  fail "the DSAR procedure must document the operator tables retrieval path"
if grep -Fq 'tables:list --output=json' docs/legal/dsar-procedure.md ||
  grep -Fq 'same authenticated one-time download' docs/legal/dsar-procedure.md; then
  fail "the DSAR procedure must use the supported tables:list form and delivery route"
fi
grep -Fq 'data_request' src/apps/nextcloud/README.md || fail "the Nextcloud README must record why data_request is not used"

echo "      - checking the mail exporter reads IMAP, not smtp4dev"
grep -Fq 'imaplib' "$MAIL_EXPORT" || fail "the mail exporter must speak IMAP"
grep -Fq 'BODY.PEEK[]' "$MAIL_EXPORT" || fail "messages must be read without marking them seen"
grep -Fq 'IMAP4_SSL' "$MAIL_EXPORT" || fail "the exporter must support TLS connections"
grep -Fq 'starttls' "$MAIL_EXPORT" || fail "the exporter must support STARTTLS"
grep -Fq 'mail_accounts' "$MAIL_CONFIG" || fail "the config reader must read the member's Mail account"
grep -Fq 'ICrypto' "$MAIL_CONFIG" || fail "the config reader must decrypt the Mail account password"
grep -Fq 'oauth_access_token' "$MAIL_CONFIG" || fail "the config reader must support OAuth mail accounts"
grep -Fq 'XOAUTH2' "$MAIL_EXPORT" || fail "the mail exporter must authenticate OAuth accounts"
grep -Fq 'IMAP' "$MAIL_TEST" || fail "the mail exporter tests must cover IMAP"
grep -Fq "src/apps/nextcloud/app/export" Makefile || fail "the unit target must run the mail exporter tests"
grep -Fq 'Account data exports' src/apps/seeder/README.md || fail "the seeder README must document the exports"
grep -Fq '/account/export/download' src/apps/sites/README.md || fail "the sites README must document the export routes"

echo "      - checking export cleanup removes only expired immutable request files"
cleanup_dir="$(mktemp -d)"
mkdir -p "${cleanup_dir}/requests" "${cleanup_dir}/results" "${cleanup_dir}/archives"
old_id="$(printf 'a%.0s' $(seq 1 24))"
fresh_id="$(printf 'b%.0s' $(seq 1 24))"
printf '%s' "{\"slug\":\"user1\",\"login\":\"user1@talos-cloud.local\",\"subject\":\"sub-1\",\"requestId\":\"${old_id}\",\"status\":\"queued\",\"requestedAt\":1}" > "${cleanup_dir}/requests/user1.${old_id}.json"
printf '%s' "{\"slug\":\"user1\",\"login\":\"user1@talos-cloud.local\",\"subject\":\"sub-1\",\"requestId\":\"${fresh_id}\",\"status\":\"queued\",\"requestedAt\":1}" > "${cleanup_dir}/requests/user1.${fresh_id}.json"
printf 'zip' > "${cleanup_dir}/archives/user1-${old_id}.zip"
printf '%s' "{\"requestId\":\"${old_id}\",\"status\":\"ready\"}" > "${cleanup_dir}/results/${old_id}.json"
touch -d '2 days ago' "${cleanup_dir}/requests/user1.${old_id}.json" "${cleanup_dir}/archives/user1-${old_id}.zip" "${cleanup_dir}/results/${old_id}.json"
if ! ( . src/scripts/export-accounts.sh; export_cleanup "${cleanup_dir}" ); then
  rmdir "${cleanup_dir}/requests" "${cleanup_dir}/results" "${cleanup_dir}/archives" "${cleanup_dir}" 2>/dev/null || true
  fail "export_cleanup must run on the fixture"
fi
[ ! -e "${cleanup_dir}/requests/user1.${old_id}.json" ] &&
  [ ! -e "${cleanup_dir}/archives/user1-${old_id}.zip" ] &&
  [ ! -e "${cleanup_dir}/results/${old_id}.json" ] &&
  [ -e "${cleanup_dir}/requests/user1.${fresh_id}.json" ] || {
  rmdir "${cleanup_dir}/requests" "${cleanup_dir}/results" "${cleanup_dir}/archives" "${cleanup_dir}" 2>/dev/null || true
  fail "export cleanup must remove expired immutable files and keep fresh ones"
}
rm -f "${cleanup_dir}/requests/user1.${fresh_id}.json"
rmdir "${cleanup_dir}/requests" "${cleanup_dir}/results" "${cleanup_dir}/archives" "${cleanup_dir}" 2>/dev/null || true

echo "    - the account data export is valid"
