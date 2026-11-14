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
  --auto-discover-url https://keycloak.kosmos.local/realms/kosmos/.well-known/openid-configuration \
  --scopes "openid email profile" \
  --group-claim-name groups --admin-group kosmos-admins
```

`groups` is **not** requested as a scope: Keycloak does not know it as a client
scope and rejects the request. The `groups` claim comes from the client's group
membership mapper, which applies to every token issued for the client.

Members of the Keycloak group `kosmos-admins` become Forgejo administrators.
Because the source lives in Forgejo's database rather than in `app.ini`, the
script converges it: `update-oauth --id <n>` when it exists, `add-oauth` when it
does not. A re-apply is therefore safe and idempotent.

## OIDC through Traefik

The issuer must be the public URL, so the token exchange goes out through
Traefik (egress to `kube-system:443`) rather than to the Keycloak Service. The
pod trusts the local CA through `SSL_CERT_FILE`, mounted from the `mkcert-ca`
ConfigMap. In-cluster name resolution of `keycloak.kosmos.local` comes from the
CoreDNS custom block that `make apply` builds from the Ingresses.

## Configuration

| Variable                                                  | Purpose                                       |
| --------------------------------------------------------- | --------------------------------------------- |
| `FORGEJO_POSTGRESQL_DATABASE` / `_USERNAME` / `_PASSWORD` | database, provisioned by the `postgresql` app |
| `FORGEJO_SECRET_KEY`                                      | instance secret key                           |
| `FORGEJO_INTERNAL_TOKEN`                                  | internal API token                            |
| `FORGEJO_OIDC_CLIENT_ID` / `_CLIENT_SECRET`               | the Keycloak client                           |
| `FORGEJO_ADMIN_GROUP`                                     | defaults to `kosmos-admins`                   |

`scripts/set-config.sh` renders `config/app.ini.template` into the
`forgejo-config` ConfigMap: the template is committed, the rendered file (which
carries the database password) is not.

## Storage

`manual`-class hostPath volume, 5Gi, mounted at `/data` — repositories, LFS
objects, avatars and `app.ini`'s runtime state all live there.

## Not yet done

SSH access to git (`git@…` remotes) is deliberately out of scope: `DISABLE_SSH`
is set and only the HTTP port is routed. It is tracked as a follow-up task.
