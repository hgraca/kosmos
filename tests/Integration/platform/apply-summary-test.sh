#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "APPLY SUMMARY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating apply summary: credentials and URLs at end of make apply"

MAKEFILE_PATH="Makefile"
CONSOLIDATED_SCRIPT="src/scripts/show-credentials.sh"

# ─── Test 1: Makefile wiring ────────────────────────────────────────────────

echo "      - checking apply target calls \$(MAKE) creds after 'Talos Cloud configs applied'"

if [ ! -f "$MAKEFILE_PATH" ]; then
  fail "Missing Makefile"
fi

apply_target_body="$({
  awk '
    BEGIN { in_target = 0 }
    /^apply:/ { in_target = 1; next }
    in_target == 1 && /^[[:alnum:]_.-]+:/ { exit }
    in_target == 1 { print }
  ' "$MAKEFILE_PATH"
} || true)"

if [ -z "$apply_target_body" ]; then
  fail "Could not read apply target body from Makefile"
fi

if ! grep -Eq '\$\(MAKE\) creds' <<<"$apply_target_body"; then
  fail "apply target does not call \$(MAKE) creds"
fi

# Verify $(MAKE) creds appears after the "Talos Cloud configs applied" message
applied_line="$(grep -n 'Talos Cloud configs applied' "$MAKEFILE_PATH" | head -1 | cut -d: -f1 || true)"
make_creds_line="$(grep -n '\$(MAKE) creds' "$MAKEFILE_PATH" | head -1 | cut -d: -f1 || true)"

if [ -z "$applied_line" ]; then
  fail "Makefile does not contain the 'Talos Cloud configs applied' message"
fi

if [ -z "$make_creds_line" ]; then
  fail "Makefile does not contain a \$(MAKE) creds call"
fi

if [ "$make_creds_line" -le "$applied_line" ]; then
  fail "\$(MAKE) creds (line $make_creds_line) must appear AFTER 'Talos Cloud configs applied' (line $applied_line) in the apply target"
fi

# ─── Test 2: URLs section exists in show-credentials.sh ─────────────────────

echo "      - checking show-credentials.sh contains a Service URLs section"

if [ ! -x "$CONSOLIDATED_SCRIPT" ]; then
  fail "Missing executable consolidated credentials script at $CONSOLIDATED_SCRIPT"
fi

required_urls=(
  'https://git.talos-cloud.local'
  'https://traefik.talos-cloud.local/dashboard/'
)
# The script derives the host from PLATFORM_DOMAIN instead of restating it.
for url in 'https://git.%s' 'https://traefik.%s/dashboard/'; do
  if ! grep -Fq "$url" "$CONSOLIDATED_SCRIPT"; then
    fail "show-credentials.sh is missing required URL template: $url"
  fi
done
# The provider's address is the issuer's origin, so the script derives it rather
# than carrying a copy that can drift from the manifests.
if ! grep -Fq 'TALOS_CLOUD_ISSUER' "$CONSOLIDATED_SCRIPT"; then
  fail "show-credentials.sh must take the provider URL from TALOS_CLOUD_ISSUER"
fi

# ─── Test 3: Script runtime output — URLs section present ───────────────────

echo "      - checking show-credentials.sh outputs a Service URLs section at runtime"

mkdir -p ".ai/tmp"
stub_bin_dir=".ai/tmp/apply-summary-test-bin"
mkdir -p "$stub_bin_dir"

cat > "$stub_bin_dir/kubectl" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$stub_bin_dir/kubectl"

script_output="$({
  PATH="$stub_bin_dir:$PATH" \
  TALOS_CLOUD_NAMESPACE="talos-cloud" \
  TALOS_CLOUD_ISSUER="https://auth.talos-cloud.local/realms/talos-cloud" \
  VALKEY_ADMIN_PASSWORD="valkey-admin-pass" \
  "$CONSOLIDATED_SCRIPT" 2>&1
} || true)"

if [ -z "$script_output" ]; then
  fail "show-credentials.sh produced no output"
fi

# URLs must appear in the output
for url in "${required_urls[@]}"; do
  if ! grep -Fq "$url" <<<"$script_output"; then
    fail "show-credentials.sh output is missing required URL: $url"
  fi
done
# The provider address is the issuer's origin, derived: a wrong strip would
# print the realm URL as the console.
if ! grep -Eq 'Keycloak: +https://auth\.talos-cloud\.local$' <<<"$script_output"; then
  fail "show-credentials.sh must print the provider's origin, not the realm URL"
fi

# ─── malformed issuer is refused, not printed ───────────────────────────────

echo "      - checking a malformed issuer is refused"

if out="$(PATH="$stub_bin_dir:$PATH" TALOS_CLOUD_ISSUER="https://auth.example.com" \
  "$CONSOLIDATED_SCRIPT" 2>&1)"; then
  fail "show-credentials.sh must refuse an issuer that names no realm"
fi
case "$out" in
  *"must be a realm issuer"*) ;;
  *) fail "the refusal must name the issuer shape, got: $out" ;;
esac
if out="$(PATH="$stub_bin_dir:$PATH" TALOS_CLOUD_ISSUER="/realms/talos-cloud" \
  "$CONSOLIDATED_SCRIPT" 2>&1)"; then
  fail "show-credentials.sh must refuse an issuer with no scheme"
fi
case "$out" in
  *"must be an absolute URL"*) ;;
  *) fail "the refusal must name the scheme rule, got: $out" ;;
esac
if out="$(PATH="$stub_bin_dir:$PATH" TALOS_CLOUD_ISSUER='https://auth.talos-cloud.local/realms/talos-cloud?x=1' \
  "$CONSOLIDATED_SCRIPT" 2>&1)"; then
  fail "show-credentials.sh must refuse an issuer carrying a query"
fi
case "$out" in
  *"query or fragment"*) ;;
  *) fail "the refusal must name the query rule, got: $out" ;;
esac
if out="$(PATH="$stub_bin_dir:$PATH" TALOS_CLOUD_ISSUER='ftp://auth.talos-cloud.local/realms/talos-cloud' \
  "$CONSOLIDATED_SCRIPT" 2>&1)"; then
  fail "show-credentials.sh must refuse a non-http(s) issuer"
fi
case "$out" in
  *"must be an absolute URL"*) ;;
  *) fail "the refusal must name the scheme rule, got: $out" ;;
esac
if out="$(PATH="$stub_bin_dir:$PATH" TALOS_CLOUD_ISSUER='https://auth.talos-cloud.local/a/../realms/talos-cloud' \
  "$CONSOLIDATED_SCRIPT" 2>&1)"; then
  fail "show-credentials.sh must refuse dot segments"
fi
case "$out" in
  *"dot segments"*) ;;
  *) fail "the refusal must name the dot-segment rule, got: $out" ;;
esac
# A prefix that itself contains /realms/ must survive the origin derivation.
nested_output="$({
  PATH="$stub_bin_dir:$PATH" \
  TALOS_CLOUD_NAMESPACE="talos-cloud" \
  TALOS_CLOUD_ISSUER="https://auth.talos-cloud.local/realms/prefix/realms/talos-cloud" \
  VALKEY_ADMIN_PASSWORD="valkey-admin-pass" \
  "$CONSOLIDATED_SCRIPT" 2>&1
} || true)"
if ! grep -Eq 'Keycloak: +https://auth\.talos-cloud\.local/realms/prefix$' <<<"$nested_output"; then
  fail "the provider origin must strip only the final /realms/<realm> suffix"
fi

# ─── Test 4: Credentials table still present in output ──────────────────────

echo "      - checking show-credentials.sh still outputs the credentials table"

if ! grep -Eiq 'application' <<<"$script_output"; then
  fail "show-credentials.sh output must include an application column/header"
fi

if ! grep -Eiq 'credential' <<<"$script_output"; then
  fail "show-credentials.sh output must include a credential column/header"
fi

if ! grep -Eiq 'username' <<<"$script_output"; then
  fail "show-credentials.sh output must include a username column/header"
fi

if ! grep -Eiq 'password' <<<"$script_output"; then
  fail "show-credentials.sh output must include a password column/header"
fi

# ─── Test 5: URLs section appears before credentials table ──────────────────

echo "      - checking URLs section appears before credentials table in output"

# Find the line number of the first URL and the header row
first_url_line="$(grep -n 'https://auth\.talos-cloud\.local' <<<"$script_output" | head -1 | cut -d: -f1 || true)"
header_line="$(grep -in 'application.*credential.*username.*password' <<<"$script_output" | head -1 | cut -d: -f1 || true)"

if [ -z "$first_url_line" ]; then
  fail "URLs section not found in output"
fi

if [ -z "$header_line" ]; then
  fail "Credentials table header not found in output"
fi

if [ "$first_url_line" -ge "$header_line" ]; then
  fail "URLs section (line $first_url_line) must appear BEFORE the credentials table header (line $header_line) in the output"
fi

echo "    - apply summary wiring and output are valid"
