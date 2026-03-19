# Architecture decision records

## 2026-03-20

- Valkey client credentials are app-scoped and must use `<APP>_VALKEY_*` naming (for example `WORDPRESS_VALKEY_USERNAME` and `WORDPRESS_VALKEY_PASSWORD`).
