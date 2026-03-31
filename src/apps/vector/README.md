# Vector

[Vector](https://vector.dev/) is a high-performance observability data pipeline used in this stack as a log collection agent.

## Role in the Kosmos stack

Vector runs as a **DaemonSet** — one pod per node — collecting container logs from the Kubernetes node filesystem and writing them to structured JSON files under `storage/logs/vector/`.

### Data flow

```
/var/log/pods/  (hostPath, readOnly)
/var/lib/rancher/k3s/agent/containerd/  (hostPath, readOnly)
    |
    v
Vector (kubernetes_logs source)
    |
    v
storage/logs/vector/<date>/<namespace>/<pod-name>.json.gz  (PVC file sink)
```

### Configuration

The Vector pipeline is delivered via a ConfigMap (`vector-config`) mounted at `/etc/vector/vector.yaml`. Key settings:

- **Source**: `kubernetes_logs` — reads pod logs from the node filesystem and enriches them with Kubernetes metadata (pod name, namespace, labels)
- **Sink**: `file` — writes gzip-compressed JSON to daily-rotated files under the PVC mount at `/vector-data/`
- **Self-exclusion**: Pod carries the `vector.dev/exclude: "true"` label, which the `kubernetes_logs` source automatically honours to prevent a log feedback loop

### Temporary file sink

The current file sink is a **temporary measure** until Loki is added to the stack. When Loki is onboarded, the file sink will be replaced with a `loki` sink and the PV/PVC for log storage will be removed from this module.

### Security posture

- Runs as root (UID 0) — required to read log files owned by arbitrary container UIDs
- `allowPrivilegeEscalation: false`, `capabilities.drop: ALL`, `readOnlyRootFilesystem: true`
- Source mounts (`/var/log`, containerd path) are `readOnly: true`
- RBAC is minimal: `list` + `watch` only on `pods`, `namespaces`, `nodes` — no `get`, no `secrets`
- NetworkPolicy: deny-all by default; explicit egress only to the Kubernetes API server (port 6443) and CoreDNS (port 53)

### Storage

- **PV/PVC**: `vector-data-pv` / `vector-data-pvc` — 5 Gi, `storageClassName: manual`, backed by `${KOSMOS_PROJECT_ROOT}/storage/logs/vector` on the host
- **Checkpoint data**: `/var/local/lib/vector` hostPath (DirectoryOrCreate) — node-local cursor state that survives pod restarts

### No credentials

Vector with a file sink has zero credentials. No entries are needed in `.env.dist` or `show-credentials.sh`. Credentials will be introduced when the Loki sink is added.
