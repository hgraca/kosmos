# S3 gateway

The member object store's front door: one administration API and one S3 data
endpoint in every environment, in front of Garage in local and demo and in front
of Hetzner Object Storage in staging and prod.

Image: `talos-cloud-s3-gateway:local` (built by `scripts/build-image.sh`)

## Endpoints

| What | Where |
| ---- | ----- |
| S3 API (members) | `https://s3.<domain>`, path-style, region `talos-cloud` |
| Administration API (in-cluster) | `http://s3-gateway:9001/v2/<Endpoint>` |
| In-cluster S3 (Nextcloud, export) | `http://s3-gateway:9000` |

The administration API serves the Garage v2 subset `sites/storage.js` and the
seed call: `ListBuckets`, `ListKeysInfo`, `GetBucketInfo`, `CreateBucket`,
`DeleteBucket`, `UpdateBucket`, `CreateKey`, `DeleteKey`, `GetKeyInfo`,
`AllowBucketKey`, `AddBucketAlias`. It is bearer-protected by the Secret
`s3-gateway` (`admin-token`), which the seed mints and the storage service and
this gateway read. The seed calls it through `admin-cli.js` inside this pod.

## What it owns

- **Buckets** are named `<uuid>-<label>`, where `<uuid>` is the member's
  Keycloak user id and `default` labels the seeded drive bucket. A member owns
  the buckets their grants prove; the names are the same on the backend.
- **Member credentials** are minted here and stored in the state volume: the
  access key id, its secret, its grants and its per-key local alias. The
  gateway verifies every member request's SigV4 signature against them.
- **Grants, expiry and quotas** are enforced on the data path: read and write
  are separate grants, an expired key is refused, and the bucket quota policy
  (`config/bucket-quotas.json`, published as `s3-gateway-bucket-quotas`) is
  enforced on PutObject, CopyObject and multipart completion.
- **State** lives in one JSON file on `s3-gateway-state-pvc`, rewritten
  atomically on every change. It holds the bucket/key records and the usage
  counters the quota policy is enforced against.

Every forwarded request is re-signed with the gateway's own backend credential:
Garage's upstream key (created on first use as `s3-gateway-upstream`, granted
read and write on each managed bucket) in local/demo, or the environment's
single Hetzner Object Storage operator key from the Secret
`s3-gateway-hetzner` in staging/prod.

The gateway does not support presigned URLs or chunked streaming payloads; the
platform's clients use header-authenticated SigV4. Signature verification binds
the request to its declared `x-amz-content-sha256` value; the gateway does not
hash a streamed body itself, so payload integrity is the backend's (or the
client's TLS) job when a client sends `UNSIGNED-PAYLOAD`.

## Upgrading a local cluster

Buckets and keys from the pre-gateway naming (`user-<slug>` buckets and
`garage-s3-<slug>` Secrets) are **not migrated**: local and demo data is
disposable, so rebuild with `make reset` instead of carrying the old namespace
forward. Staging and prod were created fresh with the `<uuid>-<label>` naming.

## Wiring

- Garage keeps running in local and demo (`ENVIRONMENTS`), directly reachable
  only by this gateway and its console; staging/prod have no Garage.
- The storage service points at the administration port and the data port; the
  importer, Nextcloud's drive mount and the seeder's export use the gateway's
  S3 endpoint.
- The storage page, the seed and the data export keep the member model from
  `src/apps/garage/README.md`; the quota policy is this app's
  `config/bucket-quotas.json`.
