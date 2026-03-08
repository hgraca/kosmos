# Kosmos
Self-hosted cloud backed by nextcloud

## Contributing

To test the project while developing, run `make test`
This includes Playwright E2E smoke tests executed in Docker (`.test-e2e` target).

## Manual steps
- Nextcloud base install is auto-configured from `.infra/nextcloud/autoconfig.php` and `.infra/nextcloud/kosmos.config.php` using `.env` values (`NEXTCLOUD_DB*`, `NEXTCLOUD_ADMIN_*`, proxy/mail settings).
- Nextcloud user entrypoint is `https://nextcloud.kosmos.local`.
- WordPress marketing entrypoint is `https://www.kosmos.local`.
- `https://kosmos.local` opens the WordPress frontpage and redirects to the canonical `www` host.
- WordPress admin routes (`/wp-admin`, `/wp-login.php`) are protected by Authentik forward auth.
- Authentik tile `Kosmos WordPress Admin` opens `https://www.kosmos.local/wp-admin/` with automatic SSO user mapping.
- WordPress baseline content/theme/menu is bootstrapped automatically by `.infra/wordpress/bootstrap-wordpress.sh` and tracked with option `kosmos_bootstrap_version`.
- WordPress installs and activates OpenID Connect Generic during bootstrap and configures it against Authentik using `AUTHENTIK_WORDPRESS_CLIENT_ID` / `AUTHENTIK_WORDPRESS_CLIENT_SECRET`.
- SSO bootstrap is automatic on `make up`: Authentik creates the default user (`KOSMOS_SSO_*`) and OIDC apps for Nextcloud/Forgejo/MinIO/OpenBao/WordPress, then Kosmos configures the services to use Authentik.
- Optional: tune Nextcloud `config.php` with the settings below.
- Authentik (admin): open `https://authentik.kosmos.local`, log in with `AUTHENTIK_BOOTSTRAP_EMAIL` / `AUTHENTIK_BOOTSTRAP_PASSWORD`, enable MFA, then manage additional providers/apps as needed.
- Forgejo 
  - storage: ensure `${STORAGE_PATH}/forgejo/data`, `${STORAGE_PATH}/forgejo/app_ini`, and `${STORAGE_PATH}/forgejo/config` exist and are owned by UID/GID 1000.
  - Authentik OIDC source is configured automatically as `authentik`.
  - database: `make up` will initialize the Forgejo database and user in the shared Postgres. If you skipped `make up`, run `bash .infra/forgejo/init-forgejo-db.sh`.
- Nextcloud SSO (Social Login):
    - Social Login app + Authentik custom OIDC provider are configured automatically.
- MinIO SSO:
  - OpenID is configured automatically against Authentik using `AUTHENTIK_MINIO_CLIENT_ID` / `AUTHENTIK_MINIO_CLIENT_SECRET`.
- OpenBao:
  - bootstrap is automatic on `make up` and initializes/unseals OpenBao if needed.
  - OIDC SSO is configured automatically against Authentik using `AUTHENTIK_OPENBAO_CLIENT_ID` / `AUTHENTIK_OPENBAO_CLIENT_SECRET`.
  - compose runtime secrets are synced from OpenBao into `${STORAGE_PATH}/openbao/compose.runtime.env` and consumed by services as `KOSMOS_SECRET_*` variables.
  - open `https://openbao.kosmos.local` to access the UI.
- If you skip `make up`, run `make .init-db` to provision DB users and databases.
- Mailpit: Web UI at `https://mailpit.kosmos.local`, SMTP at `mailpit:1025` for internal services.
- Mailpit auth: UI uses `MAILPIT_UI_USER` / `MAILPIT_UI_PASSWORD`, SMTP uses `MAILPIT_SMTP_USER` / `MAILPIT_SMTP_PASSWORD`.
- Forgejo: Web UI at `https://forgejo.kosmos.local`. Email delivery is configured to use Mailpit with SMTP auth.
- Coolify + local Kubernetes (development):
  - `make up` bootstraps a default Coolify root user from `KOSMOS_SSO_*` values and applies `.infra/coolify/patches/0001-trusted-header-autologin.patch` via `.infra/coolify/apply-coolify-patch.sh`.
  - open `https://coolify.kosmos.local` (SSO from Authentik should land directly in the dashboard).
  - `make up` also bootstraps a local `k3d` cluster (`kosmos-local`, k3s-based) and a local OCI registry (`registry:5000`) inside the compose stack.
  - a demo workload is deployed in namespace `demo` and pulls from the local internal registry (`registry:5000/kosmos/demo-nginx:1.29.2-alpine`) to validate registry-backed Kubernetes deployment flow.
  - verify Kubernetes is healthy with `make test` (includes `.infra/test-k8s.sh`).
  - for Coolify image pushes, use registry image names like `registry:5000/<app-name>:<git-sha>`.
  - Coolify should be used for build/push workflows; runtime deployment target is the local k3s cluster.
- Nextcloud email: configure SMTP host `mailpit`, port `1025`, and SMTP auth with `MAILPIT_SMTP_USER` / `MAILPIT_SMTP_PASSWORD`.
- Authentik email: configure SMTP host `mailpit`, port `1025`, and SMTP auth with `MAILPIT_SMTP_USER` / `MAILPIT_SMTP_PASSWORD`.

## WordPress compliance and operations runbook

- Compliance gate inputs are versioned at `.infra/wordpress/vendor/unibiz/manifest.env` and `.infra/wordpress/vendor/licenses/unibiz-and-plugins.csv`.
- Bootstrap fails closed if Unibiz SPDX/source/checksum metadata is missing or mismatched.
- Epic 02 MVP plugin policy is deterministic: only manifest-declared managed plugins are active (`openid-connect-generic`), and bundled `akismet` and `hello` remain inactive.

### Backup and recovery runbook

Backup contract:
- Full backups are created under repository-root `backups/<YYYYMMDDTHHMMSSZ>/`.
- Every `backup-<tool>` target writes exactly one `*.gz` artifact in that timestamp folder.
- `backup-all` also writes `backups/<timestamp>/manifest.txt` with the timestamp and expected artifact names.
- `backups/` is operator-managed backup material and must be persisted separately from `${STORAGE_PATH}`.
- `${STORAGE_PATH}` is the active runtime state for mounted service volumes; restore targets overwrite this live state.

Restore warning (destructive):
- All restore targets are destructive for their scope and can overwrite files and/or databases.
- Run restores only in a maintenance window and validate `BACKUP_DIR=backups/<timestamp>` before execution.

Full stack operations:
- Create full backup: `make backup-all`
- Restore full backup: `make restore-all BACKUP_DIR=backups/<timestamp>`

Per-tool backup targets:
```text
make backup-mariadb
make backup-postgresql
make backup-redis
make backup-minio
make backup-registry
make backup-k3s
make backup-traefik
make backup-crowdsec
make backup-vector
make backup-ofelia
make backup-openbao
make backup-openbao-sso-launcher
make backup-ip-reputation-filter
make backup-mailpit
make backup-nextcloud
make backup-wordpress
make backup-authentik
make backup-forgejo
make backup-coolify
make backup-minio-sso-launcher
```

Per-tool restore targets:
```text
make restore-mariadb BACKUP_DIR=backups/<timestamp>
make restore-postgresql BACKUP_DIR=backups/<timestamp>
make restore-redis BACKUP_DIR=backups/<timestamp>
make restore-minio BACKUP_DIR=backups/<timestamp>
make restore-registry BACKUP_DIR=backups/<timestamp>
make restore-k3s BACKUP_DIR=backups/<timestamp>
make restore-traefik BACKUP_DIR=backups/<timestamp>
make restore-crowdsec BACKUP_DIR=backups/<timestamp>
make restore-vector BACKUP_DIR=backups/<timestamp>
make restore-ofelia BACKUP_DIR=backups/<timestamp>
make restore-openbao BACKUP_DIR=backups/<timestamp>
make restore-openbao-sso-launcher BACKUP_DIR=backups/<timestamp>
make restore-ip-reputation-filter BACKUP_DIR=backups/<timestamp>
make restore-mailpit BACKUP_DIR=backups/<timestamp>
make restore-nextcloud BACKUP_DIR=backups/<timestamp>
make restore-wordpress BACKUP_DIR=backups/<timestamp>
make restore-authentik BACKUP_DIR=backups/<timestamp>
make restore-forgejo BACKUP_DIR=backups/<timestamp>
make restore-coolify BACKUP_DIR=backups/<timestamp>
make restore-minio-sso-launcher BACKUP_DIR=backups/<timestamp>
```

WordPress backward compatibility aliases:
- `make wordpress-backup` (alias for `make backup-wordpress`)
- `make wordpress-restore BACKUP_DIR=backups/<timestamp>` (alias for `make restore-wordpress BACKUP_DIR=...`)

### Recovery checkpoints

- Restore DB snapshot in a maintenance window if managed page/menu data is lost.
- Re-run `make up` (or `.init-wordpress-bootstrap`) to reapply deterministic managed state.
- Validate with `make test` and confirm:
  - required slugs/menu contract,
  - public/protected route behavior,
  - child theme + plugin scope determinism.

### Unibiz version bump workflow

1. Update Unibiz version/source/checksum/SPDX in `.infra/wordpress/vendor/unibiz/manifest.env`.
2. Update evidence row in `.infra/wordpress/vendor/licenses/unibiz-and-plugins.csv`.
3. If visual changes are needed, update child-theme files under `.infra/wordpress/bootstrap/kosmos-child-theme/`.
4. Bump `WORDPRESS_BOOTSTRAP_VERSION` in `.infra/docker-compose.yml` and rerun `make test`.

### Nextcloud config:
```php
// /var/www/html/config/config.php

'memcache.local' => '\\OC\\Memcache\\APCu',
'memcache.locking' => '\\OC\\Memcache\\Redis',
'redis' => [
  'host' => 'cache',
  'port' => 6379,
  'password' => 'YOUR_PASSWORD',
],

'trusted_domains' =>
  array (
    0 => 'kosmos.com',
  ),
'overwrite.cli.url' => 'https://kosmos.com',
'overwriteprotocol' => 'https',

# Nextcloud-Specific Tuning
# prevents Login redirect loops, Incorrect IP detection, Security warnings
'overwriteprotocol' => 'https',
'trusted_proxies' => ['web'],
'forwarded_for_headers' => ['HTTP_X_FORWARDED_FOR'],

// MinIO configuration
'objectstore' => [
    'class' => '\\OC\\Files\\ObjectStore\\S3',
    'arguments' => [
        'bucket' => 'nextcloud',
        'autocreate' => false,
        'key' => getenv('MINIO_ROOT_USER'),
        'secret' => getenv('MINIO_ROOT_PASSWORD'),
        'hostname' => 'minio',
        'port' => 9000,
        'use_ssl' => false,
        'region' => 'us-east-1',
        'use_path_style' => true,
    ],
],
```
