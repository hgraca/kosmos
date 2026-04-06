# Vector

[Vector](https://vector.dev/) is a high-performance observability data pipeline used in this stack as a log collection agent.

## Role in the Kosmos stack

Vector runs as a **DaemonSet** — one pod per node — collecting container logs from the Kubernetes node filesystem and forwarding them to Loki for storage and querying.

> **Dependency**: Vector requires Loki to be deployed. The `loki` sink will fail to connect if Loki is not running.

### Data flow

```
/var/log/pods/  (hostPath, readOnly)
/var/lib/rancher/k3s/agent/containerd/  (hostPath, readOnly)
    |
    v
Vector (kubernetes_logs source)
    |
    v
Loki (http://loki:3100, snappy-compressed JSON push)
```

### Configuration

The Vector pipeline is defined inline in the HelmChart CRD (`helmchart.yaml`) via the `customConfig` values key. The Helm chart internally manages config delivery. Key settings:

- **Source**: `kubernetes_logs` — reads pod logs from the node filesystem and enriches them with Kubernetes metadata (pod name, namespace, labels)
- **Sink**: `loki` — pushes snappy-compressed JSON log streams to Loki at `http://loki:3100` with labels derived from Kubernetes metadata (`namespace`, `pod`, `container`, `node`)
- **Self-exclusion**: Pod carries the `vector.dev/exclude: "true"` label, which the `kubernetes_logs` source automatically honours to prevent a log feedback loop

### Security posture

- Runs as root (UID 0) — required to read log files owned by arbitrary container UIDs
- `allowPrivilegeEscalation: false`, `capabilities.drop: ALL`, `readOnlyRootFilesystem: true`
- Source mounts (`/var/log`, containerd path) are `readOnly: true`
- RBAC is minimal: `list` + `watch` only on `pods`, `namespaces`, `nodes` — no `get`, no `secrets`
- NetworkPolicy: deny-all by default; explicit egress only to the Kubernetes API server (port 6443), CoreDNS (port 53), and Loki (port 3100)

### Storage

- **Checkpoint data**: `/var/local/lib/vector` hostPath (DirectoryOrCreate) — node-local cursor state that survives pod restarts
- No PV/PVC — log data is forwarded to Loki in real time, not written to disk

### No credentials

Vector with a Loki sink has zero credentials. Loki runs with `auth_enabled: false` — no tokens or passwords are required. No entries are needed in `.env.dist` or `show-credentials.sh`.
