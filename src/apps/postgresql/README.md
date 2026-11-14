# PostgreSQL

Shared PostgreSQL instance for the apps that need a relational database.

Image: `postgres:17.6` (PostgreSQL licence)

## Role in the Kosmos stack

One instance, one database and one role per consumer. It replaces the private
PostgreSQL that Authentik used to ship, and it is what MariaDB was not: a
database with consumers that still exist.

| Consumer | Database | Role     |
| -------- | -------- | -------- |
| Keycloak | keycloak | keycloak |
| Forgejo  | forgejo  | forgejo  |

`bootstrap.sh` creates those databases and roles idempotently after the
StatefulSet is ready. An existing role keeps its password — rotating it is a
manual operation, not something a re-apply does behind your back.

## Configuration

| Variable                                                   | Purpose                      |
| ---------------------------------------------------------- | ---------------------------- |
| `POSTGRESQL_PASSWORD`                                      | superuser password           |
| `KEYCLOAK_POSTGRESQL_DATABASE` / `_USERNAME` / `_PASSWORD` | Keycloak's database and role |
| `FORGEJO_POSTGRESQL_DATABASE` / `_USERNAME` / `_PASSWORD`  | Forgejo's database and role  |

The superuser password reaches the pod through the `postgresql-credentials`
secret. Nothing is exposed outside the cluster: the Service is ClusterIP and the
NetworkPolicy admits only `keycloak` and `forgejo` pods on port 5432.

## Storage

A single `manual`-class hostPath volume at
`${KOSMOS_PROJECT_ROOT}/storage/databases/postgresql`, 10Gi.
