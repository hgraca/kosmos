# PROJECT SPECIFIC

Stack: PHP 8.4, Laravel, MariaDB, MongoDB

## /etc/hosts

The `/etc/hosts` file is world writable in this environment — no `sudo` is required to append entries, 
and  you can use the symlink `.hosts` in the project root to change it.

## MAKEFILE AUTHORITY

Lifecycle commands:

- `make up`: Boots up the whole development environment, meaning all docker containers necessary to run the application in development
- `make down`: Shuts down the development environment, meaning all docker containers necessary to run the application in development (it leaves running the containers that might be in use by other projects)

Never bypass the Makefile. Extend the Makefile if lifecycle changes are required.

### Apply log-redirect pattern

Lifecycle scripts executed by `make apply` (e.g., CoreDNS hosts update, Authentik admin recovery, app seed scripts) must redirect all output (stdout + stderr) to `storage/logs/apply-<name>.log`. On success, no console output. On failure, print a single line pointing to the log file and exit 1. The established one-liner pattern is:

```makefile
if [ -x "path/to/script.sh" ]; then log_file="storage/logs/apply-<name>.log"; if ! path/to/script.sh >> "$$log_file" 2>&1; then printf "Description failed (check %s)\n" "$$log_file"; exit 1; fi; fi
```

- `>> "$$log_file"` appends (so multiple runs accumulate in the same log file).
- The outer `if [ -x ... ]` guard makes it a no-op when the script doesn't exist (e.g., an app isn't in the stack yet).
- The inner `if ! ... ; then ... fi` catches non-zero exit codes and reports the log path to the operator.

## ENV variables

- All variables in .env.dist must 
  - be prefixed by the application they apply to
  - have a blank line between different application scope
  - be ordered alphabetically by their key
- `AUTHENTIK_BOOTSTRAP_EMAIL` and all app-specific admin email variables (e.g., `WORDPRESS_ADMIN_EMAIL`) must use the same default value in `.env.dist` to enable automatic OIDC account linking
  
When we change .env.dist, we must copy it to .env

## K3s storage

- Stateful database workloads must persist data under the repository `storage/` folder.
- Persistent storage configuration must be declared in app-local Kubernetes manifests (`src/apps/<app>/k8s/storage.yaml`), not in platform shell scripts.

## Artifacts policy

- Any externally downloaded app artifact (plugins, templates, binaries, archives) must be stored in the corresponding app folder `src/apps/<app>/artifacts/`.
- Artifact download logic must reuse existing files and only download when the artifact is missing.
- The Makefile must provide a refresh target that force re-downloads artifacts when explicitly requested.
- Downloaded artifacts are part of the repository state and must be committed to git.

## Credentials reporting policy

- Every app added to the stack must have its operational credentials represented in `make creds` output.
- `make creds` must remain wired to the platform script `src/scripts/show-credentials.sh`.
- For each new app credential set, the consolidated script must implement secret-first with env-fallback reporting.
- Any new app onboarding that introduces credentials must extend `tests/Integration/platform/consolidated-credentials-target-test.sh` with coverage for the new credential rows.

## CoreDNS in-cluster DNS

- Pods cannot resolve `*.kosmos.local` hostnames natively — these exist only in the host `/etc/hosts`.
- `src/apps/coredns/scripts/set-coredns-hosts.sh` dynamically discovers all Ingress hostnames and the Traefik ClusterIP, then writes a `coredns-custom` ConfigMap in `kube-system` mapping every hostname to Traefik's ClusterIP.
- The ConfigMap key must be `kosmos.server` (a `*.server` key creates a separate CoreDNS server block). Never use `*.override` keys — they inject into the existing `.:53` block which already has a `hosts` plugin, causing a parse error.
- The script must run AFTER the app apply loop in `make apply` — Ingress resources must exist before hostname discovery.
- The generated server block must include `fallthrough` so unmatched queries reach upstream DNS.
- NetworkPolicy egress rules for any app that needs DNS must allow UDP+TCP port 53 to CoreDNS pods in `kube-system` (match both `k8s-app: kube-dns` and `app.kubernetes.io/name: coredns` labels).
- Adding a new app with an Ingress resource automatically gets CoreDNS coverage on the next `make apply` — no manual DNS configuration needed.
