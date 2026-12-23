#!/usr/bin/env bash
# A branch instance is the same app, rendered into its own namespace and hosts.
# The manifests stay the single source, so this checks the one place that turns
# them into an instance: what changes, and what must not.
set -euo pipefail

fail() {
    echo "QA RENDER TEST FAILED: $1" >&2
    exit 1
}

echo "    - validating the branch renderer"

SCRIPT="src/scripts/qa-render.sh"
[ -x "$SCRIPT" ] || fail "missing or not executable: $SCRIPT"
bash -n "$SCRIPT" || fail "$SCRIPT does not parse"

SLUG="feat-render"
NS="qa-${SLUG}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

render() { "$SCRIPT" "$SLUG" <"src/apps/sites/k8s/$1" >"$work/$1"; }

for manifest in sites.yaml sessions.yaml sync.yaml storage.yaml network-policy.yaml; do
    render "$manifest" || fail "rendering $manifest failed"
done

echo "      - checking the instance gets its own namespace"
grep -q "namespace: ${NS}$" "$work/sites.yaml" || fail "the Deployment must move to ${NS}"
if grep -q "namespace: kosmos$" "$work/sites.yaml"; then
    fail "no object may be left in the shared namespace"
fi
grep -q "namespace: ${NS}$" "$work/network-policy.yaml" ||
    fail "a NetworkPolicy in the wrong namespace fences nothing"

echo "      - checking the cluster-scoped volume is the instance's own"
grep -q "name: sites-data-pv-${SLUG}$" "$work/storage.yaml" ||
    fail "a PersistentVolume name is cluster-scoped and must not collide"
grep -q "path: \${KOSMOS_PROJECT_ROOT}/storage/qa/${SLUG}/sites$" "$work/storage.yaml" ||
    fail "the instance must keep its data outside the shared tree"

# The boot substitutes the project root before or after this renders: both orders
# have to land the instance's data in its own directory, never the shared one.
KOSMOS_PROJECT_ROOT=/project envsubst '$KOSMOS_PROJECT_ROOT' <src/apps/sites/k8s/storage.yaml |
    "$SCRIPT" "$SLUG" >"$work/storage-substituted.yaml" || fail "rendering a substituted manifest failed"
grep -q "path: /project/storage/qa/${SLUG}/sites$" "$work/storage-substituted.yaml" ||
    fail "a substituted project root must still point at the instance's own data"
grep -q "path: /project/storage/sites$" "$work/storage-substituted.yaml" &&
    fail "the instance must never mount the shared instance's data"

echo "      - checking a rebuilt image is a new tag"
grep -q "image: kosmos-sites:${NS}$" "$work/sites.yaml" || fail "the site image must carry the instance tag"
grep -q "value: kosmos-sites:${NS}$" "$work/sync.yaml" ||
    fail "a build Job must run the instance image, not the shared one"
if grep -q 'kosmos-sites:local' "$work/sites.yaml" "$work/sync.yaml"; then
    fail "no workload may keep the shared image tag"
fi

echo "      - checking the instance's own coordinates"
grep -q "value: ${NS}$" "$work/sync.yaml" || fail "the build jobs must be created in the instance namespace"
grep -A1 'name: PLATFORM_REF' "$work/sync.yaml" | grep -q "value: ${NS}$" ||
    fail "the sync must follow the ref the publish wrote, not the default branch"
grep -q "value: ${SLUG}.kosmos.local,www.${SLUG}.kosmos.local$" "$work/sites.yaml" ||
    fail "the platform hosts must be the instance's own"

echo "      - checking the server knows which instance it is"
grep -A1 'name: PLATFORM_REF' "$work/sites.yaml" | grep -q "value: ${NS}$" ||
    fail "the sites Deployment must carry the ref, or the preview reads as shared"
KOSMOS_ENV=local envsubst '$KOSMOS_ENV' <"$work/sites.yaml" |
    grep -A1 'name: KOSMOS_ENV' | grep -q 'value: local$' ||
    fail "the sites Deployment must learn its environment, or the menu hides dev apps"
grep -A1 'name: PLATFORM_REF' "$work/sync.yaml" | grep -q "value: ${NS}$" ||
    fail "the sync must follow the same ref the server serves"

echo "      - checking the shared apps stay shared"
grep -q 'value: https://git.${PLATFORM_DOMAIN}$' "$work/sites.yaml" ||
    fail "the forge is shared: its address must not be rewritten"
grep -q 'value: ${KOSMOS_ISSUER}$' "$work/sessions.yaml" ||
    fail "the identity provider is shared: its address must not be rewritten"
KOSMOS_ISSUER=https://auth.kosmos.local/realms/kosmos envsubst '$KOSMOS_ISSUER' <"$work/sessions.yaml" |
    grep -q 'value: https://auth.kosmos.local/realms/kosmos$' ||
    fail "the shared issuer must render to the provider every instance signs in to"
# The branch apply runs its own envsubst list, and a variable missing from it
# reaches the cluster as the literal placeholder. It carries the raw issuer
# alone on purpose: the derived host, prefix and realm belong to the shared
# apps, which a branch never renders.
if ! grep -Fq '$KOSMOS_ISSUER' src/scripts/qa-branch.sh; then
    fail "the branch apply must pass KOSMOS_ISSUER to envsubst"
fi
if ! grep -Fq '$KOSMOS_ENV' src/scripts/qa-branch.sh; then
    fail "the branch apply must pass KOSMOS_ENV to envsubst"
fi

echo "      - checking a slug is a DNS label or nothing"
if "$SCRIPT" 'not a slug' </dev/null >/dev/null 2>&1; then
    fail "a slug that is not a DNS label must be refused"
fi
if "$SCRIPT" </dev/null >/dev/null 2>&1; then
    fail "the renderer must refuse to run without a slug"
fi

echo "    branch renderer is valid"
