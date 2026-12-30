#!/usr/bin/env bash
# The login theme is derived from the design system rather than restated, and the
# visitor's variant reaches it through a cookie. Both are easy to break without
# noticing — a copied colour drifts, a renamed cookie silently falls back to the
# default variant — so they are asserted here.

set -euo pipefail

fail() {
  echo "KEYCLOAK LOGIN THEME TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the keycloak login and account themes"

THEME="src/apps/keycloak/theme/login"
ACCOUNT="src/apps/keycloak/theme/account"
PROPS="$THEME/theme.properties"
CSS="$THEME/resources/css/talos-cloud.css"
ACCOUNT_PROPS="$ACCOUNT/theme.properties"
ACCOUNT_CSS="$ACCOUNT/resources/css/talos-cloud.css"
LAUNCHER="$THEME/resources/js/talos-cloud-theme.js"
WORKLOAD="src/apps/keycloak/k8s/keycloak.yaml"
REALM="src/apps/keycloak/config/realm.json"
SET_CONFIG="src/apps/keycloak/scripts/set-config.sh"
BOOTSTRAP="src/apps/keycloak/scripts/bootstrap.sh"
RUNTIME="src/design-system/js/theme.js"

for path in "$PROPS" "$CSS" "$ACCOUNT_PROPS" "$ACCOUNT_CSS" "$LAUNCHER" "$BOOTSTRAP"; do
  [ -f "$path" ] || fail "missing $path"
done
[ -x "$BOOTSTRAP" ] || fail "$BOOTSTRAP must be executable, or the apply loop skips it"

echo "      - checking the theme inherits upstream instead of forking it"
grep -qx 'parent=keycloak.v2' "$PROPS" ||
  fail "the theme must inherit keycloak.v2 — a copied template goes stale on upgrade"
grep -Eq '^styles=.*css/tokens\.css' "$PROPS" ||
  fail "the theme must load css/tokens.css, the generated palette"
grep -Eq '^styles=.*css/talos-cloud\.css' "$PROPS" ||
  fail "the theme must load css/talos-cloud.css"
grep -qx 'scripts=js/talos-cloud-theme.js' "$PROPS" ||
  fail "the theme must load js/talos-cloud-theme.js, which applies the visitor's choice"
grep -Eq '^darkMode=false' "$PROPS" ||
  fail "darkMode must be off so the design system tokens decide the mode, not the OS"

echo "      - checking no palette colour is restated"
literals="$(grep -Eh '^[[:space:]]*(background|color|border(-[a-z]+)?-color|fill|stroke)[[:space:]]*:' "$CSS" "$ACCOUNT_CSS" |
  grep -Ei '#[0-9a-f]{3,8}\b|rgba?\(|hsla?\(|oklch\(' || true)"
[ -z "$literals" ] ||
  fail "a palette colour is hard-coded; it must come from the generated tokens:
$literals"

echo "      - checking the account console maps patternfly onto the same tokens"
grep -qx 'parent=keycloak.v3' "$ACCOUNT_PROPS" ||
  fail "the account theme must inherit keycloak.v3, the console's own theme type"
grep -Eq '^styles=.*css/tokens\.css' "$ACCOUNT_PROPS" ||
  fail "the account theme must load css/tokens.css, the generated palette"
grep -Eq '^styles=.*css/talos-cloud\.css' "$ACCOUNT_PROPS" ||
  fail "the account theme must load css/talos-cloud.css"
grep -qx 'scripts=js/talos-cloud-theme.js' "$ACCOUNT_PROPS" ||
  fail "the account theme must load js/talos-cloud-theme.js"
grep -Eq '^darkMode=false' "$ACCOUNT_PROPS" ||
  fail "the account theme must not follow the operating system's dark mode"
for var in '--pf-v5-global--BackgroundColor--100: var(--background)' \
  '--pf-v5-global--Color--100: var(--foreground)' \
  '--pf-v5-global--primary-color--100: var(--primary)' \
  '--pf-v5-global--BorderColor--300: var(--border-strong)'; do
  grep -Fq -- "$var" "$ACCOUNT_CSS" ||
    fail "the account theme must map $var"
done
grep -Fq 'content: "Talos";' "$ACCOUNT_CSS" ||
  fail "the account console masthead wordmark must read Talos"

echo "      - checking the palette is generated, not committed"
grep -Fq 'build.mjs --out' "$SET_CONFIG" ||
  fail "set-config.sh must generate the theme palette from src/design-system"
grep -Fq 'create configmap keycloak-theme' "$SET_CONFIG" ||
  fail "set-config.sh must create the keycloak-theme ConfigMap"
if [ -e "src/apps/keycloak/theme/login/resources/css/tokens.css" ]; then
  fail "the generated tokens.css must not be committed — it is built at apply time"
fi

echo "      - checking the theme reaches the pod as a directory"
grep -Fq 'mountPath: /opt/keycloak/themes/${TALOS_CLOUD_ISSUER_REALM}' "$WORKLOAD" ||
  fail "the keycloak-theme ConfigMap must be mounted at /opt/keycloak/themes/talos-cloud"
for item in 'path: login/theme.properties' 'path: login/resources/css/tokens.css' \
  'path: login/resources/css/talos-cloud.css' 'path: login/resources/js/talos-cloud-theme.js' \
  'path: account/theme.properties' 'path: account/resources/css/talos-cloud.css' \
  'path: account/resources/css/tokens.css' 'path: account/resources/js/talos-cloud-theme.js'; do
  grep -Fq "$item" "$WORKLOAD" || fail "the theme volume is missing $item"
done
grep -Fq 'name: KC_SPI_THEME_STATIC_MAX_AGE' "$WORKLOAD" ||
  fail "the static cache must be off, or a browser keeps last month's stylesheet"
grep -Fq 'talos-cloud-theme-hash' "$BOOTSTRAP" ||
  fail "bootstrap.sh must roll the deployment when the theme files change"

echo "      - checking the realm points at the theme"
grep -Fq '"loginTheme": "__REALM__"' "$REALM" ||
  fail "the realm template must declare loginTheme talos-cloud for a fresh install"
grep -Fq '"accountTheme": "__REALM__"' "$REALM" ||
  fail "the realm template must declare accountTheme talos-cloud for a fresh install"
grep -Fq 'THEME="${TALOS_CLOUD_ISSUER_REALM:-${PLATFORM_NAME:-talos-cloud}}"' "$BOOTSTRAP" &&
  grep -Fq 'loginTheme=$THEME -s accountTheme=$THEME' "$BOOTSTRAP" ||
  fail "bootstrap.sh must set both themes on an existing realm, which import never rewrites"
grep -Fq 'displayName=Talos' "$BOOTSTRAP" ||
  fail "bootstrap.sh must set the login wordmark on an existing realm"

echo "      - checking the visitor's choice travels on a cookie the site writes"
grep -Fq "COOKIE_NAME = 'talos-cloud-theme'" "$RUNTIME" ||
  fail "the design system runtime must name the shared cookie"
grep -Fq 'document.cookie' "$RUNTIME" ||
  fail "the design system runtime must mirror the choice into a cookie"
grep -Fq 'domain=' "$RUNTIME" ||
  fail "the cookie must be scoped to the parent domain, or it never reaches auth.*"
grep -Fq 'samesite=lax' "$RUNTIME" ||
  fail "the cookie must be SameSite=Lax"
grep -Fq 'talos-cloud-theme=([^;]*)' "$LAUNCHER" ||
  fail "the login theme must read the same cookie the runtime writes"
for variant_file in src/design-system/tokens/variants/*.json; do
  variant="$(basename "$variant_file" .json)"
  grep -Fq "'$variant'" "$LAUNCHER" ||
    fail "the login theme must recognise the '$variant' variant"
done
default_variant="$(jq -r '.meta.defaultVariant' src/design-system/tokens/talos-cloud.tokens.json)"
grep -Fq "var variant = '${default_variant}';" "$LAUNCHER" ||
  fail "the login theme's default must be the design system's default variant"

echo "      - checking a failed theme probe reports the diagnostic"
TESTDIR="$(mktemp -d)"
trap 'rm -r "$TESTDIR"' EXIT
mkdir -p "$TESTDIR/bin"
cat >"$TESTDIR/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" get configmap keycloak-theme "*) printf '%s\n' '{"data":{"tokens.css":"x"}}'; exit 0 ;;
  *" get deployment keycloak "*) exit 0 ;;
  *" rollout status deployment/keycloak "*) exit 0 ;;
  *" patch deployment keycloak "*) exit 0 ;;
  *" exec deployment/keycloak "*)
    echo "Error from server: the theme directory is unreadable" >&2
    exit 1
    ;;
esac
exit 0
STUB
chmod +x "$TESTDIR/bin/kubectl"
if PATH="$TESTDIR/bin:$PATH" TALOS_CLOUD_NAMESPACE=talos-cloud \
  TALOS_CLOUD_ENV=local TALOS_CLOUD_ISSUER_REALM=talos-cloud \
  bash "$BOOTSTRAP" >"$TESTDIR/out" 2>&1; then
  fail "a failed theme probe must fail bootstrap.sh"
fi
grep -Fq 'the talos-cloud theme is not mounted in the pod: Error from server' "$TESTDIR/out" ||
  fail "bootstrap.sh must include kubectl's diagnostic in the theme probe failure"
