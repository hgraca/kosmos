# Secrets for `gitops/staging`

The overlays reference SOPS-encrypted secrets that are not committed for
`staging`: they encrypt to the environment's rule in `.sops.yaml`.
The `^gitops/staging/` creation rule in `.sops.yaml` encrypts them to
`age1yrdxjxp5qvw40yyu7zxskaenx2ljnpeec3qnydrs5m6vq8fxgersx83z5k` — the public key the operator's `TALOS_CLOUD_STAGING_SOPS_AGE_KEY_FILE` must hold.
To rotate to a new key, update the recipient on the rule and re-encrypt the
environment's `*.sops.yaml` files with `sops updatekeys`.

Create them with `staging`'s key pair:

    TALOS_CLOUD_ENV=staging src/scripts/demo-sops.sh gitops/staging/manifests/talos-cloud/<app> <secret-name> < values.env

Then regenerate the rendered realm and forge configuration for `staging`
(neither embeds the mail sender credential; the seeder reconciles the no-reply
app password into the live realm and the `sites-mail` Secret). The realm
render also needs `ARGOCD_OIDC_CLIENT_SECRET` set for the Argo CD client —
re-render the realm after any change to `src/apps/keycloak/config/realm.json`,
such as a new client, and create `argocd-oidc.sops.yaml` with the same
`clientSecret`:

    ARGOCD_OIDC_CLIENT_SECRET=... TALOS_CLOUD_ENV=staging src/scripts/demo-keycloak-realm.sh gitops/staging/manifests/talos-cloud/keycloak
    TALOS_CLOUD_ENV=staging src/scripts/demo-forgejo-config.sh gitops/staging/manifests/talos-cloud/forgejo

**Commit and push** the created `*.sops.yaml` files (they are encrypted, so
they belong in git) to the revision Argo CD tracks: the cluster renders from
the remote repository, so an uncommitted secret is invisible and every
Application whose kustomization lists it fails to render. A later
`gitops-env-render.sh` run keeps the operator's `*.sops.yaml` files and
`--check` ignores them.

The remote-only overlays (and the keys their secrets need) are described in
`NOTES.md`.

| Secret                                        |
| --------------------------------------------- |
| `argocd-oidc` (`argocd`)                      |
| `backup-s3` (`backup`)                        |
| `forgejo-config` (`forgejo`)                  |
| `forgejo-db-credentials` (`forgejo`)          |
| `forgejo-oidc-client` (`forgejo`)             |
| `oauth2-proxy-secrets` (`inbuxa-admin`)       |
| `inbuxa-credentials` (`inbuxa`)               |
| `inbuxa-seed` (`inbuxa`)                      |
| `keycloak-bootstrap-credentials` (`keycloak`) |
| `keycloak-db-credentials` (`keycloak`)        |
| `keycloak-realm` (`keycloak`)                 |
| `nextcloud-credentials` (`nextcloud`)         |
| `nextcloud-db-credentials` (`nextcloud`)      |
| `nextcloud-oidc-client` (`nextcloud`)         |
| `postgresql-consumers` (`postgresql`)         |
| `postgresql-credentials` (`postgresql`)       |
| `s3-gateway-hetzner` (`s3-gateway-hetzner`)   |
| `seeder-env` (`seeder`)                       |
| `sites-core-db` (`sites`)                     |
| `sites-import` (`sites`)                      |
| `sites-social` (`sites`)                      |
| `sites-usage` (`sites`)                       |

For `s3-gateway-hetzner`, set `access-key` and `secret-key` to this
environment's Hetzner Object Storage key pair
(`TALOS_CLOUD_<ENV>_S3_ACCESS_KEY` / `TALOS_CLOUD_<ENV>_S3_SECRET_KEY`), and
`endpoint`/`region` when `TALOS_CLOUD_<ENV>_S3_ENDPOINT` /
`TALOS_CLOUD_<ENV>_S3_REGION` override the nbg1 defaults.
