# Sites

One static site per Forgejo user or organisation, served at
`https://<slug>.kosmos.local/`.

Two Astro projects feed it, and neither is shared with the other:

| Project     | Repository                     | Serves                             |
| ----------- | ------------------------------ | ---------------------------------- |
| `template/` | `<user>/site`, `<org>/website` | `<slug>.kosmos.local`              |
| `platform/` | `kosmos/website`               | `kosmos.local`, `www.kosmos.local` |

There is no separate website application: the platform's own site is a site like
the rest, held in its own repository.

Each user owns a `<user>/site` repository (seeded from `template/`) and edits it
through Decap at `/admin/`, signed in with their own Kosmos account.

## The CMS sign-in

The CMS is a client of the **realm**, not of the forge, which is what makes
signing out complete: this server holds the ID token, so the identity provider
ends the session silently — no consent page, no confirmation, and no forge
session in between. The secret stays here and the browser only ever holds this
platform's own session cookie:

| Endpoint               | Does                                                                                                                             |
| ---------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `/admin/auth/start`    | sends the browser to the identity provider's authorize endpoint, with a state cookie                                             |
| `/admin/auth/callback` | checks the state, exchanges the code with the secret, refuses a token whose account does not own this host, sets a signed cookie |
| `/admin/auth/session`  | returns the token to the page, or `401`                                                                                          |

The cookie is `kosmos_cms`: HMAC-signed, `HttpOnly`, `Secure`, and set on the
parent domain, so one sign-in covers the portal, both platform hostnames and
every `<slug>` site. It names who is signed in and nothing more — what a session
may edit is decided on the server, from the host it was authorised for.

`public/admin/index.html` calls the session endpoint before Decap initialises and
seeds Decap's own session storage, so the CMS opens already signed in. Decap then
talks to `/admin/api/…` on this origin: the server forwards to the forge with
**its own** token, refusing any path outside the site the session may edit. The
browser never holds a forge credential.

Sessions live in memory, so a restart costs one silent re-authorisation.

## Signing out

One sign-out ends every session the platform can reach, without the person
visiting each app:

| Step                      | What ends it                                                                                                                                 |
| ------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| CMS                       | `/admin/auth/logout` clears the cookie and drops the token                                                                                   |
| Provider session          | the same redirect carries the ID token, so Keycloak ends it silently and returns to the site                                                 |
| Garage console, dashboard | Keycloak iframes the single front-channel URL registered for the admin proxies — `/sso/signout` here — which iframes each `/oauth2/sign_out` |
| CMS again                 | Keycloak also POSTs a logout token to `/admin/auth/backchannel`, so the session dies even with no browser involved                           |

**Forgejo is not included, and cannot be.** Its logout is a CSRF-protected POST
and it has no front- or back-channel endpoint, so only a person can end that
session; it expires with `SESSION_LIFE_TIME` otherwise.

## Signing up

The platform's header carries **Sign Up**, and it leads to `/signup` — a page of
the platform site with a form. It asks for a name, a password, and the address the
platform gives that name; the address is what the person signs in with.

**This app administers nothing.** It holds no identity-provider credential and
never calls the provider's admin API: a compromised build or a tenant's code
running in this pod cannot touch an account. The account is made by
[the seeder](../seeder/README.md), which already holds the credential it needs.

| Step | What happens |
| --- | --- |
| `GET /signup` | the platform site's own page (`platform/src/pages/signup.astro`) |
| `GET /signup/account-suggestions?name=…` | the first address that name may take |
| `POST /signup` | validates the form, **reserves** the address, answers `303` |
| `GET /signup/requests/<address>` | `creating`, `created` or `failed` |
| `GET /signup/done` | the waiting page, which polls the request and reports the outcome |

### The address

A name yields `first.last@kosmos.local`, then a middle initial taken from the
right (`aaaa.c.dddd`), then the whole thing numbered (`aaaa.c.dddd.1`, to `.50`).
The address's **local part is the site's hostname** (`aaaa.c.dddd` →
`aaaa-c-dddd.kosmos.local`) and the **forge username** — one identity, and no `@`
where a username is expected. A local part that would shadow a platform host
(`auth`, `git`, `garage`, `www`, …) or take an organisation's hostname is refused.

What the ladder may offer is not decided here: the seeder publishes
`directory.json` on the volume — the addresses and organisation hostnames the
realm actually holds — and the portal answers from that plus the requests still
waiting.

### The request, and why it is a file

The portal and the seeder share a volume (`/data/signup`). A sign-up is a file
named after the address, created with `O_EXCL`:

- **the file is the reservation** — two people racing for one address cannot both
  win; the second is told it is taken, exactly as if the realm held it;
- **the password is sealed** with a key both pods carry (`signup-key`, AES-256-CBC
  with a SHA-256 key), so the volume never holds a readable credential, and the
  seeder deletes the payload the moment it reads it;
- **the outcome is on the request**, so the waiting page shows *created* or
  *failed* — never a quietly substituted address. A failure is a failure.

The seeder creates the account, splits the display name into the two the profile
asks for, joins `kosmos-users`, and marks the request. Everything the account owns
then follows from the realm in the same run: a Forgejo account, `<local-part>-org`,
a `site` repository, an ingress rule, a `sites-sync` entry and a bucket. The site
itself appears when the sync loop builds it, so the page says "within a minute"
rather than pretending it is there.

**Out of scope on a development cluster:** email verification, captcha, rate
limiting and password reset. Keycloak has no SMTP here and Mailpit is a
development-only app, so every account is created with `emailVerified: true`. All
of it is required before this route serves anything but a development cluster.

## Organisation sites

A host can belong to a person or to an organisation. A person's site is built
from `<user>/site` and only that account may edit it; an organisation's site is
built from `<org>/website` and **whoever the forge grants push on that repository
may edit it** — so the organisation's admins manage access with teams, and this
server simply asks.

An organisation is declared by a `<name>-admins` group in the realm. `make seed`
creates the Forgejo organisation under its first admin, puts the other admins in
the Owners team, creates and seeds `<org>/website`, and serves it at
`<org>.kosmos.local`. The platform's own organisation is skipped by that loop:
its site is seeded separately, from `platform/`.

## The platform site

`platform/` is the Kosmos landing page — its own Astro project, with its own
dependencies: Tailwind 4 through `@tailwindcss/vite` and daisyUI 5 on the
`dracula` theme, dark only. The user-site template keeps none of that.

Every word of copy lives in `src/content/site/index.md` frontmatter, and
`public/admin/config.yml` exposes each field to Decap, so the page is editable
end to end — the collection is a single file because the landing page is a single
document.

The seed writes `kosmos/website` from `platform/` **only while that content file
is absent**, then leaves the repository alone. From the first seed on, the
repository is the source: an edit made through the CMS or straight out of git is
never overwritten by a later `make seed`.

That guard freezes the whole project, not only the copy, so the seed is not how a
project change ships: **`make sites-publish` is.** It runs
`src/scripts/publish-platform-site.sh`, which stages `platform/` and
`src/design-system/` into a working clone of `kosmos/website`, leaves
`src/content/` as the CMS has it, commits and pushes — the sites service rebuilds
within a minute. `CONTENT=1` takes this repository's copy of the content as well.

Deleting `src/content/site/index.md` in `kosmos/website` and re-running `make seed`
still replaces the live project whole. Treat that as recovery for a repository that
lost its content file, not as the publishing path: it overwrites everything, so the
previous content has to be restored and any CMS edits re-applied.

To see a change before it is published, `make sites-dev` runs the project's own
Astro dev server in the background at `http://127.0.0.1:4321`, with hot reload
across `platform/` and `src/design-system/`. `make sites-dev-status`,
`make sites-dev-logs` (`FOLLOW=1` to tail) and `make sites-dev-stop` drive it;
`SITE_DEV_HOST` and `SITE_DEV_PORT` move it.

`make qa <branch>` does the whole loop for a branch: it checks the branch out on
the main checkout (releasing its worktree), rebuilds and rolls the sites app when
the branch changes it, publishes when the repository differs, and returns only
once the site serves the branch's page — so a rebuild is never guessed at.

## How it works

`server.js` runs a single process that does three things on a loop
(`SYNC_INTERVAL_SECONDS`, 60s by default):

1. `git pull` every site's repository into `/data/<owner>/repo`;
2. when the HEAD moved, `npm ci && npm run build` it in place;
3. serve `/data/<owner>/repo/dist` for that host.

The user list and a Forgejo access token arrive through the `sites-sync` secret,
which `src/scripts/seed-platform.sh` writes. Nothing here is per-user state in
Kubernetes: adding a user re-runs the seed and the next sync picks the site up.

## Routing

The `sites` service publishes no static Ingress. `seed-platform.sh` generates one
Ingress (`sites-users`) that routes every site **by host** to this service — one
rule each for `<slug>.kosmos.local`, `kosmos.local` and `www.kosmos.local` —
because the host list is data, not configuration.

## Egress

The build needs the public npm registry, so the policy allows TCP 443 out. Clones
go through Traefik to Forgejo, which is why 443 is also listed for `kube-system`.

## Building the image

```sh
docker build -t kosmos-sites:local src/apps/sites
k3d image import kosmos-sites:local -c kosmos
```
