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
- SSO bootstrap is automatic on `make up`: Authentik creates the default user (`KOSMOS_SSO_*`) and OIDC apps for Nextcloud/Forgejo/MinIO, then Kosmos configures the services to use Authentik.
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
