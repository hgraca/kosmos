# Garage

S3-compatible object storage backend for the Talos Cloud platform.

Image: `dxflrs/garage:v2.5.0` (AGPL-3.0)

## Endpoints

| What                   | Where                                                     |
| ---------------------- | --------------------------------------------------------- |
| S3 API (users)         | `https://s3.talos-cloud.local`, region `garage`, path-style    |
| Admin API (in-cluster) | `http://garage:3903`                                      |
| Console                | `https://garage.talos-cloud.local` (SSO, `talos-cloud-admins` only) |

## Per-user access

`make seed` creates, for every Keycloak user, a bucket `user-<slug>` and an S3 key
`user-<slug>` allowed to read and write **only** that bucket. The key is stored in
a Secret `garage-s3-<slug>`, because Garage shows a new key's secret exactly once;
a key whose Secret is gone is replaced on the next seed rather than left broken.

`make creds` prints each key with its bucket. For example:

```sh
aws --endpoint-url https://s3.talos-cloud.local --region garage s3 ls
```

The console keeps using the admin token, so it sees every bucket — it is a
platform-operator tool, not a per-user interface.

## What a member owns

A member manages their own storage from `/storage` on the portal, which asks the
storage service (`sites-storage`, see `src/apps/sites/README.md`); the key is
minted there and never by the portal. Three rules hold that surface together:

- **A bucket per scope.** Garage implements neither S3 ACLs nor bucket policies —
  access is per-key-per-bucket — so isolation is a bucket of its own, never a
  prefix inside a shared one. A credential is granted on exactly one bucket, with
  read and write chosen separately, and may carry an expiry.
- **Two names.** The global name is `user-<slug>--<label>`, which is what makes
  ownership and uniqueness legible across a single flat namespace; the label is
  also a **local alias** on the credential, so the member's client addresses
  `s3.talos-cloud.local/<label>`. Garage resolves a local alias for the requesting key.
- **The separator is the safety, not decoration.** A slug can never contain `--`
  (the seeder collapses every run of separators to one dash) and a label may not,
  so `user-<slug>--<label>` cannot equal any `user-<slug2>`. Without it, `ann`
  naming a bucket `bob` would create `user-ann-bob` — the default bucket of an
  account that may sign up tomorrow, which the seed would then grant that account.
- **Never adopt.** A name that already exists is refused. Before granting on a
  bucket that exists, the seed requires the user's own key to be on it already and
  no other key besides; a bucket that fails either test stops the seed with a
  message rather than handing an account someone else's data. Ownership is the
  grant, never the name. The repair for a lost key is deliberate — delete the
  bucket, or grant the key by hand, and run the seed again.

## Quotas

A composed name is at most 63 characters, the limit every S3 client enforces, so
a label's room is whatever the slug leaves after `user-` and the separator; the
service refuses a label that would not fit rather than sending a name a client
cannot carry.

`config/bucket-quotas.json` holds the default every bucket gets — 10 GiB, no
object ceiling — published as the `garage-bucket-quotas` ConfigMap. The seed
applies it to each user's bucket on every run; the storage service applies it when
a member creates one. This bucket policy is the effective cap on the member's
Nextcloud drive too, since the drive's files live in `user-<slug>`; Nextcloud's
`default_quota` reads the same figure for the local home storage, which the
external mount does not use. `byAccountType` is reserved for the per-account-type
overrides that come with account types; nothing reads it yet.

The quota is **per bucket**, so it does not bound a member: the storage service
caps an account at 20 buckets and a bucket at 8 credentials, and that cap is what
actually bounds usage today. A quota also does not partition the shared Garage
volume — the development `garage-data-pv` is 10 GiB for the whole instance — so
the aggregate ceiling is the volume; size it and the cluster layout for the
expected membership, or lower the policy in `config/bucket-quotas.json`.

The Nextcloud drive mounts each member's default `user-<slug>` bucket over
`files_external` using the seeded `garage-s3-<slug>` key, so the drive and the
member's S3 client read and write the same objects. The other buckets a member
creates stay S3-only. `make backup` archives Garage's `garage-meta-pvc` and
`garage-data-pvc` volumes and its `garage-*` Secrets (admin credentials, storage
token, per-user S3 keys) with the platform, so the drive's files and their
credentials are backed up.

## The storage service's own credential

The service administers buckets and keys, so `make seed` issues it a Garage
administration token scoped to the endpoints it calls and nothing else — never the
master `admin_token`, which also administers the cluster layout and every bucket.
The token is stored in the Secret `garage-storage-token`. Garage shows it once and
keeps only a hash, so the Secret is the single copy: a token that never reached it
is deleted and reissued on the next seed.
