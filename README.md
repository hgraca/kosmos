# Kosmos
Self-hosted cloud backed by nextcloud

## Contributing

To test the project while developing, run `make test`

## Manual steps
- Nextcloud base install is auto-configured from `.infra/nextcloud/autoconfig.php` and `.infra/nextcloud/kosmos.config.php` using `.env` values (`NEXTCLOUD_DB*`, `NEXTCLOUD_ADMIN_*`, proxy/mail settings).
- Optional: tune Nextcloud `config.php` with the settings below.
- Authentik (SSO): open `https://authentik.kosmos.local`, log in with `AUTHENTIK_BOOTSTRAP_EMAIL` / `AUTHENTIK_BOOTSTRAP_PASSWORD`, enable MFA, then create an OIDC Provider + Application for each service (e.g. Sentry, Git).
- Forgejo 
  - storage: ensure `${STORAGE_PATH}/forgejo/data` and `${STORAGE_PATH}/forgejo/config` exist and are owned by UID/GID 1000.
  - Authentik OIDC: in Authentik, create an OIDC Provider + Application for Forgejo.
  - Authentik OIDC: set redirect URI to `https://forgejo.kosmos.local/user/oauth2/authentik/callback`.
  - Authentik OIDC: copy the Client ID, Client Secret, and the OpenID Connect discovery URL from Authentik.
  - Authentik OIDC: in Forgejo (admin user) go to Site Administration -> Authentication Sources -> Add Authentication Source.
  - Authentik OIDC: set Authentication type `OAuth2`, Authentication name `authentik`, OAuth2 provider `OpenID Connect`.
  - Authentik OIDC: set Client ID / Client Secret, OpenID Connect Auto Discovery URL, and Scopes `openid profile email`.
  - database: `make up` will initialize the Forgejo database and user in the shared Postgres. If you skipped `make up`, run `bash .infra/forgejo/init-forgejo-db.sh`.
- Nextcloud SSO (Social Login):
    - Install the "Social login" app in Nextcloud.
    - In Authentik, create an OIDC Provider + Application for Nextcloud.
    - Set the Authentik redirect URI to `https://kosmos.local/apps/sociallogin/custom_oidc/auth`.
    - In Nextcloud Admin -> Social login, add a Custom OpenID Connect provider:
        - Identifier: `authentik`
        - Name: `Kosmos SSO`
        - Client ID / Client Secret: from Authentik
        - Discovery URL / Issuer: the issuer URL from Authentik for the Nextcloud application
        - Scopes: `openid profile email`
- If you skip `make up`, run `make .init-db` to provision DB users and databases.
- Mailpit: Web UI at `https://mailpit.kosmos.local`, SMTP at `mailpit:1025` for internal services.
- Mailpit auth: UI uses `MAILPIT_UI_USER` / `MAILPIT_UI_PASSWORD`, SMTP uses `MAILPIT_SMTP_USER` / `MAILPIT_SMTP_PASSWORD`.
- Forgejo: Web UI at `https://forgejo.kosmos.local`. Email delivery is configured to use Mailpit with SMTP auth.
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
