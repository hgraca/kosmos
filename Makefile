# Mute all `make` specific output. Comment this out to get some debug information.
.SILENT:
MAKEFLAGS += --no-print-directory
SHELL=/bin/bash
EXEC_SHELL=/bin/bash
# if there is a file or folder with the name of the target, add to the phony list:
#.PHONY:
## SECONDEXPANSION is needed to be able to resolve `psr4: .docker-wrap-$$@` to `psr4: .docker-wrap-psr4`
#.SECONDEXPANSION:

# Load .env if it exists
ifneq (,$(wildcard .env))
	include .env
	export
endif

RUNTIME_ENV_FILE=$(STORAGE_PATH)/openbao/compose.runtime.env
BACKUP_ROOT=backups
BACKUP_ARTIFACT_EXTENSION=gz
K3S_ROOT=.k3s
K3S_PLATFORM_TOFU_DIR=$(K3S_ROOT)/platform/tofu
K3S_PLATFORM_K8S_DIR=$(K3S_ROOT)/platform/k8s
K3S_APP?=
K3S_APP_DIR=$(K3S_ROOT)/apps/$(K3S_APP)
K3S_APP_TOFU_DIR=$(K3S_APP_DIR)/tofu
K3S_APP_K8S_DIR=$(K3S_APP_DIR)/k8s
BACKUP_ALL_TOOLS=mariadb postgresql redis minio registry k3s traefik crowdsec vector ofelia openbao openbao-sso-launcher ip-reputation-filter mailpit nextcloud wordpress authentik forgejo coolify minio-sso-launcher
RESTORE_ALL_TOOLS=postgresql mariadb redis minio registry k3s crowdsec vector ofelia openbao openbao-sso-launcher ip-reputation-filter mailpit traefik authentik nextcloud wordpress forgejo coolify minio-sso-launcher

BACKUP_PREPARE = BACKUP_RUN_TIMESTAMP="$${BACKUP_TIMESTAMP:-$$(date -u +%Y%m%dT%H%M%SZ)}"; BACKUP_TARGET_DIR="$(CURDIR)/$(BACKUP_ROOT)/$$BACKUP_RUN_TIMESTAMP"; mkdir -p "$$BACKUP_TARGET_DIR"
RESTORE_REQUIRE_BACKUP_DIR = :
RESTORE_RESOLVE_BACKUP_DIR = if [ -n "$(BACKUP_DIR)" ]; then BACKUP_INPUT="$(BACKUP_DIR)"; else LATEST_BACKUP_NAME="$$(ls -1 "$(CURDIR)/$(BACKUP_ROOT)" 2>/dev/null | grep -E '^[0-9]{8}T[0-9]{6}Z$$' | sort | tail -n 1 || true)"; if [ -z "$$LATEST_BACKUP_NAME" ]; then echo "ERROR: No backup found under $(BACKUP_ROOT). Provide BACKUP_DIR=$(BACKUP_ROOT)/<timestamp>."; exit 1; fi; BACKUP_INPUT="$(BACKUP_ROOT)/$$LATEST_BACKUP_NAME"; echo "BACKUP_DIR not provided. Using latest backup: $$BACKUP_INPUT"; fi; if [[ "$$BACKUP_INPUT" = /* ]]; then BACKUP_PATH="$$BACKUP_INPUT"; else BACKUP_PATH="$(CURDIR)/$$BACKUP_INPUT"; fi; if [ ! -d "$$BACKUP_PATH" ]; then echo "ERROR: Backup directory does not exist: $$BACKUP_PATH"; exit 1; fi
RESTORE_REQUIRE_ARTIFACT = if [ ! -f "$$ARTIFACT_PATH" ]; then echo "ERROR: Missing backup artifact: $$ARTIFACT_PATH"; exit 1; fi; if [ ! -s "$$ARTIFACT_PATH" ]; then echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; exit 1; fi; if ! gzip -t "$$ARTIFACT_PATH" >/dev/null 2>&1; then echo "ERROR: Backup artifact is not a readable gzip file: $$ARTIFACT_PATH"; exit 1; fi

k3s-up:
	sudo systemctl start k3s && echo "K3s is up"

k3s-down:
	sudo systemctl stop k3s && echo "K3s is down"

k3s-platform-tofu-init:
	@if [ ! -d "$(K3S_PLATFORM_TOFU_DIR)" ]; then echo "ERROR: Missing OpenTofu platform directory: $(K3S_PLATFORM_TOFU_DIR)"; exit 1; fi
	tofu -chdir="$(K3S_PLATFORM_TOFU_DIR)" init

k3s-platform-tofu-plan:
	@if [ ! -d "$(K3S_PLATFORM_TOFU_DIR)" ]; then echo "ERROR: Missing OpenTofu platform directory: $(K3S_PLATFORM_TOFU_DIR)"; exit 1; fi
	tofu -chdir="$(K3S_PLATFORM_TOFU_DIR)" plan

k3s-platform-tofu-apply:
	@if [ ! -d "$(K3S_PLATFORM_TOFU_DIR)" ]; then echo "ERROR: Missing OpenTofu platform directory: $(K3S_PLATFORM_TOFU_DIR)"; exit 1; fi
	tofu -chdir="$(K3S_PLATFORM_TOFU_DIR)" apply

k3s-platform-tofu-destroy:
	@if [ ! -d "$(K3S_PLATFORM_TOFU_DIR)" ]; then echo "ERROR: Missing OpenTofu platform directory: $(K3S_PLATFORM_TOFU_DIR)"; exit 1; fi
	tofu -chdir="$(K3S_PLATFORM_TOFU_DIR)" destroy

k3s-platform-k8s-apply:
	@if [ ! -d "$(K3S_PLATFORM_K8S_DIR)" ]; then echo "ERROR: Missing platform k8s directory: $(K3S_PLATFORM_K8S_DIR)"; exit 1; fi
	kubectl apply -f "$(K3S_PLATFORM_K8S_DIR)"

k3s-platform-k8s-delete:
	@if [ ! -d "$(K3S_PLATFORM_K8S_DIR)" ]; then echo "ERROR: Missing platform k8s directory: $(K3S_PLATFORM_K8S_DIR)"; exit 1; fi
	kubectl delete -f "$(K3S_PLATFORM_K8S_DIR)"

k3s-app-tofu-init:
	@if [ -z "$(K3S_APP)" ]; then echo "ERROR: Set K3S_APP=<app>."; exit 1; fi
	@if [ ! -d "$(K3S_APP_TOFU_DIR)" ]; then echo "ERROR: Missing app OpenTofu directory: $(K3S_APP_TOFU_DIR)"; exit 1; fi
	tofu -chdir="$(K3S_APP_TOFU_DIR)" init

k3s-app-tofu-plan:
	@if [ -z "$(K3S_APP)" ]; then echo "ERROR: Set K3S_APP=<app>."; exit 1; fi
	@if [ ! -d "$(K3S_APP_TOFU_DIR)" ]; then echo "ERROR: Missing app OpenTofu directory: $(K3S_APP_TOFU_DIR)"; exit 1; fi
	tofu -chdir="$(K3S_APP_TOFU_DIR)" plan

k3s-app-tofu-apply:
	@if [ -z "$(K3S_APP)" ]; then echo "ERROR: Set K3S_APP=<app>."; exit 1; fi
	@if [ ! -d "$(K3S_APP_TOFU_DIR)" ]; then echo "ERROR: Missing app OpenTofu directory: $(K3S_APP_TOFU_DIR)"; exit 1; fi
	tofu -chdir="$(K3S_APP_TOFU_DIR)" apply

k3s-app-tofu-destroy:
	@if [ -z "$(K3S_APP)" ]; then echo "ERROR: Set K3S_APP=<app>."; exit 1; fi
	@if [ ! -d "$(K3S_APP_TOFU_DIR)" ]; then echo "ERROR: Missing app OpenTofu directory: $(K3S_APP_TOFU_DIR)"; exit 1; fi
	tofu -chdir="$(K3S_APP_TOFU_DIR)" destroy

k3s-app-k8s-apply:
	@if [ -z "$(K3S_APP)" ]; then echo "ERROR: Set K3S_APP=<app>."; exit 1; fi
	@if [ ! -d "$(K3S_APP_K8S_DIR)" ]; then echo "ERROR: Missing app k8s directory: $(K3S_APP_K8S_DIR)"; exit 1; fi
	kubectl apply -f "$(K3S_APP_K8S_DIR)"

k3s-app-k8s-delete:
	@if [ -z "$(K3S_APP)" ]; then echo "ERROR: Set K3S_APP=<app>."; exit 1; fi
	@if [ ! -d "$(K3S_APP_K8S_DIR)" ]; then echo "ERROR: Missing app k8s directory: $(K3S_APP_K8S_DIR)"; exit 1; fi
	kubectl delete -f "$(K3S_APP_K8S_DIR)"

night-agent:
	opencode run --agent build " \
    You are working autonomously. Read TASKS.no-vcs.md and implement tasks in order. \
    After each task: \
    	- create an e2e test to verify the task is correctly implemented \
    	- if the task has acceptance criteria, create a test for each acceptance criteria \
    	- run the project's tests and fix failures \
    When a task tests run pass, commit the changes with the task title as the commit title \
    and the task description as the commit description. \
    Repeat this until there are no more tasks."

epic:
	bash .ai/team/po_monitor.sh &
	opencode --agent Product_Owner > "Execute the workflow as described in .ai/team/TEAM_FLOW.md for the task described in EPIC.no-vcs.md"

rebuild: purge build

up:
	$(MAKE) build
	$(MAKE) open

build:
	$(MAKE) .init-hosts
	$(MAKE) .init-folders
	$(MAKE) .init-nextcloud-autoconfig
	$(MAKE) .init-nextcloud-config
	$(MAKE) .init-nextcloud-permissions
	$(MAKE) .init-wordpress-permissions
	$(MAKE) .init-local-certificates
	$(MAKE) .init-crowdsec-bouncer
	$(MAKE) .init-openbao-runtime-env
	$(MAKE) .init-coolify-runtime-env
	$(MAKE) .init-db
	@set -euo pipefail; \
		if [ -n "$(PROFILE)" ]; then \
			env -u CROWDSEC_BOUNCER_API_KEY docker compose --env-file .env --env-file $(RUNTIME_ENV_FILE) -f .infra/docker-compose.yml --profile "$(PROFILE)" up -d --wait --scale wordpress-bootstrap=0; \
		else \
			env -u CROWDSEC_BOUNCER_API_KEY docker compose --env-file .env --env-file $(RUNTIME_ENV_FILE) -f .infra/docker-compose.yml up -d --wait --scale wordpress-bootstrap=0; \
		fi
	$(MAKE) .init-k8s
	$(MAKE) .init-sso
	$(MAKE) .init-coolify-runtime-env
	$(MAKE) .init-wordpress-bootstrap
	$(MAKE) .init-coolify-user
	$(MAKE) .patch-coolify
	$(MAKE) .init-nextcloud-mail
	$(MAKE) .init-nextcloud-calendar
	$(MAKE) .init-nextcloud-office

open:
	xdg-open "https://kosmos.local"
	xdg-open "https://kosmos.local/wp-admin"
	xdg-open "http://authentik.kosmos.local"
	xdg-open "http://traefik.kosmos.local"
	@if [ -n "$${MAILPIT_UI_USER:-}" ] && [ -n "$${MAILPIT_UI_PASSWORD:-}" ]; then \
		xdg-open "https://$${MAILPIT_UI_USER}:$${MAILPIT_UI_PASSWORD}@mailpit.kosmos.local"; \
	else \
		xdg-open "https://mailpit.kosmos.local"; \
	fi
	sleep 3
	$(MAKE) show-sso-user

down:
	docker compose --env-file .env -f .infra/docker-compose.yml down --remove-orphans

purge:
	$(MAKE) .purge-k8s
	docker compose --env-file .env -f .infra/docker-compose.yml down -v --remove-orphans
	docker volume ls -q --filter label=com.docker.compose.project=kosmos | xargs -r docker volume rm -f
	docker run --rm -v ${STORAGE_PATH}:/storage alpine:3.20.3 sh -c 'rm -rf /storage/*'
	rm -rf ${CERTIFICATES_LOCATION}
	bash .infra/crowdsec/clear-crowdsec-bouncer-key.sh

test: date purge .test-compose .test-policy .test-secrets build .test-urls .test-nextcloud .test-wordpress .test-wordpress-migration-rollback .test-sso .test-k8s .test-backup-contract .test-e2e

date:
	date +"%Y-%m-%d-%H:%M:%S"

config:
	docker compose --env-file .env -f .infra/docker-compose.yml config

backup-all:
	@set -euo pipefail; \
		BACKUP_TIMESTAMP="$$(date -u +%Y%m%dT%H%M%SZ)"; \
		BACKUP_DIR="$(BACKUP_ROOT)/$$BACKUP_TIMESTAMP"; \
		for tool in $(BACKUP_ALL_TOOLS); do \
			echo "Running backup-$$tool..."; \
			if ! $(MAKE) "backup-$$tool" BACKUP_TIMESTAMP="$$BACKUP_TIMESTAMP"; then \
				echo "ERROR: backup-all failed at tool: $$tool"; \
				exit 1; \
			fi; \
		done; \
		MANIFEST_PATH="$$BACKUP_DIR/manifest.txt"; \
		printf 'timestamp=%s\n' "$$BACKUP_TIMESTAMP" > "$$MANIFEST_PATH"; \
		for artifact in $(foreach tool,$(BACKUP_ALL_TOOLS),$(tool).$(BACKUP_ARTIFACT_EXTENSION)); do \
			if [ ! -s "$$BACKUP_DIR/$$artifact" ]; then \
				echo "ERROR: Missing expected artifact: $$BACKUP_DIR/$$artifact"; \
				exit 1; \
			fi; \
			printf 'artifact=%s\n' "$$artifact" >> "$$MANIFEST_PATH"; \
		done; \
		echo "Full backup created at: $$BACKUP_DIR"

restore-all:
	@set -euo pipefail; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		MANIFEST_PATH="$$BACKUP_PATH/manifest.txt"; \
		if [ ! -f "$$MANIFEST_PATH" ]; then \
			echo "ERROR: Missing manifest: $$MANIFEST_PATH"; \
			exit 1; \
		fi; \
		for artifact in $(foreach tool,$(BACKUP_ALL_TOOLS),$(tool).$(BACKUP_ARTIFACT_EXTENSION)); do \
			if [ ! -s "$$BACKUP_PATH/$$artifact" ]; then \
				echo "ERROR: Missing expected artifact: $$BACKUP_PATH/$$artifact"; \
				exit 1; \
			fi; \
		done; \
		for tool in $(RESTORE_ALL_TOOLS); do \
			echo "Running restore-$$tool..."; \
			if ! $(MAKE) "restore-$$tool" BACKUP_DIR="$$BACKUP_PATH"; then \
				echo "ERROR: restore-all failed at tool: $$tool"; \
				exit 1; \
			fi; \
		done; \
		echo "Full restore completed from: $$BACKUP_PATH"

backup-wordpress:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		$(BACKUP_PREPARE); \
		DB_DUMP_PATH="$$BACKUP_TARGET_DIR/wordpress-db.sql"; \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/wordpress.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating WordPress DB dump..."; \
		docker compose --env-file .env -f .infra/docker-compose.yml exec -T mariadb sh -lc 'MYSQL_PWD="$$MYSQL_ROOT_PASSWORD" mariadb-dump --single-transaction --quick -u root "$$MYSQL_DATABASE"' > "$$DB_DUMP_PATH"; \
		if [ ! -s "$$DB_DUMP_PATH" ]; then \
			echo "ERROR: DB dump is empty: $$DB_DUMP_PATH"; \
			exit 1; \
		fi; \
		echo "Creating WordPress backup artifact..."; \
		docker run --rm -v "$(STORAGE_PATH)/wordpress/html:/wordpress_html:ro" -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'mkdir -p /payload/html && cp /backup/wordpress-db.sql /payload/wordpress-db.sql && cp -a /wordpress_html/. /payload/html/ && tar -C /payload -czf /backup/wordpress.$(BACKUP_ARTIFACT_EXTENSION) wordpress-db.sql html'; \
		rm -f "$$DB_DUMP_PATH"; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "WordPress backup created: $$ARTIFACT_PATH"

restore-wordpress:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/wordpress.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" wordpress-db.sql >/dev/null 2>&1; then \
			echo "ERROR: Missing wordpress-db.sql inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		if ! tar -tzf "$$ARTIFACT_PATH" html >/dev/null 2>&1; then \
			echo "ERROR: Missing html payload inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring WordPress files from $$ARTIFACT_PATH..."; \
		docker run --rm -v "$$BACKUP_PATH:/backup:ro" -v "$(STORAGE_PATH)/wordpress/html:/wordpress_html" alpine:3.20.3 sh -c 'rm -rf /wordpress_html/* /wordpress_html/.[!.]* /wordpress_html/..?* && tar -xzf /backup/wordpress.gz -C /wordpress_html --strip-components=1 html && chown -R 33:33 /wordpress_html'; \
		echo "Restoring WordPress database from $$ARTIFACT_PATH..."; \
		tar -xOzf "$$ARTIFACT_PATH" wordpress-db.sql | docker compose --env-file .env -f .infra/docker-compose.yml exec -T mariadb sh -lc 'MYSQL_PWD="$$MYSQL_ROOT_PASSWORD" mariadb -u root "$$MYSQL_DATABASE"'; \
		echo "WordPress restore completed from: $$BACKUP_PATH"

backup-mariadb:
	@set -euo pipefail; \
		$(BACKUP_PREPARE); \
		DB_DUMP_PATH="$$BACKUP_TARGET_DIR/mariadb.sql"; \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/mariadb.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating MariaDB backup dump..."; \
		docker compose --env-file .env -f .infra/docker-compose.yml exec -T mariadb sh -lc 'MYSQL_PWD="$$MYSQL_ROOT_PASSWORD" mariadb-dump --single-transaction --quick -u root --all-databases' > "$$DB_DUMP_PATH"; \
		if [ ! -s "$$DB_DUMP_PATH" ]; then \
			echo "ERROR: MariaDB dump is empty: $$DB_DUMP_PATH"; \
			exit 1; \
		fi; \
		docker run --rm -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /backup -czf /backup/mariadb.$(BACKUP_ARTIFACT_EXTENSION) mariadb.sql'; \
		rm -f "$$DB_DUMP_PATH"; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "MariaDB backup created: $$ARTIFACT_PATH"

restore-mariadb:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/mariadb.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" mariadb.sql >/dev/null 2>&1; then \
			echo "ERROR: Missing mariadb.sql inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring MariaDB from $$ARTIFACT_PATH..."; \
		tar -xOzf "$$ARTIFACT_PATH" mariadb.sql | docker compose --env-file .env -f .infra/docker-compose.yml exec -T mariadb sh -lc 'MYSQL_PWD="$$MYSQL_ROOT_PASSWORD" mariadb -u root'; \
		docker run --rm -v "$(STORAGE_PATH)/mariadb:/mariadb" alpine:3.20.3 sh -c 'chown -R 999:999 /mariadb'; \
		echo "MariaDB restore completed from: $$BACKUP_PATH"

backup-postgresql:
	@set -euo pipefail; \
		$(BACKUP_PREPARE); \
		DB_DUMP_PATH="$$BACKUP_TARGET_DIR/postgresql.sql"; \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/postgresql.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating PostgreSQL backup dump..."; \
		docker compose --env-file .env -f .infra/docker-compose.yml exec -T postgresql sh -lc 'PGPASSWORD="$$POSTGRES_PASSWORD" pg_dumpall -U "$$POSTGRES_USER"' > "$$DB_DUMP_PATH"; \
		if [ ! -s "$$DB_DUMP_PATH" ]; then \
			echo "ERROR: PostgreSQL dump is empty: $$DB_DUMP_PATH"; \
			exit 1; \
		fi; \
		docker run --rm -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /backup -czf /backup/postgresql.$(BACKUP_ARTIFACT_EXTENSION) postgresql.sql'; \
		rm -f "$$DB_DUMP_PATH"; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "PostgreSQL backup created: $$ARTIFACT_PATH"

restore-postgresql:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/postgresql.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" postgresql.sql >/dev/null 2>&1; then \
			echo "ERROR: Missing postgresql.sql inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring PostgreSQL from $$ARTIFACT_PATH..."; \
		tar -xOzf "$$ARTIFACT_PATH" postgresql.sql | docker compose --env-file .env -f .infra/docker-compose.yml exec -T postgresql sh -lc 'PGPASSWORD="$$POSTGRES_PASSWORD" psql -v ON_ERROR_STOP=1 -U "$$POSTGRES_USER" postgres'; \
		docker run --rm -v "$(STORAGE_PATH)/postgres:/postgres" alpine:3.20.3 sh -c 'chown -R 70:70 /postgres'; \
		echo "PostgreSQL restore completed from: $$BACKUP_PATH"

backup-redis:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		if [ ! -d "$(STORAGE_PATH)/redis" ]; then \
			echo "ERROR: Redis data directory does not exist: $(STORAGE_PATH)/redis"; \
			exit 1; \
		fi; \
		$(BACKUP_PREPARE); \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/redis.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating Redis backup artifact..."; \
		docker run --rm -v "$(STORAGE_PATH)/redis:/redis_data:ro" -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /redis_data -czf /backup/redis.$(BACKUP_ARTIFACT_EXTENSION) .'; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Redis backup created: $$ARTIFACT_PATH"

restore-redis:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/redis.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" >/dev/null 2>&1; then \
			echo "ERROR: Backup artifact is not a readable tar archive: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring Redis data from $$ARTIFACT_PATH..."; \
		docker run --rm -v "$$BACKUP_PATH:/backup:ro" -v "$(STORAGE_PATH)/redis:/redis_data" alpine:3.20.3 sh -c 'rm -rf /redis_data/* /redis_data/.[!.]* /redis_data/..?* && tar -C /redis_data -xzf /backup/redis.$(BACKUP_ARTIFACT_EXTENSION) && chown -R 999:1000 /redis_data'; \
		echo "Redis restore completed from: $$BACKUP_PATH"

backup-minio:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		if [ ! -d "$(STORAGE_PATH)/minio" ]; then \
			echo "ERROR: MinIO data directory does not exist: $(STORAGE_PATH)/minio"; \
			exit 1; \
		fi; \
		$(BACKUP_PREPARE); \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/minio.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating MinIO backup artifact..."; \
		docker run --rm -v "$(STORAGE_PATH)/minio:/minio_data:ro" -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /minio_data -czf /backup/minio.$(BACKUP_ARTIFACT_EXTENSION) .'; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "MinIO backup created: $$ARTIFACT_PATH"

restore-minio:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/minio.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" >/dev/null 2>&1; then \
			echo "ERROR: Backup artifact is not a readable tar archive: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring MinIO data from $$ARTIFACT_PATH..."; \
		docker run --rm -v "$$BACKUP_PATH:/backup:ro" -v "$(STORAGE_PATH)/minio:/minio_data" alpine:3.20.3 sh -c 'rm -rf /minio_data/* /minio_data/.[!.]* /minio_data/..?* && tar -C /minio_data -xzf /backup/minio.$(BACKUP_ARTIFACT_EXTENSION)'; \
		echo "MinIO restore completed from: $$BACKUP_PATH"

backup-registry:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		if [ ! -d "$(STORAGE_PATH)/registry" ]; then \
			echo "ERROR: Registry data directory does not exist: $(STORAGE_PATH)/registry"; \
			exit 1; \
		fi; \
		$(BACKUP_PREPARE); \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/registry.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating Registry backup artifact..."; \
		docker run --rm -v "$(STORAGE_PATH)/registry:/registry_data:ro" -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /registry_data -czf /backup/registry.$(BACKUP_ARTIFACT_EXTENSION) .'; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Registry backup created: $$ARTIFACT_PATH"

restore-registry:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/registry.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" >/dev/null 2>&1; then \
			echo "ERROR: Backup artifact is not a readable tar archive: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring Registry data from $$ARTIFACT_PATH..."; \
		docker run --rm -v "$$BACKUP_PATH:/backup:ro" -v "$(STORAGE_PATH)/registry:/registry_data" alpine:3.20.3 sh -c 'rm -rf /registry_data/* /registry_data/.[!.]* /registry_data/..?* && tar -C /registry_data -xzf /backup/registry.$(BACKUP_ARTIFACT_EXTENSION)'; \
		echo "Registry restore completed from: $$BACKUP_PATH"

backup-k3s:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		if [ ! -d "$(STORAGE_PATH)/k3s/kubeconfig" ]; then \
			echo "ERROR: k3s data directory does not exist: $(STORAGE_PATH)/k3s/kubeconfig"; \
			exit 1; \
		fi; \
		$(BACKUP_PREPARE); \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/k3s.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating k3s backup artifact..."; \
		docker run --rm -v "$(STORAGE_PATH)/k3s/kubeconfig:/k3s_data:ro" -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /k3s_data -czf /backup/k3s.$(BACKUP_ARTIFACT_EXTENSION) .'; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "k3s backup created: $$ARTIFACT_PATH"

restore-k3s:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/k3s.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" >/dev/null 2>&1; then \
			echo "ERROR: Backup artifact is not a readable tar archive: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring k3s data from $$ARTIFACT_PATH..."; \
		docker run --rm -v "$$BACKUP_PATH:/backup:ro" -v "$(STORAGE_PATH)/k3s/kubeconfig:/k3s_data" alpine:3.20.3 sh -c 'rm -rf /k3s_data/* /k3s_data/.[!.]* /k3s_data/..?* && tar -C /k3s_data -xzf /backup/k3s.$(BACKUP_ARTIFACT_EXTENSION)'; \
		echo "k3s restore completed from: $$BACKUP_PATH"

backup-traefik:
	@set -euo pipefail; \
		if [ ! -d "$(CURDIR)/.infra/traefik" ]; then \
			echo "ERROR: Traefik config directory does not exist: $(CURDIR)/.infra/traefik"; \
			exit 1; \
		fi; \
		$(BACKUP_PREPARE); \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/traefik.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating Traefik backup artifact..."; \
		docker run --rm -v "$(CURDIR)/.infra:/infra:ro" -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /infra -czf /backup/traefik.$(BACKUP_ARTIFACT_EXTENSION) traefik'; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Traefik backup created: $$ARTIFACT_PATH"

restore-traefik:
	@set -euo pipefail; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/traefik.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" traefik >/dev/null 2>&1; then \
			echo "ERROR: Missing traefik payload inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring Traefik config from $$ARTIFACT_PATH..."; \
		docker run --rm -v "$$BACKUP_PATH:/backup:ro" -v "$(CURDIR)/.infra:/infra" alpine:3.20.3 sh -c 'rm -rf /infra/traefik/* /infra/traefik/.[!.]* /infra/traefik/..?* && tar -xzf /backup/traefik.$(BACKUP_ARTIFACT_EXTENSION) -C /infra --strip-components=1 traefik'; \
		echo "Traefik restore completed from: $$BACKUP_PATH"

backup-crowdsec:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		if [ ! -d "$(STORAGE_PATH)/crowdsec" ]; then \
			echo "ERROR: CrowdSec storage directory does not exist: $(STORAGE_PATH)/crowdsec"; \
			exit 1; \
		fi; \
		$(BACKUP_PREPARE); \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/crowdsec.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating CrowdSec backup artifact..."; \
		docker run --rm -v "$(STORAGE_PATH):/storage:ro" -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /storage -czf /backup/crowdsec.$(BACKUP_ARTIFACT_EXTENSION) crowdsec'; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "CrowdSec backup created: $$ARTIFACT_PATH"

restore-crowdsec:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/crowdsec.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" crowdsec >/dev/null 2>&1; then \
			echo "ERROR: Missing crowdsec payload inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring CrowdSec data from $$ARTIFACT_PATH..."; \
		docker run --rm -v "$$BACKUP_PATH:/backup:ro" -v "$(STORAGE_PATH):/storage" alpine:3.20.3 sh -c 'rm -rf /storage/crowdsec/* /storage/crowdsec/.[!.]* /storage/crowdsec/..?* && tar -xzf /backup/crowdsec.$(BACKUP_ARTIFACT_EXTENSION) -C /storage --strip-components=1 crowdsec'; \
		echo "CrowdSec restore completed from: $$BACKUP_PATH"

backup-vector:
	@set -euo pipefail; \
		if [ ! -d "$(CURDIR)/.infra/vector" ]; then \
			echo "ERROR: Vector config directory does not exist: $(CURDIR)/.infra/vector"; \
			exit 1; \
		fi; \
		$(BACKUP_PREPARE); \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/vector.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating Vector backup artifact..."; \
		docker run --rm -v "$(CURDIR)/.infra:/infra:ro" -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /infra -czf /backup/vector.$(BACKUP_ARTIFACT_EXTENSION) vector'; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Vector backup created: $$ARTIFACT_PATH"

restore-vector:
	@set -euo pipefail; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/vector.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" vector >/dev/null 2>&1; then \
			echo "ERROR: Missing vector payload inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring Vector config from $$ARTIFACT_PATH..."; \
		docker run --rm -v "$$BACKUP_PATH:/backup:ro" -v "$(CURDIR)/.infra:/infra" alpine:3.20.3 sh -c 'rm -rf /infra/vector/* /infra/vector/.[!.]* /infra/vector/..?* && tar -xzf /backup/vector.$(BACKUP_ARTIFACT_EXTENSION) -C /infra --strip-components=1 vector'; \
		echo "Vector restore completed from: $$BACKUP_PATH"

backup-ofelia:
	@set -euo pipefail; \
		$(BACKUP_PREPARE); \
		METADATA_PATH="$$BACKUP_TARGET_DIR/ofelia.txt"; \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/ofelia.$(BACKUP_ARTIFACT_EXTENSION)"; \
		printf 'service=ofelia\nstate=stateless\n' > "$$METADATA_PATH"; \
		docker run --rm -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /backup -czf /backup/ofelia.$(BACKUP_ARTIFACT_EXTENSION) ofelia.txt'; \
		rm -f "$$METADATA_PATH"; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Ofelia backup created: $$ARTIFACT_PATH"

restore-ofelia:
	@set -euo pipefail; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/ofelia.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" ofelia.txt >/dev/null 2>&1; then \
			echo "ERROR: Missing ofelia metadata inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Ofelia restore validation completed from: $$BACKUP_PATH"

backup-openbao:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		if [ ! -d "$(STORAGE_PATH)/openbao" ]; then \
			echo "ERROR: OpenBao storage directory does not exist: $(STORAGE_PATH)/openbao"; \
			exit 1; \
		fi; \
		$(BACKUP_PREPARE); \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/openbao.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating OpenBao backup artifact..."; \
		docker run --rm -v "$(STORAGE_PATH):/storage:ro" -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /storage -czf /backup/openbao.$(BACKUP_ARTIFACT_EXTENSION) openbao'; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "OpenBao backup created: $$ARTIFACT_PATH"

restore-openbao:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/openbao.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" openbao >/dev/null 2>&1; then \
			echo "ERROR: Missing openbao payload inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring OpenBao data from $$ARTIFACT_PATH..."; \
		docker run --rm -v "$$BACKUP_PATH:/backup:ro" -v "$(STORAGE_PATH):/storage" alpine:3.20.3 sh -c 'rm -rf /storage/openbao/* /storage/openbao/.[!.]* /storage/openbao/..?* && tar -xzf /backup/openbao.$(BACKUP_ARTIFACT_EXTENSION) -C /storage --strip-components=1 openbao'; \
		echo "OpenBao restore completed from: $$BACKUP_PATH"

backup-openbao-sso-launcher:
	@set -euo pipefail; \
		if [ ! -f "$(CURDIR)/.infra/openbao/openbao-sso-launcher.py" ]; then \
			echo "ERROR: OpenBao SSO launcher file does not exist: $(CURDIR)/.infra/openbao/openbao-sso-launcher.py"; \
			exit 1; \
		fi; \
		$(BACKUP_PREPARE); \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/openbao-sso-launcher.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating OpenBao SSO launcher backup artifact..."; \
		docker run --rm -v "$(CURDIR)/.infra/openbao:/openbao:ro" -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /openbao -czf /backup/openbao-sso-launcher.$(BACKUP_ARTIFACT_EXTENSION) openbao-sso-launcher.py'; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "OpenBao SSO launcher backup created: $$ARTIFACT_PATH"

restore-openbao-sso-launcher:
	@set -euo pipefail; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/openbao-sso-launcher.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" openbao-sso-launcher.py >/dev/null 2>&1; then \
			echo "ERROR: Missing openbao-sso-launcher.py inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring OpenBao SSO launcher from $$ARTIFACT_PATH..."; \
		docker run --rm -v "$$BACKUP_PATH:/backup:ro" -v "$(CURDIR)/.infra/openbao:/openbao" alpine:3.20.3 sh -c 'tar -xzf /backup/openbao-sso-launcher.$(BACKUP_ARTIFACT_EXTENSION) -C /openbao openbao-sso-launcher.py'; \
		echo "OpenBao SSO launcher restore completed from: $$BACKUP_PATH"

backup-ip-reputation-filter:
	@set -euo pipefail; \
		if [ ! -d "$(CURDIR)/.infra/blocklist" ]; then \
			echo "ERROR: IP reputation filter directory does not exist: $(CURDIR)/.infra/blocklist"; \
			exit 1; \
		fi; \
		$(BACKUP_PREPARE); \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/ip-reputation-filter.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating IP reputation filter backup artifact..."; \
		docker run --rm -v "$(CURDIR)/.infra:/infra:ro" -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /infra -czf /backup/ip-reputation-filter.$(BACKUP_ARTIFACT_EXTENSION) blocklist'; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "IP reputation filter backup created: $$ARTIFACT_PATH"

restore-ip-reputation-filter:
	@set -euo pipefail; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/ip-reputation-filter.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" blocklist >/dev/null 2>&1; then \
			echo "ERROR: Missing blocklist payload inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring IP reputation filter data from $$ARTIFACT_PATH..."; \
		docker run --rm -v "$$BACKUP_PATH:/backup:ro" -v "$(CURDIR)/.infra:/infra" alpine:3.20.3 sh -c 'rm -rf /infra/blocklist/* /infra/blocklist/.[!.]* /infra/blocklist/..?* && tar -xzf /backup/ip-reputation-filter.$(BACKUP_ARTIFACT_EXTENSION) -C /infra --strip-components=1 blocklist'; \
		echo "IP reputation filter restore completed from: $$BACKUP_PATH"

backup-mailpit:
	@set -euo pipefail; \
		$(BACKUP_PREPARE); \
		METADATA_PATH="$$BACKUP_TARGET_DIR/mailpit.txt"; \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/mailpit.$(BACKUP_ARTIFACT_EXTENSION)"; \
		printf 'service=mailpit\nstate=stateless\n' > "$$METADATA_PATH"; \
		docker run --rm -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /backup -czf /backup/mailpit.$(BACKUP_ARTIFACT_EXTENSION) mailpit.txt'; \
		rm -f "$$METADATA_PATH"; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Mailpit backup created: $$ARTIFACT_PATH"

restore-mailpit:
	@set -euo pipefail; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/mailpit.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" mailpit.txt >/dev/null 2>&1; then \
			echo "ERROR: Missing mailpit metadata inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Mailpit restore validation completed from: $$BACKUP_PATH"

backup-nextcloud:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		if [ ! -d "$(STORAGE_PATH)/nextcloud" ]; then \
			echo "ERROR: Nextcloud storage directory does not exist: $(STORAGE_PATH)/nextcloud"; \
			exit 1; \
		fi; \
		$(BACKUP_PREPARE); \
		DB_DUMP_PATH="$$BACKUP_TARGET_DIR/nextcloud.sql"; \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/nextcloud.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating Nextcloud database dump..."; \
		docker compose --env-file .env -f .infra/docker-compose.yml exec -T postgresql sh -lc 'PGPASSWORD="$$POSTGRES_PASSWORD" pg_dump -U "$$POSTGRES_USER" "$(NEXTCLOUD_DB)"' > "$$DB_DUMP_PATH"; \
		if [ ! -s "$$DB_DUMP_PATH" ]; then \
			echo "ERROR: Nextcloud database dump is empty: $$DB_DUMP_PATH"; \
			exit 1; \
		fi; \
		echo "Creating Nextcloud backup artifact..."; \
		docker run --rm -v "$(STORAGE_PATH):/storage:ro" -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'mkdir -p /payload/nextcloud && cp /backup/nextcloud.sql /payload/nextcloud.sql && cp -a /storage/nextcloud/. /payload/nextcloud/ && tar -C /payload -czf /backup/nextcloud.$(BACKUP_ARTIFACT_EXTENSION) nextcloud.sql nextcloud'; \
		rm -f "$$DB_DUMP_PATH"; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Nextcloud backup created: $$ARTIFACT_PATH"

restore-nextcloud:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/nextcloud.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" nextcloud.sql >/dev/null 2>&1; then \
			echo "ERROR: Missing nextcloud.sql inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		if ! tar -tzf "$$ARTIFACT_PATH" nextcloud >/dev/null 2>&1; then \
			echo "ERROR: Missing nextcloud payload inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring Nextcloud files from $$ARTIFACT_PATH..."; \
		docker run --rm -v "$$BACKUP_PATH:/backup:ro" -v "$(STORAGE_PATH):/storage" alpine:3.20.3 sh -c 'rm -rf /storage/nextcloud/* /storage/nextcloud/.[!.]* /storage/nextcloud/..?* && tar -xzf /backup/nextcloud.$(BACKUP_ARTIFACT_EXTENSION) -C /storage --strip-components=1 nextcloud && chown -R 33:33 /storage/nextcloud'; \
		echo "Restoring Nextcloud database from $$ARTIFACT_PATH..."; \
		tar -xOzf "$$ARTIFACT_PATH" nextcloud.sql | docker compose --env-file .env -f .infra/docker-compose.yml exec -T postgresql sh -lc 'PGPASSWORD="$$POSTGRES_PASSWORD" psql -v ON_ERROR_STOP=1 -U "$$POSTGRES_USER" "$(NEXTCLOUD_DB)"'; \
		echo "Nextcloud restore completed from: $$BACKUP_PATH"

backup-authentik:
	@set -euo pipefail; \
		$(BACKUP_PREPARE); \
		DB_DUMP_PATH="$$BACKUP_TARGET_DIR/authentik.sql"; \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/authentik.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating Authentik database dump..."; \
		docker compose --env-file .env -f .infra/docker-compose.yml exec -T postgresql sh -lc 'PGPASSWORD="$$POSTGRES_PASSWORD" pg_dump -U "$$POSTGRES_USER" "$(AUTHENTIK_DB)"' > "$$DB_DUMP_PATH"; \
		if [ ! -s "$$DB_DUMP_PATH" ]; then \
			echo "ERROR: Authentik database dump is empty: $$DB_DUMP_PATH"; \
			exit 1; \
		fi; \
		docker run --rm -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /backup -czf /backup/authentik.$(BACKUP_ARTIFACT_EXTENSION) authentik.sql'; \
		rm -f "$$DB_DUMP_PATH"; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Authentik backup created: $$ARTIFACT_PATH"

restore-authentik:
	@set -euo pipefail; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/authentik.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" authentik.sql >/dev/null 2>&1; then \
			echo "ERROR: Missing authentik.sql inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring Authentik database from $$ARTIFACT_PATH..."; \
		tar -xOzf "$$ARTIFACT_PATH" authentik.sql | docker compose --env-file .env -f .infra/docker-compose.yml exec -T postgresql sh -lc 'PGPASSWORD="$$POSTGRES_PASSWORD" psql -v ON_ERROR_STOP=1 -U "$$POSTGRES_USER" "$(AUTHENTIK_DB)"'; \
		echo "Authentik restore completed from: $$BACKUP_PATH"

backup-forgejo:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		if [ ! -d "$(STORAGE_PATH)/forgejo" ]; then \
			echo "ERROR: Forgejo storage directory does not exist: $(STORAGE_PATH)/forgejo"; \
			exit 1; \
		fi; \
		$(BACKUP_PREPARE); \
		DB_DUMP_PATH="$$BACKUP_TARGET_DIR/forgejo.sql"; \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/forgejo.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating Forgejo database dump..."; \
		docker compose --env-file .env -f .infra/docker-compose.yml exec -T postgresql sh -lc 'PGPASSWORD="$$POSTGRES_PASSWORD" pg_dump -U "$$POSTGRES_USER" "$(FORGEJO_DB)"' > "$$DB_DUMP_PATH"; \
		if [ ! -s "$$DB_DUMP_PATH" ]; then \
			echo "ERROR: Forgejo database dump is empty: $$DB_DUMP_PATH"; \
			exit 1; \
		fi; \
		echo "Creating Forgejo backup artifact..."; \
		docker run --rm -v "$(STORAGE_PATH):/storage:ro" -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'mkdir -p /payload/forgejo && cp /backup/forgejo.sql /payload/forgejo.sql && cp -a /storage/forgejo/. /payload/forgejo/ && tar -C /payload -czf /backup/forgejo.$(BACKUP_ARTIFACT_EXTENSION) forgejo.sql forgejo'; \
		rm -f "$$DB_DUMP_PATH"; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Forgejo backup created: $$ARTIFACT_PATH"

restore-forgejo:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/forgejo.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" forgejo.sql >/dev/null 2>&1; then \
			echo "ERROR: Missing forgejo.sql inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		if ! tar -tzf "$$ARTIFACT_PATH" forgejo >/dev/null 2>&1; then \
			echo "ERROR: Missing forgejo payload inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring Forgejo files from $$ARTIFACT_PATH..."; \
		docker run --rm -v "$$BACKUP_PATH:/backup:ro" -v "$(STORAGE_PATH):/storage" alpine:3.20.3 sh -c 'rm -rf /storage/forgejo/* /storage/forgejo/.[!.]* /storage/forgejo/..?* && tar -xzf /backup/forgejo.$(BACKUP_ARTIFACT_EXTENSION) -C /storage --strip-components=1 forgejo && chown -R ${UID:-1000}:${GID:-1000} /storage/forgejo'; \
		echo "Restoring Forgejo database from $$ARTIFACT_PATH..."; \
		tar -xOzf "$$ARTIFACT_PATH" forgejo.sql | docker compose --env-file .env -f .infra/docker-compose.yml exec -T postgresql sh -lc 'PGPASSWORD="$$POSTGRES_PASSWORD" psql -v ON_ERROR_STOP=1 -U "$$POSTGRES_USER" "$(FORGEJO_DB)"'; \
		echo "Forgejo restore completed from: $$BACKUP_PATH"

backup-coolify:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		if [ ! -d "$(STORAGE_PATH)/coolify" ]; then \
			echo "ERROR: Coolify storage directory does not exist: $(STORAGE_PATH)/coolify"; \
			exit 1; \
		fi; \
		$(BACKUP_PREPARE); \
		DB_DUMP_PATH="$$BACKUP_TARGET_DIR/coolify.sql"; \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/coolify.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating Coolify database dump..."; \
		docker compose --env-file .env -f .infra/docker-compose.yml exec -T postgresql sh -lc 'PGPASSWORD="$$POSTGRES_PASSWORD" pg_dump -U "$$POSTGRES_USER" "$(COOLIFY_DB)"' > "$$DB_DUMP_PATH"; \
		if [ ! -s "$$DB_DUMP_PATH" ]; then \
			echo "ERROR: Coolify database dump is empty: $$DB_DUMP_PATH"; \
			exit 1; \
		fi; \
		echo "Creating Coolify backup artifact..."; \
		docker run --rm -v "$(STORAGE_PATH):/storage:ro" -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'mkdir -p /payload/coolify && cp /backup/coolify.sql /payload/coolify.sql && cp -a /storage/coolify/. /payload/coolify/ && tar -C /payload -czf /backup/coolify.$(BACKUP_ARTIFACT_EXTENSION) coolify.sql coolify'; \
		rm -f "$$DB_DUMP_PATH"; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Coolify backup created: $$ARTIFACT_PATH"

restore-coolify:
	@set -euo pipefail; \
		if [ -z "$(STORAGE_PATH)" ]; then \
			echo "ERROR: STORAGE_PATH is not set."; \
			exit 1; \
		fi; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/coolify.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" coolify.sql >/dev/null 2>&1; then \
			echo "ERROR: Missing coolify.sql inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		if ! tar -tzf "$$ARTIFACT_PATH" coolify >/dev/null 2>&1; then \
			echo "ERROR: Missing coolify payload inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring Coolify files from $$ARTIFACT_PATH..."; \
		docker run --rm -v "$$BACKUP_PATH:/backup:ro" -v "$(STORAGE_PATH):/storage" alpine:3.20.3 sh -c 'rm -rf /storage/coolify/* /storage/coolify/.[!.]* /storage/coolify/..?* && tar -xzf /backup/coolify.$(BACKUP_ARTIFACT_EXTENSION) -C /storage --strip-components=1 coolify && chown -R 9999:9999 /storage/coolify'; \
		echo "Restoring Coolify database from $$ARTIFACT_PATH..."; \
		tar -xOzf "$$ARTIFACT_PATH" coolify.sql | docker compose --env-file .env -f .infra/docker-compose.yml exec -T postgresql sh -lc 'PGPASSWORD="$$POSTGRES_PASSWORD" psql -v ON_ERROR_STOP=1 -U "$$POSTGRES_USER" "$(COOLIFY_DB)"'; \
		echo "Coolify restore completed from: $$BACKUP_PATH"

backup-minio-sso-launcher:
	@set -euo pipefail; \
		if [ ! -f "$(CURDIR)/.infra/minio/minio-sso-launcher.py" ]; then \
			echo "ERROR: MinIO SSO launcher file does not exist: $(CURDIR)/.infra/minio/minio-sso-launcher.py"; \
			exit 1; \
		fi; \
		$(BACKUP_PREPARE); \
		ARTIFACT_PATH="$$BACKUP_TARGET_DIR/minio-sso-launcher.$(BACKUP_ARTIFACT_EXTENSION)"; \
		echo "Creating MinIO SSO launcher backup artifact..."; \
		docker run --rm -v "$(CURDIR)/.infra/minio:/minio:ro" -v "$$BACKUP_TARGET_DIR:/backup" alpine:3.20.3 sh -c 'tar -C /minio -czf /backup/minio-sso-launcher.$(BACKUP_ARTIFACT_EXTENSION) minio-sso-launcher.py'; \
		if [ ! -s "$$ARTIFACT_PATH" ]; then \
			echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "MinIO SSO launcher backup created: $$ARTIFACT_PATH"

restore-minio-sso-launcher:
	@set -euo pipefail; \
		$(RESTORE_REQUIRE_BACKUP_DIR); \
		$(RESTORE_RESOLVE_BACKUP_DIR); \
		ARTIFACT_PATH="$$BACKUP_PATH/minio-sso-launcher.$(BACKUP_ARTIFACT_EXTENSION)"; \
		$(RESTORE_REQUIRE_ARTIFACT); \
		if ! tar -tzf "$$ARTIFACT_PATH" minio-sso-launcher.py >/dev/null 2>&1; then \
			echo "ERROR: Missing minio-sso-launcher.py inside artifact: $$ARTIFACT_PATH"; \
			exit 1; \
		fi; \
		echo "Restoring MinIO SSO launcher from $$ARTIFACT_PATH..."; \
		docker run --rm -v "$$BACKUP_PATH:/backup:ro" -v "$(CURDIR)/.infra/minio:/minio" alpine:3.20.3 sh -c 'tar -xzf /backup/minio-sso-launcher.$(BACKUP_ARTIFACT_EXTENSION) -C /minio minio-sso-launcher.py'; \
		echo "MinIO SSO launcher restore completed from: $$BACKUP_PATH"

show-sso-user:
	@set -euo pipefail; \
		if [ -z "$${KOSMOS_SSO_USER:-}" ]; then \
			echo "KOSMOS_SSO_USER is not set in .env"; \
			exit 1; \
		fi; \
		echo "Default SSO user: $${KOSMOS_SSO_USER}"; \
		if [ -n "$${KOSMOS_SSO_EMAIL:-}" ]; then \
			echo "Default SSO email: $${KOSMOS_SSO_EMAIL}"; \
		fi; \
		if [ -n "$${KOSMOS_SSO_PASSWORD:-}" ]; then \
			echo "Default SSO email: $${KOSMOS_SSO_PASSWORD}"; \
		fi

########################################################################################################################
# Hidden
#
.init-openbao-runtime-env:
	@mkdir -p $(STORAGE_PATH)/openbao
	@if [ ! -f $(RUNTIME_ENV_FILE) ]; then \
		touch $(RUNTIME_ENV_FILE); \
		chmod 600 $(RUNTIME_ENV_FILE) || true; \
	fi

.init-coolify-runtime-env:
	@set -euo pipefail; \
		if ! grep -q '^COOLIFY_APP_ID=' $(RUNTIME_ENV_FILE); then echo "COOLIFY_APP_ID=coolify" >> $(RUNTIME_ENV_FILE); fi; \
		if ! grep -q '^COOLIFY_APP_KEY=' $(RUNTIME_ENV_FILE); then echo "COOLIFY_APP_KEY=base64:$$(openssl rand -base64 32)" >> $(RUNTIME_ENV_FILE); fi; \
		if ! grep -q '^COOLIFY_PUSHER_APP_ID=' $(RUNTIME_ENV_FILE); then echo "COOLIFY_PUSHER_APP_ID=coolify" >> $(RUNTIME_ENV_FILE); fi; \
		if ! grep -q '^COOLIFY_PUSHER_APP_KEY=' $(RUNTIME_ENV_FILE); then echo "COOLIFY_PUSHER_APP_KEY=$$(openssl rand -hex 16)" >> $(RUNTIME_ENV_FILE); fi; \
		if ! grep -q '^COOLIFY_PUSHER_APP_SECRET=' $(RUNTIME_ENV_FILE); then echo "COOLIFY_PUSHER_APP_SECRET=$$(openssl rand -hex 32)" >> $(RUNTIME_ENV_FILE); fi; \
		if ! grep -q '^COOLIFY_TRUSTED_HEADER_AUTH_ENABLED=' $(RUNTIME_ENV_FILE); then echo "COOLIFY_TRUSTED_HEADER_AUTH_ENABLED=true" >> $(RUNTIME_ENV_FILE); fi; \
		if ! grep -q '^COOLIFY_ROOT_USERNAME=' $(RUNTIME_ENV_FILE); then echo "COOLIFY_ROOT_USERNAME=$${KOSMOS_SSO_USER:-admin}" >> $(RUNTIME_ENV_FILE); fi; \
		if ! grep -q '^COOLIFY_ROOT_USER_EMAIL=' $(RUNTIME_ENV_FILE); then echo "COOLIFY_ROOT_USER_EMAIL=$${KOSMOS_SSO_EMAIL:-admin@kosmos.local}" >> $(RUNTIME_ENV_FILE); fi; \
		if ! grep -q '^COOLIFY_ROOT_USER_PASSWORD=' $(RUNTIME_ENV_FILE); then echo "COOLIFY_ROOT_USER_PASSWORD=$${KOSMOS_SSO_PASSWORD:-CoolifyAdmin1!}" >> $(RUNTIME_ENV_FILE); fi

.patch-coolify:
	bash .infra/coolify/apply-coolify-patch.sh

.init-coolify-user:
	bash .infra/coolify/bootstrap-coolify.sh

.init-hosts: ## Set up project services in hosts file
	echo -e "\n\n====== Ensure the project hosts are in the hosts file ====== \n"
	@grep -qxF '127.0.0.2    localhost2' /etc/hosts || echo '127.0.0.2    localhost2' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    kosmos.local' /etc/hosts || echo '127.0.0.2    kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    nextcloud.kosmos.local' /etc/hosts || echo '127.0.0.2    nextcloud.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    www.kosmos.local' /etc/hosts || echo '127.0.0.2    www.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    traefik.kosmos.local' /etc/hosts || echo '127.0.0.2    traefik.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    authentik.kosmos.local' /etc/hosts || echo '127.0.0.2    authentik.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    openbao.kosmos.local' /etc/hosts || echo '127.0.0.2    openbao.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    minio.kosmos.local' /etc/hosts || echo '127.0.0.2    minio.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    minio-api.kosmos.local' /etc/hosts || echo '127.0.0.2    minio-api.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    forgejo.kosmos.local' /etc/hosts || echo '127.0.0.2    forgejo.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    coolify.kosmos.local' /etc/hosts || echo '127.0.0.2    coolify.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    mailpit.kosmos.local' /etc/hosts || echo '127.0.0.2    mailpit.kosmos.local' | tee -a /etc/hosts > /dev/null
	echo -e "Done! \n"

.init-folders:
	mkdir -p $(STORAGE_PATH)/nextcloud/html
	mkdir -p $(STORAGE_PATH)/nextcloud/config
	mkdir -p $(STORAGE_PATH)/nextcloud/apps
	mkdir -p $(STORAGE_PATH)/nextcloud/data
	mkdir -p $(STORAGE_PATH)/wordpress/html
	mkdir -p $(STORAGE_PATH)/wordpress/db
	mkdir -p $(STORAGE_PATH)/mariadb

	mkdir -p $(STORAGE_PATH)/forgejo/data
	mkdir -p $(STORAGE_PATH)/forgejo/app_ini
	mkdir -p $(STORAGE_PATH)/forgejo/config

	mkdir -p $(STORAGE_PATH)/coolify/ssh
	mkdir -p $(STORAGE_PATH)/coolify/applications
	mkdir -p $(STORAGE_PATH)/coolify/databases
	mkdir -p $(STORAGE_PATH)/coolify/services
	mkdir -p $(STORAGE_PATH)/coolify/backups
	docker run --rm -v $(STORAGE_PATH)/coolify:/coolify alpine:3.20.3 sh -c 'chown -R 9999:9999 /coolify'

	mkdir -p $(STORAGE_PATH)/registry

	mkdir -p $(STORAGE_PATH)/k3s/kubeconfig

	mkdir -p $(STORAGE_PATH)/postgres

	mkdir -p $(STORAGE_PATH)/redis

	mkdir -p $(STORAGE_PATH)/minio

	mkdir -p $(STORAGE_PATH)/openbao/data

	mkdir -p $(STORAGE_PATH)/crowdsec/data
	mkdir -p $(STORAGE_PATH)/crowdsec/config

	mkdir -p $(STORAGE_PATH)/logs
	mkdir -p $(CERTIFICATES_LOCATION)

.init-nextcloud-autoconfig:
	docker run --rm \
		-v $(PWD)/.infra/nextcloud/autoconfig.php:/source/autoconfig.php:ro \
		-v $(STORAGE_PATH)/nextcloud/config:/target \
		alpine:3.20.3 sh -c 'cp /source/autoconfig.php /target/autoconfig.php'

.init-nextcloud-config:
	docker run --rm \
		-v $(PWD)/.infra/nextcloud/kosmos.config.php:/source/kosmos.config.php:ro \
		-v $(STORAGE_PATH)/nextcloud/config:/target \
		alpine:3.20.3 sh -c 'cp /source/kosmos.config.php /target/kosmos.config.php'

.init-nextcloud-permissions:
	docker run --rm -v $(STORAGE_PATH)/nextcloud:/nextcloud alpine:3.20.3 \
		sh -c 'chown -R 33:33 /nextcloud/html /nextcloud/config /nextcloud/apps /nextcloud/data'
	docker run --rm -v $(STORAGE_PATH)/wordpress:/wordpress alpine:3.20.3 \
		sh -c 'chown -R 999:999 /wordpress/db'
	docker run --rm -v $(STORAGE_PATH)/mariadb:/mariadb alpine:3.20.3 \
		sh -c 'chown -R 999:999 /mariadb'

.init-wordpress-permissions:
	docker run --rm -v $(STORAGE_PATH)/wordpress:/wordpress alpine:3.20.3 \
		sh -c 'chown -R 33:33 /wordpress/html'

.init-local-certificates:  ## Generate local certificates
	if [ ! -f ${CERTIFICATES_LOCATION}/wildcard.local.pem ] || [ ! -f ${CERTIFICATES_LOCATION}/wildcard.local.key.pem ]; then \
		echo "Certificates missing, will create them at: ${CERTIFICATES_LOCATION}"; \
		mkdir -p ${CERTIFICATES_LOCATION}; \
		mkcert \
			-cert-file ${CERTIFICATES_LOCATION}/wildcard.local.pem \
			-key-file ${CERTIFICATES_LOCATION}/wildcard.local.key.pem \
			"kosmos.local" "*.kosmos.local"; \
		echo "Certificates created at: ${CERTIFICATES_LOCATION}"; \
	else \
		echo "Certificates already exist at: ${CERTIFICATES_LOCATION}"; \
	fi

.init-crowdsec-bouncer:  ## Generate CrowdSec bouncer API key if missing
	bash .infra/crowdsec/generate-crowdsec-bouncer-key.sh

.init-db:
	$(MAKE) .init-db-nextcloud
	$(MAKE) .init-db-authentik
	$(MAKE) .init-db-openbao
	$(MAKE) .init-db-forgejo
	$(MAKE) .init-db-coolify

.init-db-forgejo:  ## Create DBs/users for forgejo if missing
	bash .infra/forgejo/init-forgejo-db.sh

.init-db-coolify:  ## Create DBs/users for coolify if missing
	bash .infra/coolify/init-coolify-db.sh

.init-k8s:
	bash .infra/k8s/bootstrap.sh

.init-wordpress-bootstrap:
	@bash .infra/wordpress/init-wordpress-bootstrap-k3s.sh

.purge-k8s:
	@docker run --rm -e DOCKER_HOST=unix:///var/run/docker.sock -v /var/run/docker.sock:/var/run/docker.sock ghcr.io/k3d-io/k3d@sha256:1b65ac8f10952b43643f795a13a41be8222f465d1b7108e2594c57bdd514c09b k3d cluster delete kosmos-local >/dev/null 2>&1 || true

.init-db-nextcloud:  ## Create DBs/users for Nextcloud if missing
	bash .infra/nextcloud/init-nextcloud-db.sh

.init-db-authentik:  ## Create DBs/users for Authentik if missing
	bash .infra/authentik/init-authentik-db.sh

.init-db-openbao:  ## Create DBs/users for OpenBao if missing
	bash .infra/openbao/init-openbao-db.sh

.init-sso:
	$(MAKE) .init-sso-authentik
	$(MAKE) .init-sso-openbao
	$(MAKE) .init-sso-forgejo
	$(MAKE) .init-sso-nextcloud

.init-sso-authentik:
	bash .infra/authentik/bootstrap-sso.sh

.init-sso-openbao:
	bash .infra/openbao/bootstrap-openbao.sh

.init-sso-forgejo:
	bash .infra/forgejo/init-forgejo-oidc.sh

.init-sso-nextcloud:
	bash .infra/nextcloud/init-nextcloud-sso.sh

.init-nextcloud-mail:
	bash .infra/nextcloud/init-nextcloud-mail.sh

.init-nextcloud-calendar:
	bash .infra/nextcloud/init-nextcloud-calendar.sh

.init-nextcloud-office:
	bash .infra/nextcloud/init-nextcloud-office.sh

.test-compose:
	@echo "Validating .infra/docker-compose.yml..."

	@echo "Checking for forbidden 'latest' tags..."
	@if grep -E 'image:.*:latest' .infra/docker-compose.yml; then \
		echo "ERROR: 'latest' image tags are forbidden."; \
		exit 1; \
	fi

	@echo "Checking for exposed database/cache ports..."
	@if grep -A5 'postgres' .infra/docker-compose.yml | grep 'ports:'; then \
		echo "ERROR: PostgreSQL must not expose ports."; \
		exit 1; \
	fi

	@if grep -A5 'redis' .infra/docker-compose.yml | grep 'ports:'; then \
		echo "ERROR: Redis must not expose ports."; \
		exit 1; \
	fi

	@echo "Checking that only reverse proxy exposes ports..."
	@awk '\
		/^services:/ { in_services=1; next } \
		in_services && /^[[:space:]]{2}[A-Za-z0-9_-]+:$$/ { svc=$$1; sub(":", "", svc) } \
		in_services && /^[[:space:]]{4}ports:/ { if (svc != "traefik") { print "ERROR: Only reverse proxy may expose ports."; exit 1 } } \
	' .infra/docker-compose.yml

	@echo "Checking zero-trust network segmentation..."
	@if ! grep -q 'app_net' .infra/docker-compose.yml; then \
		echo "ERROR: app_net missing."; \
		exit 1; \
	fi

	@echo "Compose validation passed."

.test-policy:
	@echo "Running policy validation (OPA)..."
	@docker run --rm \
		-v "$(PWD):/repo:ro" \
		openpolicyagent/opa:0.64.1 \
		eval --format pretty --fail-defined \
		-d /repo/tests/policy.rego \
		-i /repo/.infra/docker-compose.yml \
		'data.kosmos.deny[_]'

.test-secrets:
	@echo "Running secret scan (gitleaks)..."
	@docker run --rm \
		-v "$(PWD):/repo:ro" \
		zricethezav/gitleaks:v8.30.0 \
		detect --source=/repo --config=/repo/.gitleaks.toml --no-git --redact --exit-code 1

.test-urls:
	@echo "Checking exposed URLs..."
	@bash .infra/test-urls.sh

.test-nextcloud:
	@echo "Checking Nextcloud installation and admin login..."
	@bash .infra/test-nextcloud.sh

.test-wordpress:
	@echo "Checking WordPress routing, auth, and bootstrap..."
	@bash .infra/test-wordpress.sh

.test-wordpress-migration-rollback:
	@echo "Checking WordPress migration and rollback scenarios..."
	@bash .infra/test-wordpress-migration-rollback.sh

.test-sso:
	@echo "Checking Authentik-backed SSO bootstrap..."
	@bash .infra/test-sso.sh

.test-e2e:
	@echo "Running Playwright end-to-end smoke tests..."
	@docker run --rm \
		-v "$(PWD):/repo" \
		-w /repo \
		--env-file .env \
		--env-file $(RUNTIME_ENV_FILE) \
		--network host \
		--add-host kosmos.local:127.0.0.2 \
		--add-host nextcloud.kosmos.local:127.0.0.2 \
		--add-host www.kosmos.local:127.0.0.2 \
		--add-host authentik.kosmos.local:127.0.0.2 \
		--add-host openbao.kosmos.local:127.0.0.2 \
		--add-host forgejo.kosmos.local:127.0.0.2 \
		--add-host minio.kosmos.local:127.0.0.2 \
		--add-host minio-api.kosmos.local:127.0.0.2 \
		--add-host coolify.kosmos.local:127.0.0.2 \
		--add-host traefik.kosmos.local:127.0.0.2 \
		--add-host mailpit.kosmos.local:127.0.0.2 \
		-e CI=1 \
		mcr.microsoft.com/playwright:v1.50.1-jammy \
		sh -lc "cd /repo/tests/e2e && npm ci --no-audit --no-fund && npx playwright test --config=playwright.config.js"

.test-k8s:
	@echo "Checking local k3s and demo app..."
	@bash .infra/test-k8s.sh

.test-vector-k3s:
	@echo "Checking Vector k3s migration contract..."
	@bash .infra/test-vector-k3s.sh

.test-openbao-k3s:
	@echo "Checking OpenBao k3s migration contract..."
	@bash .infra/test-openbao-k3s.sh

.test-minio-k3s:
	@echo "Checking MinIO k3s migration contract..."
	@bash .infra/test-minio-k3s.sh

.test-authentik-k3s:
	@echo "Checking Authentik k3s migration contract..."
	@bash .infra/test-authentik-k3s.sh

.test-wordpress-k3s:
	@echo "Checking WordPress k3s migration contract..."
	@bash .infra/test-wordpress-k3s.sh

.test-nextcloud-k3s:
	@echo "Checking Nextcloud k3s migration contract..."
	@bash .infra/test-nextcloud-k3s.sh

.test-forgejo-k3s:
	@echo "Checking Forgejo k3s migration contract..."
	@bash .infra/test-forgejo-k3s.sh

.test-coolify-k3s:
	@echo "Checking Coolify k3s migration contract..."
	@bash .infra/test-coolify-k3s.sh

.test-traefik-k3s:
	@echo "Checking Traefik k3s migration contract..."
	@bash .infra/test-traefik-k3s.sh

.test-postgresql-k3s:
	@echo "Checking PostgreSQL k3s migration contract..."
	@bash .infra/test-postgresql-k3s.sh

.test-cache-k3s:
	@echo "Checking Redis (cache) k3s migration contract..."
	@bash .infra/test-cache-k3s.sh

.test-backup-contract:
	@echo "Checking backup contract coverage..."
	@bash .infra/test-backup-contract.sh
