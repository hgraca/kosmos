# Security notes and accepted risks (Art. 32)

> **Status:** DRAFT — pending legal review.
> **Related:** [breach-response.md](breach-response.md),
> [retention-schedule.md](retention-schedule.md).

## Transport

- External traffic is TLS through Traefik (mkcert in local, platform CA).
- Keycloak `sslRequired: external` — TLS is terminated at Traefik for
  `auth.talos-cloud.local`; internal HTTP is cluster-only.
- **Accepted risk (local only):** PostgreSQL runs over plain TCP in-cluster.
  Accepted for the single-node local k3d cluster; **must** move to TLS for
  staging and production (the same review applies to other in-cluster plaintext
  links such as the Valkey cache).

## Backups

- `make backup` writes to `storage/backups/<UTC>/` under `umask 077`: directory
  `0700`, files `0600` (S7 Task 3). `garage-secrets.json` and `postgres.dump` are
  never world-readable.
- **Accepted risk:** backups are protected by host filesystem permissions only,
  not encrypted at rest. **Requirement for staging/production:** encrypt the
  backup destination at rest (or use encrypted storage) and restrict access to
  the operator; document the key handling. Restore uses the same archive
  (`make restore`).
- Backups include the portal audit trail (`sites-audit.tar`, from `/data/audit`
  on `sites-data-pvc`); `restore.sh` restores it when present (S7 Task 2).
- Backups include deleted data until the 30-day retention prune (S6 Task 1,
  S4 Task 4).

## Access and logging

- Keycloak events: `eventsEnabled` and `adminEventsEnabled` in the realm
  template and applied by `bootstrap.sh` (S7 Task 1); expiry 90 days is S6
  Task 2.
- Portal audit record: `/data/audit/audit.jsonl` (`AUDIT_DIR`), one JSON line per
  deletion request, export request and account-data rectification with
  timestamp, actor, subject, action and outcome — no passwords or tokens;
  directory `0700`, file `0600`; swept by S6 Task 7.
- No log collector or monitoring stack is deployed yet (SigNoz not implemented);
  pod logs rely on cluster log rotation (S6 Task 6). Breach detection is manual —
  see the detection hooks in [breach-response.md](breach-response.md).

## Review date

- `TODO(operator/legal)`: review this risk record before staging and production;
  record the approver and date here.
