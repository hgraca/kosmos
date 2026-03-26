# PROJECT SPECIFIC

Stack: PHP 8.4, Laravel, MariaDB, MongoDB

## MAKEFILE AUTHORITY

Lifecycle commands:

- `make up`: Boots up the whole development environment, meaning all docker containers necessary to run the application in development
- `make down`: Shuts down the development environment, meaning all docker containers necessary to run the application in development (it leaves running the containers that might be in use by other projects)

Never bypass the Makefile. Extend the Makefile if lifecycle changes are required.

## ENV variables

- All variables in .env.dist must 
  - be prefixed by the application they apply to
  - have a blank line between different application scope
  - be ordered alphabetically by their key
  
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
