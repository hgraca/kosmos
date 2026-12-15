# CrowdSec

The behaviour engine behind the edge: its LAPI holds the ban decisions and its
agent reads Traefik's access logs. Traefik enforces the decisions through the
`security-crowdsec` middleware (the bouncer plugin), attached at the
`websecure` entrypoint.

## What runs

| Component        | Kind           | Role                                                                                                                                                    |
| ---------------- | -------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `crowdsec-lapi`  | Deployment (1) | Local API on `crowdsec-service.kosmos.svc.cluster.local:8080`; registers the bouncer from `crowdsec-keys` and fetches the community blocklist from CAPI |
| `crowdsec-agent` | DaemonSet      | reads `/var/log/containers/traefik-*_kube-system_*.log` (the `crowdsecurity/traefik` collection) and reports to the LAPI                                |

The official chart is installed by a `HelmChart` CR (`crowdsec-0.24.3`), chart
and image pinned. Two PersistentVolumeClaims hold the LAPI's state and its
CAPI credentials (default storage class `local-path`).

## The node's logs

PodSecurity `baseline` rejects a `hostPath` volume in a pod spec, so the chart's
own `/var/log` mount is off (`agent.hostVarLog: false`). `k8s/storage.yaml`
binds the node's `/var/log` as a `manual` PV/PVC, mounted read-only at
`/var/log` in the agent — the same PV/PVC pattern the other apps use for their
data. The agent only reads.

## The bouncer key

`crowdsec-keys` in `kosmos` and `crowdsec-bouncer-key` in `kube-system` carry the
same `BOUNCER_KEY_traefik`. They are written by `src/apps/traefik/scripts/set-secrets.sh`,
which the Makefile's `.wait-traefik` runs before the Traefik chart — the pod
cannot start without the secret it mounts, and a fresh cluster has no apply loop
before that point. `CROWDSEC_BOUNCER_KEY` in `.env` overrides the generated key;
its placeholder is the documented "generate and keep" signal.

## The middleware

`security-crowdsec` in `k8s/security-middlewares.yaml` (owned by the traefik
app) runs CrowdSec's `stream` mode: the cache refreshes from the LAPI every
minute, so the request path never calls it. `clientTrustedIPs` carries the
four cluster ranges — the edge sees the k3d proxy's address and a still-running
agent must never lock out pods or probes.

## What it does not cover

- **AppSec / WAF** is disabled (the chart default): this is IP remediation,
  not request-body inspection.
- **Offline**: the LAPI retries CAPI registration until the network is back;
  the bouncer keeps its last stream cache and fails open in the meantime, so
  the platform keeps serving.
- **Metrics** are not scraped yet; the NetworkPolicy leaves the agent's 6060
  closed and the LAPI's metrics port is disabled.
