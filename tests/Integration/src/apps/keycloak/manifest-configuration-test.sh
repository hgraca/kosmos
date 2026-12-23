#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "KEYCLOAK MANIFEST TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating keycloak manifests"

WORKLOAD="src/apps/keycloak/k8s/keycloak.yaml"
INGRESS="src/apps/keycloak/k8s/ingress.yaml"
ACCOUNT="src/apps/keycloak/k8s/ingressroute-account.yaml"

# Keycloak's host and routes render from the issuer, so no override can leave
# them publishing a different address.
# The Makefile derives the default from PLATFORM_NAME; ask it for the value.
make_issuer="$(make --no-print-directory --eval='_issuer: ; @printf "%s" "$(TALOS_CLOUD_ISSUER)"' _issuer)"
[ -n "$make_issuer" ] || fail "the Makefile must declare a TALOS_CLOUD_ISSUER default"
case "$make_issuer" in
*://*/realms/*) ;;
*) fail "TALOS_CLOUD_ISSUER's default must be an absolute realm issuer: ${make_issuer}" ;;
esac
for derived in TALOS_CLOUD_ISSUER_ORIGIN TALOS_CLOUD_ISSUER_HOST TALOS_CLOUD_ISSUER_REALM TALOS_CLOUD_ISSUER_PREFIX TALOS_CLOUD_ISSUER_HTTP_PATH; do
  if ! grep -Eq "^${derived} :=" Makefile; then
    fail "the Makefile must derive ${derived} from TALOS_CLOUD_ISSUER"
  fi
done

echo "      - checking the image is pinned"
if ! grep -Eq 'image:[[:space:]]*quay\.io/keycloak/keycloak:[0-9]+\.[0-9]+\.[0-9]+@sha256:[0-9a-f]{64}([[:space:]]|$)' "$WORKLOAD"; then
  fail "keycloak must run an explicitly pinned quay.io/keycloak/keycloak release — a floating tag moves the identity provider under every client"
fi

echo "      - checking the realm is imported at startup"
if ! grep -Fq -- '--import-realm' "$WORKLOAD"; then
  fail "keycloak must start with --import-realm so the talos-cloud realm exists"
fi
if ! grep -Fq 'name: keycloak-realm' "$WORKLOAD"; then
  fail "the rendered realm ConfigMap must be mounted"
fi
if ! grep -Fq 'mountPath: /opt/keycloak/data/import' "$WORKLOAD"; then
  fail "the realm ConfigMap must be mounted at /opt/keycloak/data/import"
fi

echo "      - checking the database wiring"
if ! grep -Fq 'value: jdbc:postgresql://postgresql:5432/keycloak' "$WORKLOAD"; then
  fail "keycloak must use the shared postgresql service and its own database"
fi
db_refs="$(grep -c 'name: keycloak-db-credentials' "$WORKLOAD")"
if [ "$db_refs" -lt 2 ]; then
  fail "keycloak must read both the database username and password from keycloak-db-credentials"
fi

echo "      - checking credentials are secret refs, never literals"
if grep -A1 -Fq 'name: KC_DB_PASSWORD' "$WORKLOAD" | grep -Fq 'value:'; then
  fail "KC_DB_PASSWORD must be a secretKeyRef"
fi
if grep -A1 -Fq 'name: KC_BOOTSTRAP_ADMIN_PASSWORD' "$WORKLOAD" | grep -Fq 'value:'; then
  fail "KC_BOOTSTRAP_ADMIN_PASSWORD must be a secretKeyRef"
fi

echo "      - checking the issuer stays the public URL"
if ! grep -Fq 'value: ${TALOS_CLOUD_ISSUER_ORIGIN}${TALOS_CLOUD_ISSUER_PREFIX}' "$WORKLOAD"; then
  fail "KC_HOSTNAME must render the issuer's origin and sub-path"
fi
if ! grep -Fq 'value: ${TALOS_CLOUD_ISSUER_HTTP_PATH}' "$WORKLOAD"; then
  fail "KC_HTTP_RELATIVE_PATH must render the issuer's prefix"
fi
if ! grep -Fq 'value: xforwarded' "$WORKLOAD"; then
  fail "KC_PROXY_HEADERS must be xforwarded behind Traefik"
fi

echo "      - checking health probes use the management port"
for probe in started ready live; do
  if ! grep -Fq "path: /health/${probe}" "$WORKLOAD"; then
    fail "missing /health/${probe} probe"
  fi
done
if ! grep -Fq 'port: management' "$WORKLOAD"; then
  fail "health probes must use the management port"
fi

echo "      - checking hardening"
for check in 'runAsNonRoot: true' 'allowPrivilegeEscalation: false'; do
  if ! grep -Fq "$check" "$WORKLOAD"; then
    fail "missing hardening setting: $check"
  fi
done
# The one hardening exception: the runtime rebuild writes into the image.
if ! grep -Fq 'readOnlyRootFilesystem: false' "$WORKLOAD"; then
  fail "keycloak must document its read-only-root exception explicitly"
fi
if ! grep -Fq 'cpu: 1000m' "$WORKLOAD" || ! grep -Fq 'memory: 1Gi' "$WORKLOAD"; then
  fail "keycloak must declare its resource limits"
fi

echo "      - checking the ingress"
if ! grep -Fq 'host: ${TALOS_CLOUD_ISSUER_HOST}' "$INGRESS"; then
  fail "ingress must render the issuer's host"
fi
if ! grep -Fq 'ingressClassName: traefik' "$INGRESS"; then
  fail "ingress must use the traefik class"
fi
# The account console is answered on the same host: a
# literal there would be the drift this refactor removes.
route_count="$(grep -c -- '- match:' "$ACCOUNT" || true)"
host_rules="$(grep -cF 'Host(`' "$ACCOUNT" || true)"
issuer_rules="$(grep -cF 'Host(`${TALOS_CLOUD_ISSUER_HOST}`)' "$ACCOUNT" || true)"
[ "$route_count" -eq "$host_rules" ] && [ "$host_rules" -eq "$issuer_rules" ] ||
  fail "every account-console route must render the issuer's host"
if ! grep -Fq 'PathPrefix(`${TALOS_CLOUD_ISSUER_PREFIX}/realms/${TALOS_CLOUD_ISSUER_REALM}/account`)' "$ACCOUNT"; then
  fail "the account-console route must render the issuer's prefix and realm"
fi
if ! grep -Fq 'PathPrefix(`${TALOS_CLOUD_ISSUER_PREFIX}/realms/master/account`)' "$ACCOUNT"; then
  fail "the master account route must render the issuer's prefix"
fi

# The placeholders above prove the manifests read the issuer; this proves the
# values they read are the issuer's, prefix included, which is what a prefixed
# deployment is broken by when a derivation drifts.
echo "      - checking a prefixed issuer renders"
prefixed="https://auth.talos-cloud.local/id/realms/talos-cloud"
derived="$(make -s TALOS_CLOUD_ISSUER="$prefixed" --eval='issuer-probe: ; @printf "%s|%s|%s|%s\n" "$(TALOS_CLOUD_ISSUER_ORIGIN)" "$(TALOS_CLOUD_ISSUER_HOST)" "$(TALOS_CLOUD_ISSUER_REALM)" "$(TALOS_CLOUD_ISSUER_PREFIX)"' issuer-probe)"
[ "$derived" = "https://auth.talos-cloud.local|auth.talos-cloud.local|talos-cloud|/id" ] ||
  fail "a prefixed issuer must derive origin|host|realm|prefix, got: ${derived}"
IFS='|' read -r origin host realm prefix <<<"$derived"
render_with_issuer() {
  TALOS_CLOUD_ISSUER_ORIGIN="$origin" TALOS_CLOUD_ISSUER_HOST="$host" \
    TALOS_CLOUD_ISSUER_REALM="$realm" TALOS_CLOUD_ISSUER_PREFIX="$prefix" \
    envsubst '$TALOS_CLOUD_ISSUER_ORIGIN $TALOS_CLOUD_ISSUER_HOST $TALOS_CLOUD_ISSUER_REALM $TALOS_CLOUD_ISSUER_PREFIX' <"$1"
}
if ! render_with_issuer "$WORKLOAD" | grep -Fq 'value: https://auth.talos-cloud.local/id'; then
  fail "KC_HOSTNAME must render the issuer's origin and prefix"
fi
if ! render_with_issuer "$ACCOUNT" | grep -Fq 'PathPrefix(`/id/realms/talos-cloud/account`)'; then
  fail "the account-console route must render the prefixed issuer path"
fi

echo "    - keycloak manifests are valid"
