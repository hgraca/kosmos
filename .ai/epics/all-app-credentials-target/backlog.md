## Task 1 - Add Make target to print app credentials table

- **Priority**: HIGH
- **Dependencies**: None
- **Owner**: @developer
- **Description**: Add a Make target that prints a consolidated credentials table (application, credential name, username, password) for all app modules, reusing app-local credential sources already maintained by the stack.

### Acceptance criteria

- `make creds` continues to work and now prints credentials for all app modules instead of only WordPress.
- Output is written to stdout in a table-like format with clear per-app grouping and includes plain-text username/password values where available.
- Implementation is done through an executable script at `src/scripts/show-credentials.sh` and Makefile target `creds` calls that script.
- The script reads values from cluster secrets first (using `kubectl --kubeconfig ".kube/config" -n "${KOSMOS_NAMESPACE:-kosmos}"`) and falls back to `.env` variables when secret keys are unavailable.
- At minimum, the consolidated output includes entries for these existing credential sets:
  - WordPress admin (`WORDPRESS_ADMIN_USER`, `WORDPRESS_ADMIN_PASSWORD`)
  - WordPress DB (`wordpress-db-credentials` secret or `WORDPRESS_DB_USER` / `WORDPRESS_DB_PASSWORD`)
  - WordPress Valkey (`wordpress-valkey-credentials` secret or `WORDPRESS_VALKEY_USERNAME` / `WORDPRESS_VALKEY_PASSWORD`)
  - MariaDB root (`mariadb-root-credentials` secret or `MARIADB_ROOT_PASSWORD`)
  - Valkey admin (`valkey-admin-credentials` secret or `VALKEY_ADMIN_PASSWORD`; username expected `admin`)
  - Authentik PostgreSQL (`authentik-postgresql-credentials` secret or `AUTHENTIK_POSTGRESQL_USERNAME` / `AUTHENTIK_POSTGRESQL_PASSWORD`)
- Existing WordPress-only helper `src/apps/wordpress/scripts/show-credentials.sh` remains executable and continues to function.
- Add integration test coverage under `tests/Integration/` validating Makefile wiring and consolidated output expectations without requiring network calls to external systems.
