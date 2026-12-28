#!/usr/bin/env bash
# The cloud import: the account page card, the portal consent routes, the
# importer service, its manifests and its read-only provider scopes.

set -euo pipefail

fail() {
  echo "CLOUD IMPORT TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the cloud import"

PAGE="src/apps/sites/platform/src/pages/account.astro"
SERVER="src/apps/sites/server.js"
CORE="src/apps/sites/import.js"
WORKER="src/apps/sites/import-worker.js"
GOOGLE="src/apps/sites/import-google.js"
MICROSOFT="src/apps/sites/import-microsoft.js"
CONVERT="src/apps/sites/import-convert.js"
IMAP="src/apps/sites/import-imap.js"
NEXTCLOUD="src/apps/sites/import-nextcloud.js"
DOCKERFILE="src/apps/sites/Dockerfile"
IMPORTER_DOCKERFILE="src/apps/sites/Dockerfile.importer"
BUILD_SCRIPT="src/apps/sites/scripts/build-image.sh"
SET_SECRETS="src/apps/sites/scripts/set-secrets.sh"
IMPORTER="src/apps/sites/k8s/importer.yaml"
IMPORTER_RBAC="src/apps/sites/k8s/importer-rbac.yaml"
NETWORK_POLICY="src/apps/sites/k8s/network-policy.yaml"
SITES_MANIFEST="src/apps/sites/k8s/sites.yaml"
STORAGE="src/apps/sites/storage.js"
README="src/apps/sites/README.md"
UNIT="src/apps/sites/test/import.test.js"

for file in "$PAGE" "$SERVER" "$CORE" "$WORKER" "$GOOGLE" "$MICROSOFT" "$CONVERT" \
  "$IMAP" "$NEXTCLOUD" "$DOCKERFILE" "$IMPORTER_DOCKERFILE" "$BUILD_SCRIPT" \
  "$SET_SECRETS" "$IMPORTER" "$IMPORTER_RBAC" "$NETWORK_POLICY" "$SITES_MANIFEST" \
  "$STORAGE" "$README" "$UNIT"; do
  [ -f "$file" ] || fail "missing $file"
done

echo "      - checking the account page offers one card per provider"
grep -Fq 'data-import-card' "$PAGE" || fail "the account page must carry the import card"
grep -Fq 'Bring your data from Google or Microsoft' "$PAGE" || fail "the import card must say what it does"
grep -Fq 'data-import-start="google"' "$PAGE" || fail "the card must offer Google"
grep -Fq 'data-import-start="microsoft"' "$PAGE" || fail "the card must offer Microsoft"
grep -Fq 'href="/account/import/google/start"' "$PAGE" || fail "the Google button must start the consent route"
grep -Fq 'href="/account/import/microsoft/start"' "$PAGE" || fail "the Microsoft button must start the consent route"
grep -Fq 'session.import === true' "$PAGE" || fail "the card must show only when the server enables the import"
grep -Fq "fetch('/account/import'" "$PAGE" || fail "the page must ask the portal for the import state"
grep -Fq 'data-import-progress' "$PAGE" || fail "the card must show progress"
grep -Fq 'data-import-report' "$PAGE" || fail "the card must show the report"
grep -Fq 'importOutcomeMessages' "$PAGE" || fail "the card must explain a refused or failed consent"
grep -Fq 'setInterval' "$PAGE" || fail "the page must poll while an import is running"
grep -Fq 'hidden' "$PAGE" || fail "the import card must start hidden"
if grep -Eq '^\s*<button' "$PAGE"; then
  fail "the import controls must come from the Button component"
fi
grep -Fq 'Google Drive/' "$PAGE" || fail "the card must name where files land"
grep -Fq 'OneDrive/' "$PAGE" || fail "the card must name where Microsoft files land"

echo "      - checking the portal serves the consent lifecycle"
grep -Fq "url.pathname === '/account/import' && req.method === 'GET'" "$SERVER" ||
  fail "the portal must answer GET /account/import"
grep -Fq 'account\/import\/' "$SERVER" || fail "the portal must route per-provider start and callback"
grep -Fq '(start|callback)' "$SERVER" || fail "the import route must cover start and callback"
grep -Fq 'IMPORT_ON' "$SERVER" || fail "the import must be gated"
grep -Fq 'sessionAnswer(session, process.env.TALOS_CLOUD_ENV, EXPORT_ON, IMPORT_ON)' "$SERVER" ||
  fail "the session answer must carry the import gate"
grep -Fq 'importAuthorizeUrl' "$SERVER" || fail "the portal must build the provider consent URL"
grep -Fq 'importExchangeCode' "$SERVER" || fail "the portal must exchange the code"
grep -Fq 'queueImport' "$SERVER" || fail "the portal must queue the sealed import request"
grep -Fq 'importStateCookie' "$SERVER" || fail "the consent state must ride a signed expiring cookie"
grep -Fq "require('./import')" "$SERVER" || fail "the portal must load the import module"
grep -Fq 'Boolean(IMPORT_KEY)' "$SERVER" || fail "the import must stay off without its sealing key"
grep -Fq 'trustedWriteOrigin' "$SERVER" || fail "write origin checks must stay"
for marker in 'action: '\''import.request'\''' 'validImportSlug' 'sameSecret(state, openedState.state)' \
  "openedState.subject !== (session.sub || '')" 'spentState'; do
  grep -Fq "$marker" "$SERVER" || fail "the import routes must carry $marker"
done
grep -Fq 'removalPending(session)' "$SERVER" || fail "an import must not start while removal is pending"
count_removal="$(grep -c 'removalPending(session)' "$SERVER" || true)"
[ "$count_removal" -ge 2 ] || fail "the callback must re-check removal after the exchange"
grep -Fq 'deletionTombstoned' "$SERVER" || fail "a deleted tombstone must not start a new import"
grep -Fq 'deletionTombstoned' src/apps/sites/deletion.js || fail "the tombstone check must exist"
grep -Fq "url.pathname === '/account/import' && req.method === 'GET'" "$SERVER" ||
  fail "the status route must exist"
grep -Fq 'import: Boolean(importOn)' "$SERVER" || fail "the session answer must report the import flag"

echo "      - checking the provider scopes are read-only"
grep -Fq 'drive.readonly' "$CORE" || fail "Google must request drive.readonly"
grep -Fq 'gmail.readonly' "$CORE" || fail "Google must request gmail.readonly"
grep -Fq 'calendar.readonly' "$CORE" || fail "Google must request calendar.readonly"
grep -Fq 'contacts.readonly' "$CORE" || fail "Google must request contacts.readonly"
grep -Fq 'Files.Read' "$CORE" || fail "Microsoft must request Files.Read"
grep -Fq 'Mail.Read' "$CORE" || fail "Microsoft must request Mail.Read"
grep -Fq 'Calendars.Read' "$CORE" || fail "Microsoft must request Calendars.Read"
grep -Fq 'Contacts.Read' "$CORE" || fail "Microsoft must request Contacts.Read"
grep -Fq 'User.Read' "$CORE" || fail "Microsoft must request User.Read for the calendar owner lookup"
grep -Fq 'offline_access' "$CORE" || fail "Microsoft must request offline_access for refresh"
if grep -Eq 'drive\.file|gmail\.modify|gmail\.send|Files\.ReadWrite|Mail\.ReadWrite|Calendars\.ReadWrite|Contacts\.ReadWrite' "$CORE" "$GOOGLE" "$MICROSOFT"; then
  fail "the import must never request a write scope"
fi
if grep -Fq 'photoslibrary' "$CORE" "$GOOGLE"; then
  fail "Google Photos is out of scope and must not be requested"
fi

echo "      - checking the importer copies files, mail and groupware"
grep -Fq 'Google Drive' "$GOOGLE" || fail "Google files must land under Google Drive/"
grep -Fq 'OneDrive' "$MICROSOFT" || fail "Microsoft files must land under OneDrive/"
grep -Fq 'Google/${' "$GOOGLE" || fail "Google mail folders must sit under Google/"
grep -Fq 'Outlook/' "$MICROSOFT" || fail "Microsoft mail folders must sit under Outlook/"
grep -Fq 'SYSTEM_FOLDER_IDS' "$GOOGLE" || fail "Google mail must skip system views, spam and trash"
grep -Fq 'recurrenceLines' "$GOOGLE" || fail "Google events must keep their recurrence"
grep -Fq 'recurrenceLines' "$MICROSOFT" || fail "Outlook events must keep their recurrence"
grep -Fq 'GRAPH_ORDINALS' "$MICROSOFT" || fail "Outlook ordinal recurrence indexes must map to numbers"
grep -Fq 'remoteItem' "$MICROSOFT" || fail "Outlook shared remote items must be excluded"
grep -Fq 'nextPageToken' "$GOOGLE" || fail "Google mail must page one bounded page at a time"
grep -Fq 'format=metadata' "$GOOGLE" || fail "Google must check message size before fetching it"
grep -Fq 'maxMessageBytes' "$GOOGLE" || fail "Google must cap each message"
grep -Fq 'maxMessageBytes' "$MICROSOFT" || fail "Microsoft must cap each message"
grep -Fq 'receivedDateTime,size' "$MICROSOFT" || fail "Microsoft must read message sizes before fetching"
grep -Fq 'nextPageToken' "$MICROSOFT" || fail "Outlook mail must page one bounded page at a time"
grep -Fq 'internalDate' "$GOOGLE" || fail "Google messages must carry their source date"
grep -Fq 'let unique =' "$GOOGLE" || fail "colliding Drive names must get a stable suffix"
grep -Fq 'entries.sort(' "$GOOGLE" || fail "collision naming must be deterministic"
grep -Fq 'folderPaths' "$GOOGLE" || fail "duplicate sibling folders must keep distinct paths"
grep -Fq 'const ordered = ' "$GOOGLE" || fail "folder paths must be built in stable id order"
grep -Fq 'failed: true' "$GOOGLE" || fail "a failed message fetch must be reported, not skipped"
grep -Fq 'failed: true' "$MICROSOFT" || fail "a failed Outlook message fetch must be reported"
grep -Fq 'receivedDateTime' "$MICROSOFT" || fail "Outlook messages must carry their source date"
grep -Fq 'SKIP_WELL_KNOWN' "$MICROSOFT" || fail "Microsoft mail must skip junk and deleted items"
grep -Fq 'application/vnd.oasis.opendocument.text' "$GOOGLE" || fail "Google documents must export as ODF"
grep -Fq 'application/vnd.oasis.opendocument.spreadsheet' "$GOOGLE" || fail "Google sheets must export as ODF"
grep -Fq 'application/vnd.oasis.opendocument.presentation' "$GOOGLE" || fail "Google slides must export as ODF"
grep -Fq "'--headless'" "$CONVERT" || fail "conversion must run LibreOffice headless"
grep -Fq 'converted' "$CONVERT" || fail "conversion must report whether it converted"
grep -Fq 'CREATE' "$IMAP" || fail "the IMAP destination must create folders"
grep -Fq 'APPEND' "$IMAP" || fail "the IMAP destination must append messages"
grep -Fq 'user:auth-tokens:add' "$NEXTCLOUD" || fail "the Nextcloud app password must be minted through occ"
grep -Fq 'user:auth-tokens:delete' "$NEXTCLOUD" || fail "the Nextcloud app password must be revoked"
grep -Fq 'CalDAV' "$NEXTCLOUD" "$README" || fail "events must land over CalDAV"
grep -Fq 'PROPFIND' "$NEXTCLOUD" || fail "the default collections must be discovered by PROPFIND"
grep -Fq 'calendars/' "$NEXTCLOUD" || fail "the CalDAV calendar collection must be addressed"
grep -Fq 'addressbooks/users/' "$NEXTCLOUD" || fail "the CardDAV address book must be addressed"

echo "      - checking quota, idempotency, report and token discard"
grep -Fq 'does not fit the free space in your drive' "$WORKER" || fail "an import over quota must be refused before starting"
grep -Fq 'remaining' "$WORKER" || fail "the quota pre-check must use the remaining quota"
grep -Fq 'quota' "$WORKER" || fail "the running cap must be reported"
grep -Fq 'core.discardTokens' "$WORKER" || fail "the provider token must be discarded when opened"
grep -Fq 'mintBucketCredentials' "$WORKER" || fail "the importer must ask the storage service for a temporary key"
grep -Fq 'import-credential' "$WORKER" || fail "the temporary key route must be addressed"
grep -Fq 'releaseBucketCredentials' "$WORKER" || fail "the temporary key must be deleted when the job ends"
grep -Fq 'safeDestinationPath' "$WORKER" || fail "provider paths must not escape the drive"
grep -Fq 'maxFileBytes' "$WORKER" || fail "the importer must cap one buffered file"
grep -Fq 'file too large' "$WORKER" || fail "an oversized file must be skipped and reported"
grep -Fq 'mail:${folder.id}' "$WORKER" || fail "mail markers must be folder-scoped"
grep -Fq 'discardTerminalTokens' "$WORKER" || fail "a crash-left token must be swept"
grep -Fq 'creditOf' "$WORKER" || fail "a replaced object must free its old size in quota checks"
grep -Fq 'pageToken' "$WORKER" || fail "mail must be paged through the provider"
grep -Fq 'message.date' "$WORKER" || fail "APPEND must carry the source message date"
grep -Fq 'stopIfCancelled' "$WORKER" || fail "a running worker must stop on cancellation"
grep -Fq 'expectedDestination' "$WORKER" || fail "quota credit must match the landing path"
grep -Fq 'previous.path !== destination' "$WORKER" || fail "a renamed file must delete its old object"
grep -Fq 'old copy could not be deleted' "$WORKER" || fail "a failed old-object delete must keep the map for retry"
grep -Fq 'readLimitedBody' "$GOOGLE" || fail "Google downloads must enforce the cap while streaming"
grep -Fq 'readLimitedBody' "$MICROSOFT" || fail "Microsoft downloads must enforce the cap while streaming"
grep -Fq 'budgetBytes' "$GOOGLE" || fail "Google mail pages must be byte-budgeted"
grep -Fq 'budgetBytes' "$MICROSOFT" || fail "Microsoft mail pages must be byte-budgeted"
grep -Fq 'maxBytes' "$CONVERT" || fail "converted output must be capped before it is read"
grep -Fq 'O_NOFOLLOW' "$CONVERT" || fail "converted output must not be read through a symlink"
grep -Fq 'x-import-capability' "$WORKER" || fail "the temp key mint/delete must carry the capability"
grep -Fq 'x-import-request' "$WORKER" || fail "the usage read must carry the request id"
grep -Fq 'talos-import-${request.requestId}-${crypto.randomBytes(4)' "$WORKER" ||
  fail "the app password name must be unique per attempt"
grep -Fq 'skipping app password revoke' "$WORKER" || fail "a stale worker must not revoke the new attempt's token"
grep -Fq 'revokeJobTokens' "$WORKER" || fail "stale job app passwords must be swept"
grep -Fq 'JOB_TOKEN_NAME' "$NEXTCLOUD" || fail "the sweep must match only job-shaped token names"
grep -Fq 'execFile' "$NEXTCLOUD" || fail "kubectl must not block the worker event loop"
grep -Fq 'async function mintAppPassword' "$NEXTCLOUD" || fail "the occ calls must be async"
grep -Fq "createHash('sha256')" "$NEXTCLOUD" || fail "DAV resource names must carry a UID digest"
grep -Fq 'cleanup:storage:' "$WORKER" || fail "a failed temp-key delete must be retried"
grep -Fq 'message.oversized' "$WORKER" || fail "an oversized mail message must be skipped and reported"
grep -Fq 'prepare:' "$WORKER" || fail "finish must clean the request before the terminal status"
grep -Fq 'another worker now owns this job' "$WORKER" || fail "a fenced worker must stop writing"
grep -Fq 'const FENCED' "$WORKER" || fail "a lost lease must abort the job"
count_owns="$(grep -c 'core.owns(config.dir, request.requestId, owner)' "$WORKER" || true)"
[ "$count_owns" -ge 6 ] || fail "every external write must check ownership first"
grep -Fq 'TLS is required for a real IMAP server' "$WORKER" || fail "plaintext IMAP must be refused outside smtp4dev"
grep -Fq "config.imap.host === 'smtp4dev' && config.imap.shared" "$WORKER" ||
  fail "plaintext IMAP must require the dev-inbox flag too"
grep -Fq 'setInterval(' "$WORKER" || fail "a heartbeat must keep the lease during long calls"
grep -Fq 'uniqueDestination' "$WORKER" || fail "converted names must get collision-free paths"
grep -Fq 'objectExists' "$WORKER" || fail "the worker must probe existing objects before PUT"
grep -Fq 'destination check failed' "$WORKER" || fail "a failed probe must skip rather than overwrite"
grep -Fq 'no free destination' "$WORKER" || fail "an exhausted candidate search must skip"
grep -Fq 'knownBefore.etag === etag' "$WORKER" || fail "only our recorded object may be replaced"
grep -Fq 'etagOf' "$WORKER" || fail "the uploaded object ETag must be recorded"
grep -Fq 'cleanup:capability:' "$WORKER" || fail "a failed capability revoke must be retried"
grep -Fq 'shared mailbox login is only allowed for the dev inbox' "$WORKER" ||
  fail "shared login mode must be refused on a real host"
grep -Fq 'revokeCapability' "$WORKER" || fail "the worker must revoke its capability at completion"
grep -Fq 'cleanupPending' "$WORKER" || fail "a cleanup pending must keep the capability valid"
grep -Fq 'cleanup:old:' "$WORKER" || fail "an old path that failed to delete must be retried separately"
grep -Fq 'convertViaService' "$WORKER" || fail "conversion must run through the sidecar when configured"
grep -Fq 'claimedByAnother' "$WORKER" || fail "a moved file must not delete another item's new path"
grep -Fq 'const destinationOf' "$WORKER" || fail "the unchanged check must include the planned path"
grep -Fq 'message.failed' "$WORKER" || fail "a failed message must be reported as skipped"
grep -Fq 'const beat =' "$WORKER" || fail "long phases must heartbeat the lease"
grep -Fq 'heartbeatActive' "$WORKER" || fail "the heartbeat must run until cleanup and status finish"
grep -Fq 'probeEtag !== previous.etag' "$WORKER" || fail "an edited old object must not be deleted"
grep -Fq 'shouldContinue' "$WORKER" || fail "the token sweep must stop when the lease is lost"
grep -Fq 'skipping capability revoke' "$WORKER" || fail "a stale worker must not revoke the replacement's capability"
count_delete_owns="$(grep -c 'core.owns(config.dir, request.requestId, owner)' "$WORKER" || true)"
[ "$count_delete_owns" -ge 8 ] || fail "each object delete must recheck ownership first"
grep -Fq 'uidOf(' "$WORKER" || fail "DAV resource names must use the source UID"
grep -Fq 'import-${String((request && request.requestId)' "$WORKER" || fail "the temp key name must carry the job id"
grep -Fq 'maxBytes: maxFileBytes' "$WORKER" || fail "downloads and conversions must be capped"
grep -Fq 'per-member mailbox credentials are required' "$WORKER" || fail "a shared login must not import member mail"
grep -Fq '!config.imap.shared && config.imap.user' "$WORKER" ||
  fail "a real server without a shared login must use the member login"
grep -Fq 'IMPORT_IMAP_SHARED' "$WORKER" || fail "the shared-login flag must be read from the environment"
grep -Fq 'IMPORT_CONVERTER_URL' "$WORKER" || fail "the converter sidecar URL must be configurable"
grep -Fq 'aes-256-gcm' "$CORE" || fail "sealed tokens must be authenticated encryption"
grep -Fq 'markCancelled' "$CORE" || fail "account removal must be able to cancel an import"
grep -Fq 'importCapability' "$CORE" || fail "a request capability must bind storage keys to member and job"
grep -Fq 'capabilityValid' "$CORE" || fail "the capability must carry and check an expiry"
grep -Fq 'stored.owner !== owner' "$CORE" || fail "a worker must be fenced from another owner's writes"
grep -Fq 'lockOwnerOf' "$CORE" || fail "the held lock must be the authoritative owner"
grep -Fq 'function owns(' "$CORE" || fail "ownership must be checkable before side effects"
grep -Fq 'typeof prepare ===' "$CORE" || fail "finish must run prepare before the terminal status"
grep -Fq 'lockOwner === String(owner)' "$CORE" || fail "a fenced worker must not release the new lock"
grep -Fq 'delete body.capability' "$CORE" || fail "a terminal request must erase its capability"
grep -Fq 'fs.utimesSync(lock' "$CORE" || fail "a status beat must refresh the claim lease"
grep -Fq 'onDisk.requestId !== request.requestId' "$CORE" || fail "claim must revalidate the request on disk"
grep -Fq 'isCancelled(dir, request.slug)' "$CORE" || fail "claim must revalidate the cancellation marker"
grep -Fq 'isCancelled' "$CORE" || fail "a cancelled slug must be checked by the queue and worker"
grep -Fq 'mail:' "$WORKER" || fail "appended mail must be mapped for idempotent re-runs"
grep -Fq 'core.saveMap' "$WORKER" || fail "the idempotent map must be saved"
grep -Fq 'conversionFailures' "$WORKER" || fail "conversion failures must be reported"
grep -Fq 'core.finish' "$WORKER" || fail "the job must finish with a status and report"
grep -Fq 'notify' "$WORKER" || fail "the importer must send the completion mail"
grep -Fq 'revokeAppPassword' "$WORKER" || fail "the app password must be revoked when the job ends"
grep -Fq 'mintAppPassword' "$WORKER" || fail "the app password must be minted for the job"
grep -Fq 'connectImap' "$WORKER" || fail "mail must go through the IMAP destination"
grep -Fq 'IMPORT_IMAP_HOST' "$WORKER" || fail "the IMAP endpoint must be configurable"
grep -Fq 'NEXTCLOUD_URL' "$WORKER" || fail "the Nextcloud endpoint must be configurable"
grep -Fq '/healthz' "$WORKER" || fail "the importer must expose a health probe"

echo "      - checking the images, manifests and secrets"
grep -Fq 'import.js' "$DOCKERFILE" || fail "the sites image must carry the import module"
grep -Fq 'import-worker.js' "$DOCKERFILE" || fail "the sites image must carry the importer module"
grep -Fq 'import.js' "$IMPORTER_DOCKERFILE" || fail "the importer image must carry the import module"
grep -Fq 'import-worker.js' "$IMPORTER_DOCKERFILE" || fail "the importer image must carry the importer entry"
grep -Fq 'libreoffice' "$IMPORTER_DOCKERFILE" || fail "the importer image must carry LibreOffice"
grep -Fq 'kubectl' "$IMPORTER_DOCKERFILE" || fail "the importer image must carry kubectl"
grep -Fq 'Dockerfile.importer' "$BUILD_SCRIPT" || fail "the build script must build the importer image"
grep -Fq 'talos-cloud-importer' "$BUILD_SCRIPT" || fail "the build script must name the importer image"

grep -Fq 'name: sites-importer' "$IMPORTER" || fail "the importer Deployment must exist"
grep -Fq 'talos-cloud-importer:local' "$IMPORTER" || fail "the importer Deployment must run the importer image"
grep -Fq 'node", "import-worker.js' "$IMPORTER" || fail "the importer Deployment must run the worker"
grep -Fq 'value: /data/import' "$IMPORTER" || fail "the importer must drain /data/import"
grep -Fq 'value: /data' "$IMPORTER" || fail "the importer must mount the shared volume"
grep -Fq 'claimName: sites-data-pvc' "$IMPORTER" || fail "the importer must share the sites volume"
grep -Fq 'name: IMPORT_KEY' "$IMPORTER" || fail "the importer must read the sealing key"
grep -Fq 'name: IMPORT_CLIENTS' "$IMPORTER" || fail "the importer must read the provider clients"
grep -Fq 'name: IMPORT_IMAP_HOST' "$IMPORTER" || fail "the importer must read the IMAP endpoint"
grep -Fq 'name: IMPORT_MAX_FILE_BYTES' "$IMPORTER" || fail "the importer must read the per-file cap"
grep -Fq 'automountServiceAccountToken: false' "$IMPORTER" || fail "the pod must not automount the ServiceAccount token"
grep -Fq 'import-converter.js' "$IMPORTER_DOCKERFILE" || fail "the importer image must carry the converter entrypoint"
grep -Fq 'sites-importer-converter' "$IMPORTER" || fail "the importer must call the converter pod"
CONVERTER="src/apps/sites/k8s/importer-converter.yaml"
[ -f "$CONVERTER" ] || fail "missing $CONVERTER"
grep -Fq 'name: sites-importer-converter' "$CONVERTER" || fail "the converter Deployment must exist"
grep -Fq 'automountServiceAccountToken: false' "$CONVERTER" || fail "the converter holds no ServiceAccount token"
grep -Fq 'import-converter.js' "$CONVERTER" || fail "the converter Deployment must run the converter"
grep -Fq 'subPath: import/convert' "$CONVERTER" || fail "the converter must mount only its scratch directory"
grep -Fq 'prepare-convert-dir' "$CONVERTER" || fail "the converter scratch directory must be prepared"
grep -Fq 'name: sites-importer-converter' "$NETWORK_POLICY" || fail "the converter needs its own policy"
if awk '/^  name: sites-importer-converter/,0' "$NETWORK_POLICY" | grep -Fq 'ipBlock'; then
  fail "the converter must have no egress at all"
fi
grep -Fq 'importer-converter.yaml' gitops/demo/manifests/talos-cloud/sites/kustomization.yaml ||
  fail "the demo overlay must deploy the converter"
grep -Fq 'fix-state-permissions' src/apps/sites/k8s/storage-service.yaml ||
  fail "the storage state volume needs an ownership init container"
grep -Fq 'name: sa-token' "$IMPORTER" || fail "the importer must mount a projected token explicitly"
grep -Fq 'IMPORT_CONVERTER_URL' "$IMPORTER" || fail "the importer must point at the converter sidecar"
grep -Fq 'import-converter.js' "$IMPORTER_DOCKERFILE" || fail "the importer image must carry the converter entrypoint"
grep -Fq 'subPath: import' "$IMPORTER" || fail "the importer must mount only the import subtree"
grep -Fq 'prepare-import-dir' "$IMPORTER" || fail "an init container must create the import subtree"
grep -Fq 'name: IMPORT_IMAP_SECURE' "$IMPORTER" || fail "the importer must read the IMAP TLS setting"
grep -Fq 'name: IMPORT_IMAP_SHARED' "$IMPORTER" || fail "the importer must read the shared-login flag"
grep -Fq 'name: IMPORT_IMAP_USER' "$IMPORTER" || fail "the importer must read the IMAP login"
grep -Fq 'STORAGE_S3_URL' "$IMPORTER" || fail "the importer must reach the S3 gateway"
grep -Fq 'STORAGE_TOKEN' "$IMPORTER" || fail "the importer must read the storage service token"
grep -Fq 'NEXTCLOUD_URL' "$IMPORTER" || fail "the importer must reach Nextcloud"
grep -Fq 'serviceAccountName: sites-importer' "$IMPORTER" || fail "the importer must run as its own service account"
grep -Fq 'containerPort: 8093' "$IMPORTER" || fail "the importer must listen on 8093"
grep -Fq 'sizeLimit' "$IMPORTER" || fail "the importer's scratch volume must be size-limited"

grep -Fq 'name: sites-importer' "$IMPORTER_RBAC" || fail "the importer RBAC must exist"
grep -Fq 'pods/exec' "$IMPORTER_RBAC" || fail "the importer mints the app password by exec"
grep -Fq 'resourceNames: ["nextcloud"]' "$IMPORTER_RBAC" || fail "the importer must resolve only the nextcloud Deployment"
grep -Fq 'deployments' "$IMPORTER_RBAC" || fail "the importer must read the nextcloud Deployment"
if grep -Fq 'resources: ["secrets"]' "$IMPORTER_RBAC"; then
  fail "the importer must not read Secrets: the storage service mints its key"
fi
grep -Fq 'import-credential' "$STORAGE" || fail "the storage service must offer the importer a temporary key"
grep -Fq 'createImportCredential' "$STORAGE" || fail "the temporary key route must mint a short-lived credential"
grep -Fq 'IMPORT_TOKEN' "$STORAGE" || fail "the storage service must take the narrower import bearer"
grep -Fq 'importerAccess' "$STORAGE" || fail "the narrower bearer must be limited to import routes"
grep -Fq 'onlyImport' "$STORAGE" || fail "the narrower bearer must only delete import keys"
grep -Fq 'read: false, write: true' "$STORAGE" || fail "the temporary import key must be write-only"
grep -Fq 'this request has no capability for account usage' "$STORAGE" ||
  fail "the importer's usage read must be capability-bound"
grep -Fq 'startsWith(`import-${String(requestId' "$STORAGE" ||
  fail "import key deletion must prove provenance from the job-bound label"
grep -Fq 'capabilityMatches' "$STORAGE" || fail "import mint and delete must verify the capability"
grep -Fq 'serialiseCapability' "$STORAGE" || fail "mint and revoke must serialize per capability"
grep -Fq 'revokedCapabilities' "$STORAGE" || fail "a finished job must be able to revoke its capability"
grep -Fq 'loadRevokedCapabilities' "$STORAGE" || fail "revocations must persist across a storage restart"
grep -Fq 'saveRevokedCapabilities' "$STORAGE" || fail "revocations must be written to the state volume"
grep -Fq 'answer.status === 404' "$STORAGE" || fail "only a 404 may prove an object absent"
grep -Fq 'STATE_DIR' src/apps/sites/k8s/storage-service.yaml || fail "the storage service needs its state volume"
grep -Fq 'sites-storage-state-pvc' src/apps/sites/k8s/storage-service.yaml || fail "the state volume must be mounted"
grep -Fq 'sites-storage-state-pv' src/apps/sites/k8s/storage.yaml || fail "the state volume must exist"
grep -Fq 'sites-storage-state-pv' gitops/demo/manifests/talos-cloud/sites/kustomization.yaml ||
  fail "the demo overlay must place the storage state volume"
grep -Fq 'import-capability' "$STORAGE" || fail "the capability revoke route must exist"
grep -Fq 'import-exists' "$STORAGE" || fail "the storage service must answer object-exists probes"
grep -Fq 'async function objectExists' "$STORAGE" || fail "the exists probe must mint an ephemeral read key"
grep -Fq 'validImportKey' "$STORAGE" || fail "import destinations need their own key validation"
grep -Fq 'etag' "$STORAGE" || fail "the exists probe must return the object ETag"
grep -Fq 'is not valid JSON' "$STORAGE" || fail "a malformed revocation file must not start empty"
grep -Fq 'could not be persisted' "$STORAGE" || fail "a failed revocation persist must be reported"
grep -Fq 'validImportKey' src/apps/sites/k8s/storage.yaml 2>/dev/null || true
grep -Fq 'capabilityValid' "$STORAGE" || fail "the storage service must reject expired capabilities"
grep -Fq 'name.startsWith(`import-${requestId}-`)' "$STORAGE" || fail "the minted key name must carry the job id"
grep -Fq 'startsWith(`import-${String(requestId' "$STORAGE" || fail "deletion must bind to the job's own key"
grep -Fq "name.startsWith('import-')" "$STORAGE" || fail "members must not take the import- credential prefix"
grep -Fq 'IMPORT_CAPABILITY_KEY' "$STORAGE" || fail "the storage service must read the capability key"
grep -Fq 'IMPORT_CAPABILITY_KEY' src/apps/sites/k8s/storage-service.yaml ||
  fail "the storage service must receive the capability key"
grep -Fq 'IMPORT_CAPABILITY_KEY' src/apps/sites/k8s/sites.yaml ||
  fail "the portal must receive the capability key"
grep -Fq 'key: import-token' src/apps/sites/k8s/storage-service.yaml ||
  fail "the storage service must read the import bearer"
grep -Fq 'key: import-token' "$IMPORTER" || fail "the importer must use the narrower bearer"
grep -Fq 'name: sites-importer' "$NETWORK_POLICY" || fail "the importer must have a network policy"
grep -Fq 'sites-importer' "$NETWORK_POLICY" || fail "the importer policy must exist"
if awk '/name: sites-importer/,0' "$NETWORK_POLICY" | grep -Fq 'policyTypes:' &&
  ! awk '/name: sites-importer/,0' "$NETWORK_POLICY" | grep -Fq -- '- Egress'; then
  fail "the importer network policy must isolate egress"
fi
grep -Fq '0.0.0.0/0' "$NETWORK_POLICY" || fail "the importer policy must reach the provider APIs on 443"
grep -Fq 'coredns' "$NETWORK_POLICY" || fail "the importer policy must allow DNS"
if awk '/name: sites-storage/,/^---/' "$NETWORK_POLICY" | grep -Fq 'sites-storage' &&
  ! awk '/name: sites-storage/,/^---/' "$NETWORK_POLICY" | grep -Fq 'sites-importer'; then
  fail "the storage service ingress must admit the importer"
fi
grep -Fq 'nextcloud-allow-dav-from-sites-importer' src/apps/nextcloud/k8s/network-policy.yaml ||
  fail "nextcloud ingress must admit the importer's DAV writes"
grep -Fq 'app.kubernetes.io/name: sites-importer' src/apps/s3-gateway/k8s/network-policy.yaml ||
  fail "the gateway ingress must admit the importer's S3 writes"
if ! awk '/name: sites-importer/,0' "$NETWORK_POLICY" | grep -Fq 'port: 1025'; then
  fail "the importer egress must allow the notification SMTP port"
fi
if ! awk '/name: sites-importer/,0' "$NETWORK_POLICY" | grep -Fq 'port: 993'; then
  fail "the importer egress must allow a real IMAP server"
fi

grep -Fq 'name: IMPORT_DIR' "$SITES_MANIFEST" || fail "the sites Deployment must be told the import directory"
grep -Fq 'value: /data/import' "$SITES_MANIFEST" || fail "the sites Deployment must name /data/import"
grep -Fq 'name: IMPORT_KEY' "$SITES_MANIFEST" || fail "the portal must read the sealing key"
grep -Fq 'name: IMPORT_CLIENTS' "$SITES_MANIFEST" || fail "the portal must read the provider clients"
grep -Fq 'sites-import' "$SITES_MANIFEST" || fail "the portal must read the sites-import secret"

grep -Fq 'sites-import' "$SET_SECRETS" || fail "set-secrets must render the sites-import secret"
grep -Fq 'clientsFromEnv' "$SET_SECRETS" || fail "set-secrets must render the provider clients"
grep -Fq 'imap-host' "$SET_SECRETS" || fail "set-secrets must set the IMAP endpoint"
grep -Fq 'IMPORT_IMAP_HOST' "$SET_SECRETS" || fail "set-secrets must read the configured IMAP host"
grep -Fq 'IMPORT_IMAP_PORT' "$SET_SECRETS" || fail "set-secrets must read the configured IMAP port"
grep -Fq 'join_import_values' "$SET_SECRETS" || fail "set-secrets must compare normalized IMAP settings"
grep -Fq 'smtp4dev' "$SET_SECRETS" || fail "the local IMAP destination is smtp4dev"
grep -Fq 'imap-port' "$SET_SECRETS" || fail "set-secrets must set the IMAP port"
grep -Fq 'imap-secure' "$SET_SECRETS" || fail "set-secrets must set the IMAP TLS setting"
grep -Fq 'imap-password' "$SET_SECRETS" || fail "set-secrets must set the IMAP credentials"
grep -Fq 'imap-shared' "$SET_SECRETS" || fail "set-secrets must set the shared-login flag"
grep -Fq '[ "${imap_host}" = "smtp4dev" ]' "$SET_SECRETS" ||
  fail "set-secrets must allow the shared login only for the dev inbox"
grep -Fq 'capability-key' "$SET_SECRETS" || fail "set-secrets must set the capability key"
grep -Fq 'IMPORT_IMAP_SECURE=false is only allowed' "$SET_SECRETS" ||
  fail "set-secrets must enforce TLS for a real IMAP host"
grep -Fq 'capability_workload in sites sites-storage' "$SET_SECRETS" ||
  fail "a changed capability key must roll both the portal and storage"
grep -Fq 'capability-key' gitops/demo/manifests/talos-cloud/sites/sites-import.sops.yaml ||
  fail "the demo import secret must carry the capability key"
grep -Fq 'name: sites-importer' gitops/demo/manifests/talos-cloud/sites/kustomization.yaml ||
  fail "the demo overlay must patch the importer network policy"

echo "      - checking the demo overlay carries the importer"
DEMO_SITES="gitops/demo/manifests/talos-cloud/sites"
grep -Fq 'src/apps/sites/k8s/importer.yaml' "$DEMO_SITES/kustomization.yaml" ||
  fail "the demo overlay must deploy the importer"
grep -Fq 'src/apps/sites/k8s/importer-rbac.yaml' "$DEMO_SITES/kustomization.yaml" ||
  fail "the demo overlay must deploy the importer RBAC"
grep -Fq 'sites-import.sops.yaml' "$DEMO_SITES/secret-generator.yaml" ||
  fail "the demo overlay must generate the sites-import secret"
grep -Fq 'ENC[AES256_GCM' "$DEMO_SITES/sites-import.sops.yaml" ||
  fail "sites-import must be SOPS-encrypted"

grep -Fq 'import_delete_data' src/scripts/seed-platform.sh ||
  fail "account removal must delete the member's import artifacts"
grep -Fq 'import_delete_data "${deletion_slug}"' src/scripts/seed-platform.sh ||
  fail "account removal must run the import cleanup"
grep -Fq 'import_status_active' src/scripts/seed-platform.sh ||
  fail "account removal must wait for a running import worker"
grep -Fq 'import_cancel_drain' src/scripts/seed-platform.sh ||
  fail "account removal must cancel and drain before destructive cleanup"
grep -Fq 'import_cancel_drain "${deletion_slug}"' src/scripts/seed-platform.sh ||
  fail "the removal flow must drain imports before deleting account data"
grep -Fq 'find "${lock}" -mmin -30' src/scripts/seed-platform.sh ||
  fail "the drain wait must see a held claim lock as active"
if awk '/^import_status_active/,/^}/' src/scripts/seed-platform.sh | grep -Fq '"status":"running"'; then
  fail "an abandoned running status must not block account removal for ever"
fi
if grep -Fq 'A worker that outlived the wait may still write' src/scripts/seed-platform.sh; then
  fail "account removal must not delete status before the worker stopped"
fi
grep -Fq 'cancelled/${slug}.json' src/scripts/seed-platform.sh ||
  fail "account removal must cancel before cleanup"
grep -Fq -- '--from-literal=import-token="${storage_import_bearer}"' src/scripts/seed-platform.sh ||
  fail "the seeder must mint the narrower import bearer"

echo "      - checking the docs describe the import"
grep -Fq '## Cloud import' "$README" || fail "the sites README must document the cloud import"
grep -Fq 'Google Photos' "$README" || fail "the docs must say Google Photos is out of scope"
grep -Fq 'import-credential' "$README" || fail "the docs must say how the importer gets its storage key"
grep -Fq 'IMPORT_IMAP_SECURE' "$README" || fail "the docs must name the IMAP TLS setting"
grep -Fq 'IMPORT_MAX_FILE_BYTES' "$README" || fail "the docs must name the per-file limit"
grep -Fq 'sites-importer' "$README" || fail "the docs must name the importer service"
grep -Fq 'idempotent' "$README" || fail "the docs must say a re-run is idempotent"

echo "      - cloud import contract holds"
