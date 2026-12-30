#!/usr/bin/env bash
# One domain per environment, declared once: local serves talos-cloud.local,
# demo demo.talos-cloud.eu, staging stg.talos-cloud.eu and prod talos-cloud.eu.
# The Makefile, load-env.sh and the demo's own manifests all agree.

set -euo pipefail

fail() {
  echo "ENVIRONMENT DOMAINS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the per-environment domain matrix"

expected_domain() {
  case "$1" in
    local) printf '%s.local' "${2:-talos-cloud}" ;;
    demo) printf 'demo.talos-cloud.eu' ;;
    staging) printf 'stg.talos-cloud.eu' ;;
    prod) printf 'talos-cloud.eu' ;;
  esac
}

for env in local demo staging prod; do
  got="$(bash src/scripts/env-domain.sh "$env" talos-cloud)"
  want="$(expected_domain "$env" talos-cloud)"
  [ "$got" = "$want" ] || fail "env-domain.sh $env must print $want (got: $got)"
done
[ "$(bash src/scripts/env-domain.sh local example)" = "example.local" ] ||
  fail "the local domain must follow PLATFORM_NAME"
if bash src/scripts/env-domain.sh qa talos-cloud >/dev/null 2>&1; then
  fail "env-domain.sh must refuse an unknown environment"
fi

echo "      - checking the Makefile derives each environment's domain and issuer"
for env in local demo staging prod; do
  want_domain="$(expected_domain "$env" talos-cloud)"
  out="$(env -u TALOS_CLOUD_ISSUER -u TALOS_CLOUD_ISSUER_REALM -u TALOS_CLOUD_NAMESPACE \
    -u TALOS_CLOUD_ENV -u TALOS_CLOUD_PUBLIC_DOMAIN -u PLATFORM_DOMAIN -u K3D_CLUSTER \
    make --no-print-directory TALOS_CLOUD_ENV="$env" \
    --eval='_show: ; @printf "%s|%s|%s|%s\n" "$(PLATFORM_DOMAIN)" "$(TALOS_CLOUD_PUBLIC_DOMAIN)" "$(TALOS_CLOUD_ISSUER)" "$(KEYCLOAK_REALM_ADMIN_USERNAME)"' \
    _show)"
  want="$want_domain|$want_domain|https://auth.$want_domain/realms/talos-cloud|talos-cloud-admin@$want_domain"
  [ "$out" = "$want" ] ||
    fail "the Makefile must derive domain, public domain, issuer and login for $env (want $want, got $out)"
done

echo "      - checking load-env.sh derives the same for a script run without make"
# A clean checkout root: the operator's gitignored `.env` may still carry an
# old TALOS_CLOUD_PUBLIC_DOMAIN and must not decide what a fresh checkout does.
clean_root="$(mktemp -d)"
trap 'rm -rf "$clean_root"' EXIT
cp .env.dist "$clean_root/.env.dist"
for env in local demo staging prod; do
  want_domain="$(expected_domain "$env" talos-cloud)"
  out="$(env -i PATH="$PATH" HOME="$HOME" TALOS_CLOUD_ENV="$env" \
    bash -c '. src/scripts/load-env.sh "$1"; printf "%s|%s|%s|%s\n" "$PLATFORM_DOMAIN" "$TALOS_CLOUD_PUBLIC_DOMAIN" "$TALOS_CLOUD_ISSUER" "$KEYCLOAK_REALM_ADMIN_USERNAME"' _ "$clean_root")"
  want="$want_domain|$want_domain|https://auth.$want_domain/realms/talos-cloud|talos-cloud-admin@$want_domain"
  [ "$out" = "$want" ] ||
    fail "load-env.sh must derive domain, public domain, issuer and login for $env (want $want, got $out)"
done

echo "      - checking a stale .env domain is ignored and a mismatched one refused"
stale_root="$(mktemp -d)"
trap 'rm -rf "$clean_root" "$stale_root"' EXIT
cp .env.dist "$stale_root/.env.dist"
printf 'TALOS_CLOUD_PUBLIC_DOMAIN=talos-cloud.eu\n' > "$stale_root/.env"
out="$(env -i PATH="$PATH" HOME="$HOME" TALOS_CLOUD_ENV=staging \
  bash -c '. src/scripts/load-env.sh "$1"; printf "%s|%s" "$PLATFORM_DOMAIN" "$TALOS_CLOUD_PUBLIC_DOMAIN"' _ "$stale_root")"
[ "$out" = "stg.talos-cloud.eu|stg.talos-cloud.eu" ] ||
  fail "load-env.sh must ignore a retired TALOS_CLOUD_PUBLIC_DOMAIN in .env (got: $out)"
printf 'PLATFORM_DOMAIN=talos-cloud.local\n' > "$stale_root/.env"
if env -i PATH="$PATH" HOME="$HOME" TALOS_CLOUD_ENV=staging \
  bash -c '. src/scripts/load-env.sh "$1"' _ "$stale_root" >/dev/null 2>&1; then
  fail "load-env.sh must refuse a PLATFORM_DOMAIN that disagrees with the environment"
fi
if bash src/scripts/env-domain.sh demo example >/dev/null 2>&1; then
  fail "env-domain.sh must refuse a renamed platform for a remote environment"
fi

echo "      - checking .env.dist does not restate an environment's domain"
if grep -Eq '^[[:space:]]*TALOS_CLOUD_PUBLIC_DOMAIN=' .env.dist; then
  fail ".env.dist must not set TALOS_CLOUD_PUBLIC_DOMAIN: it derives from TALOS_CLOUD_ENV"
fi
if grep -Eq '^[[:space:]]*PLATFORM_DOMAIN=' .env.dist; then
  fail ".env.dist must not set PLATFORM_DOMAIN: it derives from the environment"
fi

echo "      - checking the demo serves on demo.talos-cloud.eu"
grep -Fq 'value: argocd.demo.talos-cloud.eu' gitops/demo/manifests/argocd/argocd/kustomization.yaml ||
  fail "the demo Argo CD ingress must serve argocd.demo.talos-cloud.eu"
grep -Fq 'auth.demo.talos-cloud.eu' gitops/demo/manifests/talos-cloud/keycloak/issuer-env.yaml ||
  fail "the demo Keycloak issuer must serve auth.demo.talos-cloud.eu"
grep -Fq 'main: demo.talos-cloud.eu' gitops/demo/manifests/talos-cloud/traefik/acme-bootstrap.yaml ||
  fail "the demo apex certificate must name demo.talos-cloud.eu"
grep -Fq 'main: "*.demo.talos-cloud.eu"' gitops/demo/manifests/talos-cloud/traefik/acme-bootstrap.yaml ||
  fail "the demo wildcard certificate must name *.demo.talos-cloud.eu"
if grep -Eq 'value: argocd\.talos-cloud\.eu|value: auth\.talos-cloud\.eu' \
  gitops/demo/manifests/argocd/argocd/kustomization.yaml gitops/demo/manifests/talos-cloud/keycloak/issuer-env.yaml; then
  fail "the demo still claims the production apex host"
fi
grep -Fq 'dns_records       = ["demo", "*.demo"]' src/platform/tofu/env/infra/main.tf ||
  fail "the demo must own the demo and *.demo records, leaving @ and * to production"
grep -Eq 'default[[:space:]]*=[[:space:]]*"talos-cloud.eu"' src/platform/tofu/env/infra/variables.tf ||
  fail "the shared DNS zone stays talos-cloud.eu"

echo "    environment domains are valid"
