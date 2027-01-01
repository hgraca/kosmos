# Inbuxa Admin console + Keycloak SSO cutover

Operator runbook for moving the Inbuxa mail domain from its internal
directory to the Keycloak OIDC directory and switching the Inbuxa Admin console
from Inbuxa OAuth to Keycloak SSO.

Applies to **staging first, then prod** — never the other way round:

| `<env>`   | `<domain>`           | Console                                 | Mail host                         |
| --------- | -------------------- | --------------------------------------- | --------------------------------- |
| `staging` | `stg.talos-cloud.eu` | `https://mail-admin.stg.talos-cloud.eu` | `https://mail.stg.talos-cloud.eu` |
| `prod`    | `talos-cloud.eu`     | `https://mail-admin.talos-cloud.eu`     | `https://mail.talos-cloud.eu`     |

> **Staging-unprovisioned waiver (2027-01-01).** Staging has no environment —
> no OpenTofu state and no operator SOPS secrets — so the staging-first gate
> cannot be met. The operator waived it and cut `prod` over directly, walking
> [Verification](#verification) on `prod` itself. The staging-first order stays
> the rule for any later environment.

Related documentation: [`src/apps/inbuxa/README.md`](../../src/apps/inbuxa/README.md),
[`src/apps/inbuxa-admin/README.md`](../../src/apps/inbuxa-admin/README.md),
[`src/apps/seeder/README.md`](../../src/apps/seeder/README.md),
[`gitops/remote-template/NOTES.md`](../../gitops/remote-template/NOTES.md).

## What the cutover changes

- Inbuxa's `Domain.directoryId` and the server-default
  `x:Authentication.directoryId` point at the reconciled Keycloak OIDC
  directory (the default is what resolves a console token whose `email` claim
  is a member's secondary address on another domain, DIR-2). Inbuxa then
  accepts Keycloak bearer tokens for `mail.<domain>` and refuses password sign
  in (DIR-29). App passwords and API keys keep working (DIR-3), and tokens
  issued before the switch stay valid (DIR-8).
- The Inbuxa Admin console discovers Keycloak through its same-origin OIDC layer
  (`INBUXA_ADMIN_AUTH_MODE=keycloak`). The host stays behind the
  `oauth2-proxy-mail-admin` gate (`--allowed-group=talos-cloud-admins`).
- Members' Nextcloud Mail and every platform sender keep authenticating with
  Inbuxa **app passwords** (converged before this cutover), so mail access is
  preserved through the switch and through a rollback.

The two switches are independent and must be flipped in this order:

1. `INBUXA_DIRECTORY_SSO=1` in the environment's `seeder-env` Secret (SOPS).
2. `INBUXA_ADMIN_AUTH_MODE=keycloak` in the environment's console env patch.

## Conventions

- Set `KUBECONFIG` for the environment once. `make up-<env>` writes it to
  `.kube/<env>.config`:

  ```sh
  export KUBECONFIG=.kube/staging.config   # or .kube/prod.config
  ```

- The operator age key for the environment is the file named by
  `TALOS_CLOUD_<ENV>_SOPS_AGE_KEY_FILE` in `.env`. Export it for `sops`:

  ```sh
  export SOPS_AGE_KEY_FILE="$(sed -n 's/^TALOS_CLOUD_STAGING_SOPS_AGE_KEY_FILE=//p' .env)"
  # prod: TALOS_CLOUD_PROD_SOPS_AGE_KEY_FILE
  ```

- Argo CD tracks the committed GitOps tree and self-heals (`automated: prune,
selfHeal`). Every change below is committed to that revision and pushed; Argo
  CD applies it. Do not `kubectl apply` or `kubectl edit` a live Deployment:
  self-heal reverts it.
- The rendered `gitops/<env>` tree is generated from `gitops/demo` +
  `gitops/remote-template`. The environment's
  `gitops/<env>/manifests/talos-cloud/inbuxa-admin/inbuxa-admin-env-patch.yaml`
  is the per-environment source of truth for `INBUXA_ADMIN_AUTH_MODE`:
  `gitops-env-render.sh` carries the existing value (`inbuxa` or `keycloak`)
  forward and `--check` accepts either, so an unrelated re-render cannot
  overwrite a cut-over environment and the checks stay green while staging and
  prod differ. Every other line of the rendered patch still follows the
  template; do not hand-edit those.

## Preconditions

Complete every item for the environment **before** flipping either switch —
except the in-cluster half of precondition 7, whose proof is the Step 1 bearer
query (run before Step 2). Commands are run with `KUBECONFIG` set as above.

### 1. All previous changes are deployed

The Inbuxa Admin, Inbuxa, seeder and Keycloak changes are merged on `main` and
Argo CD reports every Application `Synced`/`Healthy`:

```sh
kubectl -n argocd get applications
kubectl -n talos-cloud get deployments,pods
```

The images are built and imported into the server's containerd by
`src/scripts/env-images.sh` (make target `images-<env>`). It builds and imports
`talos-cloud-inbuxa-admin:27.1-rc.32` together with the Sites, S3 gateway,
seeder and Nextcloud images, then rolls the deployments that use them,
including `deployment/inbuxa-admin`:

```sh
make images-<env>
kubectl -n talos-cloud get deployment inbuxa-admin \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
kubectl -n talos-cloud rollout status deployment/inbuxa-admin
```

The deployment must run `docker.io/library/talos-cloud-inbuxa-admin:27.1-rc.32`
and be Ready. Re-run `make images-<env>` after a server rebuild (`make
rebuild-<env>`) because the image store lives on the server.

### 2. Operator SOPS secret `oauth2-proxy-secrets` exists

The console's gate reads `oauth2-proxy-secrets` with two keys:

| Key             | Source                       | Value                                                                                                             |
| --------------- | ---------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| `client-secret` | live Keycloak client         | the Keycloak `oauth2-proxy` client secret; equal to `OAUTH2_PROXY_CLIENT_SECRET` in `seeder-env` when that is set |
| `cookie-secret` | `OAUTH2_PROXY_COOKIE_SECRET` | base64url of 32 random bytes: `openssl rand -base64 32 \| tr '+/' '-_' \| tr -d '='`                              |

It is operator-created (not rendered) at
`gitops/<env>/manifests/talos-cloud/inbuxa-admin/oauth2-proxy-secrets.sops.yaml`
and must be committed/pushed. Each environment's `creation_rules` entry for
`^gitops/<env>/` in `.sops.yaml` names its age public key, printed in
`gitops/<env>/SECRETS.md`; confirm the recipient matches the key in
`SOPS_AGE_KEY_FILE` before creating or editing a secret, and if you rotate the
key, replace the recipient on the rule and re-encrypt the environment's
`*.sops.yaml` files. After writing or editing, confirm the environment's age
key can decrypt it before committing:

```sh
SOPS_AGE_KEY_FILE="$SOPS_AGE_KEY_FILE" sops -d \
  gitops/<env>/manifests/talos-cloud/inbuxa-admin/oauth2-proxy-secrets.sops.yaml >/dev/null
```

If the Secret is missing, create it (the environment's `^gitops/<env>/`
rule is already in `.sops.yaml`; confirm the recipient matches your key first):

```sh
TALOS_CLOUD_ENV=<env> src/scripts/demo-sops.sh \
  gitops/<env>/manifests/talos-cloud/inbuxa-admin oauth2-proxy-secrets <<'EOF'
client-secret=<the Keycloak oauth2-proxy client secret, or OAUTH2_PROXY_CLIENT_SECRET if set>
cookie-secret=<base64url 32 bytes>
EOF
```

Verify the live Secret has both keys and that the client secret matches the
Keycloak `oauth2-proxy` client, without printing the secret:

```sh
kubectl -n talos-cloud get secret oauth2-proxy-secrets -o json |
  jq -r '.data | keys[]'
sealed="$(kubectl -n talos-cloud get secret oauth2-proxy-secrets -o jsonpath='{.data.client-secret}')"
configured="$(kubectl -n talos-cloud get secret seeder-env -o jsonpath='{.data.OAUTH2_PROXY_CLIENT_SECRET}')"
if [ -n "$configured" ]; then
  [ "$sealed" = "$configured" ] && echo "client secret matches seeder-env" || echo "client secret MISMATCH"
else
  echo "seeder-env omits OAUTH2_PROXY_CLIENT_SECRET; compare oauth2-proxy-secrets.client-secret with the Keycloak oauth2-proxy client in the admin console"
fi
```

The live Keycloak `oauth2-proxy` client secret is the source of truth: when
`seeder-env` carries `OAUTH2_PROXY_CLIENT_SECRET`, the seeder writes that value
to Keycloak, and otherwise it keeps the existing Keycloak client secret. When
`seeder-env` omits it, verify in the Keycloak admin console (`auth.<domain>/admin/`,
realm `talos-cloud`, Clients → `oauth2-proxy` → Credentials) that the client
secret matches `oauth2-proxy-secrets.client-secret` without echoing it. A
mismatch makes the gate fail the Keycloak token exchange.

### 3. The seeder reconciled the Keycloak clients and published the seeder secret

The seeder reconciles, on every pass:

- the confidential `oauth2-proxy` client with redirect
  `https://mail-admin.<domain>/oauth2/callback` and web origin
  `https://mail-admin.<domain>`;
- the public PKCE `inbuxa-admin` client with redirect
  `https://mail-admin.<domain>/oauth/callback`, web origin
  `https://mail-admin.<domain>`, default scopes including `profile`, `email`,
  `groups`, `openid`, `offline_access`, and the `inbuxa` audience mapper;
- the confidential service-account `inbuxa-seeder` client with default scopes
  `openid`, `email`, `profile`, the `inbuxa` audience mapper, and a hardcoded
  `upn` claim `service-account-inbuxa-seeder@<domain>`;
- the `inbuxa-seeder` Secret (`client-id`, `client-secret`, `issuer`) from the
  Keycloak client secret.

Verify in the Keycloak admin console (`auth.<domain>/admin/`, realm
`talos-cloud`) or with the Admin API that all three clients and their
redirects/audience exist. Verify the Kubernetes Secret:

```sh
kubectl -n talos-cloud get secret inbuxa-seeder -o json |
  jq -r '.data | { "client-id": .["client-id"], issuer: .issuer }
    | to_entries[] | "\(.key)=\(.value | @base64d)"'
```

The seeder log line `inbuxa-seeder secret current` (and `oauth2-proxy client
current`, `inbuxa-admin client current`) confirms reconciliation. **Never set an
`email` attribute on the `service-account-inbuxa-seeder` user** — Inbuxa reads
`email` before `upn` when choosing a domain's directory (DIR-2), which would
break the service token's address resolution.

### 4. Inbuxa app passwords have converged

The seeder owns both the member and sender credentials; no operator mail
password is involved:

- one `x:AppPassword` per member, stored encrypted in the member's provisioned
  Nextcloud Mail account (`Talos Cloud Nextcloud Mail <fingerprint>`);
- one `no-reply@<domain>` app password (`Talos Cloud platform sender
<fingerprint>`) distributed to all four senders.

Verify a recent seeder pass finished without warnings and wrote the sender
secret:

```sh
kubectl -n talos-cloud get jobs -l app.kubernetes.io/name=seeder
kubectl -n talos-cloud logs -l app.kubernetes.io/name=seeder --tail=200 |
  grep -E 'WARN|mailbox|sender|directory'
kubectl -n talos-cloud get secret sites-mail -o json |
  jq -r '.data | {host, port, secure, user}
    | to_entries[] | "\(.key)=\(.value | @base64d)"'
[ -n "$(kubectl -n talos-cloud get secret sites-mail -o jsonpath='{.data.password}' | base64 -d)" ] &&
  echo "sites-mail password is set" || echo "sites-mail password is MISSING"
```

`host` must be `mail.<domain>`, `port` `465`, `secure` `true`, `user`
`no-reply@<domain>`, and `password` non-empty. Check the consumers:

- **Keycloak**: realm `smtpServer` has `host=mail.<domain>`, `port=465`,
  `ssl=true`, `auth=true`, `user` and `from` both `no-reply@<domain>`, and the
  same password as `sites-mail`. The seeder updates it live through the Admin
  API; the rendered realm deliberately carries no sender password.
- **Forgejo**: Deployment env `GITEA__mailer__PASSWD` reads `sites-mail` key
  `password`; notifications work.
- **Nextcloud**: env `TALOS_CLOUD_SMTP_PASSWORD_FILE` points at the mounted
  `sites-mail` password (`/etc/talos-cloud/mail/password`); share notifications
  work.
- **Sites**: reads `sites-mail` (`host`, `port`, `secure`, `user`, `password`);
  the sign-up/confirmation path sends.
- `sites-mail` carries the seeder's `talos-cloud-sender-roll-*` annotations for
  `sites`, `sites-importer`, `forgejo` and `nextcloud`, proving all four rolled
  with the current credential, and carries no Argo CD tracking metadata.

Members' Nextcloud Mail accounts use app passwords and work before the switch;
send a test message from a member mailbox to confirm. Existing mailboxes keep
working without migration (the seeder leaves their primary password untouched).

### 5. Admin roles are mapped

On every pass the seeder reads `talos-cloud-admins` membership from Keycloak
and reconciles each realm member's Inbuxa account role: members of
`talos-cloud-admins` get `{"@type": "Admin"}`, other members get `User`
(only `roles` is patched; app-password credentials are untouched). The seeded
`admin@<domain>` (Admin) and `no-reply@<domain>` (User) accounts are outside
this loop, and the passwordless
`service-account-inbuxa-seeder@<domain>` account is pre-created with `Admin`
before the domain is ever pointed at the OIDC directory.

Verify before the cutover through the Inbuxa Admin console (or the Inbuxa admin
API with an operator token) that the platform admin's account is `Admin`, a
regular member is `User`, and `service-account-inbuxa-seeder` is `Admin` with no
password credential.

### 6. `mail-admin.<domain>` is reachable through its gate

The console runs only in staging and prod, at `mail-admin.<domain>`, behind
`oauth2-proxy-mail-admin` on Traefik port 4180. Verify before the cutover:

- `deployment/oauth2-proxy-mail-admin` and `deployment/inbuxa-admin` are Ready;
- an anonymous visit to `https://mail-admin.<domain>` redirects to Keycloak;
- a `talos-cloud-admins` member reaches the console behind the gate and can
  sign in with the seeded Inbuxa `admin@<domain>` credential through Inbuxa's
  own OAuth (`INBUXA_ADMIN_AUTH_MODE=inbuxa`, the default); the console carries
  the Talos Cloud theme;
- a non-admin realm member (`user1@<domain>`, group `talos-cloud-users`) is
  refused by the gate (403, never reaches the console);
- the console pod log shows `inbuxa-admin sso: mode=inbuxa`.

Check the logs and pods:

```sh
kubectl -n talos-cloud rollout status deployment/oauth2-proxy-mail-admin
kubectl -n talos-cloud rollout status deployment/inbuxa-admin
kubectl -n talos-cloud logs deployment/inbuxa-admin --tail=50
kubectl -n talos-cloud logs deployment/oauth2-proxy-mail-admin --tail=50
```

### 7. The Keycloak issuer is publicly reachable and Inbuxa's policy admits it

The OIDC directory fetches `https://auth.<domain>/realms/talos-cloud`
discovery/JWKS; in-cluster the public hostname is DNATed by the k3s serviceLB
pod to the Traefik pod, so `inbuxa-allow-egress` admits both on 443 and 8443,
beside DNS and the public-443 rule for S3/ACME/DNS. Confirm the issuer is
publicly reachable with a valid certificate from the operator host:

```sh
curl -fsS "https://auth.<domain>/realms/talos-cloud/.well-known/openid-configuration" | jq -r .issuer
kubectl -n talos-cloud get networkpolicy inbuxa-allow-egress -o yaml
```

The issuer must print `https://auth.<domain>/realms/talos-cloud` (staging:
`https://auth.stg.talos-cloud.eu/realms/talos-cloud`; prod:
`https://auth.talos-cloud.eu/realms/talos-cloud`), and the policy must allow
DNS, public 443, and 443/8443 to the `traefik` namespace's Traefik pod and the
`kube-system` serviceLB pod (`svccontroller.k3s.cattle.io/svcname: traefik`).
The operator-host check proves public reachability and the certificate only,
not Inbuxa's pod egress; the in-cluster proof is Step 1, where Inbuxa must
accept the `inbuxa-seeder` Keycloak bearer token (validating it requires
fetching the issuer's discovery/JWKS). If that Step 1 JMAP query fails on
token validation, check Inbuxa's egress policy, DNS and logs before
proceeding. The console and its oauth2-proxy gate reach the same issuer
through Traefik.

## Cutover — staging first

Perform the steps for `staging`, verify every item under [Verification](#verification),
and only then repeat the same two steps for `prod`. Where staging is
unprovisioned and the waiver above applies, run the same two steps for `prod`
directly and walk [Verification](#verification) on `prod`.

### Step 1 — point the mail domain at the Keycloak OIDC directory

Set `INBUXA_DIRECTORY_SSO=1` in the environment's `seeder-env` Secret — `<env>`
is the environment being cut over (`staging`, or `prod` under the waiver
above), whose SOPS age-key variable is `TALOS_CLOUD_STAGING_SOPS_AGE_KEY_FILE`
or `TALOS_CLOUD_PROD_SOPS_AGE_KEY_FILE`. Edit the SOPS file with the
environment's age key (the key may be absent in a secret created before this
change; add it under `stringData`; keep it a string):

```sh
env=staging   # or: env=prod
export SOPS_AGE_KEY_FILE="$(sed -n "s/^TALOS_CLOUD_$(printf '%s' "$env" | tr a-z A-Z)_SOPS_AGE_KEY_FILE=//p" .env)"
sops edit "gitops/$env/manifests/talos-cloud/seeder/seeder-env.sops.yaml"
```

Or set it non-interactively:

```sh
env=staging   # or: env=prod
export SOPS_AGE_KEY_FILE="$(sed -n "s/^TALOS_CLOUD_$(printf '%s' "$env" | tr a-z A-Z)_SOPS_AGE_KEY_FILE=//p" .env)"
sops set "gitops/$env/manifests/talos-cloud/seeder/seeder-env.sops.yaml" \
  '["stringData"]["INBUXA_DIRECTORY_SSO"]' '"1"'
```

In the decrypted view, `stringData.INBUXA_DIRECTORY_SSO` must read `"1"`.
`INBUXA_URL` may be omitted (the seeder defaults to
`http://inbuxa-admin-api:8080` and maps the legacy `http://inbuxa:8080` and
`http://inbuxa-admin:8080` values to it). Commit and push this change **for
that environment only** to the revision Argo CD tracks. Argo CD syncs the `seeder`
Application and the `seeder-env` Secret; the CronJob starts a pod each minute.
Trigger a pass immediately if desired:

```sh
kubectl -n talos-cloud create job --from=cronjob/seeder \
  "seeder-cutover-$(date +%s)"
```

Wait for a successful pass and check its log:

```sh
kubectl -n talos-cloud get jobs -l app.kubernetes.io/name=seeder
kubectl -n talos-cloud logs -l app.kubernetes.io/name=seeder --tail=200 |
  grep -E 'directory|WARN|sender|mailbox'
```

The pass that flips the domain logs:
`directory switched to Keycloak OIDC` (and no
`WARN: Inbuxa could not reconcile the domain's sign-in directory`); a pass that
only points the server default at the directory logs
`directory default switched to Keycloak OIDC`. The seeder
authenticates with the token it had before the switch (DIR-8); on the next pass
it uses the `inbuxa-seeder` Keycloak service token because the domain is now
OIDC.

**Expected transient state:** the console is still on `INBUXA_ADMIN_AUTH_MODE=inbuxa`,
which uses Inbuxa password OAuth; once the domain is OIDC, Inbuxa refuses
password sign-in, so console sign-in is unavailable until Step 2. Mail continues
on app passwords (DIR-3).

Verify Step 1 **before** Step 2 — the OIDC directory exists and the domain
points at it. Mint a token from the published `inbuxa-seeder` service account
and query the admin API (the next seeder pass uses this same token):

```sh
(
  issuer="$(kubectl -n talos-cloud get secret inbuxa-seeder -o jsonpath='{.data.issuer}' | base64 -d)"
  secret_file="$(mktemp "${TMPDIR:-/tmp}/inbuxa-seeder.XXXXXX")"
  trap 'rm -f "$secret_file"' EXIT
  kubectl -n talos-cloud get secret inbuxa-seeder -o jsonpath='{.data.client-secret}' |
    base64 -d > "$secret_file"
  token="$(curl -fsS -X POST "$issuer/protocol/openid-connect/token" \
    --data-urlencode grant_type=client_credentials \
    --data-urlencode client_id=inbuxa-seeder \
    --data-urlencode client_secret@"$secret_file" | jq -r .access_token)"

  curl -fsS "https://mail.<domain>/jmap" \
    -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
    -d '{"using":["urn:ietf:params:jmap:core","urn:inbuxa:jmap:registry"],"methodCalls":[["x:Domain/query",{"filter":{"name":"<domain>"}},"dq"],["x:Domain/get",{"#ids":{"resultOf":"dq","name":"x:Domain/query","path":"/ids"},"properties":["name","directoryId"]},"dg"],["x:Directory/get",{"ids":null},"dirs"],["x:Authentication/get",{"ids":["singleton"],"properties":["directoryId"]},"ag"]]}' |
    jq .
)
```

Expect:

- `x:Directory/get.list` contains an `@type: "Oidc"` directory with
  `issuerUrl` = `https://auth.<domain>/realms/talos-cloud`,
  `requireAudience: "inbuxa"`, `claimUsername: "preferred_username"`,
  `usernameDomain: "<domain>"`, `claimName: "name"`, `claimGroups: "groups"`;
- `x:Domain/get.list[0].directoryId` equals that directory's `id`;
- `x:Authentication/get` for `singleton` has the same `directoryId` (the
  default that resolves a console token whose `email` claim names no configured
  domain).

Also confirm the domain refuses password sign-in now (DIR-29): an attempt with
`admin@<domain>` and `INBUXA_ADMIN_PASSWORD` returns an authentication error and
no token. Send/receive from a member mailbox still works on its app password,
and a platform sender still sends. If any check fails, stop and fix it before
Step 2 (or roll back Step 1 as in [Rollback](#rollback)).

### Step 2 — switch the console to Keycloak SSO

Edit the environment's console overlay patch,
`gitops/<env>/manifests/talos-cloud/inbuxa-admin/inbuxa-admin-env-patch.yaml`,
and change the auth-mode env value:

```yaml
- name: INBUXA_ADMIN_AUTH_MODE
  value: keycloak
```

Leave the other values rendered for the environment (`API_BASE_URL` =
`https://mail-admin.<domain>`, `INBUXA_PUBLIC_URL` = `https://mail.<domain>`,
`KEYCLOAK_ISSUER` = `https://auth.<domain>/realms/talos-cloud`). Commit and push
**for this environment only**. Argo CD syncs the `inbuxa-admin` Application and
rolls the Deployment because its env changed:

```sh
kubectl -n talos-cloud rollout status deployment/inbuxa-admin
kubectl -n talos-cloud logs deployment/inbuxa-admin --tail=50
```

The log must show
`inbuxa-admin sso: mode=keycloak issuer=https://auth.<domain>/realms/talos-cloud upstream=http://inbuxa.talos-cloud.svc.cluster.local:8080`.
In `keycloak` mode the container writes
`/tmp/inbuxa-admin/discovery.json` and the same-origin `sso.conf`; the console
discovers Keycloak at `https://mail-admin.<domain>/.well-known/openid-configuration`,
proxies `/oauth/*` to Keycloak (dropping the console's `prompt=login`), and
proxies `/jmap`, `/api/`, `/auth/`, `/healthz/`, `/scim/` and `/logo` to the
in-cluster `inbuxa` Service.

## Verification

Perform all of these after Step 2 in the environment being cut over, before
touching the next one.

### Admin reaches the console through Keycloak SSO

- With an active Keycloak realm session for `talos-cloud-admin@<domain>` (or any
  other member of `talos-cloud-admins`), open `https://mail-admin.<domain>`.
  The oauth2-proxy gate sends the browser through Keycloak and returns silently
  (no second password prompt, no forced `prompt=login`), and the console loads
  with no password page of its own.
- Console admin screens work: domain, accounts/roles, mailboxes, policies, etc.
  Console API calls are served same-origin and proxied to Inbuxa; there are no
  CSP or CORS errors in the browser console.
- `kubectl logs deployment/inbuxa-admin` shows requests served and
  `mode=keycloak`; `kubectl logs deployment/oauth2-proxy-mail-admin` shows the
  authenticated session. A request without a gate session gets a redirect to
  Keycloak, not the console.

### Non-admin is refused by the gate

- As `user1@<domain>` (a valid `talos-cloud-users` member, not in
  `talos-cloud-admins`), open `https://mail-admin.<domain>`.
  oauth2-proxy denies the request (403 / access denied) and the console is
  never reached. Keycloak signs the user in, but `--allowed-group=talos-cloud-admins`
  refuses them.

### Members' Nextcloud Mail sends and receives with app passwords

- Sign in to `https://cloud.<domain>` as a member (for example
  `user1@<domain>`), open Mail, read an existing message, and send a new message
  to `user2@<domain>` or to the same mailbox. Confirm it arrives and that the
  Inbuxa log shows the IMAPS/submissions authentication.
- No member sees a mailbox password prompt; the provisioned Mail account keeps
  using the Inbuxa app password stored by the seeder. Check the seeder log has
  no `WARN` about member app passwords or mailboxes.

### Platform senders still send

The senders all use the `no-reply@<domain>` Inbuxa app password from
`sites-mail`; verify each path:

- **Keycloak**: request a password-reset email for a test account (the realm
  `smtpServer` uses `mail.<domain>:465`, `no-reply@<domain>`); it arrives.
- **Forgejo**: trigger a notification mail (for example assign or mention a
  member on an issue/PR); it arrives. `GITEA__mailer__PASSWD` comes from
  `sites-mail` through the env override.
- **Nextcloud**: share a file with another member (or send through any
  Nextcloud mail notice); it arrives. Nextcloud reads
  `TALOS_CLOUD_SMTP_PASSWORD_FILE` from the mounted `sites-mail` Secret.
- **Sites**: exercise a mail-sending path (for example a sign-up confirmation
  on the environment's site); the message arrives. Sites reads `sites-mail`.

Check the live credential matches across consumers:

```sh
kubectl -n talos-cloud get secret sites-mail -o jsonpath='{.data.password}' |
  base64 -d | sha256sum
kubectl -n talos-cloud logs deployment/forgejo --tail=100 | grep -i mail || true
kubectl -n talos-cloud logs deployment/nextcloud --tail=100 | grep -i smtp || true
```

The seeder log shows `sender  no-reply@<domain>` (or `app password rotated` on
the pass that changed it) and never `WARN: the Keycloak realm mail transport
could not be updated`.

### Inbuxa password sign-in is refused (DIR-29)

- On an OIDC domain Inbuxa refuses password authentication. Attempt the seeded
  Inbuxa account's password sign-in against `https://mail.<domain>` (for
  example the `/api/auth` auth-code request the seeder uses with
  `admin@<domain>` and `INBUXA_ADMIN_PASSWORD`, or by opening the old console
  sign-in path). It must return an authentication error and issue no token;
  the console has no password page.
- App passwords and API keys continue to authenticate (DIR-3), and tokens
  issued before the switch remain valid (DIR-8).

### `mail.<domain>` accepts Keycloak bearer tokens

Mint a token from the `inbuxa-seeder` service account (audience `inbuxa`) and
call the JMAP endpoint on the public mail host. The same query used for the
Step 1 check must return `methodResponses` with a `x:Domain/query` result, an
`@type: "Oidc"` directory entry, and the domain's `directoryId` equal to that
directory's `id`:

```sh
(
  issuer="$(kubectl -n talos-cloud get secret inbuxa-seeder -o jsonpath='{.data.issuer}' | base64 -d)"
  secret_file="$(mktemp "${TMPDIR:-/tmp}/inbuxa-seeder.XXXXXX")"
  trap 'rm -f "$secret_file"' EXIT
  kubectl -n talos-cloud get secret inbuxa-seeder -o jsonpath='{.data.client-secret}' |
    base64 -d > "$secret_file"
  token="$(curl -fsS -X POST "$issuer/protocol/openid-connect/token" \
    --data-urlencode grant_type=client_credentials \
    --data-urlencode client_id=inbuxa-seeder \
    --data-urlencode client_secret@"$secret_file" | jq -r .access_token)"

  curl -fsS "https://mail.<domain>/jmap" \
    -H "Authorization: Bearer $token" \
    -H 'Content-Type: application/json' \
    -d '{"using":["urn:ietf:params:jmap:core","urn:inbuxa:jmap:registry"],"methodCalls":[["x:Domain/query",{"filter":{"name":"<domain>"}},"dq"],["x:Domain/get",{"#ids":{"resultOf":"dq","name":"x:Domain/query","path":"/ids"},"properties":["name","directoryId"]},"dg"],["x:Directory/get",{"ids":null},"dirs"],["x:Authentication/get",{"ids":["singleton"],"properties":["directoryId"]},"ag"]]}' |
    jq .
)
```

An anonymous `/jmap` call must return 401, and a token without the `inbuxa`
audience must be rejected.

### Logs and health

```sh
kubectl -n talos-cloud get pods -l app.kubernetes.io/name=inbuxa
kubectl -n talos-cloud get pods -l app.kubernetes.io/name=inbuxa-admin
kubectl -n talos-cloud get pods -l app.kubernetes.io/name=oauth2-proxy-mail-admin
kubectl -n talos-cloud logs deployment/inbuxa --tail=200
kubectl -n talos-cloud logs deployment/inbuxa-admin --tail=100
kubectl -n talos-cloud logs deployment/oauth2-proxy-mail-admin --tail=100
kubectl -n talos-cloud logs -l app.kubernetes.io/name=seeder --tail=200
```

There must be no `WARN: Inbuxa sign-in failed` (the next seeder pass must
authenticate with the `inbuxa-seeder` service token), no directory unavailable
errors in Inbuxa, and all Argo CD Applications must remain `Synced`/`Healthy`.

## Repeat for prod

Once every check above passes on `staging` and any issues are resolved — or
directly when the staging-unprovisioned waiver above applies — repeat
[Cutover](#cutover--staging-first) with:

- `KUBECONFIG=.kube/prod.config`;
- `TALOS_CLOUD_PROD_SOPS_AGE_KEY_FILE` for SOPS;
- `<domain>=talos-cloud.eu`, `INBUXA_DIRECTORY_SSO=1` in
  `gitops/prod/manifests/talos-cloud/seeder/seeder-env.sops.yaml`;
- `INBUXA_ADMIN_AUTH_MODE=keycloak` in
  `gitops/prod/manifests/talos-cloud/inbuxa-admin/inbuxa-admin-env-patch.yaml`;
- all verification steps again on production.

Prod is public mail: unless the staging-unprovisioned waiver above applies, do
not flip it until staging has been clean for a soak period and the staging
rollback path has been understood.

## Rollback

Rollback restores the internal Inbuxa directory and the console's Inbuxa OAuth
sign-in without touching accounts or mail.

1. Set `INBUXA_DIRECTORY_SSO=0` in the environment's `seeder-env` SOPS Secret
   (the reverse of Step 1; `sops edit` or
   `sops set ... '["stringData"]["INBUXA_DIRECTORY_SSO"]' '"0"'`).
2. Set `INBUXA_ADMIN_AUTH_MODE=inbuxa` in the environment's console overlay env
   patch.
3. Commit and push both changes for the environment. Argo CD syncs both.
4. Wait for a seeder pass. At the start of the pass the directory is still OIDC,
   so it authenticates with the `inbuxa-seeder` service token (accepted until
   the server default is cleared), sets `Domain.directoryId` and
   `x:Authentication.directoryId`
   to `null`, and logs `directory restored to internal`. On the next pass it
   falls back to Inbuxa password PKCE sign-in as `admin@<domain>`.
5. The console rolls back to `INBUXA_ADMIN_AUTH_MODE=inbuxa` and talks to
   `https://mail.<domain>` with the seeded Inbuxa `admin@<domain>` credential
   through Inbuxa OAuth again.

If you want to minimise the window in which the console cannot sign in, flip
the directory flag first and wait for the seeder's `directory restored to
internal` line before flipping the console to `inbuxa`; either way the two
settings must end in agreement.

What is preserved:

- Inbuxa accounts, mailboxes, messages, roles and existing primary passwords are
  untouched; the seeded `admin@<domain>` credential still works on the internal
  directory.
- Member Nextcloud Mail keeps using its app password (app passwords and API
  keys work under either directory, DIR-3), and member mailboxes keep working.
- Platform senders keep using the `sites-mail` app password.
- Tokens issued while the directory was OIDC are not revoked (DIR-8).

The seeder also lets an operator set `Domain.directoryId` and
`x:Authentication.directoryId` to `null` directly over the Inbuxa admin API
(`x:Domain/set` and `x:Authentication/set` updates) as an immediate alternative;
the seeder then converges on the internal directory on its next pass.

## Break-glass

### Keycloak / directory outage

A domain whose OIDC directory is unreachable has **no fallback**:

- sign-in against the directory fails (DIR-4) and an unavailable directory is
  not treated as the internal directory (DIR-5);
- recipient lookup through an unreachable directory fails temporarily (4xx) and
  mail is not accepted instead of silently falling back (DIR-11);
- an invalid or rejected token is an authentication failure and counts toward
  the sign-in ban (DIR-30), while a network/provider fault is a temporary error
  and is not counted.

The `mail-admin.<domain>` gate and console sign-in also depend on Keycloak, so
nobody can sign in through them during an outage; there is no keyless admin
fallback. App passwords/API keys still authenticate existing mail paths
(DIR-3), but directory-dependent recipient lookup stops (DIR-11), so new mail is
deferred/not accepted. Keep the outage short and repair Keycloak; if you must
return the domain to its internal directory while Keycloak is broken, use
Inbuxa recovery mode.

### Inbuxa recovery mode

Recovery mode starts the pre-directory full-permission recovery administrator,
which holds every permission even when the domain's OIDC directory is broken.
It is a temporary lever on the Inbuxa Deployment, not a second sign-in mode.
The variable names and listener defaults below are upstream Inbuxa's 27.1-rc
server settings (upstream repository
`https://git.coffeylabs.org/inbuxa/inbuxa-server`); this platform pins that
server image (`27.1-rc.65`) in `src/apps/inbuxa/k8s/inbuxa.yaml`:

1. Add these environment variables to the **`inbuxa` container only** (not the
   `seed` initContainer — `--seed` refuses to run in recovery mode):
   - `INBUXA_RECOVERY_MODE=1`;
   - `INBUXA_RECOVERY_ADMIN=<user>:<strong-password>` or
     `INBUXA_RECOVERY_ADMIN_FILE` pointing at a mounted secret file. Prefer a
     short-lived SOPS Secret (for example `inbuxa-recovery`) and a
     `secretKeyRef`/`INBUXA_RECOVERY_ADMIN_FILE`; never commit the password in
     plaintext;
   - recovery listener env, if you need to move it away from the default:
     `INBUXA_RECOVERY_MODE_BIND` (default `[::]`), `INBUXA_RECOVERY_MODE_PORT`
     (default `8080`) and `INBUXA_RECOVERY_MODE_URL` (`scheme://host[:port]`
     the recovery listener is reached at; unset leaves generated URLs relative).
     Leave the defaults so the recovery listener binds `[::]` on the existing
     port 8080; if you change the port/bind, update the Service/probes in the
     same patch, and use `kubectl port-forward` directly to the pod if the
     health probes cannot follow it.
2. Apply the patch through GitOps (an emergency commit to the environment
   overlay) or suspend auto-sync before patching, because Argo CD self-heals
   imperative edits. Roll the Deployment.
3. In recovery mode only the recovery listener runs: the normal mail listeners
   (`INBUXA_LISTENER_PORTS` and the PROXY `INBUXA_MAIL_PROXY_LISTENERS` copies)
   do not start, the web interface is disabled, SMTP queue/services are not
   started, HTTP Basic is accepted everywhere, and bans are off. Mail delivery
   pauses while this pod is up; keep the window short.
4. Reach the recovery listener over Basic auth (for example through a
   `kubectl port-forward` or from a pod that can reach the `inbuxa` Service 8080) and repair the registry using the JMAP admin API:
   - return the domain to the internal directory: clear both the domain's
     `directoryId` (`x:Domain/set`
     `{"update": {"<domain-id>": {"directoryId": null}}}`) and the server
     default (`x:Authentication/set`
     `{"update": {"singleton": {"directoryId": null}}}`) — clearing only the
     domain would fall back to the OIDC default;
   - or fix the OIDC directory with `x:Directory/set` (issuer, audience,
     claims) if Keycloak is reachable again.
5. Remove the recovery env variables (revert the emergency commit / re-enable
   auto-sync), roll the normal Deployment back, and confirm the mail listeners
   are up and the desired sign-in mode works. If Keycloak is still down, the
   rollback to the internal directory restores Inbuxa password sign-in and mail;
   the console rolls back with `INBUXA_ADMIN_AUTH_MODE=inbuxa` as above.

Recovery mode is an emergency procedure; the host-side recovery CLI is not
built. After the incident, re-run the normal seed/verification and cut over
again when Keycloak is healthy.

## Operator cleanup follow-up: retired SOPS values

The app-password change retired several operator-managed values. Current code
ignores them while the seeder converges the live values; remove them when
convenient (ideally in the same commit that adds `INBUXA_DIRECTORY_SSO`) so
secrets hold only what is read. Identify them by listing the keys of each
secret without printing values (replace `<env>` with `staging` or `prod` and
`<ENV>` with `STAGING` or `PROD`):

```sh
export SOPS_AGE_KEY_FILE="$(sed -n 's/^TALOS_CLOUD_<ENV>_SOPS_AGE_KEY_FILE=//p' .env)"
sops -d --output-type json gitops/<env>/manifests/talos-cloud/seeder/seeder-env.sops.yaml |
  jq -r '.stringData | keys[]'
sops -d --output-type json gitops/<env>/manifests/talos-cloud/nextcloud/nextcloud-credentials.sops.yaml |
  jq -r '.stringData | keys[]'
sops -d --output-type json gitops/<env>/manifests/talos-cloud/forgejo/forgejo-config.sops.yaml |
  jq -r '.data["app.ini"]' |
  awk '/^\[mailer\]/{m=1; next} /^\[/{m=0} m && /^PASSWD[[:space:]]*=/{print "[mailer] PASSWD present"}'
```

| Secret / file                                                                                                    | Retired or stale value                                                                               | Why it is safe to remove / what code does                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| ---------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `seeder-env` (`gitops/<env>/manifests/talos-cloud/seeder/seeder-env.sops.yaml`)                                  | `INBUXA_MAIL_DERIVATION_KEY` (and the same variable in `.env`)                                       | Retired derivation-key scheme; nothing in the seeder reads it. Member and sender credentials come from `x:AppPassword` and Nextcloud Mail's stored passwords. Remove the key with `sops unset ... '["stringData"]["INBUXA_MAIL_DERIVATION_KEY"]'` or in `sops edit`.                                                                                                                                                                                                                                                                                                                                                                                                          |
| `nextcloud-credentials`                                                                                          | `mail-derivation-key`; old static sender `smtp-password`                                             | Both are ignored: `mail-derivation-key` is retired, and in Inbuxa environments the mounted `sites-mail` file (`TALOS_CLOUD_SMTP_PASSWORD_FILE`) replaces the chart's `SMTP_PASSWORD` in `zz-talos-cloud-smtp.config.php`. Set `smtp-password: ""` (the value `scripts/set-secrets.sh` writes) and drop `mail-derivation-key` with `sops unset`/`sops edit`.                                                                                                                                                                                                                                                                                                                   |
| `forgejo-config` (`gitops/<env>/manifests/talos-cloud/forgejo/forgejo-config.sops.yaml`)                         | A printed `PASSWD = ...` inside the `[mailer]` section of `app.ini` from the pre-app-password render | Forgejo's Deployment env `GITEA__mailer__PASSWD` from the seeder-owned `sites-mail` Secret overrides any `[mailer] PASSWD` in `app.ini`, so the printed value is inert. Re-render to drop it: `TALOS_CLOUD_ENV=<env> src/scripts/demo-forgejo-config.sh gitops/<env>/manifests/talos-cloud/forgejo`. The script also rewrites `config-hash.yaml`, but the renderer copies the demo's hash into staging and prod (`gitops-env-render.sh --check` requires it), so in a remote environment revert `config-hash.yaml` to its committed value — the removed line was overridden, so no roll is needed. **Leave `[database] PASSWD` alone** — that is Forgejo's database password. |
| `sites-mail` overlay file (`gitops/<env>/manifests/talos-cloud/sites/sites-mail.sops.yaml`, if left from before) | Operator SOPS copy of the sender credential                                                          | `sites-mail` is now seeder-owned and removed from the sites Kustomization's ksops generator. Argo CD no longer renders that file; the live Secret is written by the seeder with no Argo tracking metadata. Delete any leftover operator `sites-mail.sops.yaml` so it cannot be mistaken for the source of truth.                                                                                                                                                                                                                                                                                                                                                              |
| `keycloak-realm` (`gitops/<env>/manifests/talos-cloud/keycloak/keycloak-realm.sops.yaml`)                        | Any pre-app-password rendered `smtpServer` sender password, if one was printed by an older render    | The seeder reconciles the live realm's `smtpServer` password through the Keycloak Admin API and the current realm render carries none. Re-render to remove it with the command below the table — the `argocd` client secret must keep equal the `argocd-oidc` Secret's `stringData.clientSecret`, and the re-render also refreshes the realm's clients and scopes to the template.                                                                                                                                                                                                                                                                                            |

Remove the realm's printed sender password — read the Argo CD client secret
inline so it stays off the command line; it is
`gitops/<env>/manifests/argocd/argocd/argocd-oidc.sops.yaml`'s
`stringData.clientSecret` (not the other OIDC files' `client-secret`):

```sh
env=staging   # or: env=prod
ARGOCD_OIDC_CLIENT_SECRET="$(sops -d --output-type json "gitops/$env/manifests/argocd/argocd/argocd-oidc.sops.yaml" | jq -r .stringData.clientSecret)" \
  TALOS_CLOUD_ENV="$env" src/scripts/demo-keycloak-realm.sh "gitops/$env/manifests/talos-cloud/keycloak"
```

Do not remove `INBUXA_SMTP_PASSWORD` from the `inbuxa-seed` Secret: it still
seeds the `no-reply` account's initial password on a new store. It is not a
sender credential once the seeder has minted the app password.

After cleaning the SOPS files, commit and push; Argo CD syncs the updated
Secrets/ConfigMaps and the seeder's next pass converges the live `sites-mail`,
realm, Forgejo and Nextcloud values. Re-check a seeder pass for warnings and
re-run the mail send/receive checks above.

## After both environments are cut over

Once both `staging` and `prod` run with `INBUXA_DIRECTORY_SSO=1` and
`INBUXA_ADMIN_AUTH_MODE=keycloak` and have soaked clean, promote the new default
in the values and prose that pin `inbuxa`:

- `gitops/remote-template/manifests/talos-cloud/inbuxa-admin/inbuxa-admin-env-patch.yaml`
  (the `INBUXA_ADMIN_AUTH_MODE` value and its comment);
- `gitops/remote-template/NOTES.md` (the "default `inbuxa`" note);
- `src/apps/inbuxa-admin/k8s/inbuxa-admin.yaml` (base default value and comment);
- `src/apps/inbuxa-admin/README.md` (the manifest-default table row and prose);
- `src/apps/inbuxa-admin/app/entrypoint/50-inbuxa-admin-sso.sh` (its default
  mode, if the fallback is changed with the manifests);
- the tests that pin the default:
  `tests/Integration/src/apps/inbuxa-admin/manifest-configuration-test.sh` and
  `tests/Integration/src/apps/inbuxa-admin/sso-layer-test.sh` (its default-mode
  check).

Then re-render both trees with `src/scripts/gitops-env-render.sh staging` and
`prod`, run the checks green, and commit the result. Re-rendering is safe at any
point: the renderer preserves each environment's `INBUXA_ADMIN_AUTH_MODE` value,
and the template/base defaults stay `inbuxa` for environments not yet cut over.
