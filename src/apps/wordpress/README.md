# WordPress App Module

This module provides the public marketing and CMS service.

- `k8s/`: WordPress deployment, ingress, and persistent storage.
- `tofu/`: reserved for app-scoped OpenTofu assets.
- `migration/`: reserved for migration and rollback notes.
- `bootstrap/`: WordPress bootstrap scripts used during apply.
- `artifacts/`: WordPress artifacts cached in git (WP-CLI, managed theme/plugin zips).

Apply behavior:

- Loads PHP runtime settings from `k8s` ConfigMap (`kosmos.ini`).
- Seeds WordPress content from `.ai/tmp/wordpress/bootstrap/seed-content` when running `make apply APP=wordpress`.
- Ensures WordPress artifacts exist in `src/apps/wordpress/artifacts/` before seed and only downloads missing files.
- Installs and activates managed theme `saas-software-technology` pinned to `0.8.8` from local artifacts.
- Installs and activates managed plugin `login-logout-menu` pinned to `1.5.2` from local artifacts.
- Installs and activates managed plugin `openid-connect-generic` pinned to `3.11.3` from local artifacts.

Artifact targets:

- `make artifacts`: download only missing artifacts (`APP=wordpress` supported).
- `make refresh-artifacts`: force refresh and re-download artifacts (`APP=wordpress` supported).
