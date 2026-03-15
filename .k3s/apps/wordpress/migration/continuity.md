# WordPress Continuity Plan (Task 8)

## Runtime substitution

- Compose `wordpress`, `wordpress-bootstrap`, and `mariadb` services are retired.
- Runtime authority moves to `.k3s/apps/wordpress/k8s/`.

## State location

- WordPress HTML/files: `${STORAGE_PATH}/wordpress/html` → k3d hostPath `/storage/wordpress/html`.
- MariaDB data: `${STORAGE_PATH}/mariadb` → k3d hostPath `/storage/mariadb`.

## Bootstrap

- WordPress bootstrap is run as a Job via `make .init-wordpress-bootstrap` which executes the bootstrap script against the k3s WordPress pod.
- MariaDB is initialized automatically on first start via the `wordpress-env` Secret.

## Backup and restore

- Backup: `make backup-wordpress` (HTML) and `make backup-mariadb` (DB).
- Restore: `make restore-wordpress` and `make restore-mariadb`.
- Restore validation: `https://www.kosmos.local` returns 200, WordPress admin accessible.

## Schema/bootstrap applicability

- MariaDB schema is initialized by WordPress on first boot.
- Bootstrap script (`bootstrap-wordpress.sh`) is idempotent and version-gated.

## Contract checks

- `www.kosmos.local` and `kosmos.local` remain Traefik entrypoints.
- WordPress admin routes protected by Authentik forward-auth.
- OIDC SSO via Authentik WordPress client remains operational.
