#!/usr/bin/env bash
# The CMS does not use Forgejo's browser flow: the site server exchanges the code
# with a confidential client, so the consent page is not shown on every login.

set -euo pipefail

fail() {
  echo "SITES CMS-SIGNIN TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the CMS sign-in contract"

SERVER="src/apps/sites/server.js"
MANIFEST="src/apps/sites/k8s/sites.yaml"
PAGE="src/apps/sites/template/src/pages/admin/index.astro"
ADMIN="src/design-system/components/templates/CmsAdmin/CmsAdmin.astro"

for f in "$SERVER" "$MANIFEST" "$PAGE" "$ADMIN"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the CMS signs in at the identity provider, not the forge"
for route in '/admin/auth/start' '/admin/auth/callback' '/admin/auth/session'; do
  if ! grep -Fq "$route" "$SERVER"; then
    fail "the server must serve $route"
  fi
done
if ! grep -Fq 'protocol/openid-connect/token' "$SERVER"; then
  fail "the server must exchange the code at the identity provider"
fi
if ! grep -Fq 'KC_CLIENT_SECRET' "$SERVER"; then
  fail "the exchange needs the client secret, which stays in the cluster"
fi
if ! grep -Fq 'id_token_hint' "$SERVER"; then
  fail "a silent logout needs the ID token handed back to the provider"
fi
if ! grep -Fq "pathname.startsWith('/admin/api/')" "$SERVER"; then
  fail "the CMS must reach the forge through this server, not with a browser token"
fi

echo "      - checking the secret never reaches the page"
if grep -Eq 'client_secret|clientSecret' "$PAGE"; then
  fail "the admin page must never carry the client secret"
fi
if ! grep -Fq 'api_root: /admin/api' src/apps/sites/template/public/admin/config.yml; then
  fail "the CMS must talk to this origin, so the forge credential never reaches the browser"
fi

echo "      - checking a refusal is a page, not an API error"
if ! grep -Fq 'function deny' "$SERVER"; then
  fail "a refused CMS sign-in lands in a browser; it must answer with a page"
fi
if grep -Fq "sendJSON(res, 403, { error: 'this account does not own" "$SERVER"; then
  fail "the callback must not answer a browser with raw JSON"
fi

echo "      - checking the CMS session can be ended"
if ! grep -Fq "'/admin/auth/logout'" "$SERVER"; then
  fail "the CMS needs a logout route, or a session outlives the identity provider"
fi
if ! grep -Fq "Max-Age=0" "$SERVER"; then
  fail "logging out must clear the session cookie"
fi
if ! grep -Fq "/admin/auth/logout" "$ADMIN"; then
  fail "Decap's own logout clears only its storage; the page must end the session too"
fi

echo "      - checking the token is bound to the host's owner"
if ! grep -Fq 'only its owner can edit it' "$SERVER"; then
  fail "a token for another account must not open this site"
fi
if ! grep -Fq 'expired or was tampered with' "$SERVER"; then
  fail "the callback must reject a state that does not match the cookie"
fi

echo "      - checking the page seeds Decap's session before it initialises"
shim="$(grep -nm1 'admin/auth/session' "$ADMIN" | cut -d: -f1)"
decap="$(grep -nm1 'script src="/admin/decap-cms.js"' "$ADMIN" | cut -d: -f1)"
[ -n "$shim" ] && [ -n "$decap" ] || fail "the page must both call the session endpoint and load Decap"
if [ "$shim" -ge "$decap" ]; then
  fail "the session must be seeded before decap-cms.js loads"
fi
if ! grep -Fq "decap-cms-user" "$ADMIN"; then
  fail "the page must seed the key Decap restores its session from"
fi
# The CMS is allowed exactly the endpoints it calls, so it is pinned: a newer
# bundle asks for a route the proxy refuses, and the editor loads nothing. Both
# site trees vendor the pinned bundle and must match its digest.
for bundle in \
  src/apps/sites/platform/public/admin/decap-cms.js \
  src/apps/sites/template/public/admin/decap-cms.js; do
  [ -f "$bundle" ] || fail "missing vendored Decap bundle: $bundle"
  [ -f "${bundle}.LICENSE.txt" ] || fail "missing Decap licence notice for $bundle"
  if [ "$(sha256sum "$bundle" | awk '{print $1}')" != \
    "b96249532ab219c5a78b57ed4ac05eb92e6446819ac217ced6f81318a0d98e70" ]; then
    fail "$bundle does not match the pinned decap-cms@3.17.3 digest"
  fi
done

echo "      - checking the deployment receives the values"
for key in KC_CLIENT_ID KC_CLIENT_SECRET CMS_COOKIE_SECRET NODE_EXTRA_CA_CERTS; do
  if ! grep -Fq "name: $key" "$MANIFEST"; then
    fail "the sites deployment must receive $key"
  fi
done

# ─── Organisation sites ────────────────────────────────────────────────────
echo "      - checking a host can belong to a user or an organisation"
if ! grep -Fq "function ownerFor" "$SERVER"; then
  fail "the server must resolve a host to its owner"
fi
if ! grep -Fq "repo: 'website'" "$SERVER"; then
  fail "an organisation's site lives in its website repository"
fi
if ! grep -Fq 'process.env.ORGS' "$SERVER"; then
  fail "the server must read the organisation mapping"
fi

echo "      - checking the forge decides who may edit an organisation site"
if ! grep -Fq "'owner'" "$SERVER"; then
  fail "an organisation site must be editable by whoever the forge grants write on its repository"
fi
if ! grep -Fq 'Ask one of its administrators' "$SERVER"; then
  fail "a refused organisation editor must be told what to do, not shown an empty page"
fi
# The token's login is the issued address; the forge team member is its local
# part, so comparing the address denies every administrator.
if ! grep -Fq 'member.login === name' "$SERVER"; then
  fail "an organisation editor must be matched by the forge username, not the issued address"
fi

echo "      - checking the seed derives organisations from the realm"
SEED="src/scripts/seed-platform.sh"
if ! grep -Fq "declared_orgs()" "$SEED"; then
  fail "the seed must discover organisations rather than hardcode them"
fi
if ! grep -Fq -- "-admins\$" "$SEED"; then
  fail "a <name>-admins group is what declares an organisation"
fi
if ! grep -Fq 'grep -vx "${PLATFORM_NAME:-talos-cloud}"' "$SEED"; then
  fail "the platform's own organisation is deployment-owned and must be skipped"
fi

echo "      - checking an organisation gets a forge org, an admin, and a site"
for needle in 'api/v1/admin/users/${first_admin_login}/orgs' 'Owners' 'api/v1/orgs/${org}/repos' 'seed_site'; do
  if ! grep -Fq "$needle" "$SEED"; then
    fail "the seed must create the forge organisation, its owners and its website ($needle)"
  fi
done
# A Keycloak name is an address and the forge rejects an `@`: every forge path is
# built from its local part, never from the login.
if ! grep -Fq 'first_admin_login="$(forge_login "${first_admin}")"' "$SEED"; then
  fail "the forge name must be the local part of the address, not the login"
fi
if ! grep -Fq 'platform_owner="$(forge_login "${KEYCLOAK_REALM_ADMIN_USERNAME}")"' "$SEED"; then
  fail "the platform organisation's owner must be the local part, not the login"
fi

echo "      - checking the CMS application covers organisation hosts"
if ! grep -Fq 'declared_orgs' "$SEED" || ! grep -Fq 'cms_callbacks' "$SEED"; then
  fail "the application's callbacks must include the organisation hosts"
fi
if ! grep -Fq 'publicClient: false' "$SEED"; then
  fail "the CMS client must be confidential: its secret stays in the cluster"
fi

echo "      - checking the deployment receives the organisation mapping"
if ! grep -Fq "name: ORGS" "$MANIFEST"; then
  fail "the sites deployment must receive the organisation mapping"
fi

echo "    CMS sign-in contract is valid"
