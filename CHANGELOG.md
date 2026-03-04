# Changelog

## 2026-03-04

### Epic 01 - WordPress marketing entrypoint and Nextcloud domain move
- Added a public marketing website entrypoint at `https://www.kosmos.local` served by WordPress through Traefik.
- Moved Nextcloud user entrypoint to `https://nextcloud.kosmos.local` while preserving authenticated product access behavior.
- Protected WordPress admin routes (`/wp-admin`, `/wp-login.php`) via Authentik while keeping public marketing pages unauthenticated.
- Added deterministic first-boot WordPress bootstrap for baseline theme/pages/navigation with persistence and idempotent reruns.
- Added migration/rollback and routing/auth/bootstrap validation coverage to the existing test workflow.
