#!/usr/bin/env bash
# The feedback board: suggestions and bug reports in talos-cloud-core, screenshots in
# Garage through the storage service, and the mails that tell each side.

set -euo pipefail

fail() {
  echo "FEEDBACK BOARD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the feedback board contract"

SERVER="src/apps/sites/server.js"
FEEDBACK="src/apps/sites/feedback.js"
MAIL="src/apps/sites/feedback-mail.js"
S3="src/apps/sites/s3.js"
STORAGE="src/apps/sites/storage.js"
RATELIMIT="src/apps/sites/ratelimit.js"
DOCKER="src/apps/sites/Dockerfile"
UNIT="src/apps/sites/test/feedback.test.js"
MAIL_UNIT="src/apps/sites/test/feedback-mail.test.js"
S3_UNIT="src/apps/sites/test/s3.test.js"
PAGE="src/apps/sites/platform/src/pages/feedback.astro"
POLICY="src/apps/sites/k8s/network-policy.yaml"
STORAGE_MANIFEST="src/apps/sites/k8s/storage-service.yaml"
README="src/apps/sites/README.md"
DS="src/design-system/components"

for f in "$SERVER" "$FEEDBACK" "$MAIL" "$S3" "$STORAGE" "$RATELIMIT" "$DOCKER" \
  "$UNIT" "$MAIL_UNIT" "$S3_UNIT" "$PAGE" "$POLICY" "$STORAGE_MANIFEST" "$README"; do
  [ -f "$f" ] || fail "missing $f"
done
for f in "$SERVER" "$FEEDBACK" "$MAIL" "$S3" "$STORAGE"; do
  node --check "$f" || fail "$f does not parse"
done

echo "      - checking the feedback tables are shaped as the store expects"
grep -Fq 'CREATE TABLE IF NOT EXISTS feedback (' "$FEEDBACK" ||
  fail "feedback needs its table"
grep -Fq "CHECK (type IN ('suggestion', 'bug'))" "$FEEDBACK" ||
  fail "the type must be suggestion or bug"
grep -Fq "CHECK (status IN ('new', 'approved', 'rejected', 'done'))" "$FEEDBACK" ||
  fail "the status is one of the four the board shows"
grep -Fq "CHECK ((type = 'bug') = (severity IS NOT NULL))" "$FEEDBACK" ||
  fail "a bug report carries a severity and a suggestion none"
grep -Fq 'CREATE TABLE IF NOT EXISTS feedback_comments' "$FEEDBACK" ||
  fail "the thread needs its table"
grep -Fq 'CREATE TABLE IF NOT EXISTS feedback_attachments' "$FEEDBACK" ||
  fail "screenshot metadata needs its table"
grep -Fq 'author_admin boolean NOT NULL DEFAULT false' "$FEEDBACK" ||
  fail "a comment records whether its author administers the platform"
grep -Fq 'object_key text NOT NULL UNIQUE' "$FEEDBACK" ||
  fail "one object key belongs to one attachment"
grep -Fq 'MAX_TITLE = 120' "$FEEDBACK" || fail "the title must be bounded"
grep -Fq 'MAX_DESCRIPTION = 4000' "$FEEDBACK" || fail "the description must be bounded"
grep -Fq 'MAX_COMMENT = 2000' "$FEEDBACK" || fail "the comment must be bounded"
grep -Fq 'AND status <> $2' "$FEEDBACK" ||
  fail "a status change must match only when the status differs"
grep -Fq 'MAX_SCREENSHOTS = 3' "$FEEDBACK" || fail "a bug report carries at most three screenshots"
grep -Fq 'MAX_SCREENSHOT_BYTES = 5 * 1024 * 1024' "$FEEDBACK" ||
  fail "each screenshot is bounded to five megabytes"
grep -Fq "IMAGE_EXTENSIONS" "$FEEDBACK" || fail "screenshots map to fixed extensions"
grep -Fq '/[\r\n]/.test(title)' "$FEEDBACK" ||
  fail "a title must not carry a line break into a mail subject"
grep -Fq 'WITH report AS (' "$FEEDBACK" ||
  fail "the report and its attachment rows must commit in one statement"
grep -Fq 'files AS (' "$FEEDBACK" ||
  fail "the attachment rows belong in the same statement"
grep -Fq 'FROM report,' "$FEEDBACK" ||
  fail "the attachment rows must read the report CTE so the parent exists first"
grep -Fq 'SELECT f.id, report.id' "$FEEDBACK" ||
  fail "the attachment's feedback_id must come from the report CTE"
grep -Fq 'CREATE TABLE IF NOT EXISTS feedback_erasures' "$FEEDBACK" ||
  fail "the erasure marker table must exist"
grep -Fq 'WHERE NOT EXISTS (SELECT 1 FROM feedback_erasures WHERE subject = $3)' "$FEEDBACK" ||
  fail "report and comment inserts must refuse an erased subject"
if grep -Fq 'DELETE FROM feedback' "$FEEDBACK"; then
  fail "one statement needs no compensating delete"
fi

echo "      - checking the routes gate on the session before touching the store"
route_block="$(awk "/url\.pathname === '\/feedback\/reports'/{flag=1} flag{print} flag && /^  }\$/{exit}" "$SERVER")"
[ -n "$route_block" ] || fail "could not extract the feedback route block"
grep -Fq "url.pathname === '/feedback/reports'" <<<"$route_block" ||
  fail "the portal must serve the feedback board route"
if grep -Fq "// ── the person's own address" <<<"$route_block"; then
  fail "the route extraction ran past the feedback block"
fi
grep -Fq 'const { session } = sessionFor(req);' <<<"$route_block" ||
  fail "the board must read the portal session"
grep -Fq "if (!session)" <<<"$route_block" || fail "the board must refuse a signed-out visitor"
grep -Fq 'trustedWriteOrigin(req, host)' <<<"$route_block" ||
  fail "a write must check the origin"
grep -Fq 'FEEDBACK_LIMIT' <<<"$route_block" || fail "posting feedback must be rate-limited"
grep -Fq 'feedbackBodiesInFlight >= FEEDBACK_MAX_INFLIGHT' <<<"$route_block" ||
  fail "concurrent upload bodies must be bounded together"
grep -Fq 'feedbackBodiesInFlight += 1' <<<"$route_block" ||
  fail "the upload must hold the in-flight counter"
grep -Fq 'feedbackBodiesInFlight -= 1' <<<"$route_block" ||
  fail "the in-flight counter must be released in a finally"
grep -Fq 'await createFeedbackReport(req, res, session);' <<<"$route_block" ||
  fail "the whole upload must run inside the held counter"
grep -Fq 'removalPending(session)' <<<"$route_block" ||
  fail "a pending removal must refuse new reports"
grep -Fq 'function removalPending(session)' "$SERVER" ||
  fail "the pending-removal gate must be named once"
grep -Fq 'const FEEDBACK_MAX_INFLIGHT =' "$SERVER" ||
  fail "the upload concurrency cap must be named once"
grep -Fq 'FEEDBACK_MAX_INFLIGHT || 2' "$SERVER" ||
  fail "the upload concurrency default must fit the pod's memory"
grep -Fq 'const FEEDBACK_LIMIT =' "$RATELIMIT" && grep -Fq 'FEEDBACK_LIMIT,' "$RATELIMIT" ||
  fail "ratelimit must export FEEDBACK_LIMIT"

echo "      - checking the report handler keeps its bounds until it is done"
report_block="$(awk '/^async function createFeedbackReport/{flag=1} flag{print} flag && /^}$/{exit}' "$SERVER")"
[ -n "$report_block" ] || fail "could not extract the feedback report handler"
grep -Fq 'readBody(req, FEEDBACK_BODY_LIMIT)' <<<"$report_block" ||
  fail "the multipart body must be capped before it is buffered"
grep -Fq 'readMultipart(req, requestBody.body)' <<<"$report_block" ||
  fail "the form must be parsed as multipart"
grep -Fq 'imageType(bytes)' <<<"$report_block" ||
  fail "a screenshot's type must come from its bytes"
grep -Fq 'FEEDBACK_MAX_SCREENSHOT_BYTES' <<<"$report_block" ||
  fail "the screenshot size cap must be enforced"
grep -Fq 'FEEDBACK_MAX_SCREENSHOTS' <<<"$report_block" ||
  fail "the screenshot count cap must be enforced"
grep -Fq 'value.size > 0 || Boolean(value.name)' <<<"$report_block" ||
  fail "an unselected file input's empty placeholder is not an upload"
grep -Fq 'authorSub: session.sub' <<<"$report_block" ||
  fail "the author must come from the session, never the request"
grep -Fq 'authorLogin: session.login' <<<"$report_block" ||
  fail "the author login must come from the session"
grep -Fq 'createFeedback(pool' <<<"$report_block" ||
  fail "the write must go through the feedback store"
grep -Fq '/feedback/objects/' <<<"$report_block" ||
  fail "screenshots must be stored through the storage service"
grep -Fq 'removeUploaded' <<<"$report_block" ||
  fail "a failed save must remove what it uploaded"
if ! grep -Fq 'if (!saved) await removeUploaded();' <<<"$report_block"; then
  fail "a saved report must keep its screenshots"
fi
grep -Fq 'removalPending(session)' <<<"$report_block" ||
  fail "the removal gate must be rechecked before the rows commit"
grep -Fq 'if (answer.erased)' <<<"$report_block" ||
  fail "an erased subject's report must be refused and its uploads removed"
grep -Fq "form.delete('screenshot')" <<<"$report_block" ||
  fail "the parsed blobs must be released before upload"
grep -Fq 'saved = true;' <<<"$report_block" ||
  fail "the save must be marked before the mail and the answer"
grep -Fq 'sendFeedbackAdminMail' <<<"$report_block" ||
  fail "a new report must mail the platform admin"
if grep -Fq 'feedbackBodiesInFlight' <<<"$report_block"; then
  fail "the handler must not release the counter the caller holds"
fi

echo "      - checking the detail route tells the page what it may do"
detail_block="$(awk '/const feedbackDetail =/{flag=1} flag{print} flag && /^  }$/{exit}' "$SERVER")"
[ -n "$detail_block" ] || fail "could not extract the feedback detail block"
grep -Fq 'const { session } = sessionFor(req);' <<<"$detail_block" ||
  fail "the detail route must read the portal session"
grep -Fq 'sessionFor(req)' <<<"$detail_block" || fail "the detail route must read the session"
grep -Fq 'const answer = await readFeedback(pool, feedbackDetail[1]);' <<<"$detail_block" ||
  fail "the detail route must read through the feedback store"
grep -Fq 'mine: answer.authorSub === session.sub' <<<"$detail_block" ||
  fail "the page must learn whether this member wrote the report"
grep -Fq 'admin: isAdmin(session)' <<<"$detail_block" ||
  fail "the page must learn whether this member administers the platform"

echo "      - checking only the author and admins may comment"
comments_block="$(awk '/const feedbackComments =/{flag=1} flag{print} flag && /^  }$/{exit}' "$SERVER")"
[ -n "$comments_block" ] || fail "could not extract the feedback comments block"
grep -Fq 'trustedWriteOrigin(req, host)' <<<"$comments_block" ||
  fail "a comment must check the origin"
grep -Fq 'removalPending(session)' <<<"$comments_block" ||
  fail "a pending removal must refuse new comments"
grep -Fq 'if (answer.erased)' <<<"$comments_block" ||
  fail "an erased subject's comment must be refused by the insert itself"
grep -Fq 'FEEDBACK_LIMIT' <<<"$comments_block" || fail "commenting must be rate-limited"
grep -Fq 'validateComment(form.get(' <<<"$comments_block" ||
  fail "the comment must be validated"
grep -Fq 'const report = await readFeedback(pool, feedbackComments[1]);' <<<"$comments_block" ||
  fail "the author check must read the report itself"
grep -Fq 'const author = report.authorSub === session.sub;' <<<"$comments_block" ||
  fail "the author must be the report's own author"
grep -Fq 'if (!author && !admin)' <<<"$comments_block" ||
  fail "anyone but the author and an admin must be refused"
grep -Fq 'addFeedbackComment' <<<"$comments_block" ||
  fail "the comment must go through the feedback store"
grep -Fq 'sendFeedbackAuthorMail' <<<"$comments_block" ||
  fail "an admin reply must mail the author"
grep -Fq 'sendFeedbackAdminMail' <<<"$comments_block" ||
  fail "an author comment must mail the admin"

echo "      - checking only talos-cloud-admins set a status"
status_block="$(awk '/const feedbackStatus =/{flag=1} flag{print} flag && /^  }$/{exit}' "$SERVER")"
[ -n "$status_block" ] || fail "could not extract the feedback status block"
[ "$(grep -cF 'if (!isAdmin(session))' <<<"$status_block" || true)" -ge 1 ] ||
  fail "the status route must refuse a member"
grep -Fq 'trustedWriteOrigin(req, host)' <<<"$status_block" ||
  fail "a status change must check the origin"
grep -Fq 'removalPending(session)' <<<"$status_block" ||
  fail "a pending removal must refuse feedback writes"
grep -Fq 'FEEDBACK_LIMIT' <<<"$status_block" ||
  fail "a status change must be rate-limited"
grep -Fq 'validateStatus(form.get(' <<<"$status_block" ||
  fail "the status must be validated"
grep -Fq 'setFeedbackStatus' <<<"$status_block" ||
  fail "the status must go through the feedback store"
grep -Fq 'sendFeedbackAuthorMail' <<<"$status_block" ||
  fail "a status change must mail the author"
grep -Fq 'if (!answer.changed)' <<<"$status_block" ||
  fail "an unchanged status must not be mailed"
unchanged_line="$(grep -n 'if (!answer.changed)' <<<"$status_block" | head -n1 | cut -d: -f1)"
mail_line="$(grep -n 'await sendFeedbackAuthorMail' <<<"$status_block" | head -n1 | cut -d: -f1)"
if [ -z "$unchanged_line" ] || [ -z "$mail_line" ] || [ "$unchanged_line" -ge "$mail_line" ]; then
  fail "the unchanged check must come before the author mail"
fi

echo "      - checking attachments stream only to a signed-in member"
attachment_block="$(awk '/const feedbackAttachment =/{flag=1} flag{print} flag && /^  }$/{exit}' "$SERVER")"
[ -n "$attachment_block" ] || fail "could not extract the feedback attachment block"
grep -Fq 'const { session } = sessionFor(req);' <<<"$attachment_block" ||
  fail "the attachment route must read the portal session"
grep -Fq 'readAttachment(pool, feedbackAttachment[1], feedbackAttachment[2])' <<<"$attachment_block" ||
  fail "the attachment must belong to the named report"
grep -Fq '/feedback/objects/' <<<"$attachment_block" ||
  fail "the bytes must come from the storage service"
grep -Fq "'x-content-type-options': 'nosniff'" "$SERVER" ||
  fail "the server must send nosniff on every response"

echo "      - checking the mails carry the prefix rule"
grep -Fq "return type === 'bug' ? '[BUG]' : '[SUGGESTION]';" "$MAIL" ||
  fail "the admin prefix must follow the type"
grep -Fq '`${typePrefix(feedback.type)} New report: ${feedback.title}`' "$MAIL" ||
  fail "the admin report subject must carry the type prefix"
grep -Fq '`${typePrefix(feedback.type)} New comment: ${feedback.title}`' "$MAIL" ||
  fail "the admin comment subject must carry the type prefix"
grep -Fq '`Your ${noun} has a new reply - Talos Cloud`' "$MAIL" ||
  fail "the author reply subject must carry no admin prefix"
grep -Fq '`Your ${noun} is now ${feedback.status} - Talos Cloud`' "$MAIL" ||
  fail "the author status subject must carry no admin prefix"
grep -Fq 'Talos — The European Cloud' "$MAIL" ||
  fail "the mail footer must carry the tagline"
grep -Fq 'function escapeHtml' "$MAIL" || fail "the mail must escape member text"
grep -Fq 'function headerValue' src/apps/sites/mail.js ||
  fail "header values must be reduced to one line"
grep -Fq 'Subject: ${encodeSubject(headerValue(subject))}' src/apps/sites/mail.js ||
  fail "the subject header must be sanitised and RFC 2047 encoded"
grep -Fq 'escapeHtml(comment.body)' "$MAIL" || fail "the comment body must be escaped"
grep -Fq 'escapeHtml(feedback.description)' "$MAIL" || fail "the description must be escaped"
grep -Fq 'feedback?feedback=' "$MAIL" || fail "the mail must link to the report's modal"
grep -Fq 'FEEDBACK_ADMIN_ADDRESS' "$SERVER" || fail "the admin address must be named once"
grep -Fq 'PLATFORM_ADMIN_LOGIN || ' "$SERVER" || fail "the admin address falls back to the admin login"
grep -Fq 'best effort' "$README" || fail "the README must say the mail is best effort"

echo "      - checking screenshots go through the storage service to Garage"
grep -Fq "FEEDBACK_BUCKET = 'feedback-attachments'" "$STORAGE" ||
  fail "the feedback bucket must be the platform's own"
grep -Fq "FEEDBACK_KEY = 'sites-feedback'" "$STORAGE" ||
  fail "the feedback bucket is opened by one fixed key"
grep -Fq 'feedbackObject = /^\/feedback\/objects\/([^/]+)$/' "$STORAGE" ||
  fail "the storage service must serve the feedback object route"
grep -Fq 'validObjectKey' "$STORAGE" || fail "object keys must be validated"
grep -Fq 'createS3Client' "$STORAGE" || fail "object requests must use the S3 client"
grep -Fq 'named.length > 1' "$STORAGE" ||
  fail "a duplicate key name must fail closed instead of choosing one"
grep -Fq 'refusing to choose one' "$STORAGE" ||
  fail "the duplicate key refusal must say what it refused"
grep -Fq 'refusing to adopt it' "$STORAGE" ||
  fail "a bucket or key without its counterpart must not be adopted"
grep -Fq 'grants.length !== 2' "$STORAGE" ||
  fail "a bucket must carry exactly our key and ownership record, nothing else"
grep -Fq "FEEDBACK_MARKER = 'owner-feedback-attachments'" "$STORAGE" ||
  fail "the feedback bucket needs its ownership record key"
grep -Fq 'DeleteBucket' "$STORAGE" ||
  fail "a failed quota update must remove the bucket it made"
new_bucket="$(awk "/^    let created = null;/{flag=1} flag{print} flag && /\[storage\] created/{exit}" "$STORAGE")"
[ -n "$new_bucket" ] || fail "could not extract the feedback bucket creation block"
grep -Fq "name: FEEDBACK_MARKER" <<<"$new_bucket" ||
  fail "the ownership record key belongs inside the rollback scope"
grep -Fq "name: FEEDBACK_KEY" <<<"$new_bucket" ||
  fail "the feedback key belongs inside the rollback scope"
grep -Fq 'await grant(created.id, key.accessKeyId' <<<"$new_bucket" ||
  fail "the grant belongs inside the creation's rollback scope"
grep -Fq 'await grant(created.id, marker.accessKeyId' <<<"$new_bucket" ||
  fail "the ownership record's grant belongs inside the rollback scope"
grep -Fq 'DeleteBucket' <<<"$new_bucket" ||
  fail "a failed grant must remove the bucket it made"
grep -Fq 'DeleteKey' <<<"$new_bucket" ||
  fail "a failed grant must remove the key it made"
grep -Fq 'STORAGE_S3_URL' "$STORAGE_MANIFEST" || fail "the manifest must declare the data path"
grep -Fq 'value: http://s3-gateway:9000' "$STORAGE_MANIFEST" ||
  fail "the manifest must name Garage's S3 port"
storage_policy="$(awk '/^  name: sites-storage$/{flag=1} flag{print} flag && /^  name: / && !/sites-storage/{exit}' "$POLICY")"
[ -n "$storage_policy" ] || fail "could not extract the storage service policy"
grep -Fq 'port: 9000' <<<"$storage_policy" ||
  fail "the storage service's egress must allow the object data path"
grep -Fq 'port: 9001' <<<"$storage_policy" ||
  fail "the storage service's egress must keep the administration API"
grep -Fq 'AWS4-HMAC-SHA256' "$S3" || fail "the S3 client must sign with SigV4"

echo "      - checking every module ships in the image"
grep -Fq 'feedback.js' "$DOCKER" || fail "the image must copy feedback.js"
grep -Fq 'feedback-mail.js' "$DOCKER" || fail "the image must copy feedback-mail.js"
grep -Fq 's3.js' "$DOCKER" || fail "the image must copy s3.js"
grep -Fq "require('./feedback')" "$SERVER" || fail "the server must load the feedback store"
grep -Fq "require('./feedback-mail')" "$SERVER" || fail "the server must load the feedback mail"

echo "      - checking the page composes the design system"
grep -Fq "from '@design-system/components/templates/BaseLayoutWithHeader'" "$PAGE" ||
  fail "the feedback page must use the portal layout"
grep -Fq '<BaseLayoutWithHeader' "$PAGE" || fail "the page must render the portal layout"
[ "$(grep -c '^</BaseLayoutWithHeader>$' "$PAGE" || true)" -eq 1 ] ||
  fail "the layout must be closed exactly once"
layout_close="$(grep -n '^</BaseLayoutWithHeader>$' "$PAGE" | cut -d: -f1)"
[ "$(sed -n "$((layout_close - 1))p" "$PAGE")" = "  </script>" ] ||
  fail "the layout must close after the script, not before it"
grep -Fq "from '@design-system/components/molecules/Dialog'" "$PAGE" ||
  fail "the modal must be the design-system Dialog"
for atom in TextField TextArea Select FileField Button Badge Card; do
  grep -Fq "from '@design-system/components/atoms/$atom'" "$PAGE" ||
    fail "the feedback page must use the design-system $atom"
done
grep -Fq 'data-feedback-page' "$PAGE" || fail "the page must declare its own root"
[ "$(grep -c 'document\.querySelector' "$PAGE" || true)" -eq 1 ] ||
  fail "the page must query the document once, to find its own root"
if grep -Eq 'data-(account-menu(-toggle)?|member)([^a-z-]|$)' "$PAGE"; then
  fail "the page must not reuse the header's member-menu hooks"
fi
for hook in 'data-feedback-form' 'data-feedback-list' 'data-feedback-dialog' \
  'data-comment-form' 'data-status-form' 'data-filter'; do
  grep -Fq "$hook" "$PAGE" || fail "the feedback page needs $hook"
done
grep -Fq 'watchSession' "$PAGE" || fail "the page must follow the portal session"
grep -Fq 'clearFeedback' "$PAGE" || fail "the page must wipe feedback when the session changes"
grep -Fq 'generation !== clearance' "$PAGE" ||
  fail "an answer must be discarded after the session changes"
grep -Fq '/feedback/reports' "$PAGE" || fail "the page must call the feedback routes"
grep -Fq "new URLSearchParams(window.location.search).get('feedback')" "$PAGE" ||
  fail "the page must open the report named in the link"
grep -Fq 'session.admin' "$PAGE" || fail "the page must follow the admin flag"
grep -Fq 'data-admin-area' "$PAGE" || fail "the admin controls must be marked on the page"
grep -Fq 'data-bug-fields' "$PAGE" || fail "the bug-only fields must be a marked block"
grep -Fq 'multipart/form-data' "$PAGE" || fail "the feedback form must upload screenshots"
grep -Fq 'name="screenshot"' "$PAGE" || fail "the form must carry screenshot inputs"
grep -Fq 'name="severity"' "$PAGE" || fail "the form must carry the severity choice"
grep -Fq 'name="type"' "$PAGE" || fail "the form must carry the type choice"
grep -Fq 'maxlength={4000}' "$PAGE" || fail "the description field must carry its bound"
grep -Fq 'maxlength={120}' "$PAGE" || fail "the title field must carry its bound"

echo "      - checking the new atoms exist and are shared"
for atom in TextArea FileField Badge; do
  [ -f "$DS/atoms/$atom/$atom.astro" ] || fail "missing $atom atom"
  [ -f "$DS/atoms/$atom/index.ts" ] || fail "missing $atom barrel"
done
grep -Fq "minlength={minlength}" "$DS/atoms/TextArea/TextArea.astro" ||
  fail "the TextArea must carry its bound"
grep -Fq 'type="file"' "$DS/atoms/FileField/FileField.astro" ||
  fail "the FileField must be the file input"
grep -Fq "tone = 'neutral'" "$DS/atoms/Badge/Badge.astro" ||
  fail "the Badge must default to the neutral tone"

echo "      - checking the board is documented"
grep -Fq '## Feedback board' "$README" || fail "the README must document the feedback board"
for route in 'GET /feedback/reports' 'POST /feedback/reports' 'GET /feedback/reports/:id' \
  'POST /feedback/reports/:id/comments' 'POST /feedback/reports/:id/status' \
  'GET /feedback/reports/:id/attachments/:attachmentId'; do
  grep -Fq "$route" "$README" || fail "the README must document $route"
done
grep -Fq '[SUGGESTION]' "$README" && grep -Fq '[BUG]' "$README" ||
  fail "the README must document the mail prefixes"

echo "    feedback board contract is valid"
