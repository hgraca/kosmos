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
login_exchange="$(awk '/url\.pathname === .\/login\/callback./,/\/login\/session/' "$SERVER")"
if ! printf '%s' "$login_exchange" | grep -Fq 'protocol/openid-connect/token'; then
  fail "the portal must exchange the code at the identity provider"
fi
if ! printf '%s' "$login_exchange" | grep -Fq 'KC_CLIENT_SECRET'; then
  fail "the exchange needs the client secret, which stays in the cluster"
fi
if ! printf '%s' "$login_exchange" | grep -Fq 'cookieHeader(req).get(stateName)'; then
  fail "the callback must read the per-flow state cookie"
fi
if ! grep -Fq 'talos_cloud_login_state_${state}=' "$SERVER"; then
  fail "each login flow must use its own state cookie"
fi
if ! grep -Fq 'the identity provider is not configured' "$SERVER"; then
  fail "sign-in must answer 503 rather than redirect to an empty client id"
fi
if ! grep -Fq '${name}=; Path=/login' "$SERVER"; then
  fail "the callback must spend the state cookie, not leave it valid"
fi

echo "      - checking the action is bound to the signed-in subject at the provider"
if ! grep -Fq "CONFIGURE_TOTP" "$SERVER"; then
  fail "the portal must allow only the actions it requests"
fi
if ! grep -Fq 'LOGIN_ACTIONS.has(action)' "$SERVER"; then
  fail "the action must be checked, not forwarded blindly"
fi
if grep -Fq "target.searchParams.set('kc_action'" "$SERVER"; then
  fail "the provider must not run an action unbound to the subject"
fi
if ! grep -Fq "armSecondFactor(session.sub, flowId, expiresAt)" "$SERVER"; then
  fail "the portal must arm the required action for the flow subject"
fi
if ! grep -Fq "secondFactorFlowParts(url.searchParams.get('flow') || '')" "$SERVER"; then
  fail "the action flow must carry a signed subject token"
fi
if ! grep -Fq "expiresAt <= Math.floor(Date.now() / 1000)" "$SERVER"; then
  fail "a flow token must expire"
fi
if ! grep -Fq "secondFactorFlowActive(flowParts.subject, flowParts.flowId)" "$SERVER"; then
  fail "a flow token must be checked against an active hold"
fi
if ! grep -Fq "url.pathname === '/account/second-factor/start'" "$SERVER"; then
  fail "the portal must issue the flow token from the signed-in page"
fi
if ! grep -Fq "if (!session || !session.sub)" "$SERVER"; then
  fail "an action flow must start from a signed-in portal session"
fi
if ! grep -Fq "claims.sub !== expectedSub" "$SERVER"; then
  fail "the action flow must be bound to the initiating portal subject"
fi
if ! grep -Fq "secondFactorState(expectedSub)" "$SERVER"; then
  fail "the callback must verify the enrolled credential"
fi
if ! grep -Fq "state.configured !== true || state.armed !== false" "$SERVER"; then
  fail "the callback must require the credential and the action completed"
fi
if ! grep -Fq "clearSecondFactor(expectedSub, expectedFlow)" "$SERVER"; then
  fail "a failed action must clear the action it armed for its flow"
fi
if ! grep -Fq "if (!expectedFlow || !(await completeSecondFactor(expectedSub, expectedFlow)))" "$SERVER"; then
  fail "success must require the flow hold to be completed"
fi
if ! grep -Fq "clearSecondFactor(flowParts.subject, flowParts.flowId)" "$SERVER"; then
  fail "cancel cleanup must clear the flow it names"
fi
if ! grep -Fq 'signValue(`${state}.${flow}`)' "$SERVER"; then
  fail "the flow cookie must be signed so its subject cannot be forged"
fi
if ! grep -Fq "actionStatus === 'cancelled'" "$SERVER"; then
  fail "a cancelled action must be reported without signing in"
fi
if ! grep -Fq "returnedAction !== requestedAction" "$SERVER"; then
  fail "an action status must name the action the flow requested"
fi
return_line="$(grep -n 'returnedAction !== requestedAction' "$SERVER" | head -n1 | cut -d: -f1)"
cancel_line="$(grep -n "actionStatus === 'cancelled'" "$SERVER" | head -n1 | cut -d: -f1)"
if [ -z "$return_line" ] || [ -z "$cancel_line" ] || [ "$return_line" -ge "$cancel_line" ]; then
  fail "the returned action must be checked before accepting cancellation"
fi
if ! grep -Fq "location: \`/account?second-factor=" "$SERVER"; then
  fail "the full-page fallback must return to the account page"
fi
state_line="$(grep -n 'raw === undefined' "$SERVER" | head -n1 | cut -d: -f1)"
subject_line="$(grep -n 'claims.sub !== expectedSub' "$SERVER" | head -n1 | cut -d: -f1)"
if [ -z "$state_line" ] || [ -z "$subject_line" ] || [ "$state_line" -ge "$subject_line" ]; then
  fail "the state must be validated before the subject is compared"
fi
if ! grep -Fq "action: requestedAction" "$SERVER"; then
  fail "the popup result must name the action that was verified"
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
if ! grep -Fq 'event.source !== popup' "$HEADER"; then
  fail "the header must only trust its own popup's report"
fi
if ! grep -Fq "if (!popup) window.location.assign('/login/start')" "$HEADER"; then
  fail "a blocked popup must fall back to a full-page sign-in"
fi
if ! grep -Fq "addEventListener('focus', refresh)" "$HEADER"; then
  fail "regaining focus must re-read the session, in case a report was missed"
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
if ! grep -Fq 'data-member hidden' "$HEADER"; then
  fail "the member menu must be hidden until the session says otherwise"
fi
flat="$(tr '\n' ' ' < "$HEADER")"
if ! grep -Eq 'data-account-menu[[:space:]]+hidden' <<<"$flat"; then
  fail "the account menu must start closed"
fi
# One menu holds the apps a member has access to and the way out.
for href in "href: '/account'" "href: 'https://git.talos-cloud.local/'" "href: 'https://cloud.talos-cloud.local/'" "href: '/storage'"; do
  if ! grep -Fq "$href" "$HEADER"; then
    fail "the member menu must link to $href"
  fi
done
# The tiles share one size in a three-column grid. Account, Storage and the dev
# inbox fill the top row; Site, Cloud and Git make the second row.
if ! grep -Fq 'grid-cols-3' "$HEADER"; then
  fail "the app grid must carry three equal columns"
fi
if grep -Fq 'col-span-' "$HEADER"; then
  fail "the app tiles must share one size, without column spans"
fi
for tile in "app: 'account'|row: 1" "app: 'storage'|row: 1" "app: 'inbox'|row: 1" \
  "app: 'site'|row: 2" "app: 'cloud'|row: 2" "app: 'git'|row: 2"; do
  app="${tile%%|*}"
  row="${tile##*|}"
  entry="$(grep -F "$app" "$HEADER" || true)"
  case "$entry" in
    *"$row"*) ;;
    *) fail "the $app tile must be placed in $row" ;;
  esac
done
# The external apps open in another tab; the in-portal pages stay here.
for url in 'https://cloud.talos-cloud.local/' 'https://git.talos-cloud.local/' \
  'https://smtp4dev.talos-cloud.local/'; do
  entry="$(grep -F "href: '$url'" "$HEADER" || true)"
  case "$entry" in
    *'external: true'*) ;;
    *) fail "$url must open in another tab" ;;
  esac
done
# The site editor lives on the member's own host, which only the session names:
# the tile is in the menu list and the session route reports the slug behind it.
if ! grep -Fq "app: 'site'" "$HEADER"; then
  fail "the member menu must carry a tile for the member's own site"
fi
site_entry="$(grep -F "app: 'site'" "$HEADER" || true)"
case "$site_entry" in
  *'external: true'*) ;;
  *) fail "the site editor must open in another tab" ;;
esac
if ! grep -Fq 'slugFor(session.login)' "$SERVER"; then
  fail "the session route must report the member's site slug"
fi
if ! grep -Fq 'SITE_HOST_OK(slug) ? slug' "$SERVER"; then
  fail "the session route must only offer a slug a site host can use"
fi
if ! grep -Fq '.talos-cloud.local/admin/' "$HEADER"; then
  fail "the site tile must point at the site editor"
fi
if ! grep -Fq "target={app.external ? '_blank' : undefined}" <<<"$flat"; then
  fail "the external tile template must open in another tab"
fi
if ! grep -Fq "rel={app.external ? 'noopener' : undefined}" <<<"$flat"; then
  fail "the external tile template must drop the opener"
fi
# The trigger is one button: a 3x3-dot apps grid with the current app inside it,
# named from the same apps list the tiles render.
ICON="src/design-system/components/atoms/Icon/Icon.astro"
ICON_TYPES="src/design-system/components/atoms/Icon/types.ts"
if ! grep -Fq 'apps: [' "$ICON" || ! grep -Fq 'M5 5h.01M12 5h.01M19 5h.01' "$ICON"; then
  fail "the icon set must draw the 3x3 apps grid as dots"
fi
toggle_block="$(awk '/data-account-menu-toggle/{flag=1} flag{print} flag && /<\/Button>/{exit}' "$HEADER")"
if ! grep -Fq '<Icon name="apps"' <<<"$toggle_block"; then
  fail "the member menu trigger must draw the 3x3-dot apps grid"
fi
if grep -Fq '<Icon name="menu"' <<<"$toggle_block"; then
  fail "the member menu trigger must no longer draw the hamburger"
fi
if ! grep -Fq 'const currentApp = apps.find(' "$HEADER"; then
  fail "the current app must come from the one apps list"
fi
if ! grep -Fq 'Astro.url.pathname' "$HEADER"; then
  fail "the current app must match the page's path"
fi
if ! grep -Fq 'data-current-app={currentApp.app}' <<<"$toggle_block"; then
  fail "the current app label must be part of the menu trigger button"
fi
if ! grep -Fq 'aria-current="page"' <<<"$toggle_block"; then
  fail "the current app label must mark itself as the current page"
fi
if ! grep -Fq '<Icon name={currentApp.icon}' <<<"$toggle_block"; then
  fail "the trigger's current app label must draw the app's icon"
fi
if ! grep -Fq '{currentApp.label}' <<<"$toggle_block"; then
  fail "the trigger's current app label must name the app"
fi
member_line="$(awk '/data-member hidden/{print NR; exit}' "$HEADER")"
pill_line="$(awk '/data-current-app=/{print NR; exit}' "$HEADER")"
if [ -z "$member_line" ] || [ "$pill_line" -le "$member_line" ]; then
  fail "the current app label must sit inside the member block, hidden when signed out"
fi
# The control ends both sessions in place: no window, no navigation.
if grep -Fq 'href="/logout"' "$HEADER"; then
  fail "sign out must act on the session, not navigate the page"
fi
if ! grep -Fq "fetch('/logout', { method: 'POST' })" "$HEADER"; then
  fail "signing out must end the sessions with a request"
fi
if grep -Fq "openPopup('/logout'" "$HEADER" || grep -Fq "window.open(\n        '/logout'" "$HEADER"; then
  fail "signing out must not open a window"
fi
if ! grep -Fq "frame.src = '/sso/signout'" "$HEADER"; then
  fail "the proxies' sessions end in the front-channel frame"
fi
if grep -Fq "window.location.assign('/logout')" "$HEADER"; then
  fail "a GET to /logout ends nothing, so the page must not ask for one"
fi
if ! grep -Fq "answer.logout_url" "$HEADER"; then
  fail "a refusal must follow the URL the server named"
fi
if ! grep -Fq "show(true)" "$HEADER"; then
  fail "a refusal must leave the sign-out control visible"
fi

echo "      - checking the sites Deployment learns its environment"
if ! grep -Fq '$$TALOS_CLOUD_ENV' Makefile; then
  fail "the apply envsubst list must carry TALOS_CLOUD_ENV"
fi
if ! grep -Fq 'name: TALOS_CLOUD_ENV' src/apps/sites/k8s/sites.yaml ||
    ! grep -Fq 'value: ${TALOS_CLOUD_ENV}' src/apps/sites/k8s/sites.yaml; then
  fail "the sites Deployment must learn its environment"
fi

echo "      - checking the session answers the environment"
if ! grep -Fq 'dev: env === ' "$SERVER"; then
  fail "the session answer must carry the environment's dev flag"
fi
if ! grep -Fq 'sessionAnswer(session, process.env.TALOS_CLOUD_ENV, EXPORT_ON)' "$SERVER"; then
  fail "the session route must read the instance's environment"
fi

echo "      - checking the admin group reaches the session"
if ! grep -Fq "const ADMIN_GROUP = process.env.ADMIN_GROUP || 'talos-cloud-admins'" "$SERVER"; then
  fail "the admin group must be named once in the server"
fi
if ! grep -Fq 'groups: Array.isArray(payload.groups)' "$SERVER"; then
  fail "the verified ID token must carry its groups claim into the session"
fi
if ! grep -Fq 'groups: claims.groups' "$SERVER"; then
  fail "a signed-in session must keep the groups the token named"
fi
if ! grep -Fq 'admin: isAdmin(session)' "$SERVER"; then
  fail "the session answer must say whether this member administers the platform"
fi

echo "      - checking the dev-only apps follow the session"
inbox_entry="$(grep -F "href: 'https://smtp4dev.talos-cloud.local/'" "$HEADER" || true)"
if [ -z "$inbox_entry" ]; then
  fail "the member menu must carry the dev inbox tile"
fi
case "$inbox_entry" in
  *'dev: true'*) ;;
  *) fail "the dev inbox tile must be flagged dev-only" ;;
esac
if ! grep -Fq "inbox: [" "$ICON"; then
  fail "the icon set must draw the dev inbox's icon"
fi
if ! grep -Fq 'hidden={app.dev || app.admin}' <<<"$flat" || ! grep -Fq 'data-dev=' <<<"$flat"; then
  fail "a dev-only tile must start hidden and be marked for the session"
fi
if ! grep -Fq 'devTiles' "$HEADER" || ! grep -Fq 'Boolean(session.dev)' "$HEADER"; then
  fail "the header must reveal the dev tiles from the session's answer"
fi

echo "      - checking the backoffice follows the admin group"
backoffice_entry="$(grep -F "app: 'backoffice'" "$HEADER" || true)"
if [ -z "$backoffice_entry" ]; then
  fail "the member menu must carry the admin backoffice tile"
fi
case "$backoffice_entry" in
  *'admin: true'*) ;;
  *) fail "the backoffice tile must be flagged admin-only" ;;
esac
case "$backoffice_entry" in
  *'row: 3'*) ;;
  *) fail "the backoffice tile must sit in its own row" ;;
esac
if ! grep -Fq 'data-admin=' "$HEADER"; then
  fail "an admin-only tile must be marked for the session"
fi
if ! grep -Fq 'adminTiles' "$HEADER" || ! grep -Fq 'Boolean(session.admin)' "$HEADER"; then
  fail "the header must reveal the admin tiles from the session's answer"
fi
if ! grep -Fq 'admin: [' "$ICON"; then
  fail "the icon set must draw the backoffice's icon"
fi

echo "      - checking the feedback tile is open to every signed-in member"
feedback_entry="$(grep -F "app: 'feedback'" "$HEADER" || true)"
if [ -z "$feedback_entry" ]; then
  fail "the member menu must carry a feedback tile"
fi
if ! grep -Fq "href: '/feedback'" "$HEADER"; then
  fail "the feedback tile must link to the feedback page"
fi
case "$feedback_entry" in
  *'row: 3'*) ;;
  *) fail "the feedback tile must sit in the third row" ;;
esac
case "$feedback_entry" in
  *'admin: false'*) ;;
  *) fail "the feedback tile must be open to every member, not admins alone" ;;
esac
case "$feedback_entry" in
  *'dev: false'*) ;;
  *) fail "the feedback tile must not be dev-only" ;;
esac
if ! grep -Fq 'icon: '\''feedback'\''' "$HEADER"; then
  fail "the feedback tile must draw the feedback icon"
fi
if ! grep -Fq 'feedback: [' "$ICON"; then
  fail "the icon set must draw the feedback's icon"
fi
if ! grep -Fq "'feedback'" "$ICON_TYPES"; then
  fail "the Icon types must name the feedback icon"
fi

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
if ! grep -Fq 'function pruneSessions' "$SERVER"; then
  fail "a per-browser session map needs its expired records dropped"
fi
if ! grep -Fq 'function clearCookie' "$SERVER"; then
  fail "issuing and clearing the cookie must share one definition of its attributes"
fi
clears="$(grep -cF '${CMS_COOKIE}=;' "$SERVER" || true)"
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
if ! grep -Fq 'function isAccountPath' "$SERVER" ||
    ! grep -Fq 'isAccountPath(url.pathname)' "$SERVER"; then
  fail "the server must answer the issuer's account console, prefix included"
fi
if ! grep -Fq 'const ISSUER_PATH = issuerUrl.pathname' "$SERVER"; then
  fail "the account path must be derived from the configured issuer"
fi
if ! grep -Fq 'function sendNotFound' "$SERVER"; then
  fail "a missing page must answer with the portal's own 404"
fi
if ! grep -Fq 'not part of Talos Cloud' "$NOT_FOUND"; then
  fail "the portal's 404 must name the portal"
fi

echo "      - checking the client accepts the portal's callback"
if ! grep -Fq 'https://${TALOS_CLOUD_DOMAIN}/login/callback' "$SEED"; then
  fail "the sites client must allow the portal's callback"
fi
if ! grep -Fq 'https://www.${TALOS_CLOUD_DOMAIN}/login/callback' "$SEED"; then
  fail "the sites client must allow the www host's callback"
fi
if ! grep -Fq 'post_logout_redirect_uri' "$SERVER"; then
  fail "the client needs a post-logout host"
fi

echo "    portal sign-in contract is valid"
