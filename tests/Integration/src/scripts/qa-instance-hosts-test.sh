#!/usr/bin/env bash
# A branch instance is served under the same trusted certificate and signs a
# person in with the account they already have — which means the shared realm
# learns the branch's hosts, and forgets them again. These are those two rules.
set -euo pipefail

fail() {
    echo "QA INSTANCE HOSTS TEST FAILED: $1" >&2
    exit 1
}

echo "    - validating branch instance hosts"

REALM="src/scripts/qa-realm.sh"
CERT="src/scripts/qa-cert.sh"

for script in "$REALM" "$CERT"; do
    [ -x "$script" ] || fail "missing or not executable: $script"
    bash -n "$script" || fail "$script does not parse"
done

echo "      - checking the realm is told the branch's own callbacks"
grep -Fq '/admin/auth/callback' "$REALM" || fail "the CMS callback must be allowed on a branch host"
grep -Fq '/login/callback' "$REALM" || fail "the portal callback must be allowed on a branch host"
grep -Fq 'post.logout.redirect.uris' "$REALM" ||
    fail "signing out on a branch host has to land somewhere allowed"

echo "      - checking both of the instance's hosts are allowed"
grep -Fq 'www.\($host)' "$REALM" ||
    fail "the www alias is a host the portal answers on, and needs its callbacks too"

echo "      - checking a rejected update is a failure, not a success"
grep -Fq -- '--fail-with-body' "$REALM" ||
    fail "an HTTP error from the provider must fail the step that made it"

echo "      - checking a lost race with the seed is redone, and reported if it is not"
grep -Fq 'the .* client changed underneath the update' src/scripts/qa-realm.sh ||
    grep -Fq 'changed underneath the update' src/scripts/qa-realm.sh ||
    fail "the update must be read back and retried when it loses a race"
grep -Fq 'keeps losing' src/scripts/qa-realm.sh ||
    fail "an update that never lands must fail the run"
grep -Fq 'post.logout.redirect.uris' src/scripts/qa-realm.sh &&
    grep -Fq '$out > 0' src/scripts/qa-realm.sh ||
    fail "the logout URL is half the update and must be read back too"

echo "      - checking removal actually removes"
grep -Fq 'remove' "$REALM" || fail "the realm step must be reversible"
grep -Fq 'map(select(ours | not))' "$REALM" ||
    fail "removal must drop every URL of both branch hosts, not just the first"

echo "      - checking it refuses to guess"
if bash "$REALM" >/dev/null 2>&1; then
    fail "the realm step must refuse to run without an action and a slug"
fi
if bash "$REALM" add 'not a slug' >/dev/null 2>&1; then
    fail "the realm step must refuse a slug that is not a DNS label"
fi
if out="$(env -u KEYCLOAK_ADMIN_USERNAME -u KEYCLOAK_ADMIN_PASSWORD \
    TALOS_CLOUD_ISSUER="https://auth.talos-cloud.local/realms/talos-cloud" bash "$REALM" add qa-x 2>&1)"; then
    fail "the realm step must refuse to run without the platform administrator"
fi
case "$out" in
    *KEYCLOAK_ADMIN*) ;;
    *) fail "the refusal must name the missing credential, got: $out" ;;
esac
# The issuer decides the realm the step administers, so a malformed one must
# stop it before any credential is used.
if out="$(TALOS_CLOUD_ISSUER=https://auth.example.com bash "$REALM" add qa-x 2>&1)"; then
    fail "the realm step must refuse an issuer that names no realm"
fi
case "$out" in
    *"must be a realm issuer"*) ;;
    *) fail "the refusal must name the issuer shape, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER=/realms/talos-cloud bash "$REALM" add qa-x 2>&1)"; then
    fail "the realm step must refuse an issuer with no scheme"
fi
case "$out" in
    *"must be an absolute URL"*) ;;
    *) fail "the refusal must name the scheme rule, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER='https://x/realms/talos-cloud?x=1' bash "$REALM" add qa-x 2>&1)"; then
    fail "the realm step must refuse an issuer carrying a query"
fi
case "$out" in
    *"query or fragment"*) ;;
    *) fail "the refusal must name the query rule, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER='ftp://x/realms/talos-cloud' bash "$REALM" add qa-x 2>&1)"; then
    fail "the realm step must refuse a non-http(s) issuer"
fi
case "$out" in
    *"must be an absolute URL"*) ;;
    *) fail "the refusal must name the scheme rule, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER='https://x/a/../realms/talos-cloud' bash "$REALM" add qa-x 2>&1)"; then
    fail "the realm step must refuse dot segments"
fi
case "$out" in
    *"dot segments"*) ;;
    *) fail "the refusal must name the dot-segment rule, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER='https://x /realms/talos-cloud' bash "$REALM" add qa-x 2>&1)"; then
    fail "the realm step must refuse whitespace in the authority"
fi
case "$out" in
    *"must be an absolute URL"*) ;;
    *) fail "the refusal must name the scheme rule, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER=https://x/realms/talos-cloud/ bash "$REALM" add qa-x 2>&1)"; then
    fail "the realm step must refuse an issuer that does not end at the realm"
fi
case "$out" in
    *"must end at the realm name"*) ;;
    *) fail "the refusal must name the trailing segment, got: $out" ;;
esac

echo "      - checking the certificate follows the cluster, not an argument"
grep -Fq '"${PLATFORM_DOMAIN}/qa"' "$CERT" ||
    fail "the certificate names must come from the live instances"
grep -Fq 'www.${slug}.${PLATFORM_DOMAIN}' "$CERT" ||
    fail "a branch's www host is two labels deep and has to be named"
grep -Fq '"*.${PLATFORM_DOMAIN}"' "$CERT" || fail "the shared wildcard must stay in the certificate"
grep -Fq 'traefik-dashboard-tls' "$CERT" || fail "the certificate has to reach the ingress controller"
grep -Fq 'an instance appeared while this ran' "$CERT" ||
    fail "two boots at once must not leave one host out of the certificate"
grep -Fq 'while verifying' "$CERT" ||
    fail "a failed listing during the check must fail, not pass as empty"
grep -Fq 'keeps losing an instance' "$CERT" ||
    fail "a certificate that never carries a live host must fail the run"

echo "    branch instance hosts are valid"
