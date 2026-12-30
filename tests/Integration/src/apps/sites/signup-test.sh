#!/usr/bin/env bash
# A visitor signs themselves up: the form, the address the portal offers, and the
# request it leaves for the seeder. The portal administers nothing.

set -euo pipefail

fail() {
  echo "SITES SIGNUP TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the sign-up contract"

SERVER="src/apps/sites/server.js"
SIGNUP="src/apps/sites/signup.js"
PAGE="src/apps/sites/platform/src/pages/signup.astro"
DONE="src/apps/sites/platform/src/pages/signup/done.astro"
HEADER="src/design-system/components/molecules/SiteHeader/SiteHeader.astro"
MANIFEST="src/apps/sites/k8s/sites.yaml"
SECRETS="src/apps/sites/scripts/set-secrets.sh"
SEED="src/scripts/seed-platform.sh"

for f in "$SERVER" "$SIGNUP" "$PAGE" "$DONE" "$HEADER" "$MANIFEST" "$SECRETS" "$SEED"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the button leads to the form"
if ! grep -Fq 'href="/signup" data-signup' "$HEADER"; then
  fail "the header's Sign Up must be a link to the form, not an inert button"
fi
if ! grep -Fq '<SiteHeader slot="header" />' "src/design-system/components/templates/BaseLayoutWithHeader/BaseLayoutWithHeader.astro"; then
  fail "every page must wear the portal header, from the layout"
fi

echo "      - checking the page is built from the design system"
for component in Button TextField Notice PasswordField Checkbox Dialog Link; do
  if ! grep -Fq "from '@design-system/components/" "$PAGE" || ! grep -Fq "$component" "$PAGE"; then
    fail "the sign-up page must use the design system's $component"
  fi
done
if grep -Eq "^const (button|label|hint) =" "$PAGE"; then
  fail "a page must not carry its own copy of a control's classes"
fi
if grep -Fq '<header' "$PAGE"; then
  fail "the page header is the design system's, not the page's"
fi

echo "      - checking the form asks for the required fields and terms agreement"
if ! grep -Fq 'method="post" action="/signup"' "$PAGE"; then
  fail "the form must post to the portal"
fi
for field in name local recovery password terms; do
  if ! grep -Fq "name=\"$field\"" "$PAGE"; then
    fail "the form must ask for the $field"
  fi
done

echo "      - checking the terms are a link away and must be accepted"
if ! grep -Fq 'data-dialog-open="terms-dialog"' "$PAGE"; then
  fail "the terms must be opened from a link on the sign-up page"
fi
if ! grep -Fq 'id="terms-dialog"' "$PAGE"; then
  fail "the sign-up page must render the terms dialog"
fi
if ! grep -Fq 'I have read and agree to the' "$PAGE"; then
  fail "the agreement checkbox must say what the person is agreeing to"
fi
DIALOG="src/design-system/components/molecules/Dialog/Dialog.astro"
[ -f "$DIALOG" ] || fail "the design system must offer a dialog"
if ! grep -Fq 'closedby="any"' "$DIALOG"; then
  fail "the dialog must be dismissible with Esc and a click outside"
fi
if ! grep -Fq 'data-dialog-close' "$DIALOG"; then
  fail "the dialog must carry a visible close control"
fi
if ! grep -Fq 'showModal()' "$DIALOG"; then
  fail "the dialog must open as a modal"
fi
CHECKBOX="src/design-system/components/atoms/Checkbox/Checkbox.astro"
if ! grep -Fq '<slot>{label}</slot>' "$CHECKBOX"; then
  fail "a checkbox label must carry a link without losing its text"
fi
if ! grep -Fq "terms: fields.terms" "$SERVER"; then
  fail "the sign-up request must pass the terms agreement to validation"
fi
if ! grep -Fq "error: 'terms'" "$SIGNUP"; then
  fail "a sign-up without the terms agreement must be refused by the portal"
fi
if ! grep -Fq "terms: 'You must accept the Terms of Service" "$PAGE"; then
  fail "the sign-up page must explain the terms refusal"
fi
if grep -Fq 'name="username"' "$PAGE"; then
  fail "the login is the address; there is no separate username"
fi
if ! grep -Fq 'PasswordField' "$PAGE"; then
  fail "the password field must be the design system's own control"
fi
REVEAL="src/design-system/components/molecules/PasswordField/PasswordField.astro"
[ -f "$REVEAL" ] || fail "the design system must offer a password field"
if ! grep -Fq 'data-reveal' "$REVEAL"; then
  fail "the password field must be able to show what was typed"
fi
if ! grep -Fq 'aria-pressed' "$REVEAL"; then
  fail "a toggle must say which state it is in, not only change its label"
fi
if ! grep -Fq 'data-generate' "$REVEAL"; then
  fail "the password field must offer a generated passphrase"
fi
PASSPHRASE="src/design-system/js/passphrase.mjs"
[ -f "$PASSPHRASE" ] || fail "the generator must live in one place"
if ! grep -Fq 'WORDS[byte]' "$PASSPHRASE"; then
  fail "the words must be picked by index, not concatenated"
fi
if ! grep -Fq '>@{PLATFORM_DOMAIN}</span' "$PAGE"; then
  fail "the domain is the platform's, shown beside the field it does not belong in"
fi
if ! grep -Fq "Astro.site?.hostname" "$PAGE"; then
  fail "the sign-up example must take the domain from the site config"
fi

echo "      - checking the address is suggested from the name"
if ! grep -Fq '/signup/account-suggestions' "$PAGE"; then
  fail "the page must ask the portal what address the name may take"
fi
if ! grep -Fq "url.pathname === '/signup/account-suggestions'" "$SERVER"; then
  fail "the suggestion must be a resource on the server, not a client-side guess"
fi
if ! grep -Fq 'function* addresses' "$SIGNUP"; then
  fail "the ladder a name follows must live in one place"
fi

echo "      - checking the portal holds no identity-provider credential"
if grep -Fq 'KC_SIGNUP_CLIENT_SECRET' "$SERVER" "$MANIFEST"; then
  fail "the portal must not carry a credential that can administer the realm"
fi
if grep -Fq 'admin/realms' "$SIGNUP"; then
  fail "the portal must not call the admin API; the seeder creates the account"
fi

echo "      - checking the mail-admin console host is reserved"
grep -Fq "'mail-admin'" "$SIGNUP" ||
  fail "the sign-up form must reserve mail-admin, the console host"
grep -Fq 'mail-admin' src/scripts/qa/slug.sh ||
  fail "a QA branch must not take the mail-admin host"

echo "      - checking the request is the reservation"
if ! grep -Fq "fs.openSync(file, 'wx', 0o600)" "$SIGNUP"; then
  fail "the request file must be created exclusively, or two people get one address"
fi
if ! grep -Fq "error.code === 'EEXIST'" "$SIGNUP"; then
  fail "a reserved address must answer taken, exactly as the realm would"
fi
if ! grep -Fq 'SIGNUP_DIR' "$MANIFEST"; then
  fail "the deployment must mount the volume the request is written to"
fi

grep -Fq 'namespaceToken: token' "$SIGNUP" ||
  fail "the request must carry its namespace reservation token"
grep -Fq '.namespaceToken // empty' "$SEED" ||
  fail "the seeder must remove only the reservation owned by the request"

echo "      - checking the password does not sit on the volume"
if ! grep -Fq "createCipheriv('aes-256-cbc'" "$SIGNUP"; then
  fail "the password must be sealed with the key both pods carry"
fi
if ! grep -Fq 'signup-key' "$SECRETS"; then
  fail "the shared key must be published for both pods"
fi
if ! grep -Fq 'openssl enc -d -aes-256-cbc' "$SEED"; then
  fail "the seeder must open what the portal sealed"
fi

echo "      - checking the outcome is reported, never a substituted address"
if ! grep -Fq "url.pathname.startsWith('/signup/requests/')" "$SERVER"; then
  fail "the page must be able to ask what became of its request"
fi
if ! grep -Fq "mark_request \"\${request_file}\" failed taken" "$SEED"; then
  fail "an address taken before the seeder arrived must fail visibly"
fi
if ! grep -Fq '/signup/requests/' "$DONE"; then
  fail "the waiting page must poll the request it was given"
fi

echo "      - checking the seeder creates the account it was asked for"
if ! grep -Fq 'Sign-up requests' "$SEED"; then
  fail "the seeder must process the queued requests"
fi
if ! grep -Fq 'SIGNUP_GROUP' "$SEED"; then
  fail "a created account must join the members group"
fi
if grep -Fq 'rest="$first"' "$SEED"; then
  fail "the seeder must leave the surname empty, never repeat a single name into it"
fi
if ! grep -Fq 'read -r first rest' "$SEED"; then
  fail "the seeder must split the display name on any whitespace, as the portal does"
fi
if ! grep -Fq "tr -s '[:space:]' ' '" "$SEED"; then
  fail "the seeder must flatten a name's whitespace before splitting it"
fi
if ! grep -Fq 'profile+=(-s lastName="$rest")' "$SEED"; then
  fail "the seeder must send the surname only when the name carries one"
fi

echo "      - checking the portal may offer only what the realm told it"
if ! grep -Fq 'directory.json' "$SEED" && ! grep -Fq 'directory.json' "$SIGNUP"; then
  fail "the seeder must publish the addresses it knows, for the ladder"
fi
if ! grep -Fq 'directory.json' "$SIGNUP"; then
  fail "the portal must read the directory the seeder writes"
fi

echo "      - checking the address a visitor typed is never proof of ownership"
if grep -Fq 'slugify(email)' "$SERVER"; then
  fail "the CMS must not grant a site to whoever claims its owner's address"
fi
if ! grep -Fq 'return name === owner.name;' "$SERVER"; then
  fail "a personal site belongs to the account whose address names it"
fi

echo "    sign-up contract is valid"
