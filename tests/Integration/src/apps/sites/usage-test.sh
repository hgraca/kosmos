#!/usr/bin/env bash
# Page-view usage: the sites server records its own pages and receives Traefik's
# OTLP access-log export for the other apps; the admin backoffice reads the
# rollups in talos-cloud-core.

set -euo pipefail

fail() {
  echo "USAGE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the page-view usage contract"

SERVER="src/apps/sites/server.js"
USAGE="src/apps/sites/usage.js"
COLLECTOR="src/apps/sites/usage-collector.js"
UNIT="src/apps/sites/test/usage.test.js"
UNIT_COLLECTOR="src/apps/sites/test/usage-collector.test.js"
DOCKER="src/apps/sites/Dockerfile"
SITES_MANIFEST="src/apps/sites/k8s/sites.yaml"
STORAGE_MANIFEST="src/apps/sites/k8s/storage.yaml"
NETWORK_POLICY="src/apps/sites/k8s/network-policy.yaml"
TRAEFIK_CHART="src/apps/traefik/k8s/helmchart.yaml"
PAGE="src/apps/sites/platform/src/pages/backoffice/usage/index.astro"
VOUCHERS_PAGE="src/apps/sites/platform/src/pages/backoffice/index.astro"
COMPLIANCE_PAGE="src/apps/sites/platform/src/pages/backoffice/compliance/index.astro"
BARCHART="src/design-system/components/molecules/BarChart/BarChart.astro"
BARCHART_BARREL="src/design-system/components/molecules/BarChart/index.ts"
BARCHART_JS="src/design-system/js/bar-chart.mjs"
ICON_TYPES="src/design-system/components/atoms/Icon/types.ts"
ICON="src/design-system/components/atoms/Icon/Icon.astro"
E2E="tests/e2e/specs/usage.spec.js"
README="src/apps/sites/README.md"
SET_SECRETS="src/apps/sites/scripts/set-secrets.sh"

for f in "$SERVER" "$USAGE" "$COLLECTOR" "$UNIT" "$UNIT_COLLECTOR" "$DOCKER" \
  "$SITES_MANIFEST" "$STORAGE_MANIFEST" "$NETWORK_POLICY" "$TRAEFIK_CHART" \
  "$PAGE" "$VOUCHERS_PAGE" "$COMPLIANCE_PAGE" "$BARCHART" "$BARCHART_BARREL" \
  "$BARCHART_JS" "$ICON_TYPES" "$ICON" "$E2E" "$README" "$SET_SECRETS"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the usage tables and their keys"
grep -Fq 'CREATE TABLE IF NOT EXISTS page_views' "$USAGE" ||
  fail "page_views needs its table"
grep -Fq 'CREATE TABLE IF NOT EXISTS usage_daily' "$USAGE" ||
  fail "usage_daily needs its table"
grep -Fq 'CREATE TABLE IF NOT EXISTS usage_visitors' "$USAGE" ||
  fail "usage_visitors needs its table"
grep -Fq 'CREATE TABLE IF NOT EXISTS usage_visitor_days' "$USAGE" ||
  fail "usage_visitor_days needs its table"
grep -Fq 'PRIMARY KEY (day, source, host, path, member_login)' "$USAGE" ||
  fail "the daily rollup is keyed by day, source, host, path and member"
grep -Fq 'PRIMARY KEY (day, source, host, visitor_hash)' "$USAGE" ||
  fail "the visitor set is keyed by day, source, host and hash"
grep -Fq 'visitor_hash text' "$USAGE" ||
  fail "raw views keep the daily visitor hash"
grep -Fq 'const RETENTION_DAYS = 30;' "$USAGE" ||
  fail "raw views and visitor sets must be retained 30 days"
grep -Fq 'usage-day:' "$USAGE" ||
  fail "the visitor hash key must rotate by UTC day"
grep -Fq "const OPERATOR_PREFIXES = ['/admin', '/backoffice'];" "$USAGE" ||
  fail "operator surfaces must stay out of the report"
grep -Fq 'const DEFAULT_RANGE_DAYS = 30;' "$USAGE" ||
  fail "the report defaults to a 30-day range"
grep -Fq 'const MAX_RANGE_DAYS = 365;' "$USAGE" ||
  fail "the report range must stay bounded"
grep -Fq 'unnest($1::date[], $2::text[], $3::text[], $4::text[], $5::text[], $6::bigint[])' "$USAGE" ||
  fail "the rollup batch must be written through unnest"
grep -Fq 'WHERE day < $1::date' "$USAGE" ||
  fail "only finished days may be finalised"
grep -Fq 'decodeURIComponent' "$USAGE" ||
  fail "paths must be decoded before the operator check"
grep -Fq "const visitorHost = host || '*';" "$USAGE" ||
  fail "unfiltered visitors must read the day-level hash set"
grep -Fq 'UNION ALL' "$USAGE" ||
  fail "a visitor hash is stored per host and for the day"
grep -Fq 'if (!secret || !identity)' "$USAGE" ||
  fail "a visitor hash needs the secret; an empty key must not hash"
grep -Fq 'const client = await pool.connect();' "$USAGE" ||
  fail "the usage writes must run in one transaction"
grep -Fq "await client.query('BEGIN');" "$USAGE" ||
  fail "the usage writes must open a transaction"
grep -Fq "await client.query('ROLLBACK').catch" "$USAGE" ||
  fail "a failed usage write must roll back"
grep -Fq 'async function recordViews(pool, views, secret)' "$USAGE" ||
  fail "site views must be written in batches"
grep -Fq 'function createViewBuffer(options = {})' "$USAGE" ||
  fail "site views need a bounded buffer"
grep -Fq 'async function drain()' "$USAGE" ||
  fail "the buffer must drain before erasure"
grep -Fq 'async function forgetMember(pool, login, secret)' "$USAGE" ||
  fail "a member's usage history needs an erasure path"

echo "      - checking the server records pages, ingests edge logs and serves the report"
route_block="$(awk '/url\.pathname === .\/backoffice\/usage\/report./{flag=1} flag{print} flag && /^  }$/{exit}' "$SERVER")"
[ -n "$route_block" ] || fail "could not extract the usage route block"
grep -Fq "url.pathname === '/backoffice/usage/report'" <<<"$route_block" ||
  fail "the portal must serve the usage report route"
grep -Fq "fetch(\`/backoffice/usage/report?\${params}\`" "$PAGE" ||
  fail "the page must fetch the report route"
! grep -Fq "url.pathname === '/account/second-factor/start'" <<<"$route_block" ||
  fail "the route extraction ran past the usage block"
grep -Fq 'if (!isAdmin(session))' <<<"$route_block" ||
  fail "the route must refuse a member"
grep -Fq 'queryUsage(pool' <<<"$route_block" ||
  fail "the route must go through the usage store"
grep -Fq 'ensureUsageSchemaReady()' <<<"$route_block" ||
  fail "the route must ensure the schema before reading"
grep -Fq 'the usage store is not configured' <<<"$route_block" ||
  fail "the route must gate on the core database"
grep -Fq 'whole number of days from 1 to 365' <<<"$route_block" ||
  fail "a bad range must answer a sentence"
grep -Fq 'the host filter is not valid' <<<"$route_block" ||
  fail "a bad host filter must answer a sentence"
grep -Fq "require('./usage')" "$SERVER" ||
  fail "the server must load the usage store"
grep -Fq "require('./usage-collector')" "$SERVER" ||
  fail "the server must load the edge log collector"
grep -Fq 'function recordSiteView(req)' "$SERVER" ||
  fail "the server must record served pages"
grep -Fq "path.extname(file) === '.html'" "$SERVER" ||
  fail "only an HTML page is a page view"
grep -Fq 'const USAGE_HASH_SECRET = process.env.USAGE_HASH_SECRET' "$SERVER" ||
  fail "the visitor hash needs its own secret"
grep -Fq 'createViewBuffer({' "$SERVER" ||
  fail "the portal must buffer its view writes"
grep -Fq 'secret: USAGE_HASH_SECRET,' "$SERVER" ||
  fail "the buffer must hash with the usage secret"
grep -Fq 'buffer.add(view)' "$SERVER" ||
  fail "the served page must enter the view buffer"
grep -Fq 'function startUsageIngest()' "$SERVER" ||
  fail "the portal must receive Traefik's OTLP export"
grep -Fq 'decodeOtlpLogs(payload)' "$SERVER" ||
  fail "the ingest must decode the OTLP export"
grep -Fq 'classifyLogBody(text, { servedHosts })' "$SERVER" ||
  fail "the ingest must classify the log bodies"
grep -Fq 'await recordUsage(pool, batch)' "$SERVER" ||
  fail "the edge flush must write the rollups"
grep -Fq 'await finaliseUsage(pool, dayOf())' "$SERVER" ||
  fail "the portal must finalise finished days and prune"
grep -Fq 'forgetMember(pool, session.login, USAGE_HASH_SECRET)' "$SERVER" ||
  fail "requesting account deletion must erase the member's usage history"
grep -Fq 'erasingMembers.add(session.login)' "$SERVER" ||
  fail "an erasure must anonymise concurrent views"
grep -Fq 'erasingMembers.has(login)' "$SERVER" ||
  fail "views during an erasure stay anonymous"
grep -Fq 'await buffer.drain()' "$SERVER" ||
  fail "erasure must drain the view buffer first"
grep -Fq 'the account removal could not erase its usage history' "$SERVER" ||
  fail "a failed erasure must not acknowledge the removal"
grep -Fq "removal.status === 'pending'" "$SERVER" ||
  fail "views after a removal request must stay anonymous"
erase_line="$(grep -n 'await forgetMember(pool, session.login' "$SERVER" | cut -d: -f1 | head -1)"
schedule_line="$(grep -n 'requestDeletion(DELETION_DIR, { login: session.login' "$SERVER" | cut -d: -f1 | head -1)"
if [ -z "$erase_line" ] || [ -z "$schedule_line" ] || [ "$erase_line" -gt "$schedule_line" ]; then
  fail "the removal must be scheduled only after the usage history is erased"
fi

echo "      - checking the collector classifies Traefik's OTLP logs"
grep -Fq 'function decodeOtlpLogs(buffer)' "$COLLECTOR" ||
  fail "the collector must decode the OTLP protobuf export"
grep -Fq 'function classifyLogBody(body, options = {})' "$COLLECTOR" ||
  fail "the collector must classify the log body JSON"
grep -Fq 'request_Accept' "$COLLECTOR" ||
  fail "the collector must read the kept Accept header"
grep -Fq 'text\/html' "$COLLECTOR" ||
  fail "only HTML navigations are page views"
grep -Fq 'isBotUserAgent' "$COLLECTOR" ||
  fail "bot user agents must not count as views"
grep -Fq 'sitesHostsFrom' "$COLLECTOR" ||
  fail "the collector must leave the sites hosts to the server"
grep -Fq 'servedHosts.has(host)' "$COLLECTOR" ||
  fail "the collector must skip hosts the sites server records"
grep -Fq 'function createAggregator(options = {})' "$COLLECTOR" ||
  fail "the collector must aggregate edge views"
grep -Fq 'get full()' "$COLLECTOR" ||
  fail "the aggregator must signal a full visitor set"
grep -Fq 'if (edgeFlushing) await edgeInFlight;' "$SERVER" ||
  fail "the ingest must not add records while a flush is writing"
grep -Fq 'usageEdgeAggregator().full' "$SERVER" ||
  fail "the ingest must flush a full visitor set instead of dropping hashes"
grep -Fq 'rejectedLogRecords: dropped' "$SERVER" ||
  fail "a stalled store must report the refused records"
grep -Fq '.merge(batch)' "$SERVER" ||
  fail "a failed flush must put its batch back"
grep -Fq 'usage.js' "$DOCKER" || fail "the image must copy usage.js"
grep -Fq 'usage-collector.js' "$DOCKER" || fail "the image must copy usage-collector.js"

echo "      - checking the manifests and the Traefik export"
grep -Fq 'name: sites-usage-ingest' "$SITES_MANIFEST" ||
  fail "the portal needs an internal ingest service"
grep -Fq 'containerPort: 8092' "$SITES_MANIFEST" ||
  fail "the portal must expose the ingest port"
grep -Fq 'name: USAGE_INGEST_PORT' "$SITES_MANIFEST" ||
  fail "the portal must be told the ingest port"
grep -Fq 'port: 8092' "$NETWORK_POLICY" ||
  fail "only Traefik may reach the ingest port"
grep -Fq 'app.kubernetes.io/name: traefik' "$NETWORK_POLICY" ||
  fail "the ingest ingress must name the ingress controller pod"
! grep -Fq 'name: usage-collector' "$SITES_MANIFEST" ||
  fail "the portal must not run a root log-reading sidecar"
! grep -Fq 'sites-usage-logs' "$SITES_MANIFEST" ||
  fail "the portal must not mount node logs"
! grep -Fq 'sites-usage-logs' "$STORAGE_MANIFEST" ||
  fail "no node-log volume may remain"
grep -Fq 'otlpLogs: true' "$TRAEFIK_CHART" ||
  fail "Traefik must enable OTLP access logs"
grep -Fq 'dualOutput: true' "$TRAEFIK_CHART" ||
  fail "Traefik must keep stdout access logs for CrowdSec"
grep -Fq 'http://sites-usage-ingest.talos-cloud.svc.cluster.local:8092/v1/logs' "$TRAEFIK_CHART" ||
  fail "Traefik must post its access logs to the portal's ingest service"
grep -Fq 'create secret generic sites-usage' "$SET_SECRETS" ||
  fail "set-secrets must provision the usage hash secret"
grep -Fq 'hash-secret=' "$SET_SECRETS" ||
  fail "the usage secret must carry its hash-secret key"

echo "      - checking the report page composes the design system"
grep -Fq "from '@design-system/components/templates/BackofficeLayout'" "$PAGE" ||
  fail "the page must use the backoffice layout"
grep -Fq '<BackofficeLayout' "$PAGE" ||
  fail "the page must render the backoffice layout"
grep -Fq "from '@design-system/components/atoms/Select'" "$PAGE" ||
  fail "the page must use the design-system Select"
grep -Fq "from '@design-system/components/molecules/BarChart'" "$PAGE" ||
  fail "the page must use the BarChart molecule"
grep -Fq "from '@design-system/js/bar-chart.mjs'" "$PAGE" ||
  fail "the page must draw bars through the design-system renderer"
grep -Fq 'data-usage-chart' "$PAGE" ||
  fail "the page must carry the usage chart"
grep -Fq 'data-usage-paths' "$PAGE" ||
  fail "the page must carry the top-pages table"
grep -Fq 'data-usage-members' "$PAGE" ||
  fail "the page must carry the per-member table"
grep -Fq 'data-usage-series' "$PAGE" ||
  fail "the chart values need an accessible table"
grep -Fq 'response.status === 401 || response.status === 403' "$PAGE" ||
  fail "an auth failure must clear the report, not just show an error"
grep -Fq 'showForbidden(' "$PAGE" ||
  fail "the page must clear its content on a forbidden answer"
grep -Fq '/backoffice/usage' "$VOUCHERS_PAGE" ||
  fail "the vouchers page must offer the usage rail item"
grep -Fq '/backoffice/usage' "$COMPLIANCE_PAGE" ||
  fail "the compliance page must offer the usage rail item"
grep -Fq "icon: 'chart'" "$PAGE" ||
  fail "the usage rail item needs its chart icon"
grep -Fq "| 'chart'" "$ICON_TYPES" ||
  fail "the chart icon must be a known icon name"
grep -Fq 'chart:' "$ICON" ||
  fail "the chart icon must be drawn"
grep -Fq 'data-bar-template' "$BARCHART" ||
  fail "the chart molecule must own the bar markup"
grep -Fq 'export function renderBars' "$BARCHART_JS" ||
  fail "the design system must export the bar renderer"
grep -Fq 'role="img"' "$BARCHART" ||
  fail "the chart frame must carry its accessible role"

echo "      - checking the README documents the report"
grep -Fq '/backoffice/usage' "$README" ||
  fail "the sites README must describe the usage report"

echo "      - checking the e2e spec drives the report"
grep -Fq "backoffice/usage" "$E2E" ||
  fail "the e2e spec must open the usage report"
grep -Fq 'status()).toBe(403)' "$E2E" ||
  fail "the e2e spec must assert a member is refused"

echo "    page-view usage contract is valid"
