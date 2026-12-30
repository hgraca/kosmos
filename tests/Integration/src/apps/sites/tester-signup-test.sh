#!/usr/bin/env bash
# The landing page's tester sign-up: the form, the row it keeps in talos-cloud-core,
# and the Talos Cloud-styled mail that says we will notify when testing starts.

set -euo pipefail

fail() {
  echo "TESTER SIGN-UP TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the tester sign-up contract"

SERVER="src/apps/sites/server.js"
TESTER="src/apps/sites/tester.js"
MAIL="src/apps/sites/mail.js"
PAGE="src/apps/sites/platform/src/pages/index.astro"
CONTENT="src/apps/sites/platform/src/content/site/index.md"
DECAP="src/apps/sites/platform/public/admin/config.yml"
MANIFEST="src/apps/sites/k8s/sites.yaml"
SITE_POLICY="src/apps/sites/k8s/network-policy.yaml"
PG_POLICY="src/apps/postgresql/k8s/network-policy.yaml"
MAIL_POLICY="src/apps/smtp4dev/k8s/network-policy.yaml"
SECRETS="src/apps/sites/scripts/set-secrets.sh"
SEEDER="src/scripts/seed-platform.sh"
BOOTSTRAP="src/apps/postgresql/scripts/bootstrap.sh"
ENV_TEMPLATE=".env.dist"
UNIT="src/apps/sites/test/tester.test.js"

for f in "$SERVER" "$TESTER" "$MAIL" "$PAGE" "$CONTENT" "$DECAP" "$MANIFEST" \
    "$SITE_POLICY" "$PG_POLICY" "$MAIL_POLICY" "$SECRETS" "$SEEDER" "$BOOTSTRAP" \
    "$ENV_TEMPLATE" "$UNIT"; do
    [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the form is on the landing page and speaks the message"
grep -Fq 'Sign up as a tester to use Talos Cloud for free while testing' "$CONTENT" ||
    fail "the landing page copy must offer the tester sign-up"
grep -Fq "frontmatter.tester" "$PAGE" || fail "the page must render the tester block"
grep -Fq 'method="post" action="/tester-signups"' "$PAGE" ||
    fail "the form must post to /tester-signups"
for component in TextField Button Notice; do
    grep -Fq "$component" "$PAGE" || fail "the tester form must use the design-system $component"
done
if grep -Fq '<input' "$PAGE"; then
    fail "the tester form must not write a raw input"
fi
grep -Fq 'name: tester' "$DECAP" || fail "the CMS must expose the tester block"

echo "      - checking the portal stores the address with its creation date"
grep -Fq "url.pathname === '/tester-signups'" "$SERVER" ||
    fail "the portal must answer the tester form's POST"
grep -Fq "url.pathname === '/tester-signups/availability'" "$SERVER" ||
    fail "the page must be able to ask whether the sign-up can run"
core_gate="$(grep -A3 'const CORE_DB_ON =' "$SERVER")"
grep -Fq "PLATFORM_REF === 'HEAD'" <<<"$core_gate" ||
    fail "a preview instance must not write the shared core database"
tester_gate="$(grep -A1 'const TESTER_ON =' "$SERVER")"
grep -Fq 'Boolean(MAIL_HOST)' <<<"$tester_gate" ||
    fail "without a mail host the sign-up must not offer itself"
grep -Fq '/tester-signups/availability' "$PAGE" ||
    fail "the page must hide the form when the portal says it cannot run"
grep -Fq 'refuse_template_secret TALOS_CLOUD_CORE_POSTGRESQL_PASSWORD' "$SECRETS" ||
    fail "the sites hook must refuse a template database password"
grep -Fq 'validateTesterEmail' "$TESTER" || fail "the address must be validated"
grep -Fq 'CREATE TABLE IF NOT EXISTS tester_signups' "$TESTER" ||
    fail "the tester list needs its table"
grep -Fq 'created_at timestamptz NOT NULL DEFAULT now()' "$TESTER" ||
    fail "the row must keep its creation date"
grep -Fq 'notified_at timestamptz' "$TESTER" ||
    fail "a pending row must be recognisable for a retry"
grep -Fq 'claimed_at timestamptz' "$TESTER" ||
    fail "a row must be claimable atomically before sending"
grep -Fq 'ON CONFLICT (email) DO NOTHING' "$TESTER" ||
    fail "a repeat sign-up must be idempotent"
grep -Fq 'DELETE FROM tester_signups WHERE email = $1' "$TESTER" ||
    fail "a failed mail must take the new row back"

echo "      - checking the confirmation mail is Talos Cloud-styled and says what comes next"
grep -Fq 'We will notify you when the testing phase starts.' "$TESTER" ||
    fail "the mail must say we will notify them when the testing phase starts"
grep -Fq 'Talos — The European Cloud' "$TESTER" ||
    fail "the mail footer must carry the tagline"
grep -Fq 'multipart/alternative' "$MAIL" ||
    fail "the mail must carry text and HTML alternatives"
grep -Fq "'#f4f6f8'" "$TESTER" &&
    grep -Fq "'#215da5'" "$TESTER" ||
    fail "the mail must paint from the Talos Cloud slate palette"
grep -Fq 'net.createConnection' "$MAIL" || fail "the mail must go over SMTP"

echo "      - checking the database is named talos-cloud-core"
grep -Fq 'TALOS_CLOUD_CORE_POSTGRESQL_DATABASE=talos-cloud-core' "$ENV_TEMPLATE" ||
    fail ".env.dist must declare the talos-cloud-core database"
grep -Fq 'TALOS_CLOUD_CORE' "$BOOTSTRAP" ||
    fail "the postgresql bootstrap must provision the Talos Cloud Core consumer"
grep -Fq 'CREATE DATABASE %I OWNER %I' "$BOOTSTRAP" ||
    fail "the bootstrap must quote the hyphenated database name"

echo "      - checking the pod reaches PostgreSQL and smtp4dev"
grep -Fq 'name: sites-core-db' "$MANIFEST" || fail "sites.yaml must feed the database credentials"
grep -Fq 'name: sites-mail' "$MANIFEST" || fail "sites.yaml must feed the mail transport"
grep -Fq 'sites-core-db' "$SECRETS" || fail "set-secrets must write the database secret"
grep -Fq 'reconcile_sites_mail_secret' "$SEEDER" ||
    fail "the seeder must write the mail secret"
grep -Fq 'set-role-password.sh' "$SECRETS" ||
    fail "a rotated database password must rotate the role too"
grep -Fq 'smtp4dev_available' "$SEEDER" ||
    fail "the mail secret must depend on smtp4dev being deployed"
grep -Fq 'name: postgresql' "$SITE_POLICY" ||
    fail "the sites egress policy must reach PostgreSQL"
grep -Fq 'port: 5432' "$SITE_POLICY" || fail "the sites egress policy must open PostgreSQL"
grep -Fq 'sites' "$PG_POLICY" || fail "PostgreSQL must admit the sites pods"
grep -Fq 'smtp4dev-allow-sites-smtp-egress' "$MAIL_POLICY" ||
    fail "smtp4dev must allow the sites pods to send"
grep -Fq 'port: 1025' "$MAIL_POLICY" || fail "the mail allowance must open SMTP"

echo "    tester sign-up contract is valid"
