#!/usr/bin/env bash
# A visitor signs up through an external identity provider: the page offers the
# configured providers, the portal runs the provider exchange, and the verified
# address becomes the recovery address of the account the seeder creates.

set -euo pipefail

fail() {
  echo "SITES SOCIAL SIGNUP TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the social sign-up contract"

SERVER="src/apps/sites/server.js"
SOCIAL="src/apps/sites/social.js"
SIGNUP="src/apps/sites/signup.js"
PAGE="src/apps/sites/platform/src/pages/signup.astro"
MANIFEST="src/apps/sites/k8s/sites.yaml"
SECRETS="src/apps/sites/scripts/set-secrets.sh"
DOCKERFILE="src/apps/sites/Dockerfile"

for f in "$SERVER" "$SOCIAL" "$SIGNUP" "$PAGE" "$MANIFEST" "$SECRETS" "$DOCKERFILE"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the catalogue covers every Keycloak social provider"
for provider in bitbucket facebook github gitlab google instagram linkedin microsoft \
  openshift paypal stackoverflow twitter; do
  if ! grep -Fq "alias: '$provider'" "$SOCIAL"; then
    fail "the catalogue must carry the Keycloak social provider $provider"
  fi
done
for provider in apple oidc; do
  if ! grep -Fq "alias: '$provider'" "$SOCIAL"; then
    fail "the catalogue must carry the $provider provider"
  fi
done
if ! grep -Fq "providerId: 'openshift-v4'" "$SOCIAL"; then
  fail "openshift must use the Keycloak factory id openshift-v4"
fi
if ! grep -Fq "providerId: 'oidc'" "$SOCIAL"; then
  fail "Apple and the generic provider must register as Keycloak oidc providers"
fi

echo "      - checking the page renders the portal's provider list"
if grep -Fq "alias: 'google'" "$PAGE"; then
  fail "the page must not carry its own copy of the provider list"
fi
for marker in 'data-provider-list' 'data-provider-template' 'data-provider-label'; do
  if ! grep -Fq "$marker" "$PAGE"; then
    fail "the page must render provider buttons from the portal's list ($marker)"
  fi
done
if ! grep -Fq 'template.content.firstElementChild.cloneNode' "$PAGE"; then
  fail "provider buttons must be cloned from the design-system template"
fi
if ! grep -Fq 'link.dataset.provider = provider.alias' "$PAGE"; then
  fail "each provider button must carry its alias"
fi
if ! grep -Fq 'link.href = provider.href' "$PAGE"; then
  fail "each provider button must take its link from the portal"
fi
if ! grep -Fq "fetch('/signup/providers'" "$PAGE"; then
  fail "the page must ask the portal which providers are configured"
fi
if ! grep -Fq "fetch('/signup/identity'" "$PAGE"; then
  fail "the page must ask the portal what the provider just verified"
fi
if ! grep -Fq 'recovery.readOnly = true' "$PAGE"; then
  fail "the verified recovery address must be read-only on the form"
fi
for code in provider provider_email provider_unverified; do
  if ! grep -Fq "$code:" "$PAGE"; then
    fail "the page must explain the $code refusal"
  fi
done

echo "      - checking the portal runs the exchange and seals the identity"
for route in "/signup/providers" "/signup/identity" "/signup/oidc/"; do
  if ! grep -Fq "$route" "$SERVER"; then
    fail "the portal must serve $route"
  fi
done
if ! grep -Fq "require('./social')" "$SERVER"; then
  fail "the portal must use the provider catalogue module"
fi
if ! grep -Fq 'socialRoute = /^\/signup\/oidc\/' "$SERVER"; then

  fail "the start and callback routes must be anchored to the provider alias"
fi
if ! grep -Fq 'sealValue(SIGNUP_KEY' "$SERVER" || ! grep -Fq 'openValue(SIGNUP_KEY' "$SERVER"; then
  fail "the state and identity cookies must be sealed and opened with the signup key"
fi
if ! grep -Fq 'identity ? identity.email : fields.recovery' "$SERVER"; then
  fail "the verified identity's address must be the recovery address on submit"
fi
if ! grep -Fq 'SIGNUP_IDENTITY_COOKIE' "$SERVER" || ! grep -Fq 'SIGNUP_STATE_COOKIE' "$SERVER"; then
  fail "the portal must carry the state and the verified identity in sealed cookies"
fi
if ! grep -Fq 'providerStateCookie(provider' "$SERVER"; then
  fail "the state cookie attributes must come from the provider-aware helper"
fi
if ! grep -Fq "responseMode === 'form_post' ? 'None' : 'Lax'" "$SOCIAL"; then
  fail "a form_post provider needs SameSite=None on the state cookie"
fi
if ! grep -Fq "clientAuth === 'basic'" "$SOCIAL"; then
  fail "providers that need HTTP Basic client auth must get it"
fi
if ! grep -Fq "SOCIAL_PROVIDERS" "$SERVER"; then
  fail "the portal must read the provider catalogue from its environment"
fi

echo "      - checking the signup layer carries the identity"
if ! grep -Fq 'input.identity' "$SIGNUP"; then
  fail "the signup form is only accepted with a verified identity when one is supplied"
fi
if ! grep -Fq 'emailVerified !== true' "$SIGNUP"; then
  fail "an unverified identity must be refused"
fi
if ! grep -Fq 'identity: values.identity' "$SIGNUP"; then
  fail "the queued request must carry the verified identity"
fi

echo "      - checking the catalogue reaches the pod through a secret"
if ! grep -Fq 'sites-social' "$SECRETS"; then
  fail "set-secrets must store the provider catalogue in the sites-social secret"
fi
if ! grep -Fq 'renderCatalog' "$SECRETS"; then
  fail "set-secrets must render the catalogue from the provider module"
fi
if ! grep -Fq 'STUB_SOCIAL_CLIENT_SECRET' "$SECRETS"; then
  fail "local must keep the stub IdP client secret stable across applies"
fi
if ! grep -Fq 'name: sites-social' "$MANIFEST"; then
  fail "the sites deployment must read the sites-social secret"
fi
if ! grep -Fq 'name: SOCIAL_PROVIDERS' "$MANIFEST"; then
  fail "the sites deployment must hand the catalogue to the server as SOCIAL_PROVIDERS"
fi
if ! grep -Fq 'social.js' "$DOCKERFILE"; then
  fail "the sites image must carry social.js"
fi

echo "      - checking the seeder links the identity and brokers sign-in"
SEED="src/scripts/seed-platform.sh"
KEYCLOAK_POLICY="src/apps/keycloak/k8s/network-policy.yaml"
SITE_POLICY="src/apps/sites/k8s/network-policy.yaml"
[ -f "$SEED" ] || fail "missing $SEED"

if ! grep -Fq 'secret_value sites-social providers' "$SEED"; then
  fail "the seeder must read the provider catalogue from the sites-social secret"
fi
if ! grep -Fq 'federated-identity' "$SEED"; then
  fail "the seeder must link the federated identity of a social sign-up"
fi
if ! grep -Fq 'SEED_IDP_ALIAS' "$SEED" || ! grep -Fq 'SEED_IDP_SUB' "$SEED"; then
  fail "the seeder must pass the provider and subject into the account creation"
fi
if ! grep -Fq 'failed identity' "$SEED" && ! grep -Fq 'mark_request "${request_file}" failed identity' "$SEED"; then
  fail "an invalid identity must fail the sign-up request"
fi
if ! grep -Fq 'idp-detect-existing-broker-user' "$SEED" || ! grep -Fq 'idp-auto-link' "$SEED"; then
  fail "the social login flow must detect an existing account and auto-link it"
fi
if ! grep -Fq 'firstBrokerLoginFlowAlias' "$SEED"; then
  fail "every identity provider must use the social login flow"
fi
if ! grep -Fq 'Reconciled every run' "$SEED" || ! grep -Fq 'could not require ${authenticator}' "$SEED"; then
  fail "the social login flow must be reconciled on every run"
fi
if ! grep -Fq -- '--fields identityProvider,userId' "$SEED" || ! grep -Fq -- 'grep -Fxq --' "$SEED"; then
  fail "the linked subject must be compared as a fixed whole line, never as a regex"
fi
if ! grep -Fq 'q email="$SEED_EMAIL"' "$SEED"; then
  fail "a duplicate recovery address must fail the request, not retry forever"
fi
if ! grep -Fq 'provider_id}" = "stackoverflow"' "$SEED"; then
  fail "the seeder must pass Stack Overflow its Stack Exchange key"
fi
if ! grep -Fq 'SOCIAL_STACKOVERFLOW_KEY' .env.dist; then
  fail "the Stack Exchange key variable belongs in .env.dist"
fi
if ! grep -Fq 'emailVerification == "trusted"' "$SEED" || ! grep -Fq 'trustEmail: $trusted' "$SEED"; then
  fail "trustEmail must follow the catalogue's email verification policy"
fi
if ! grep -Fq 'flow_ready=no' "$SEED" || ! grep -Fq 'identity providers left unchanged' "$SEED"; then
  fail "an incomplete login flow must stop provider reconciliation"
fi
if ! grep -Fq '(if $jw != "" then {' "$SEED"; then
  fail "OIDC signature validation must require a JWKS URL"
fi
if ! grep -Fq 'openedState.nonce' "$SERVER"; then
  fail "the callback must pass the sealed nonce into the exchange"
fi
if ! grep -Fq '.stub.realm' "$SEED" || ! grep -Fq 'admin/realms' "$SEED"; then
  fail "the seeder must set up the local stub IdP realm"
fi
if ! grep -Fq 'created ${provider_alias}' "$SEED"; then
  fail "the seeder must create an identity provider per configured provider"
fi
if ! grep -Fq 'port: 443' "$KEYCLOAK_POLICY"; then
  fail "Keycloak must reach external identity providers over HTTPS"
fi
if ! grep -Fq 'app.kubernetes.io/name: sites' "$KEYCLOAK_POLICY"; then
  fail "Keycloak must admit the portal for the local stub IdP"
fi
if ! grep -Fq 'app.kubernetes.io/name: keycloak' "$SITE_POLICY"; then
  fail "the portal must reach Keycloak over its Service for the local stub IdP"
fi

echo "SITES SOCIAL SIGNUP TEST PASSED"
