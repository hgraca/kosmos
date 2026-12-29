# Remote-only overlays for `staging` and `prod`

Besides the overlays every environment gets from `gitops/demo`, the remote
environments run the ones in `gitops/remote-template`:

- `manifests/talos-cloud/inbuxa/` — the Inbuxa mail server: the environment's
  domain, the Hetzner Object Storage bucket
  `talos-cloud-<env>-inbuxa-blobs`, the Hetzner DNS/ACME configuration, and
  the headless mail Service behind the PROXY protocol edge proxy. The
  hostNetwork HAProxy edge proxy lives in
  `manifests/kube-system/inbuxa-mail-proxy/` and binds the mail ports the
  firewall already opens for `staging` and `prod`; it re-resolves the headless
  Service through kube-dns so a pod roll cannot leave a stale IP. The seed and
  the seeder's per-pass reconciliation also allow the shared front-door source
  `10.42.0.1` and turn on HTTP `useXForwarded`, so automatic bans never catch
  kubelet probes or Traefik and judge HTTP requests by the real client. The
  seeder reaches that reconciliation through the pod-publishing `inbuxa-admin`
  Service, which stays reachable when a failed readiness probe hides the pod
  from the public `inbuxa` Service. It needs:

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
  `http://inbuxa-admin:8080` when unset; the legacy `http://inbuxa:8080` is
  mapped to it), `INBUXA_ADMIN_PASSWORD` and
  `INBUXA_MAIL_DERIVATION_KEY` (`INBUXA_MAIL_DERIVATION_KEY`), and its
  `postgresql-consumers` secret gains the three `INBUXA_POSTGRESQL_*` keys.
  `nextcloud-credentials` gains `mail-derivation-key`
  (`INBUXA_MAIL_DERIVATION_KEY`), and `sites-mail` carries `host`, `port`,
  `secure`, `user` and `password` (the no-reply sender). See
  `src/apps/inbuxa/README.md` for the values and the operator steps.

  Pick `INBUXA_ADMIN_PASSWORD` and `INBUXA_SMTP_PASSWORD` to pass Inbuxa's
  password policy (8–128 characters, zxcvbn score ≥ 3): the seed checks it on
  its last call, and a rejected first seed leaves the store refusing to seed
  again until the `inbuxa` database is cleared. `INBUXA_MAIL_DERIVATION_KEY` is
  the platform key every member's mailbox password is derived from
  (base64url(HMAC-SHA256(key, Keycloak user id))); no shared mailbox password is
  stored, and changing the key changes every derived password. Both secrets must
  carry the same value: the seeder checks they agree and rolls the Nextcloud
  pod when the key changes, then converges both Inbuxa and Nextcloud Mail.

- `manifests/talos-cloud/backup/` — the daily off-site backup CronJob: it runs
  the same `src/scripts/backup.sh` as `make backup` inside the cluster and
  uploads the snapshot to `talos-cloud-<env>-backups/<env>/<UTC stamp>/`,
  keeping the newest 30. It reads one secret:

  | Secret      | Keys                                                                                                                                       |
  | ----------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
  | `backup-s3` | `access-key` (`TALOS_CLOUD_<ENV>_S3_ACCESS_KEY`), `secret-key` (`TALOS_CLOUD_<ENV>_S3_SECRET_KEY`), `bucket` (`talos-cloud-<env>-backups`) |

  The bucket comes from the `s3` OpenTofu root's `backups_bucket` output. See
  `src/apps/backup/README.md`.
