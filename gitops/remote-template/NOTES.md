# Remote-only overlays for `staging` and `prod`

Besides the overlays every environment gets from `gitops/demo`, the remote
environments run the ones in `gitops/remote-template`:

- `manifests/talos-cloud/inbuxa-admin/` — the Inbuxa Admin console at
  `mail-admin.<domain>` and its oauth2-proxy admin gate. The console signs in
  with the seeded Inbuxa `admin@<domain>` credential through Inbuxa's own
  OAuth until the later SSO cutover; the host itself is admitted only to
  members of `talos-cloud-admins`. The overlay ships the same-origin Keycloak
  layer behind `INBUXA_ADMIN_AUTH_MODE` (default `inbuxa`; flip to `keycloak`
  at the S3 cutover — see `src/apps/inbuxa-admin/README.md`). The Keycloak
  `oauth2-proxy` client needs the callback
  `https://mail-admin.<domain>/oauth2/callback`. The overlay renders the app's
  base manifests and carrier patches from `src/apps/inbuxa-admin/k8s` with the
  `mail-admin` route and `/oauth2` path on the proxy Service port 4180, the
  environment's issuer/callback, `API_BASE_URL`, `INBUXA_PUBLIC_URL` and
  `KEYCLOAK_ISSUER`, the mkcert CA drop (the remote issuer is publicly
  signed), and the kubelet probe address. It reads one operator-created SOPS
  secret:

  | Secret                 | Keys                                                                                                                                                   |
  | ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
  | `oauth2-proxy-secrets` | `client-secret` (`OAUTH2_PROXY_CLIENT_SECRET`), `cookie-secret` (base64url of 32 random bytes: `openssl rand -base64 32 \| tr '+/' '-_' \| tr -d '='`) |

- `manifests/talos-cloud/inbuxa/` — the Inbuxa mail server: the environment's
  domain, the Hetzner Object Storage bucket
  `talos-cloud-<env>-inbuxa-blobs`, the Hetzner DNS/ACME configuration, and
  the headless mail Service behind the PROXY protocol edge proxy. The
  hostNetwork HAProxy edge proxy lives in
  `manifests/kube-system/inbuxa-mail-proxy/` and binds the mail ports the
  firewall already opens for `staging` and `prod`; it re-resolves the headless
  Service through kube-dns so a pod roll cannot leave a stale IP. The seed and
  the seeder's per-pass reconciliation also allow the pod network
  `10.42.0.0/16`, turn on HTTP `useXForwarded`, and add the `pop3s` listener
  (port 995, proxy copy 10995) to a store seeded without it — Inbuxa writes
  listeners only when the store has none — so automatic bans never catch
  kubelet probes or Traefik and judge HTTP requests by the real client. The
  seeder reaches that reconciliation through the pod-publishing
  `inbuxa-admin-api` Service, which stays reachable when a failed readiness
  probe hides the pod from the public `inbuxa` Service. It needs:

  | Secret               | Keys                                                                                                                                           |
  | -------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------- |
  | `inbuxa-credentials` | `pg-password` (`INBUXA_POSTGRESQL_PASSWORD`), `s3-secret-key` (`TALOS_CLOUD_<ENV>_S3_SECRET_KEY`), `dns-token` (`TALOS_CLOUD_<ENV>_DNS_TOKEN`) |
  | `inbuxa-seed`        | `admin-password` (`INBUXA_ADMIN_PASSWORD`), `sender-password` (`INBUXA_SMTP_PASSWORD`), `s3-access-key` (`TALOS_CLOUD_<ENV>_S3_ACCESS_KEY`)    |

- `manifests/talos-cloud/s3-gateway-hetzner/` — the gateway's HTTPS egress
  allowance, and the `s3-gateway-hetzner` credential Secret it reads. The
  Secret carries `access-key` and `secret-key`
  (`TALOS_CLOUD_<ENV>_S3_ACCESS_KEY` / `_S3_SECRET_KEY`) and, when the
  environment overrides them, `endpoint` and `region`
  (`TALOS_CLOUD_<ENV>_S3_ENDPOINT` / `_S3_REGION`; both default to nbg1). The
  gateway overlay itself is in the common template; the demo fronts in-cluster
  Garage and does not get this overlay.

  The same environment's `seeder-env` secret gains `INBUXA_URL` (the default
  `http://inbuxa-admin-api:8080` when unset; the legacy `http://inbuxa:8080`
  and `http://inbuxa-admin:8080` are mapped to it) and
  `INBUXA_ADMIN_PASSWORD`, and its `postgresql-consumers` secret gains the three
  `INBUXA_POSTGRESQL_*` keys. `sites-mail` is **seeder-owned** (not an operator
  SOPS secret and not in Argo's tree): the seeder writes `host`, `port`,
  `secure`, `user` and the no-reply app password `password`, updates the live
  realm's `smtpServer` through the Keycloak Admin API, wires `sites-mail` into
  Forgejo (`GITEA__mailer__PASSWD`) and Nextcloud
  (`TALOS_CLOUD_SMTP_PASSWORD_FILE`), drops any residual Argo tracking metadata
  from the Secret so a sync cannot prune or revert it, and rolls those
  deployments when it rotates. `keycloak-realm` and
  `forgejo-config` render without any sender password. See
  `src/apps/inbuxa/README.md` for the values and the operator steps.

  Pick `INBUXA_ADMIN_PASSWORD` and `INBUXA_SMTP_PASSWORD` to pass Inbuxa's
  password policy (8–128 characters, zxcvbn score ≥ 3): the seed checks it on
  its last call, and a rejected first seed leaves the store refusing to seed
  again until the `inbuxa` database is cleared. `INBUXA_SMTP_PASSWORD` only
  seeds the no-reply account's initial password; the seeder then mints app
  passwords for members' Nextcloud Mail and every sender. The old
  `INBUXA_MAIL_DERIVATION_KEY` in `seeder-env` and `mail-derivation-key` in
  `nextcloud-credentials` are retired and ignored — remove them from those
  secrets when convenient; existing mailboxes keep their primary password and
  converge to an app password on the next seeder pass.

- `manifests/talos-cloud/backup/` — the daily off-site backup CronJob: it runs
  the same `src/scripts/backup.sh` as `make backup` inside the cluster and
  uploads the snapshot to `talos-cloud-<env>-backups/<env>/<UTC stamp>/`,
  keeping the newest 30. It reads one secret:

  | Secret      | Keys                                                                                                                                       |
  | ----------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
  | `backup-s3` | `access-key` (`TALOS_CLOUD_<ENV>_S3_ACCESS_KEY`), `secret-key` (`TALOS_CLOUD_<ENV>_S3_SECRET_KEY`), `bucket` (`talos-cloud-<env>-backups`) |

  The bucket comes from the `s3` OpenTofu root's `backups_bucket` output. See
  `src/apps/backup/README.md`.
