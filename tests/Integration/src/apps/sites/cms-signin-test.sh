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
PAGE="src/apps/sites/template/public/admin/index.html"

for f in "$SERVER" "$MANIFEST" "$PAGE"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the server performs the exchange, not the browser"
for route in '/admin/auth/start' '/admin/auth/callback' '/admin/auth/session'; do
  if ! grep -Fq "$route" "$SERVER"; then
    fail "the server must serve $route"
  fi
done
if ! grep -Fq 'login/oauth/access_token' "$SERVER"; then
  fail "the server must exchange the code with the forge"
fi
if ! grep -Fq 'OAUTH_CLIENT_SECRET' "$SERVER"; then
  fail "the exchange needs the client secret — that is what skips the consent page"
fi

echo "      - checking the secret never reaches the page"
if grep -Eq 'client_secret|clientSecret' "$PAGE"; then
  fail "the admin page must never carry the client secret"
fi

echo "      - checking the token is bound to the host's owner"
if ! grep -Fq 'does not own this site' "$SERVER"; then
  fail "a token for another account must not open this site"
fi
if ! grep -Fq 'invalid state' "$SERVER"; then
  fail "the callback must reject a state that does not match the cookie"
fi

echo "      - checking the page seeds Decap's session before it initialises"
shim="$(grep -n 'admin/auth/session' "$PAGE" | head -1 | cut -d: -f1)"
decap="$(grep -n 'script src="https://unpkg.com/decap-cms' "$PAGE" | head -1 | cut -d: -f1)"
[ -n "$shim" ] && [ -n "$decap" ] || fail "the page must both call the session endpoint and load Decap"
if [ "$shim" -ge "$decap" ]; then
  fail "the session must be seeded before decap-cms.js loads"
fi
if ! grep -Fq "decap-cms-user" "$PAGE"; then
  fail "the page must seed the key Decap restores its session from"
fi

echo "      - checking the deployment receives the values"
for key in DECAP_CLIENT_ID DECAP_CLIENT_SECRET CMS_COOKIE_SECRET NODE_EXTRA_CA_CERTS; do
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
if ! grep -Fq 'permissions.push' "$SERVER"; then
  fail "an organisation site must be editable by whoever the forge grants push on its repository"
fi
if ! grep -Fq 'may not edit this organisation site' "$SERVER"; then
  fail "a refused organisation editor must be told, not shown an empty page"
fi

echo "      - checking the seed derives organisations from the realm"
SEED="src/scripts/seed-platform.sh"
if ! grep -Fq "declared_orgs()" "$SEED"; then
  fail "the seed must discover organisations rather than hardcode them"
fi
if ! grep -Fq -- "-admins\$" "$SEED"; then
  fail "a <name>-admins group is what declares an organisation"
fi
if ! grep -Fq "grep -vx 'kosmos'" "$SEED"; then
  fail "the platform's own organisation is deployment-owned and must be skipped"
fi

echo "      - checking an organisation gets a forge org, an admin, and a site"
for needle in 'api/v1/admin/users/${first_admin}/orgs' 'Owners' 'api/v1/orgs/${org}/repos' 'seed_site'; do
  if ! grep -Fq "$needle" "$SEED"; then
    fail "the seed must create the forge organisation, its owners and its website ($needle)"
  fi
done

echo "      - checking the CMS application covers organisation hosts"
if ! grep -Fq 'declared_orgs' "$SEED" || ! grep -Fq 'cms_callbacks' "$SEED"; then
  fail "the application's callbacks must include the organisation hosts"
fi
if ! grep -Fq 'confidential_client: true' "$SEED"; then
  fail "updating the application must keep it confidential, or the consent page returns"
fi

echo "      - checking the deployment receives the organisation mapping"
if ! grep -Fq "name: ORGS" "$MANIFEST"; then
  fail "the sites deployment must receive the organisation mapping"
fi

echo "    CMS sign-in contract is valid"
