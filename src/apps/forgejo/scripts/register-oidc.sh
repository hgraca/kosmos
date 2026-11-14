#!/usr/bin/env bash
# Registers Keycloak as Forgejo's OAuth2 source. Idempotent: an existing source
# named keycloak is left alone, because Forgejo stores it in the database rather
# than in app.ini — changing it is `forgejo admin auth update-oauth`.
set -euo pipefail

KOSMOS_NAMESPACE="${KOSMOS_NAMESPACE:-kosmos}"
KUBECTL=(kubectl --kubeconfig ".kube/config")
ADMIN_GROUP="${FORGEJO_ADMIN_GROUP:-kosmos-admins}"

for var in FORGEJO_OIDC_CLIENT_ID FORGEJO_OIDC_CLIENT_SECRET; do
    if [ -z "${!var:-}" ]; then
        echo "${var} must be set in .env" >&2
        exit 1
    fi
done

"${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" rollout status deployment/forgejo --timeout=180s

existing="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec deployment/forgejo -- forgejo -w /data admin auth list 2>/dev/null || true)"
if grep -Fq 'keycloak' <<<"$existing"; then
    echo "Keycloak authentication source already registered"
    exit 0
fi

# The list above can race a restart and come back empty, so "already exists" is
# success too — re-registering is the only thing that must never happen.
if ! out="$("${KUBECTL[@]}" -n "$KOSMOS_NAMESPACE" exec deployment/forgejo -- \
    forgejo -w /data admin auth add-oauth \
    --name keycloak \
    --provider openidConnect \
    --key "$FORGEJO_OIDC_CLIENT_ID" \
    --secret "$FORGEJO_OIDC_CLIENT_SECRET" \
    --auto-discover-url "https://keycloak.kosmos.local/realms/kosmos/.well-known/openid-configuration" \
    --scopes "openid email profile groups" \
    --group-claim-name groups \
    --admin-group "$ADMIN_GROUP" 2>&1)"; then
    if grep -Fq 'already exists' <<<"$out"; then
        echo "Keycloak authentication source already registered"
        exit 0
    fi
    printf '%s\n' "$out" >&2
    exit 1
fi

echo "Registered Keycloak as the Forgejo authentication source"
