#!/usr/bin/env bash
# Every environment's GitOps tree carries an overlay exactly for the apps its
# ENVIRONMENTS/DISABLED markers admit, through the shared app_applies rule.

set -euo pipefail

fail() {
  echo "APPLY GUARD TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating that the GitOps trees honour every app's markers"

HELPER="src/scripts/app-applies.sh"
[ -f "$HELPER" ] || fail "Missing the shared rule: $HELPER"

echo "      - checking the shared rule reads both markers"
applies() { # <app> <env>
  (TALOS_CLOUD_ENV="$2" bash -c '. "$1"; app_applies "$2"' _ "$HELPER" "$1")
}
if ! applies keycloak local; then
  fail "an app with neither marker must apply everywhere"
fi
if applies smtp4dev staging; then
  fail "smtp4dev must not apply outside its ENVIRONMENTS"
fi
if ! applies smtp4dev local; then
  fail "smtp4dev must apply in local"
fi
if applies openbao local; then
  fail "a DISABLED app must not apply anywhere"
fi

echo "      - checking a parked app has no overlay in any GitOps tree"
if find gitops -type d -path '*/manifests/*/openbao' | grep -q .; then
  fail "a DISABLED app must not appear in a GitOps tree"
fi

echo "      - checking an environment-gated app appears only where its marker admits it"
[ -d gitops/local/manifests/talos-cloud/smtp4dev ] ||
  fail "local must carry the smtp4dev overlay"
for env in demo staging prod; do
  if [ -d "gitops/$env/manifests/talos-cloud/smtp4dev" ]; then
    fail "gitops/$env must not carry smtp4dev (ENVIRONMENTS is local only)"
  fi
done
[ -d gitops/local/manifests/talos-cloud/garage ] && [ -d gitops/demo/manifests/talos-cloud/garage ] ||
  fail "garage applies in local and demo, so both trees must carry it"
for env in staging prod; do
  if [ -d "gitops/$env/manifests/talos-cloud/garage" ]; then
    fail "gitops/$env must not carry garage (ENVIRONMENTS is local and demo)"
  fi
done

echo "      - checking every app admitted by local has an overlay"
missing=""
for app_dir in src/apps/*/k8s; do
  app="$(basename "$(dirname "$app_dir")")"
  [ "$app" = "_template" ] && continue
  ( . "$HELPER"; app_applies "$app" ) || continue
  if find gitops/local/manifests -type d -name "$app" | grep -q .; then
    continue
  fi
  missing="$missing $app"
done
[ -z "$missing" ] || fail "the local GitOps tree is missing overlays for:$missing"
[ -d gitops/local/manifests/kube-system/coredns ] ||
  fail "coredns has no manifests of its own; its in-cluster hosts refresh uses its own overlay"

echo "    - the GitOps trees honour every app's markers"
