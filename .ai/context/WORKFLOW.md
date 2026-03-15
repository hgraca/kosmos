# WORKFLOW

## CHANGE CONTROL

### MUST

* When you learn something new, or you are given a new rule to follow, add it to the MEMORY.md file
* Modify smallest possible surface
* Preserve service names
* Preserve networks
* Preserve volumes
* Preserve compose structure for non-migrated services
* Keep k3s/OpenTofu migration assets under `.k3s` with modular per-application boundaries
* Preserve reverse proxy integration
* Document manual setup steps  in the README.md
* When possible, reuse existing docker compose services, for example if a postgres db is needed by a service, it should use the existing db service
* When a temporary folder/location is needed, create it in `./no-vcs`, and remove it once it's not needed anymore

### MUST NOT

* Refactor unrelated systems
* Reformat entire files
* Add speculative improvements
* Remove persistent volumes
* Change existing files locations
* Rename docker compose services, networks nor volumes
* Create links in the root folder to files in the nested folders

## MAKEFILE AUTHORITY

Allowed commands:
* `make up`
* `make down`
* `make purge`
* `make test`
* During the k3s migration epic, `make` targets that manage `.k3s` plus `tofu`/`kubectl` when no equivalent Make target exists

Never bypass the Makefile when an equivalent target exists. Extend the Makefile if lifecycle changes are required.

## VALIDATION LOOP

After every modification:

1. Run `make test`.
   - For `k3s-migration`, run relevant tool-scoped e2e checks after each migrated tool and run full e2e suite at the end of the epic.
2. Evaluate health.
3. If failure:
   * Diagnose one failing component.
   * Apply minimal fix.
   * Repeat.

Maximum iterations: 100. If reached, abort, output a structured failure report, and stop editing.

When a task is finished, with all tests passing, 
commit the changes with the task title as the commit title
and the task description as the commit description

When you finish all given assignments, output a message stating
* you have finished,
* what tasks are done,
* what tasks are not done, and why
* how much time was spent on each task
* how much time it took in total

## HEALTH CRITERIA

Healthy system requires:
* All containers running
* Healthchecks passing
* No restart loops
* Reverse proxy responding
* TLS active
* No critical log errors
* DB reachable
* Cache reachable
* Identity provider reachable

## DETERMINISM

Services must:
* Use fixed image tags
* Define explicit networks
* Define explicit volumes
* Define explicit restart policy
* Define healthchecks

Compose must be idempotent.

## STOP CONDITION

Stop when:
* System stable
* Logs clean
* Healthchecks passing
* Endpoints reachable
