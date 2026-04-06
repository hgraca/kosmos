# Grafana

[Grafana](https://grafana.com/oss/grafana/) is the open-source observability and data visualization platform used in Kosmos as the centralized log visualization UI.

## Prerequisites

Before running `make up`, add the following entry to your `/etc/hosts` file (requires sudo):

```
127.0.0.2    grafana.kosmos.local
```

This is required so that `https://grafana.kosmos.local` resolves from the host browser. Without this entry, the Grafana admin UI is inaccessible. The entry follows the same pattern as other `*.kosmos.local` services (Authentik, Traefik, Mailpit, etc.).

## Role in the Kosmos stack

Grafana runs as a **Deployment** (single replica) in the `kosmos` namespace, querying Loki for log data and exposing a browser-accessible dashboard for platform administrators.

### Data flow

```
Loki (StatefulSet, port 3100)
    |
    | HTTP GET /loki/api/v1/query*
    |
    v
Grafana (Deployment, port 3000)
    |
    | stored on PVC
    v
storage/databases/grafana/  (hostPath PV, SQLite DB + dashboard metadata)
    |
    v
https://grafana.kosmos.local  (via Traefik Ingress, TLS)
```

### Configuration

- **Datasource**: Loki is pre-provisioned as the default datasource via the HelmChart CRD's `datasources` values key. The Helm chart internally manages the provisioning ConfigMap. No manual setup required.
- **Auth**: Admin credentials injected via K8s Secret `grafana-admin-credentials`. Anonymous access explicitly disabled (`GF_AUTH_ANONYMOUS_ENABLED=false`).
- **Telemetry**: Anonymous usage statistics disabled (`GF_ANALYTICS_REPORTING_ENABLED=false`).
- **Root URL**: `GF_SERVER_ROOT_URL=https://grafana.kosmos.local` for correct redirect URLs and OIDC readiness.

### Security posture

- Runs as non-root (UID 472, GID 472) — Grafana's default user
- `allowPrivilegeEscalation: false`, `capabilities.drop: ALL`, `readOnlyRootFilesystem: true`
- `runAsNonRoot: true` on the main container; the chart's `init-chown-data` initContainer runs as root only to `chown /var/lib/grafana`
- The chart's `initChownData` feature manages permission fixing via a busybox initContainer
- Pod-level `runAsNonRoot` is NOT set — initContainer legitimately needs root for permission fixing
- NetworkPolicy: deny-all by default; explicit ingress from Traefik (kube-system, port 3000); egress only to Loki (port 3100) and CoreDNS (port 53)

### Storage

- **PV/PVC**: `grafana-data-pv` / `grafana-data-pvc` — 5 Gi, `storageClassName: manual`, backed by `${KOSMOS_PROJECT_ROOT}/storage/databases/grafana` on the host
- **Scratch space**: `/tmp` emptyDir — Grafana writes temporary files

### Deployment strategy

Uses `strategy.type: Recreate` — required for `ReadWriteOnce` PVC safety to prevent dual-attach during rollouts.

### Credentials

Grafana admin credentials are managed via:
- `.env` file: `GRAFANA_ADMIN_USER`, `GRAFANA_ADMIN_PASSWORD`
- K8s Secret: `grafana-admin-credentials` (keys: `username`, `password`)

See `make creds` for current credential values.

### Service

Grafana is exposed as a ClusterIP Service on port 3000 (`http`) and accessible at `https://grafana.kosmos.local` via Traefik Ingress.
