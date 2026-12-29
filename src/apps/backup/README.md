# Backup

The daily off-site backup of **staging and prod** — local and demo keep data on
the developer's machine and use `make backup` instead.

## What it runs

A `CronJob` in the `talos-cloud` namespace at **02:00 UTC** runs the same
`src/scripts/backup.sh` `make backup` runs, in its in-cluster mode:

- the script uses the ServiceAccount's credentials (`kubectl` without a
  kubeconfig) and takes the shared `platform-lock` Lease, so the seeder and a
  workstation `make backup` never run beside it;
- it fences the drive, stops the S3 gateway, and dumps what a manifest cannot
  recreate: `pg_dumpall` (all databases and roles, Inbuxa included), the forge
  tree (`/data`), the drive volume, the portal audit trail, the S3 gateway's
  state volume and the gateway / per-user S3 key Secrets;
- it uploads the snapshot to `s3://talos-cloud-<env>-backups/<env>/<UTC stamp>/`
  over the environment's Hetzner Object Storage key and keeps the newest
  **30** snapshots (`BACKUP_RETENTION_COUNT`), pruning older ones after a
  successful upload.

The bucket and the images come from the environment: the bucket from
`src/platform/tofu/env/s3`, the image is the seeder image (it already carries
`kubectl`, `aws-cli`, `tar` and `jq`).

## Secrets

The overlay carries one SOPS Secret, `backup-s3`:

| Key          | Value                                                              |
| ------------ | ------------------------------------------------------------------ |
| `access-key` | `TALOS_CLOUD_<ENV>_S3_ACCESS_KEY`                                  |
| `secret-key` | `TALOS_CLOUD_<ENV>_S3_SECRET_KEY`                                  |
| `bucket`     | `talos-cloud-<env>-backups` (the `s3` root's `backups_bucket` output) |

The endpoint and region default to `nbg1.your-objectstorage.com` / `nbg1`
(`BACKUP_S3_ENDPOINT` / `BACKUP_S3_REGION` override them).

## Restoring

`make restore BACKUP=<dir>` still restores into the local cluster from a local
snapshot directory; for a remote environment, download a snapshot from the
bucket and restore by hand until the restore side gains its remote mode.

## When a run fails

`kubectl -n talos-cloud get jobs` names the failed run; its pod log says which
step stopped. A run that dies after stopping the S3 gateway leaves the
pre-stop scale recorded on the Deployment, so the next run starts it again.
