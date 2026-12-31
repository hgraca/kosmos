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
- while the gateway is stopped it copies the object data that lives in the
  environment's Hetzner Object Storage — every member bucket the gateway state
  records and the `talos-cloud-<env>-inbuxa-blobs` bucket — into the snapshot
  under `objects/<bucket>/`. The copy is server-side (`aws s3 cp --recursive`
  inside the account), so object metadata travels intact and nothing is staged
  on a volume. Inbuxa is stopped before the database dump and stays stopped
  through its bucket's copy, so the dump and the blobs are one moment (local
  and demo keep their objects in Garage, which travels in `garage-data.tar`);
- it uploads the snapshot to `s3://talos-cloud-<env>-backups/<env>/<UTC stamp>/`
  over the environment's Hetzner Object Storage key and keeps the newest
  **30** snapshots (`BACKUP_RETENTION_COUNT`), pruning older ones after a
  successful upload.

The bucket and the images come from the environment: the bucket from
`src/platform/tofu/env/s3`, the image is the seeder image (it already carries
`kubectl`, `aws-cli`, `tar` and `jq`).

## Pausing Argo CD

A backup stops the S3 gateway, Inbuxa, Garage and the sites writer while their
state is copied, and a restore stops every writer it replaces. Argo CD's
self-heal would scale a stopped Deployment straight back to its manifest scale,
so both scripts first add a **deny sync window** to the `default` AppProject
(`platform-lock:<lease holder>`, `* * * * *` for `1h`, so it is continuously
active while the rule stands — the controller checks sync windows before it
auto-syncs) and remove it again when they release the `platform-lock` lease. A
run that leaves the platform held (a fence still up, the lease lost) keeps its
window, as it keeps its fences; the next backup or restore's pause drops stale
`platform-lock:` windows, and an operator clears it by deleting the window from
AppProject `argocd/default` once the fence is cleared. On a cluster with no
Argo CD yet (a lost cluster restored before its first bootstrap) the pause is a
no-op. In-cluster runs use the `backup` ServiceAccount;
`src/apps/argocd/k8s/backup-sync-window.yaml` grants it `get` and `patch` on
that one AppProject, and carries the `ValidatingAdmissionPolicy` (with its
binding) that admits the patch only when every `spec` field but `syncWindows`
is unchanged, every window without a `platform-lock:` description is preserved,
and any `platform-lock:` window it leaves has the helper's one deny shape —
Kubernetes RBAC cannot limit a patch to one field.

## Secrets

The overlay carries one SOPS Secret, `backup-s3`:

| Key          | Value                                                                 |
| ------------ | --------------------------------------------------------------------- |
| `access-key` | `TALOS_CLOUD_<ENV>_S3_ACCESS_KEY`                                     |
| `secret-key` | `TALOS_CLOUD_<ENV>_S3_SECRET_KEY`                                     |
| `bucket`     | `talos-cloud-<env>-backups` (the `s3` root's `backups_bucket` output) |

The endpoint and region default to `nbg1.your-objectstorage.com` / `nbg1`
(`BACKUP_S3_ENDPOINT` / `BACKUP_S3_REGION` override them).

## Restoring

`make restore BACKUP=<dir>` restores into the local cluster from a local
snapshot directory; `make restore BACKUP=<dir> VERIFY=1` checks a snapshot
into a scratch database without touching the running platform.

A snapshot in the bucket is restored the same way, from the operator's machine,
by naming it as an `s3://` source — the script downloads it first and the
object buckets go back to their names under `objects/`:

```bash
set -a; . ./.env; set +a
export TALOS_CLOUD_ENV=prod
export TALOS_CLOUD_KUBECONFIG="$PWD/.kube/prod.config"
export AWS_ACCESS_KEY_ID="$TALOS_CLOUD_PROD_S3_ACCESS_KEY" \
       AWS_SECRET_ACCESS_KEY="$TALOS_CLOUD_PROD_S3_SECRET_KEY"
src/scripts/restore.sh --verify "s3://talos-cloud-prod-backups/prod/<stamp>/"
src/scripts/restore.sh --all    "s3://talos-cloud-prod-backups/prod/<stamp>/"
```

`TALOS_CLOUD_KUBECONFIG` names the target cluster; nothing else is honoured
(an ambient `KUBECONFIG` is ignored on purpose, a restore is destructive).
`--verify` takes only the backup lock; `--all` fences the writers (Inbuxa
included), restores the volumes, the gateway state, the object buckets and the
databases, and brings the platform back. With an `s3://` source the object
buckets are copied back server-side from the snapshot in the bucket; a local
snapshot's `objects/` tree is uploaded. The restore is additive: an object the
bucket holds that the snapshot does not is left in place — it never deletes —
The snapshot's `objects-inventory.json` records every bucket it copied with
its object count; a restore checks that inventory before anything is written
and refuses a snapshot short of it (an empty bucket counts as recorded). `staging` takes its own bucket and
kubeconfig.

## The backoffice page

The platform administrator's `/backoffice/backups` page lists the snapshots in the
environment's backups bucket (stamp, size, age, the MANIFEST) and drives five
actions. The portal reads the bucket directly with the environment's
S3 key (the `backup-s3` Secret, mounted into the `sites` deployment when it
exists — Hetzner Object Storage keys are project-wide, so the portal's key
could write; the code only lists and reads, and deletes go through the runner); Every action — `Back up now`, `Verify`, `Restore`, `Download` and `Delete` — is
written as a `backup_requests` row in the core database (the portal owns the
table's DDL) and carried out by the `backup-requests` CronJob (every minute, the
`backup` ServiceAccount): a backup runs `backup.sh`, verify/restore run
`restore.sh --verify|--all` against the snapshot's `s3://` path, a delete removes
the snapshot prefix under the backup lease, and a download builds a zip of the
snapshot's files — the object buckets stay in Object Storage and are not in the
zip — built on `/backup`, measured, then copied into the export queue's own
backups/ area only if it fits `EXPORT_MAX_BYTES` and the shared export volume
can hold it plus the seeder's 256 MiB headroom (`download_archive_room`), with
its one-shot tokened link; the room check and the copy hold the
`.archive-space.lock` flock the seeder's export builder takes too. `Restore` and `Delete` need the snapshot stamp
typed in, a `running` row older than the hour deadline is marked failed, and
the lease keeps one backup or restore running at a time.

## When a run fails

`kubectl -n talos-cloud get jobs` names the failed run; its pod log says which
step stopped. A run that dies after stopping the S3 gateway leaves the
pre-stop scale recorded on the Deployment, so the next run starts it again.
