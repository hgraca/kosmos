#!/usr/bin/env bash
# Registers Keycloak as Forgejo's OAuth2 source. Idempotent: an existing source
# named keycloak is left alone, because Forgejo stores it in the database rather
# than in app.ini — changing it is `forgejo admin auth update-oauth`.
#
# No group grants instance administration: running the forge is operator work,
# done through the CLI. A platform user administers their own organisation.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
KUBECTL=(kubectl --kubeconfig ".kube/config")

for var in FORGEJO_OIDC_CLIENT_ID FORGEJO_OIDC_CLIENT_SECRET; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status deployment/forgejo --timeout=180s

# On a fresh cluster Keycloak's apply may still be importing the realm when this
# runs. The discovery URL is the readiness signal the provider needs, so wait for
# it instead of failing the whole apply.
code=""
for _ in $(seq 1 60); do
    code="$(curl -s -o /dev/null -w '%{http_code}' \
        https://auth.kosmos.local/realms/kosmos/.well-known/openid-configuration 2>/dev/null || true)"
    if [ "${code}" = "200" ]; then break; fi
    sleep 5
done
if [ "${code}" != "200" ]; then
    echo "Keycloak discovery did not answer (HTTP ${code:-none})" >&2
    exit 1
fi

existing="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec deployment/forgejo -- forgejo -w /data admin auth list 2>/dev/null || true)"
source_id="$(awk '/keycloak/ {print $1; exit}' <<<"$existing")"

# Editing app.ini cannot change a source Forgejo keeps in its database, so an
# existing one is updated in place. `add` is the fallback when the list raced a
# restart and came back empty.
ACTION="add-oauth"
if [ -n "$source_id" ]; then
    ACTION="update-oauth"
fi
ID_ARGS=()
if [ "$ACTION" = "update-oauth" ]; then
    ID_ARGS=(--id "$source_id")
fi

if ! out="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec deployment/forgejo -- \
    forgejo -w /data admin auth "$ACTION" "${ID_ARGS[@]}" \
    --name keycloak \
    --provider openidConnect \
    --key "$FORGEJO_OIDC_CLIENT_ID" \
    --secret "$FORGEJO_OIDC_CLIENT_SECRET" \
    --auto-discover-url "https://auth.kosmos.local/realms/kosmos/.well-known/openid-configuration" \
    --scopes "openid email profile groups" \
    --group-claim-name groups \
    --admin-group "" 2>&1)"; then
    if grep -Fq 'already exists' <<<"$out"; then
        echo "Keycloak authentication source already registered"
        exit 0
    fi
    printf '%s\n' "$out" >&2
    exit 1
fi

echo "Forgejo authentication source keycloak is in place"
