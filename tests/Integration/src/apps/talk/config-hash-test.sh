#!/usr/bin/env bash
# The Talk Janus config is a subPath Secret mount, which never refreshes in a
# running pod; the overlay carries a pod-template hash so a changed Secret rolls
# the backend.

set -euo pipefail

fail() {
  echo "TALK CONFIG HASH TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the Talk Janus config restart-on-change"

HASH="gitops/local/manifests/talos-cloud/talk/config-hash.yaml"
TURN_HASH="gitops/local/manifests/talos-cloud/talk/turn-credentials-hash.yaml"
KUST="gitops/local/manifests/talos-cloud/talk/kustomization.yaml"
SECRETS="src/scripts/local-secrets.sh"

[ -f "$HASH" ] || fail "missing $HASH"
[ -f "$TURN_HASH" ] || fail "missing $TURN_HASH"
grep -Fq 'kind: Deployment' "$HASH" || fail "the hash patch must target a Deployment"
grep -Fq 'name: talk' "$HASH" || fail "the hash patch must target the talk Deployment"
grep -Eq 'talos-cloud-config-hash: "[0-9a-f]{16}"' "$HASH" ||
  fail "the talk Deployment must carry a 16-char config hash annotation"
grep -Eq 'talos-cloud-credentials-hash: "[0-9a-f]{16}"' "$HASH" ||
  fail "the talk Deployment must carry a 16-char credentials hash annotation"
grep -Fq 'name: talk-turn' "$TURN_HASH" ||
  fail "the credentials hash patch must target the talk-turn Deployment"
grep -Eq 'talos-cloud-credentials-hash: "[0-9a-f]{16}"' "$TURN_HASH" ||
  fail "the talk-turn Deployment must carry a 16-char credentials hash annotation"
grep -Fq 'config-hash.yaml' "$KUST" &&
  grep -Fq 'turn-credentials-hash.yaml' "$KUST" ||
  fail "the talk overlay must apply both hash patches"
grep -Fq 'talos-cloud-config-hash' "$SECRETS" &&
  grep -Fq 'talos-cloud-credentials-hash' "$SECRETS" ||
  fail "local-secrets.sh must write both talk hash annotations"
grep -Fq 'sha256sum "$janus_config"' "$SECRETS" ||
  fail "local-secrets.sh must hash the rendered Janus configuration"
grep -Fq 'signaling_secret" "$turn_secret" "$internal_secret' "$SECRETS" ||
  fail "local-secrets.sh must hash the talk credentials for both deployments"

echo "      - checking the committed hashes match the rendered inputs"
if [ -n "${TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE:-}" ] &&
  [ -r "${TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE:-}" ] &&
  command -v sops >/dev/null 2>&1 && command -v yq >/dev/null 2>&1; then
  decrypted="$(SOPS_AGE_KEY_FILE="$TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE" sops -d \
    gitops/local/manifests/talos-cloud/talk/talk-credentials.sops.yaml)" ||
    fail "could not decrypt talk-credentials.sops.yaml"
  signaling="$(yq -r '.stringData["signaling-secret"]' <<<"$decrypted")"
  turn="$(yq -r '.stringData["turn-secret"]' <<<"$decrypted")"
  internal="$(yq -r '.stringData["internal-secret"]' <<<"$decrypted")"
  expected="$(INTERNAL_SECRET="$internal" envsubst '${INTERNAL_SECRET}' \
    < src/apps/talk/config/janus.jcfg | sha256sum | cut -c1-16)"
  grep -Fq "talos-cloud-config-hash: \"${expected}\"" "$HASH" ||
    fail "talk config-hash.yaml is stale; run src/scripts/local-secrets.sh"
  expected_creds="$(printf '%s\n%s\n%s\n' "$signaling" "$turn" "$internal" |
    sha256sum | cut -c1-16)"
  grep -Fq "talos-cloud-credentials-hash: \"${expected_creds}\"" "$HASH" &&
    grep -Fq "talos-cloud-credentials-hash: \"${expected_creds}\"" "$TURN_HASH" ||
    fail "talk credentials hashes are stale; run src/scripts/local-secrets.sh"
fi

echo "    - the Talk Janus config restart-on-change is valid"
