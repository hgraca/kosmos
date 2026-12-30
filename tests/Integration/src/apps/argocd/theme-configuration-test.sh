#!/usr/bin/env bash
# The Argo CD theme: one generated token sheet, a stylesheet that maps argo-ui
# onto the tokens, and the pre-paint script that reads the design choice.

set -euo pipefail

fail() {
  echo "ARGOCD THEME TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the Argo CD design-system theme"

CSS="src/apps/argocd/theme/talos-cloud.css"
JS="src/apps/argocd/theme/talos-cloud-theme.js"

for f in "$CSS" "$JS" src/apps/argocd/scripts/render-theme.sh; do
  [ -f "$f" ] || fail "missing $f"
done
[ -x src/apps/argocd/scripts/render-theme.sh ] || fail "render-theme.sh must be executable"

echo "      - checking the theme CSS uses the design tokens, never a literal colour"
grep -Fq '@import "./tokens.css"' "$CSS" || fail "talos-cloud.css must import the generated tokens.css"
grep -Fq 'var(--' "$CSS" || fail "talos-cloud.css must paint with the design tokens"
if grep -Eq '#[0-9a-fA-F]{3,6}\b' "$CSS"; then
  fail "talos-cloud.css must not name a literal hex colour"
fi
for token in background surface surface-raised foreground foreground-muted primary primary-foreground border sidebar success danger; do
  grep -Fq "var(--${token})" "$CSS" || fail "talos-cloud.css does not use the --${token} token"
done
# Every rule is scoped under the attribute the pre-paint script sets, so it
# outranks argo-ui's two-class .theme-* rules without !important.
if grep -Eq '^[[:space:]]*\.(argo|sidebar|cd-|white-box|login)' "$CSS"; then
  fail "every stylesheet rule must be scoped under :root[data-talos-cloud]"
fi
if [ "$(grep -cE '^[[:space:]]+[a-z-]+:.*!important' "$CSS")" -gt 1 ]; then
  fail "!important belongs to the inline body background alone"
fi

echo "      - checking every overlay commits the generated token sheet"
src/apps/argocd/scripts/render-theme.sh --check ||
  fail "committed argocd tokens.css is stale; run src/apps/argocd/scripts/render-theme.sh"

echo "      - checking the pre-paint script's query, cookie and default behaviour"
node - "$JS" <<'NODE' || fail "talos-cloud-theme.js did not behave as specified"
const fs = require('node:fs');
const vm = require('node:vm');
const code = fs.readFileSync(process.argv[2], 'utf8');

function run({ search = '', cookie = '', hostname = 'argocd.talos-cloud.local' } = {}) {
  const attrs = {};
  const writes = [];
  const document = {
    documentElement: {
      setAttribute(k, v) { attrs[k] = v; },
      style: {},
    },
    get cookie() { return cookie; },
    set cookie(v) { writes.push(v); },
  };
  const window = {
    location: { search, hostname },
    matchMedia: () => ({ matches: false, addEventListener() {} }),
  };
  vm.runInNewContext(code, { document, window, URLSearchParams, decodeURIComponent });
  return { attrs, writes };
}

let out = run({ search: '?talos-cloud-theme=nord:dark' });
if (out.attrs['data-talos-cloud'] !== 'nord' || out.attrs['data-mode'] !== 'dark') {
  throw new Error('query variant:mode was not applied: ' + JSON.stringify(out.attrs));
}
if (!out.writes.some((c) => c.includes('talos-cloud-theme=nord:dark') && c.includes('domain=talos-cloud.local'))) {
  throw new Error('a query choice was not mirrored into the parent-domain cookie: ' + JSON.stringify(out.writes));
}

out = run({ cookie: 'talos-cloud-theme=' + encodeURIComponent('zinc:light') });
if (out.attrs['data-talos-cloud'] !== 'zinc' || out.attrs['data-mode'] !== 'light') {
  throw new Error('cookie variant:mode was not applied: ' + JSON.stringify(out.attrs));
}

out = run({ search: '?talos-cloud-theme=dracula:dark', cookie: 'talos-cloud-theme=' + encodeURIComponent('zinc:light') });
if (out.attrs['data-talos-cloud'] !== 'dracula') {
  throw new Error('the query must beat the cookie: ' + JSON.stringify(out.attrs));
}

out = run();
if (out.attrs['data-talos-cloud'] !== 'slate' || 'data-mode' in out.attrs) {
  throw new Error('without a choice it must default to slate and leave the mode to the OS: ' + JSON.stringify(out.attrs));
}

out = run({ cookie: 'talos-cloud-theme=' + encodeURIComponent('%E0%A4%A') });
if (out.attrs['data-talos-cloud'] !== 'slate' || 'data-mode' in out.attrs) {
  throw new Error('a malformed cookie must fall back to slate, not throw: ' + JSON.stringify(out.attrs));
}

out = run({ search: '?talos-cloud-theme=bogus:dark' });
if (out.attrs['data-talos-cloud'] !== 'slate' || out.attrs['data-mode'] !== 'dark') {
  throw new Error('an unknown variant must fall back to slate, keeping the valid mode: ' + JSON.stringify(out.attrs));
}

out = run({ search: '?talos-cloud-theme=contrast' });
if (out.attrs['data-talos-cloud'] !== 'contrast' || 'data-mode' in out.attrs) {
  throw new Error('a variant-only query must leave the mode unset: ' + JSON.stringify(out.attrs));
}
if (!out.writes.some((c) => c.includes('talos-cloud-theme=contrast:light'))) {
  throw new Error('a variant-only query must still persist the resolved mode: ' + JSON.stringify(out.writes));
}
NODE

echo "      - checking the overlay mounts the theme and points Argo CD at it"
for env in demo local; do
  overlay="gitops/$env/manifests/argocd/argocd"
  grep -Fq 'ui.cssurl: "./theme/talos-cloud.css"' "$overlay/helmchart-values.yaml" ||
    fail "$env: argocd-cm must load the theme stylesheet from /shared/app/theme"
  grep -Fq 'mountPath: /shared/app/theme' "$overlay/helmchart-values.yaml" ||
    fail "$env: the server must mount the theme ConfigMap under /shared/app"
  grep -Fq 'talos-cloud-theme.js=../../../../../src/apps/argocd/theme/talos-cloud-theme.js' "$overlay/kustomization.yaml" ||
    fail "$env: the argocd-theme ConfigMap must carry the pre-paint script"
  grep -Fq 'talos-cloud.css=../../../../../src/apps/argocd/theme/talos-cloud.css' "$overlay/kustomization.yaml" ||
    fail "$env: the argocd-theme ConfigMap must carry the theme stylesheet"
done

echo "    - the Argo CD theme is valid"
