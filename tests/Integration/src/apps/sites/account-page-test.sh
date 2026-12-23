#!/usr/bin/env bash
# The account page and the control that leads to it. Both live on every portal
# page, so they share a document and must not share a data hook.

set -euo pipefail

fail() {
  echo "ACCOUNT PAGE TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the account page and its entry point"

PAGE="src/apps/sites/platform/src/pages/account.astro"
HEADER="src/design-system/components/molecules/SiteHeader/SiteHeader.astro"

if [ ! -f "$PAGE" ]; then
  fail "Missing account page: $PAGE"
fi
if [ ! -f "$HEADER" ]; then
  fail "Missing portal header: $HEADER"
fi

echo "      - checking the page looks up its hooks inside its own root"
# The header carries data hooks of its own, and it renders before the content:
# a document-wide query finds the header's control first and the page then
# renders nothing at all.
if ! grep -Fq 'data-account-page' "$PAGE"; then
  fail "the account page must declare its own root"
fi
root_queries="$(grep -c 'document\.querySelector' "$PAGE" || true)"
if [ "${root_queries}" -ne 1 ]; then
  fail "the account page must query the document once, to find its own root"
fi

echo "      - checking the page does not reuse the header's hook"
# The header carries the member menu's hooks within its own scope; a page that
# reuses a name is matched by whichever query runs first.
if grep -Eq 'data-(account-menu(-toggle)?|member)([^a-z-]|$)' "$PAGE"; then
  fail "the account page must not reuse the header's member-menu hooks"
fi

echo "      - checking the page shows both addresses, each from its own attribute"
# The realm's username is the address Talos Cloud issued and the login; `email` is the
# person's own, where a reset mail goes. A page that reads one for the other shows
# the wrong address to whoever sees it.
if ! grep -Fq 'session.user' "$PAGE"; then
  fail "the talos-cloud address must come from the login the realm issued"
fi
if ! grep -Fq 'session.email' "$PAGE"; then
  fail "the recovery address must come from the realm's email attribute"
fi

echo "      - checking the hostname rule is shared, not copied"
# A page that re-inlines the rule is how the two drifted apart before.
DONE="src/apps/sites/platform/src/pages/signup/done.astro"
if ! grep -Fq "lib/hostname.mjs" "$DONE"; then
  fail "done.astro must take the hostname rule from lib/hostname.mjs"
fi
if grep -Fq '[^a-z0-9]+' "$DONE"; then
  fail "done.astro carries its own copy of the hostname rule"
fi

echo "      - checking the account page no longer repeats the header's app links"
# The signed-in menu is where a member reaches their site, git and storage: the
# page holds the account's own details and nothing the menu already offers.
for row in 'Your site' 'Your git' 'Your editor' 'Your storage'; do
  if grep -Fq "$row" "$PAGE"; then
    fail "the account page must not repeat the menu's $row link"
  fi
done
for hook in data-site data-git data-admin; do
  if grep -Fq "$hook" "$PAGE"; then
    fail "the account page must not keep the $hook hook"
  fi
done

echo "      - checking the recovery address heading says what it changes"
if ! grep -Fq 'Change your recovery address' "$PAGE"; then
  fail "the recovery form's heading must say it changes the recovery address"
fi
if grep -Fq '>Change it<' "$PAGE"; then
  fail "the recovery heading must not stay the generic Change it"
fi

echo "      - checking the page can change the recovery address"
if ! grep -Fq 'data-recovery-form' "$PAGE"; then
  fail "the account page must offer a way to change the recovery address"
fi
if ! grep -Fq "'/account/email'" "$PAGE"; then
  fail "the form must post to the portal, never to the provider"
fi
if ! grep -Fq "url.pathname === '/account/email'" src/apps/sites/server.js; then
  fail "the portal must serve the route the form posts to"
fi

echo "      - checking the recovery field carries no visible label of its own"
# The section heading already says what it changes; a second label above the
# input is noise, but the input still needs a name for a screen reader.
if grep -Fq 'New recovery address' "$PAGE"; then
  fail "the recovery field must not repeat a visible label above its input"
fi
if ! grep -Fq 'hideLabel' "$PAGE"; then
  fail "the recovery field's label must stay for screen readers only"
fi

echo "      - checking the page can change the password"
if ! grep -Fq 'data-password-form' "$PAGE"; then
  fail "the account page must offer a way to change the password"
fi
if ! grep -Fq 'molecules/PasswordField' "$PAGE"; then
  fail "the new password must use the shared field with its strength bar"
fi
if ! grep -Fq 'name="current"' "$PAGE"; then
  fail "changing a password must ask for the current one"
fi
if ! grep -Fq 'name="confirm"' "$PAGE"; then
  fail "the new password must be typed twice"
fi
if ! grep -Fq "'/account/password'" "$PAGE"; then
  fail "the password form must post to the portal, never to the provider"
fi
# Without a method the native fallback is a GET, putting passwords in the URL.
if ! grep -Fq 'method="post"' "$PAGE"; then
  fail "the account forms must post, so no password ever reaches a URL"
fi
# The page checks the confirmation, but a native post skips that script: the
# portal must refuse a mismatch too.
if ! grep -Fq "form.get('confirm')" src/apps/sites/server.js; then
  fail "the server must refuse a mismatched password confirmation"
fi
# A double submit would replay the old password and overwrite the success note.
if ! grep -Fq 'passwordSubmit.disabled = true' "$PAGE"; then
  fail "the password form must disable its submit while the change is in flight"
fi
if ! grep -Fq "url.pathname === '/account/password'" src/apps/sites/server.js; then
  fail "the portal must serve the route the password form posts to"
fi

echo "      - checking the second factor opens the provider's own enrolment page"
if ! grep -Fq 'data-second-factor' "$PAGE"; then
  fail "the account page must offer a second-factor control"
fi
if ! grep -Fq "/login/start?kc_action=CONFIGURE_TOTP&flow=" "$PAGE"; then
  fail "the control must start the provider's CONFIGURE_TOTP action"
fi
if ! grep -Fq "'/account/second-factor/start'" "$PAGE"; then
  fail "the page must ask the portal for a signed flow token"
fi
if ! grep -Fq 'window.open(' "$PAGE"; then
  fail "the enrolment page must open in a popup"
fi
if ! grep -Fq 'popupPosition(window, width, height)' "$PAGE"; then
  fail "the enrolment popup must be centred by the shared helper"
fi
if grep -Fq "'/account/second-factor'" "$PAGE"; then
  fail "the page must not arm the factor through a portal write route"
fi
if ! grep -Fq "event.data.action === 'CONFIGURE_TOTP'" "$PAGE"; then
  fail "the page must confirm only the verified second-factor action"
fi
if ! grep -Fq "'/account/second-factor/cancel'" "$PAGE"; then
  fail "closing the popup must clear the action it armed"
fi
if ! grep -Fq 'if (!response.ok) throw' "$PAGE"; then
  fail "a failed cancel cleanup must be reported, not masked as unchanged"
fi
if ! grep -Fq 'URLSearchParams({ flow })' "$PAGE"; then
  fail "cancel cleanup must name the signed flow it is clearing"
fi
if ! grep -Fq '&return=account' "$PAGE"; then
  fail "the blocked-popup fallback must return to the account page"
fi
if ! grep -Fq "get('second-factor')" "$PAGE"; then
  fail "the page must show the outcome left by the fallback"
fi
if ! grep -Fq 'enrolling.closed' "$PAGE"; then
  fail "the control must ignore clicks while its popup is open"
fi

echo "      - checking the header leads to the account page"
if ! grep -Fq "href: '/account'" "$HEADER"; then
  fail "the header must link to /account"
fi
if ! grep -Fq "app: 'account'" "$HEADER"; then
  fail "the account link must be one of the menu's app tiles"
fi
if ! grep -Fq 'data-signout' "$HEADER"; then
  fail "the header must still carry the sign-out control"
fi

echo "      - checking the account link is shown only to a signed-in member"
# The portal's header never changes shape, so the controls swap instead: the
# menu holding the apps and sign-out is revealed as one, never beside sign-in.
if ! grep -Fq 'data-member hidden' "$HEADER"; then
  fail "the member menu must be revealed with the session, not beside sign-in"
fi
flat="$(tr '\n' ' ' < "$HEADER")"
if ! grep -Eq 'data-account-menu[[:space:]]+hidden' <<<"$flat"; then
  fail "the apps in the menu must start closed"
fi
if ! grep -Fq '{apps.map(' "$HEADER"; then
  fail "the member menu must render its app tiles from the one apps list"
fi

echo "    - account page and entry point are valid"
