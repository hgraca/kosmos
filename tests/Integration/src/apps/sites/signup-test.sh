#!/usr/bin/env bash
# A visitor creates their own account: the button opens a form, the portal decides
# what a login may be, and the account is created with a service account.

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
HEADER="src/apps/sites/platform/src/pages/index.astro"
MANIFEST="src/apps/sites/k8s/sites.yaml"

for f in "$SERVER" "$SIGNUP" "$PAGE" "$DONE" "$HEADER" "$MANIFEST"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the button leads to the form"
if ! grep -Fq 'href="/signup" data-signup' "$HEADER"; then
  fail "the header's Sign Up must be a link to the form, not an inert button"
fi

echo "      - checking the form posts to the portal"
if ! grep -Fq 'method="post" action="/signup"' "$PAGE"; then
  fail "the form must post to the portal, which is where the account is created"
fi
for field in name email password; do
  if ! grep -Fq "name=\"$field\"" "$PAGE"; then
    fail "the form must ask for the $field"
  fi
done

echo "      - checking the server owns the decision"
if ! grep -Fq "url.pathname === '/signup' && req.method === 'POST'" "$SERVER"; then
  fail "the portal must answer POST /signup"
fi
if ! grep -Fq 'frontDoor' "$SERVER"; then
  fail "signing up belongs to the platform hosts, not to a user's site"
fi
if ! grep -Fq "redirect(res, \`/signup/?error=\${checked.error}\`, 303)" "$SERVER"; then
  fail "a refused form must come back to the form, not to a bare error"
fi
if ! grep -Fq 'readForm(req)' "$SERVER"; then
  fail "the body must be read with a size limit, not buffered blindly"
fi

echo "      - checking sign-up does not exist where it is not configured"
if ! grep -Fq 'if (!KC_SIGNUP_CLIENT_ID || !KC_SIGNUP_CLIENT_SECRET)' "$SERVER"; then
  fail "an unconfigured portal must refuse the route outright"
fi
if ! grep -Fq 'sendNotFound(res, PLATFORM_ORG' "$SERVER"; then
  fail "the refused route answers the portal's own 404, not a config error"
fi

echo "      - checking a login cannot take a name the platform already gives away"
if ! grep -Fq "host.endsWith('-org')" "$SIGNUP"; then
  fail "every account owns <login>-org, so an address may not end that way"
fi
if ! grep -Fq "slug(groupName.slice(0, -'-admins'.length)) === host" "$SIGNUP"; then
  fail "an organisation's hostname is its group name slugified, not spelled"
fi

echo "      - checking a dropped connection does not stop the server"
if ! grep -Fq 'the form could not be read' "$SERVER"; then
  fail "a request that disconnects mid-form must not take the process down"
fi

echo "      - checking the organisation lookup reads every page"
if ! grep -Fq 'async function allGroups' "$SIGNUP"; then
  fail "an organisation past the first page would lose its hostname"
fi
if ! grep -Fq 'page.length < GROUP_PAGE' "$SIGNUP"; then
  fail "the group listing must follow first/max until it is exhausted"
fi

echo "      - checking the account is switched on only after its membership"
if ! grep -Fq 'enabled: false' "$SIGNUP"; then
  fail "the seeder provisions enabled accounts, so a new one starts off"
fi

echo "      - checking the address is suggested from the name"
if ! grep -Fq '/signup/account-suggestions' "$PAGE"; then
  fail "the page must ask the portal what address the name may take"
fi
if ! grep -Fq '/signup/account-suggestions' "$SERVER"; then
  fail "the suggestion must be a resource on the server, not a client-side guess"
fi
if ! grep -Fq 'async function* addresses' "$SIGNUP" && ! grep -Fq 'function* addresses' "$SIGNUP"; then
  fail "the ladder a name follows must live in one place"
fi

echo "      - checking a half-made account is removed, not left behind"
if ! grep -Fq "method: 'DELETE'" "$SIGNUP"; then
  fail "a member who cannot join kosmos-users must not be left as an account"
fi

echo "      - checking the login is a hostname, so platform hosts are reserved"
for host in auth git www admin signup; do
  if ! grep -Fq "'$host'," "$SIGNUP"; then
    fail "the reserved list must hold $host, or a login would shadow it"
  fi
done
if ! grep -Fq 'RESERVED_HOSTS.has(host)' "$SIGNUP"; then
  fail "an address whose host the platform answers on must be refused"
fi
if ! grep -Fq 'const EMAIL =' "$SIGNUP"; then
  fail "the address shape must be declared once"
fi
if ! grep -Fq 'addressDomain !== domain' "$SIGNUP"; then
  fail "the address must be one this platform gives out"
fi

echo "      - checking the address a visitor typed is never proof of ownership"
if grep -Fq 'slugify(email)' "$SERVER"; then
  fail "the CMS must not grant a site to whoever claims its owner's address"
fi
if ! grep -Fq 'return name === owner.name;' "$SERVER"; then
  fail "a personal site belongs to the account whose address names it"
fi
if ! grep -Fq "lastIndexOf('@')" "$SERVER"; then
  fail "the site belongs to the address's local part, never the whole address"
fi

echo "      - checking the account is created with the service account"
if ! grep -Fq 'grant_type: ' "$SIGNUP" || ! grep -Fq "'client_credentials'" "$SIGNUP"; then
  fail "the portal must authenticate to the provider with the signup client"
fi
if ! grep -Fq 'emailVerified: true' "$SIGNUP"; then
  fail "no mail path exists, so an unverified address would lock the account out"
fi
if ! grep -Fq 'groups?search=' "$SIGNUP"; then
  fail "a new account must join the members group"
fi
if ! grep -Fq 'created.status === 409' "$SIGNUP"; then
  fail "a login or address already taken must be reported as taken"
fi

echo "      - checking the portal holds the secret, never the browser"
if ! grep -Fq 'KC_SIGNUP_CLIENT_SECRET' "$SERVER"; then
  fail "the secret must reach the server from its environment"
fi
if ! grep -Fq 'name: signup-oauth' "$MANIFEST"; then
  fail "the deployment must read the signup secret"
fi
if grep -Fq 'KC_SIGNUP_CLIENT_SECRET' "$PAGE"; then
  fail "the page must never carry the client secret"
fi

echo "      - checking the image carries the module the server requires"
if ! grep -Fq 'COPY signup.js' "src/apps/sites/Dockerfile"; then
  fail "the sites image must ship signup.js, or every sign-up throws"
fi

echo "      - checking the success page names the address the account owns"
if ! grep -Fq '${host}.kosmos.local' "$DONE"; then
  fail "the success page must show the site the account will answer on"
fi

echo "    sign-up contract is valid"
