#!/usr/bin/env bash
# DSAR and breach operations: the contact channel is configurable, and the
# procedures and registers carry the operational steps, timelines and columns.

set -euo pipefail

fail() {
  echo "DSAR BREACH OPS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating DSAR and breach operations"

CONTACT="src/apps/sites/platform/src/legal/contact.mjs"
PRIVACY="src/apps/sites/platform/src/legal/privacy.mjs"
DSAR="docs/legal/dsar-procedure.md"
DSAR_REG="docs/legal/dsar-register.md"
BREACH="docs/legal/breach-response.md"
BREACH_REG="docs/legal/breach-register.md"
README="docs/legal/README.md"

for f in "$CONTACT" "$PRIVACY" "$DSAR" "$DSAR_REG" "$BREACH" "$BREACH_REG" "$README"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the privacy contact is deployment-configurable"
grep -Fq 'PUBLIC_PRIVACY_CONTACT' "$CONTACT" ||
  fail "contact module must read PUBLIC_PRIVACY_CONTACT"
grep -Fq 'PUBLIC_CONTROLLER_CONTACT' "$CONTACT" ||
  fail "contact module must read PUBLIC_CONTROLLER_CONTACT"
grep -Fq 'PRIVACY_CONTACT' "$PRIVACY" ||
  fail "privacy notice must use the configured privacy contact"
grep -Fq 'CONTROLLER_CONTACT' "$PRIVACY" ||
  fail "privacy notice must use the configured controller contact"
grep -Fq 'procEnv.PUBLIC_PRIVACY_CONTACT' "$CONTACT" ||
  fail "the contact module must resolve the privacy address in build and runtime"
grep -Fq 'procEnv.PUBLIC_CONTROLLER_CONTACT' "$CONTACT" ||
  fail "the contact module must resolve the controller address in build and runtime"
grep -Fq "PUBLIC_PRIVACY_CONTACT', value: process.env.PUBLIC_PRIVACY_CONTACT" src/apps/sites/sync.js ||
  fail "the builder Job must receive the privacy contact address"
grep -Fq "PUBLIC_CONTROLLER_CONTACT', value: process.env.PUBLIC_CONTROLLER_CONTACT" src/apps/sites/sync.js ||
  fail "the builder Job must receive the controller contact address"
for var in PUBLIC_PRIVACY_CONTACT PUBLIC_CONTROLLER_CONTACT; do
  grep -Fq "name: ${var}" src/apps/sites/k8s/sites.yaml ||
    fail "the sites Deployment must receive ${var}"
  grep -Fq "name: ${var}" src/apps/sites/k8s/sync.yaml ||
    fail "the sync Deployment must receive ${var}"
  grep -Fq "value: \${${var}}" src/apps/sites/k8s/sites.yaml ||
    fail "the sites Deployment must render ${var} through envsubst"
  grep -Fq "value: \${${var}}" src/apps/sites/k8s/sync.yaml ||
    fail "the sync Deployment must render ${var} through envsubst"
  case "$var" in
    PUBLIC_PRIVACY_CONTACT) value="privacy@talos-cloud.eu" ;;
    PUBLIC_CONTROLLER_CONTACT) value="hallo@talos-cloud.eu" ;;
  esac
  grep -Fq "$value" gitops/local/manifests/talos-cloud/sites/kustomization.yaml ||
    fail "the local GitOps overlay must resolve ${var}"
  grep -Fq "$var" src/scripts/qa-branch.sh ||
    fail "branch preview rendering must pass ${var} through envsubst"
done
grep -Fq 'PUBLIC_PRIVACY_CONTACT=privacy@talos-cloud.eu' .env.dist ||
  fail ".env.dist must declare the default privacy contact"
grep -Fq 'PUBLIC_CONTROLLER_CONTACT=hallo@talos-cloud.eu' .env.dist ||
  fail ".env.dist must declare the default controller contact"
grep -Fq 'CONTACT_TAG' src/apps/sites/sync.js &&
  grep -Fq 'wantedStamp(head) === stampFor(owner)' src/apps/sites/sync.js ||
  fail "a contact change must rebuild published sites"

echo "      - checking the DSAR procedure covers rights, identity and deadlines"
for marker in 'Access (Art. 15)' 'Rectification (Art. 16)' 'Erasure (Art. 17)' \
  'Restriction (Art. 18)' 'Objection (Art. 21)' 'Portability (Art. 20)' \
  'Identity verification' 'One month from receipt' 'keycloak_disable_user'; do
  grep -Fq "$marker" "$DSAR" || fail "DSAR procedure is missing: $marker"
done
grep -Fq 'Template only' "$DSAR_REG" ||
  fail "DSAR register must state it is a template only"
grep -Fq 'Due date' "$DSAR_REG" || fail "DSAR register needs a due date column"

echo "      - checking the breach runbook and register"
for marker in '72 hours' 'Art. 33(3)' 'Art. 34' 'Detection hooks' \
  'audit.jsonl' 'Notification templates'; do
  grep -Fq "$marker" "$BREACH" || fail "breach response is missing: $marker"
done
grep -Fq 'Template only' "$BREACH_REG" ||
  fail "breach register must state it is a template only"
for marker in 'Detected at' 'Likely consequences' 'Measures taken' \
  'Notified supervisory authority'; do
  grep -Fq "$marker" "$BREACH_REG" || fail "breach register is missing: $marker"
done

echo "      - checking the legal README indexes the operational files"
grep -Fq 'dsar-procedure.md' "$README" || fail "README must index the DSAR procedure"
grep -Fq 'breach-response.md' "$README" || fail "README must index the breach response"

echo "    DSAR and breach operations contract is valid"
