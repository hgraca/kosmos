#!/usr/bin/env bash
# The design tokens are the single source of colour: applications import CSS
# generated from them and never restate a colour. Every variant must satisfy
# WCAG AA in both modes, or the build refuses to emit anything.

set -euo pipefail

fail() {
  echo "KOSMOS TOKENS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the design tokens"

CONTRACT="tokens/kosmos.tokens.json"
VARIANTS="tokens/variants"
BUILD="tokens/build.mjs"
APP="src/apps/sites/platform"

for f in "$CONTRACT" "$BUILD" "$APP/src/styles/app.css" "$APP/package.json"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the shared contract"
for key in meta typography radius spacing; do
  grep -q "\"$key\"" "$CONTRACT" || fail "the contract must define '$key'"
done
grep -q '"colorSpace": "oklch"' "$CONTRACT" || fail "the contract must declare oklch"

echo "      - checking every variant is complete and accessible"
# build.mjs validates completeness and AA for both modes, and fails if any miss.
node "$BUILD" --check || fail "a variant fails validation or WCAG AA"

echo "      - checking the variants stay recognisably different"
mapfile -t names < <(ls "$VARIANTS"/*.json | xargs -n1 basename | sed 's/\.json$//')
[ "${#names[@]}" -ge 3 ] || fail "expected three variants, found ${#names[@]}"
if [ "${#names[@]}" -gt 1 ]; then
  primaries=""
  for n in "${names[@]}"; do
    p="$(node -e "console.log(require('./$VARIANTS/' + process.argv[1]).light.primary)" "$n.json")"
    grep -qxF "$p" <<<"$primaries" && fail "variants $n and another share a primary colour"
    primaries="$primaries$p"$'\n'
  done
fi

echo "      - checking the app consumes tokens, not raw palette classes"
if grep -rqE 'bg-base-|text-base-content|border-base-content' \
  "$APP/src/pages" "$APP/src/components" "$APP/src/layouts"; then
  fail "application code must use semantic tokens, not palette classes"
fi
for token in background surface foreground primary accent border muted; do
  grep -q -- "--color-$token:" "$APP/src/styles/app.css" ||
    fail "app.css must map the '$token' token"
done
grep -q 'tokens.generated.css' "$APP/src/styles/app.css" ||
  fail "app.css must import the generated tokens"

echo "      - checking the app generates tokens before it builds"
grep -q 'build-tokens.mjs' "$APP/package.json" ||
  fail "the build must regenerate the tokens first"

echo "      - checking the site repository receives the token source"
grep -q 'shared="${8:-}"' src/scripts/seed-platform.sh ||
  fail "seed_site must accept shared dirs"
if ! grep -A4 'org-${PLATFORM_ORG}' src/scripts/seed-platform.sh | grep -Fq '"tokens"'; then
  fail "the platform site must be seeded with tokens/"
fi

echo "    design tokens are valid"
