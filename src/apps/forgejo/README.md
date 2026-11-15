# Forgejo

Self-hosted git forge (GitHub clone) for the Kosmos platform.

Image: `codeberg.org/forgejo/forgejo:17.0.1` (GPL-3.0-or-later)

## Role in the Kosmos stack

Git hosting with web UI, issues and pull requests. **There is no local password
login**: `app.ini` sets `DISABLE_REGISTRATION` and
`ALLOW_ONLY_EXTERNAL_REGISTRATION`, and the only authentication source is
Keycloak.

The source is registered by `scripts/register-oidc.sh`, after `make apply` rebuilds
the CoreDNS hosts block (the discovery URL is the public Keycloak host):

```
forgejo admin auth add-oauth --provider openidConnect \
  --auto-discover-url https://auth.kosmos.local/realms/kosmos/.well-known/openid-configuration \
  --scopes "openid email profile groups" \
  --group-claim-name groups --admin-group ""
```

`groups` is requested like any other scope: the realm declares it as a client
scope carrying the group-membership mapper, and the Forgejo client has it as a
default scope. Without that, Keycloak answers `invalid_scope`.

**Members of `kosmos-admins` are the forge's instance administrators.** That is
the platform organisation's admin group, and today there is one organisation. When
more Keycloak organisations are added, only the platform organisation's admins
keep the instance flag; another organisation's admin gets its own Forgejo
organisation and nothing more.

Every user also owns a Forgejo organisation of their own — `make seed` creates
`<user>-org` and leaves that user as its owner (Forgejo shares one namespace
between users and organisations, which is why the suffix is needed).

**The sign-in page offers the identity provider only.** `ENABLE_INTERNAL_SIGNIN =
false` removes the username/password form (no platform user has a forge password),
and the button reads "Sign in with Kosmos" — the source is named after the
organisation, `FORGEJO_IDENTITY_NAME` (default `Kosmos`). Because that name is
part of the callback path (`/user/oauth2/<name>/callback`), the Keycloak client
allows `https://git.kosmos.local/user/oauth2/*`.

Because the source lives in Forgejo's database rather than in `app.ini`, the
script converges it: `update-oauth --id <n>` when it exists, `add-oauth` when it
does not. A re-apply is therefore safe and idempotent.

## OIDC through Traefik

The issuer must be the public URL, so the token exchange goes out through
Traefik (egress to `kube-system:443`) rather than to the Keycloak Service. The
pod trusts the local CA through `SSL_CERT_FILE`, mounted from the `mkcert-ca`
ConfigMap. In-cluster name resolution of `auth.kosmos.local` comes from the
CoreDNS custom block that `make apply` builds from the Ingresses.

## Configuration

| Variable                                                  | Purpose                                       |
| --------------------------------------------------------- | --------------------------------------------- |
| `FORGEJO_POSTGRESQL_DATABASE` / `_USERNAME` / `_PASSWORD` | database, provisioned by the `postgresql` app |
| `FORGEJO_SECRET_KEY`                                      | instance secret key                           |
| `FORGEJO_INTERNAL_TOKEN`                                  | internal API token                            |
| `FORGEJO_OIDC_CLIENT_ID` / `_CLIENT_SECRET`               | the Keycloak client                           |

`scripts/set-config.sh` renders `config/app.ini.template` into the
`forgejo-config` ConfigMap: the template is committed, the rendered file (which
carries the database password) is not.

## Storage

`manual`-class hostPath volume, 5Gi, mounted at `/data` — repositories, LFS
objects, avatars and `app.ini`'s runtime state all live there.

## SSH access

Git over SSH is served by Forgejo itself (`START_SSH_SERVER`), listening on 22 in
the pod and advertised as port **2222**:

```sh
git clone ssh://git@git.kosmos.local:2222/<owner>/<repo>.git
# or, with the port in ~/.ssh/config for git.kosmos.local: Port 2222
git clone git@git.kosmos.local:<owner>/<repo>.git
```

The host keys live in `/data/ssh` on the data volume, so they survive a pod
restart and clients keep trusting the host.

The Service is a **LoadBalancer** — the only one in the platform besides Traefik —
because k3d's load balancer reaches a node port only through klipper, which serves
LoadBalancer services. `make up` maps `127.0.0.2:2222` to it. The network policy
admits 22 from the node and pod CIDRs, since that path has no namespace to select
on; authentication is the SSH key.
