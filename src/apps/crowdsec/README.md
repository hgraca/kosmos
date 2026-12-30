# CrowdSec

The behaviour engine behind the edge: its LAPI holds the ban decisions and its
agent reads Traefik's access logs. Traefik enforces the decisions through the
`security-crowdsec` middleware (the bouncer plugin), attached at the
`websecure` entrypoint.

## What runs

| Component        | Kind           | Role                                                                                                                                                         |
| ---------------- | -------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `crowdsec-lapi`  | Deployment (1) | Local API on `crowdsec-service.talos-cloud.svc.cluster.local:8080`; registers the bouncer from `crowdsec-keys` and fetches the community blocklist from CAPI |
| `crowdsec-agent` | DaemonSet      | reads `/var/log/containers/traefik-*_kube-system_*.log` (the `crowdsecurity/traefik` collection) and reports to the LAPI                                     |

The official chart is installed by a `HelmChart` CR (`crowdsec-0.24.3`), chart
and image pinned. One PersistentVolumeClaim (default storage class `local-path`)
holds the LAPI's config and CAPI credentials. The LAPI database is deliberately
ephemeral: a registered bouncer keeps its key hash there and CrowdSec's startup
only adds a missing name, so a persisted database would strand a rotated key;
decisions refetch from the Central API and the agent on restart.

## The node's logs

PodSecurity `baseline` rejects a `hostPath` volume in a pod spec, so the chart's
own `/var/log` mount is off (`agent.hostVarLog: false`). `k8s/storage.yaml`
binds the node's `/var/log` as a `manual` PV/PVC, mounted read-only at
`/var/log` in the agent — the same PV/PVC pattern the other apps use for their
data. The agent only reads.

## The bouncer key

`crowdsec-keys` in `talos-cloud` and `crowdsec-bouncer-key` in `kube-system` carry the
same `BOUNCER_KEY_traefik`. They are written by `src/apps/traefik/scripts/set-secrets.sh`,
which the Traefik overlay's SOPS `crowdsec-bouncer-key` secret supplies before
the chart starts — the pod cannot start without the secret it mounts, and the
overlay creates it before the chart starts. `CROWDSEC_BOUNCER_KEY` in `.env` overrides the generated key;
its placeholder is the documented "generate and keep" signal.

## The middleware

`security-crowdsec` in `k8s/security-middlewares.yaml` (owned by the traefik
app) runs CrowdSec's `stream` mode: the cache refreshes from the LAPI every
minute, so the request path never calls it. `clientTrustedIPs` carries the
four cluster ranges — the edge sees the k3d proxy's address and a still-running
agent must never lock out pods or probes.

## Real client IP

The bouncer judges the address Traefik sees. Traefik's service runs with
`externalTrafficPolicy: Local` so a load balancer keeps the real client address;
if another proxy sits in front, name it in Traefik's `forwardedHeaders.trustedIPs`
and in the bouncer's `forwardedHeadersTrustedIPs`. Locally the peer is k3d's edge
proxy — trusted, so no browser request can prove a ban; the runtime test asserts
the wiring instead.

## Rotation

`src/apps/traefik/scripts/set-secrets.sh` writes both Secrets on every run and
keeps `crowdsec-bouncer-applied` (a `key-sha256` marker) of the key the pods
were last restarted with. When the desired key's hash differs from that marker
it restarts the LAPI — which registers the bouncer from its environment on a
fresh database — and Traefik, which rereads the mounted file, then updates the
marker. A crash at any boundary makes the next run repeat the restarts, so the
marker never claims a key the pods do not hold. Losing one of the two Secrets is
not a rotation: the other copy is reused; losing both mints a new key and
restarts.

## Single-node only

The agent's PV binds one node's `/var/log`. That is right for this single-node
k3d cluster; a multi-node cluster needs a log volume per node (a local-path
StorageClass or a DaemonSet-local hostPath, which PodSecurity baseline rejects),
so the agent would stay Pending on every node but one.

## What it does not cover

- **AppSec / WAF** is disabled (the chart default): this is IP remediation,
  not request-body inspection.
- **Offline**: the bouncer runs with `updateMaxFailure: -1` and
  `streamStartupBlock: false` — a LAPI outage keeps the last stream cache and
  never turns into 403s for every client. The LAPI retries CAPI registration
  until the network is back.
- **Metrics** are not scraped yet: the LAPI's metrics port is disabled and the
  agent's 6060 admits only kubelet probes (the chart gates its probes on that
  port), never another pod.
- **Credentials**: there is no `make creds` row — the bouncer key is consumed by
  the pods only and has no operator use.
- **Egress** is https only to any destination: NetworkPolicy is L3/L4 and the
  CAPI and hub sit behind rotating CDN addresses, so a pinned `ipBlock` would
  break blocklist and hub updates. There is no L7 egress proxy in the platform.
