# Loki

[Loki](https://grafana.com/oss/loki/) is a horizontally-scalable, highly-available, multi-tenant log aggregation system inspired by Prometheus. It is designed to be very cost-effective and easy to operate.

## Role in the Kosmos stack

Loki runs as a **StatefulSet** in monolithic (single binary) mode, collecting structured logs pushed by Vector and exposing them for querying by Grafana.

### Data flow

```
Vector (DaemonSet)
    |
    | HTTP POST /loki/api/v1/push (snappy-compressed JSON)
    |
    v
Loki (StatefulSet, port 3100)
    |
    | stored on PVC
    v
storage/databases/loki/  (hostPath PV, TSDB index + chunks + compactor)
    |
    v
Grafana  (HTTP GET /loki/api/v1/query*)
```

### Configuration

The Loki pipeline is defined inline in the HelmChart CRD (`helmchart.yaml`) via the `loki` values key. The Helm chart internally manages config delivery. Key settings:

- **Schema**: TSDB (`store: tsdb`) with `schema: v13` — Loki's recommended index store for modern single-node deployments
- **Storage**: Filesystem-backed chunks at `/loki/chunks` backed by the PVC; compactor working directory at `/loki/compactor`
- **Retention**: 30 days (`retention_period: 720h`) with compaction enabled
- **Auth**: `auth_enabled: false` — single-tenant, no authentication layer required
- **Ring**: In-memory (`kvstore.store: inmemory`) with `instance_addr: 127.0.0.1` — appropriate for single-node deployments
- **Pattern ingester**: Explicitly disabled (`pattern_ingester.enabled: false`) to prevent spurious warnings with the v13 schema

### Security posture

- Runs as non-root (UID 10001, GID 10001) — Loki's default non-root user
- `allowPrivilegeEscalation: false`, `capabilities.drop: ALL`, `readOnlyRootFilesystem: true`
- `runAsNonRoot: true` on the main container; initContainer runs as root only to `chown /loki`
- initContainer (`fix-permissions`) capabilities limited to `CHOWN` + `DAC_OVERRIDE` with all others dropped
- Pod-level `runAsNonRoot` is NOT set — initContainer legitimately needs root for permission fixing
- NetworkPolicy: deny-all by default; explicit ingress from Vector (port 3100) and Grafana (port 3100); egress only to CoreDNS (port 53)

### Storage

- **PV/PVC**: `loki-data-pv` / `loki-data-pvc` — 10 Gi, `storageClassName: manual`, backed by `${KOSMOS_PROJECT_ROOT}/storage/databases/loki` on the host
- **Scratch space**: `/tmp` emptyDir — Loki writes temporary files during compaction and indexing

### No credentials

Loki uses `auth_enabled: false` for single-tenant operation. No credentials are needed. No entries are required in `.env.dist` or `show-credentials.sh`.

### Service

Loki is exposed as a ClusterIP Service on port 3100 (`http`). It is NOT exposed via Ingress — it is an internal infrastructure service only accessible to Vector and Grafana within the cluster.
