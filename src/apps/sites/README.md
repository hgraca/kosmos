# Sites

One static site per Forgejo user, served at `https://kosmos.local/<user>/`.

Each user owns a `<user>/site` repository (seeded from the website template) and
edits it through Decap at `/<user>/admin/`, signed in with their own Forgejo
account.

## The CMS sign-in

The forge shows an OAuth consent page on every login for a *public* client, and
reuses a grant only for a confidential one. So the CMS application is
confidential, its secret stays here, and this server performs the exchange:

| Endpoint | Does |
| --- | --- |
| `/admin/auth/start` | sends the browser to the forge's authorize endpoint, with a state cookie |
| `/admin/auth/callback` | checks the state, exchanges the code with the secret, refuses a token whose account does not own this host, sets a signed cookie |
| `/admin/auth/session` | returns the token to the page, or `401` |

`public/admin/index.html` calls the last one before Decap initialises and seeds
Decap's own session storage, so the CMS opens already signed in. The token is
kept in memory: a restart costs one silent re-authorisation, because the grant
already exists.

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
user list is data, not configuration. Those prefixes win over the website's `/`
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
