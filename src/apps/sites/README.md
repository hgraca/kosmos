# Sites

One static site per Forgejo user, served at `https://kosmos.local/<user>/`.

Every site — the platform's, a person's, an organisation's — is built from
`template/` and served here. There is no separate website application.

Each user owns a `<user>/site` repository (seeded from that template) and
edits it through Decap at `/<user>/admin/`, signed in with their own Forgejo
account.

## The CMS sign-in

The CMS is a client of the **realm**, not of the forge, which is what makes
signing out complete: this server holds the ID token, so the identity provider
ends the session silently — no consent page, no confirmation, and no forge
session in between. The secret stays here and the browser only ever holds this
platform's own session cookie:

| Endpoint | Does |
| --- | --- |
| `/admin/auth/start` | sends the browser to the forge's authorize endpoint, with a state cookie |
| `/admin/auth/callback` | checks the state, exchanges the code with the secret, refuses a token whose account does not own this host, sets a signed cookie |
| `/admin/auth/session` | returns the token to the page, or `401` |

`public/admin/index.html` calls the session endpoint before Decap initialises and
seeds Decap's own session storage, so the CMS opens already signed in. Decap then
talks to `/admin/api/…` on this origin: the server forwards to the forge with
**its own** token, refusing any path outside the site the session may edit. The
browser never holds a forge credential.

Sessions live in memory, so a restart costs one silent re-authorisation.

## Signing out

One sign-out ends every session the platform can reach, without the person
visiting each app:

| Step | What ends it |
| --- | --- |
| CMS | `/admin/auth/logout` clears the cookie and drops the token |
| Provider session | the same redirect carries the ID token, so Keycloak ends it silently and returns to the site |
| Garage console, dashboard | Keycloak iframes the single front-channel URL registered for the admin proxies — `/sso/signout` here — which iframes each `/oauth2/sign_out` |
| CMS again | Keycloak also POSTs a logout token to `/admin/auth/backchannel`, so the session dies even with no browser involved |

**Forgejo is not included, and cannot be.** Its logout is a CSRF-protected POST
and it has no front- or back-channel endpoint, so only a person can end that
session; it expires with `SESSION_LIFE_TIME` otherwise.

## Organisation sites

A host can belong to a person or to an organisation. A person's site is built
from `<user>/site` and only that account may edit it; an organisation's site is
built from `<org>/website` and **whoever the forge grants push on that repository
may edit it** — so the organisation's admins manage access with teams, and this
server simply asks.

An organisation is declared by a `<name>-admins` group in the realm. `make seed`
creates the Forgejo organisation under its first admin, puts the other admins in
the Owners team, creates and seeds `<org>/website`, and serves it at
`<org>.kosmos.local`. The platform's own organisation is skipped: `kosmos.local`
comes from the deployment, not from a repository.

## How it works

`server.js` runs a single process that does three things on a loop
(`SYNC_INTERVAL_SECONDS`, 60s by default):

1. `git pull` every user's `site` repository into `/data/<user>/repo`;
2. when the HEAD moved, `npm ci && npm run build` it in place;
3. serve `/<user>/…` from `/data/<user>/repo/dist`.

The user list and a Forgejo access token arrive through the `sites-sync` secret,
which `src/scripts/seed-platform.sh` writes. Nothing here is per-user state in
Kubernetes: adding a user re-runs the seed and the next sync picks the site up.

## Routing

The `sites` service publishes no static Ingress. `seed-platform.sh` applies one
Ingress rule per user (`PathPrefix /<user>`) pointing at this service, because the
user list is data, not configuration.
rule, so `kosmos.local/<user>/` resolves here while `kosmos.local/` stays on the
org site.

## Egress

The build needs the public npm registry, so the policy allows TCP 443 out. Clones
go through Traefik to Forgejo, which is why 443 is also listed for `kube-system`.

## Building the image

```sh
docker build -t kosmos-sites:local src/apps/sites
k3d image import kosmos-sites:local -c kosmos
```
