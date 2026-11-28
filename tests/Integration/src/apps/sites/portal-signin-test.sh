#!/usr/bin/env bash
# The portal's sign-in: a popup at the identity provider, one platform session,
# and a sign-out that ends the provider session for every application behind it.

set -euo pipefail

fail() {
  echo "SITES PORTAL-SIGNIN TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the portal sign-in contract"

SERVER="src/apps/sites/server.js"
PAGE="src/apps/sites/platform/src/pages/index.astro"
# The header is the layout's, not the page's: one bar, every page.
HEADER="src/design-system/components/molecules/SiteHeader/SiteHeader.astro"
# The popup's position is arithmetic across screens: it lives in its own module
# so it can be tested without a second monitor.
POPUP="src/design-system/js/popup-position.mjs"
LAYOUT="src/design-system/components/templates/BaseLayoutWithHeader/BaseLayoutWithHeader.astro"
# The document itself — where a popup can be closed before the body paints.
DOCUMENT="src/design-system/components/templates/BaseLayout/BaseLayout.astro"
NOT_FOUND="src/apps/sites/platform/src/pages/404.astro"
SEED="src/scripts/seed-platform.sh"

for f in "$SERVER" "$PAGE" "$HEADER" "$POPUP" "$LAYOUT" "$NOT_FOUND" "$SEED"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the portal serves its own sign-in routes"
for route in "'/login/start'" "'/login/callback'" "'/login/session'" "'/logout'"; do
  if ! grep -Fq "$route" "$SERVER"; then
    fail "the server must serve $route"
  fi
done
if ! grep -Fq 'frontDoor' "$SERVER"; then
  fail "the sign-in routes belong to the portal's hosts, not to every site"
fi

echo "      - checking the code is exchanged here, with the secret"
login_exchange="$(awk '/\/login\/callback/,/popupResult\(res, 200/' "$SERVER")"
if ! printf '%s' "$login_exchange" | grep -Fq 'protocol/openid-connect/token'; then
  fail "the portal must exchange the code at the identity provider"
fi
if ! printf '%s' "$login_exchange" | grep -Fq 'KC_CLIENT_SECRET'; then
  fail "the exchange needs the client secret, which stays in the cluster"
fi
if ! printf '%s' "$login_exchange" | grep -Fq 'kosmos_login_state'; then
  fail "the callback must reject a state that does not match the cookie"
fi

echo "      - checking the popup reports back instead of navigating the page"
if ! grep -Fq 'window.opener.postMessage' "$SERVER"; then
  fail "the popup must hand the result to the page that opened it"
fi
if ! grep -Fq "addEventListener('message'" "$HEADER"; then
  fail "the header must listen for the popup's report"
fi
if ! grep -Fq "event.origin !== window.location.origin" "$HEADER"; then
  fail "the header must only trust a message from its own origin"
fi
if ! grep -Fq 'window.open(' "$HEADER"; then
  fail "signing in must open a popup, not navigate away"
fi

echo "      - checking the popup is centred on the screen it opens from"
if ! grep -Fq 'popupPosition(window, width, height)' "$HEADER"; then
  fail "the popup's position must come from the shared helper"
fi
if ! grep -Fq 'availLeft' "$POPUP"; then
  fail "a second screen has its own origin: centring on its width alone lands on the first"
fi

echo "      - checking the header reflects the session"
for hook in 'data-signin' 'data-signup' 'data-signout'; do
  if ! grep -Fq "$hook" "$HEADER"; then
    fail "the header needs $hook to swap its buttons"
  fi
done
if ! grep -Fq 'data-signout hidden' "$HEADER"; then
  fail "sign out must be hidden until the session says otherwise"
fi
# The control lives in the header and must not navigate: it opens the portal's
# logout in a popup, the way sign-in opens the provider.
if grep -Fq 'href="/logout"' "$HEADER"; then
  fail "sign out must act on the session, not navigate the page"
fi
if ! grep -Fq "window.open(" "$HEADER" ; then
  fail "signing out must happen in a popup, like signing in"
fi

echo "      - checking a sign-out keeps the page and ends the session in a popup"
if ! grep -Fq "'/logout'," "$HEADER"; then
  fail "signing out must open a popup, the way signing in does"
fi
if ! grep -Fq "window.location.assign('/logout')" "$HEADER"; then
  fail "a blocked popup must fall back to the sign-out page"
fi
if ! grep -Fq 'popup.close()' "$HEADER"; then
  fail "the sign-out popup must be closed once it has landed"
fi
if ! grep -Fq 'away' "$HEADER"; then
  fail "the popup must not be closed before the round trip started"
fi
if ! grep -Fq "window.name === 'kosmos-sign-out'" "$DOCUMENT"; then
  fail "the popup must close before the landing page paints"
fi
if ! grep -Fq 'kosmos-signed-out' "$DOCUMENT" "$HEADER"; then
  fail "the popup must tell the page it is gone"
fi
if ! grep -Fq 'deadline' "$HEADER"; then
  fail "a provider that never returns must not disable the button for ever"
fi
if ! grep -Fq 'window.focus()' "$HEADER"; then
  fail "the popup must not take the focus from the page"
fi

echo "      - checking the header is on every page"
if ! grep -Fq '<SiteHeader slot="header" />' "$LAYOUT"; then
  fail "the layout must place the header, so no page can forget it"
fi
for page in "$PAGE" src/apps/sites/platform/src/pages/signup.astro \
    src/apps/sites/platform/src/pages/signup/done.astro; do
  if grep -Fq '<header' "$page"; then
    fail "$page must not build its own header"
  fi
done

echo "      - checking one sign-in reaches both portal hosts"
if ! grep -Fq 'function cookieScope' "$SERVER"; then
  fail "the session cookie's domain must be derived from the request host"
fi
if ! grep -Fq '/^[\d.]+$/' "$SERVER"; then
  fail "an IP address has no parent domain; the cookie must stay host-only there"
fi
scoped="$(grep -cF 'cookieAttributes(host)}' "$SERVER" || true)"
if [ "$scoped" -ne 2 ]; then
  fail "setting and clearing the cookie must take their domain from one helper"
fi
if ! grep -Fq 'function clearCookie' "$SERVER"; then
  fail "issuing and clearing the cookie must share one definition of its attributes"
fi
clears="$(grep -cF 'kosmos_cms=;' "$SERVER" || true)"
if [ "$clears" -ne 1 ]; then
  fail "every clear must go through clearCookie, or its domain stops matching"
fi

echo "      - checking a sign-out ends the provider session"
if ! grep -Fq 'id_token_hint' "$SERVER"; then
  fail "a silent sign-out needs the ID token handed back to the provider"
fi
if ! grep -Fq 'post_logout_redirect_uri' "$SERVER"; then
  fail "the provider must return the browser to the portal"
fi

echo "      - checking a session reaches only the site it was authorised for"
if ! grep -Fq 'function sameOwner' "$SERVER"; then
  fail "the server must compare the session's site with the host's site"
fi
if ! grep -Fq 'sameOwner(session.owner, owner)' "$SERVER"; then
  fail "the CMS endpoints must refuse a session authorised for another site"
fi

echo "      - checking the account console answers with the portal's 404"
if ! grep -Fq 'realms\/[^/]+\/account' "$SERVER"; then
  fail "the server must answer the identity provider's account console"
fi
if ! grep -Fq 'function sendNotFound' "$SERVER"; then
  fail "a missing page must answer with the portal's own 404"
fi
if ! grep -Fq 'not part of Kosmos' "$NOT_FOUND"; then
  fail "the portal's 404 must name the portal"
fi

echo "      - checking the client accepts the portal's callback"
if ! grep -Fq 'https://kosmos.local/login/callback' "$SEED"; then
  fail "the sites client must allow the portal's callback"
fi
if ! grep -Fq 'https://www.kosmos.local/login/callback' "$SEED"; then
  fail "the sites client must allow the www host's callback"
fi
if ! grep -Fq 'post_logout_redirect_uri' "$SERVER"; then
  fail "the client needs a post-logout host"
fi

echo "    portal sign-in contract is valid"
