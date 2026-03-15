# CrowdSec Continuity Plan (Task 12)

## Runtime substitution

- Compose `crowdsec` service is retired.
- Runtime authority moves to `.k3s/apps/crowdsec/k8s/`.

## State location

- CrowdSec data: `${STORAGE_PATH}/crowdsec/data` → k3d hostPath `/storage/crowdsec/data`.
- CrowdSec config: `${STORAGE_PATH}/crowdsec/config` → k3d hostPath `/storage/crowdsec/config`.
- Log input: `/logs` (= `${STORAGE_PATH}/logs`) mounted read-only.

## Backup and restore

- Backup: `make backup-crowdsec`.
- Restore: `make restore-crowdsec`.

## Schema/bootstrap applicability

- CrowdSec initializes its own DB on first boot.
- Bouncer API key must be provisioned and passed to Traefik bouncer plugin.

## Contract checks

- CrowdSec LAPI reachable at k3s NodePort 32000.
- Traefik bouncer plugin connects to `http://k3d-kosmos-local-server-0:32000`.
- Log acquisition reads `/logs/traefik.*.log`.
