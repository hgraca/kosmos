# Garage

The object store backend for **local and demo** (`ENVIRONMENTS`): the S3
gateway in `src/apps/s3-gateway` fronts it, and staging/prod use Hetzner Object
Storage instead. Garage is not exposed publicly; the gateway owns `s3.<domain>`.

Image: `dxflrs/garage:v2.5.0` (AGPL-3.0)

## Endpoints

| What                | Where                                                          |
| ------------------- | -------------------------------------------------------------- |
| S3 API (gateway)    | `http://garage:3900`, region `garage`, path-style              |
| Admin API (gateway) | `http://garage:3903`                                           |
| Console             | `https://garage.talos-cloud.local` (SSO, `talos-cloud-admins`) |

Only the `s3-gateway` pod reaches the administration and data ports; the
console keeps its operator view. Members and the platform's services talk to the
gateway, never to Garage directly.

## Role behind the gateway

Garage stores the objects and is the backend the gateway mirrors its state
into. When the gateway creates a member bucket it creates the same-name bucket
in Garage and grants its own upstream key (`s3-gateway-upstream`) read and write
on it; `s3_region` is `garage`. Member keys, grants, local aliases, expiry and
usage are the gateway's (`src/apps/s3-gateway/README.md`), not Garage's.

A local cluster seeded before the gateway fronted Garage keeps its old
`user-<slug>` buckets and `garage-s3-<slug>` Secrets; they are not migrated into
the `<uuid>-<label>` namespace — local data is disposable, so rebuild with
`make reset`.

`make seed` no longer talks to Garage: it calls the gateway's administration
API, which creates each member's `<uuid>-default` bucket, its seeded key and the
quota policy on it. `make creds` prints the per-member keys (Secret
`s3-member-<slug>`) and the reachable endpoint `https://s3.<domain>`.

## Backup

`make backup` archives Garage's `garage-meta-pvc` and `garage-data-pvc` volumes
and its `garage-*` Secrets, and the gateway's own state volume and Secrets
(`s3-gateway-state.tar`, `s3-gateway-secrets.json`) so the bucket metadata and
member credentials come back together.
