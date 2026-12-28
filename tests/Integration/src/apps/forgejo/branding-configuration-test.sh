#!/usr/bin/env bash
# Forgejo wears the Talos Cloud name and brand.
# Images come from the design-system brand assets.

set -euo pipefail

fail() {
  echo "FORGEJO BRANDING TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the forgejo branding"

CONFIG="src/apps/forgejo/config/app.ini.template"
SCRIPT="src/apps/forgejo/scripts/set-config.sh"
WORKLOAD="src/apps/forgejo/k8s/forgejo.yaml"
BRAND="src/design-system/assets/brand"

for f in "$CONFIG" "$SCRIPT" "$WORKLOAD"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the app wears the product name and tagline"
grep -Fq 'APP_NAME = Talos' "$CONFIG" || fail "app.ini must name the product Talos"
grep -Fq 'APP_SLOGAN = The European Cloud' "$CONFIG" || fail "app.ini must carry the tagline"
grep -Fq 'APP_DISPLAY_NAME_FORMAT = {APP_NAME} — {APP_SLOGAN}' "$CONFIG" ||
  fail "the display name must read Talos — The European Cloud"
if grep -Fq 'APP_NAME = Forgejo' "$CONFIG"; then
  fail "app.ini must not keep Forgejo's own app name"
fi

echo "      - checking the brand images come from the design system"
declare -A assets=(
  [logo.svg]="icon/favicon.svg"
  [favicon.svg]="icon/favicon.svg"
  [favicon.png]="icon/apple-touch-icon-180.png"
  [apple-touch-icon.png]="icon/apple-touch-icon-180.png"
  [logo.png]="icon/icon-512.png"
  [avatar_default.png]="icon/icon-192.png"
)
grep -Fq "BRAND=\"$BRAND\"" "$SCRIPT" || fail "set-config.sh must read the shared brand assets from $BRAND"
for key in "${!assets[@]}"; do
  src="${assets[$key]}"
  [ -f "$BRAND/$src" ] || fail "the design system is missing the brand asset $src"
  grep -Fq "$key=\$BRAND/$src" "$SCRIPT" ||
    fail "set-config.sh must map $key to $BRAND/$src"
done

echo "      - checking the brand images are published with the theme"
grep -Fq "\"\${brand_from_file[@]}\"" "$SCRIPT" ||
  fail "the forgejo-theme ConfigMap must publish the brand assets"
grep -Fq 'forgejo-theme' "$SCRIPT" || fail "set-config.sh must publish the forgejo-theme ConfigMap"
for key in "${!assets[@]}"; do
  grep -Fq -- "- key: $key" "$WORKLOAD" || fail "the brand volume must carry $key"
done

echo "      - checking Forgejo serves the brand from its custom public root"
grep -Fq 'mountPath: /data/gitea/public/assets/img' "$WORKLOAD" ||
  fail "the brand images must mount at /data/gitea/public/assets/img"
if ! grep -Eq 'mkdir -p .*public/assets/img' "$WORKLOAD"; then
  fail "the init container must create the brand asset directory"
fi
grep -Fq 'name: brand-assets' "$WORKLOAD" || fail "the brand assets must be a named volume"
if ! awk '
  /^        - name: brand-assets$/ { brand = 1; next }
  brand && /^        - name: / { brand = 0 }
  brand && /^[[:space:]]+name: forgejo-theme$/ { found = 1 }
  END { exit !found }
' "$WORKLOAD"; then
  fail "the brand volume must read the forgejo-theme ConfigMap"
fi

echo "      - checking the GitOps overlays carry the same brand keys"
for env in demo staging prod; do
  OVERLAY="gitops/$env/manifests/talos-cloud/forgejo/kustomization.yaml"
  [ -f "$OVERLAY" ] || fail "missing $OVERLAY"
  for key in "${!assets[@]}"; do
    src="${assets[$key]}"
    grep -Fq "$key=../../../../../$BRAND/$src" "$OVERLAY" ||
      fail "$OVERLAY must map $key to $BRAND/$src"
  done
done

echo "    - forgejo branding is valid"
