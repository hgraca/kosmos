# PROJECT SPECIFIC

Stack: PHP 8.4, Laravel, MariaDB, MongoDB

## MAKEFILE AUTHORITY

Lifecycle commands:

- `make kup`: Boots up the whole development environment, meaning all docker containers necessary to run the application in development
- `make kdn`: Shuts down the development environment, meaning all docker containers necessary to run the application in development (it leaves running the containers that might be in use by other projects)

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
