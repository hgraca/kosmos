# Garage

S3-compatible object storage backend for the Kosmos platform.

Image: `dxflrs/garage:v2.5.0` (AGPL-3.0)

## Endpoints

| What | Where |
| --- | --- |
| S3 API (users) | `https://s3.kosmos.local`, region `garage`, path-style |
| Admin API (in-cluster) | `http://garage:3903` |
| Console | `https://garage.kosmos.local` (SSO, `kosmos-admins` only) |

## Per-user access

`make seed` creates, for every Keycloak user, a bucket `user-<slug>` and an S3 key
`user-<slug>` allowed to read and write **only** that bucket. The key is stored in
a Secret `garage-s3-<slug>`, because Garage shows a new key's secret exactly once;
a key whose Secret is gone is replaced on the next seed rather than left broken.

`make creds` prints each key with its bucket. For example:

```sh
aws --endpoint-url https://s3.kosmos.local --region garage s3 ls
```

The console keeps using the admin token, so it sees every bucket — it is a
platform-operator tool, not a per-user interface.
