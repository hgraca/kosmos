# Valkey App Module

Valkey is the platform's shared cache. Its consumer is **Nextcloud**, which
keeps its distributed cache, its transactional file locking and its PHP sessions
here — the last of those is what lets Nextcloud run more than one pod without
sticky routing.

## Deployment

Raw manifests (`k8s/valkey.yaml`): one Deployment and one Service, on the
official `valkey/valkey:8.0.1` image pinned by digest. There is no chart.

The Bitnami chart this module used to ship (`valkey-5.4.9.tgz`) cannot be
installed: `charts.bitnami.com` answers **403** for every user agent. The
workload is written out instead, keeping the arguments the chart's values
carried — standalone server, ACL file, append-only persistence on the existing
PVC, and the Service still named `valkey` so consumers address it unchanged.

## Directory Layout

| Path                         | Contents                                                   |
| ---------------------------- | ---------------------------------------------------------- |
| `k8s/valkey.yaml`            | Deployment + Service                                       |
| `k8s/network-policy.yaml`    | Deny-by-default, with one admission rule per consumer      |
| `k8s/storage.yaml`           | PersistentVolume + PersistentVolumeClaim                   |
| `scripts/set-secrets.sh`     | ACL file and admin credentials, regenerated on every apply |
| `scripts/set-app-secrets.sh` | Per-consumer credentials, minted from `.env`               |

## Access control

There is no shared password: `set-secrets.sh` writes a `users.acl` file into the
Secret `valkey-acl`, and the server starts with `--aclfile`. Each app that sets
`<APP>_VALKEY_PASSWORD` in `.env` gets a user of its own, restricted to the key
prefix `<APP>:` — so one app cannot read another's keys. The prefix is only half
of it: a client with `+@all` could still run `FLUSHALL` or `CONFIG`, which touch
no key at all. So an app's user gets every command **except** the administrative
and dangerous families, and the three keyless commands that would take the whole
cache down (`FLUSHALL`, `FLUSHDB`, `SWAPDB`) are denied by name beside them.

A consumer whose key prefix it cannot choose names extra patterns in
`<APP>_VALKEY_KEY_PATTERNS` (space separated). Nextcloud needs this: phpredis
writes session keys under the fixed prefix `PHPREDIS_SESSION:`, which no setting
can rename, so its ACL line admits `~nextcloud:*` **and**
`~PHPREDIS_SESSION:*`.

ACL changes are applied by rewriting the Secret and restarting the pod.

## Network

`k8s/network-policy.yaml` denies every ingress and egress for the valkey pods and
then admits exactly one consumer: pods labelled `app.kubernetes.io/name:
nextcloud`, on 6379. A second consumer is a second rule, named after it — never a
namespace-wide selector.

## Storage

`k8s/storage.yaml` declares a `manual`-class hostPath volume at
`storage/databases/valkey/` in the project root, and the PVC `valkey-data-pvc`.
The Deployment mounts it at `/data`, which is where the official image keeps its
append-only files.
