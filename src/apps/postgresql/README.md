# PostgreSQL

Shared PostgreSQL instance for the apps that need a relational database.

Image: `postgres:17.12` (PostgreSQL licence)

## Role in the Talos Cloud stack

One instance, one database and one role per consumer. It is the platform's only
relational database now that the per-app PostgreSQL and MariaDB are gone.

| Consumer         | Database         | Role             |
| ---------------- | ---------------- | ---------------- |
| Keycloak         | keycloak         | keycloak         |
| Forgejo          | forgejo          | forgejo          |
| Nextcloud        | nextcloud        | nextcloud        |
| Euro-Office      | eurooffice       | eurooffice       |
| Talos Cloud Core | talos-cloud-core | talos_cloud_core |
| Inbuxa           | inbuxa           | inbuxa           |

`bootstrap.sh` creates those databases and roles idempotently after the
StatefulSet is ready. An existing role keeps its password — rotating it is a
manual operation, not something a re-apply does behind your back. The consumer's
`set-secrets.sh` hook rotates through `scripts/set-role-password.sh`, so the
role and the Secret its pod reads move together; the local overlay's
`local-secrets.sh` writes the Secret straight from `.env`, so rotate the role
with the same helper there.

## Configuration

| Consumer and database                                                                 |
| ------------------------------------------------------------------------------------- |
| `POSTGRESQL_PASSWORD` — the superuser                                                 |
| `KEYCLOAK_POSTGRESQL_DATABASE` / `_USERNAME` / `_PASSWORD` — Keycloak                 |
| `FORGEJO_POSTGRESQL_DATABASE` / `_USERNAME` / `_PASSWORD` — Forgejo                   |
| `NEXTCLOUD_POSTGRESQL_DATABASE` / `_USERNAME` / `_PASSWORD` — Nextcloud               |
| `EURO_OFFICE_POSTGRESQL_DATABASE` / `_USERNAME` / `_PASSWORD` — Euro-Office           |
| `TALOS_CLOUD_CORE_POSTGRESQL_DATABASE` / `_USERNAME` / `_PASSWORD` — Talos Cloud Core |
| `INBUXA_POSTGRESQL_DATABASE` / `_USERNAME` / `_PASSWORD` — Inbuxa                     |

The superuser password reaches the pod through the `postgresql-credentials`
secret. Nothing is exposed outside the cluster: the Service is ClusterIP and the
NetworkPolicy admits only `keycloak`, `forgejo`, `nextcloud`, `euro-office`,
`sites` and `inbuxa` pods on port 5432.

## Storage

A single `manual`-class hostPath volume at
`${TALOS_CLOUD_PROJECT_ROOT}/storage/databases/postgresql`, 10Gi.

## The connection is not encrypted, and that is a recorded risk

Keycloak, Forgejo, Nextcloud, Euro-Office and Talos Cloud Core (through the `sites`
pod) all reach this server over plain TCP on the cluster's pod network, and
Forgejo carries `SSL_MODE = disable` for it.
The only boundary protecting the traffic is `k8s/network-policy.yaml`, which
admits port 5432 from those workloads and nothing else.

Accepted 2026-11-29, and it ends at the first of these:

- **A cluster with more than one node**, or any environment other than a
  developer's own. A pod network on one node is a memory copy; across nodes it is
  a network, and the NetworkPolicy no longer describes who can read the packets.
- **The production split** (`memory/active/project.md`, "Tenancy"), where user and
  organisation workloads move to a separate cluster — that cluster needs TLS from
  the start, not a retrofit.
- **Any client outside this namespace.** Nothing outside `talos-cloud` may connect
  today, and a second consumer would be a second reason to encrypt rather than
  widen the policy.

The ending action is the same for all three: a CA in the cluster, `ssl: on` here,
`sslmode=verify-full` in Forgejo's `app.ini` and `KC_DB_URL`'s `sslmode` in
Keycloak's Deployment. `tests/Integration/src/apps/postgresql/manifest-configuration-test.sh`
asserts the plaintext setting, so switching it is a visible change rather than a
silent one.
