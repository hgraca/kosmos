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

BACKUP_PREPARE = BACKUP_RUN_TIMESTAMP="$${BACKUP_TIMESTAMP:-$$(date -u +%Y%m%dT%H%M%SZ)}"; BACKUP_TARGET_DIR="$(BACKUP_ROOT)/$$BACKUP_RUN_TIMESTAMP"; mkdir -p "$$BACKUP_TARGET_DIR"
RESTORE_REQUIRE_BACKUP_DIR = if [ -z "$(BACKUP_DIR)" ]; then echo "ERROR: BACKUP_DIR is required. Example: make restore-wordpress BACKUP_DIR=$(BACKUP_ROOT)/<timestamp>"; exit 1; fi
RESTORE_RESOLVE_BACKUP_DIR = BACKUP_INPUT="$(BACKUP_DIR)"; if [[ "$$BACKUP_INPUT" = /* ]]; then BACKUP_PATH="$$BACKUP_INPUT"; else BACKUP_PATH="$(CURDIR)/$$BACKUP_INPUT"; fi; if [ ! -d "$$BACKUP_PATH" ]; then echo "ERROR: BACKUP_DIR does not exist: $$BACKUP_PATH"; exit 1; fi
RESTORE_REQUIRE_ARTIFACT = if [ ! -f "$$ARTIFACT_PATH" ]; then echo "ERROR: Missing backup artifact: $$ARTIFACT_PATH"; exit 1; fi; if [ ! -s "$$ARTIFACT_PATH" ]; then echo "ERROR: Backup artifact is empty: $$ARTIFACT_PATH"; exit 1; fi; if ! gzip -t "$$ARTIFACT_PATH" >/dev/null 2>&1; then echo "ERROR: Backup artifact is not a readable gzip file: $$ARTIFACT_PATH"; exit 1; fi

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

up:
	$(MAKE) .up
	xdg-open "https://kosmos.local"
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

test: purge .test-compose .test-policy .test-secrets .up .test-urls .test-nextcloud .test-wordpress .test-wordpress-migration-rollback .test-sso .test-k8s .test-e2e

config:
	docker compose --env-file .env -f .infra/docker-compose.yml config

backup-all:
	@set -euo pipefail; \
		BACKUP_TIMESTAMP="$$(date -u +%Y%m%dT%H%M%SZ)"; \
		$(MAKE) backup-wordpress BACKUP_TIMESTAMP="$$BACKUP_TIMESTAMP"; \
		echo "Full backup created at: $(BACKUP_ROOT)/$$BACKUP_TIMESTAMP"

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

wordpress-backup: backup-wordpress

wordpress-restore: restore-wordpress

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

.up:
	$(MAKE) .init-hosts
	$(MAKE) .init-folders
	$(MAKE) .init-nextcloud-autoconfig
	$(MAKE) .init-nextcloud-config
	$(MAKE) .init-nextcloud-permissions
	$(MAKE) .init-local-certificates
	$(MAKE) .init-crowdsec-bouncer
	$(MAKE) .init-openbao-runtime-env
	$(MAKE) .init-coolify-runtime-env
	$(MAKE) .init-db

	env -u CROWDSEC_BOUNCER_API_KEY docker compose --env-file .env --env-file $(RUNTIME_ENV_FILE) -f .infra/docker-compose.yml up -d --wait --scale wordpress-bootstrap=0
	$(MAKE) .init-sso
	$(MAKE) .init-coolify-runtime-env
	env -u CROWDSEC_BOUNCER_API_KEY docker compose --env-file .env --env-file $(RUNTIME_ENV_FILE) -f .infra/docker-compose.yml up -d --wait --scale wordpress-bootstrap=0
	$(MAKE) .init-wordpress-bootstrap
	$(MAKE) .init-coolify-user
	$(MAKE) .patch-coolify
	$(MAKE) .init-k8s
	$(MAKE) .init-nextcloud-mail
	$(MAKE) .init-nextcloud-calendar
	$(MAKE) .init-nextcloud-office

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
		sh -c 'chown -R 33:33 /wordpress/html && chown -R 999:999 /wordpress/db'
	docker run --rm -v $(STORAGE_PATH)/mariadb:/mariadb alpine:3.20.3 \
		sh -c 'chown -R 999:999 /mariadb'

.init-local-certificates:  ## Generate local certificates
	if [ ! -d ${CERTIFICATES_LOCATION} ]; then \
		echo "Certificates don't exist, will create them at: ${CERTIFICATES_LOCATION}"; \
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
	docker compose --env-file .env --env-file $(RUNTIME_ENV_FILE) -f .infra/docker-compose.yml up --no-deps wordpress-bootstrap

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
	@if ! grep -q 'proxy_net' .infra/docker-compose.yml; then \
		echo "ERROR: proxy_net missing."; \
		exit 1; \
	fi

	@if ! grep -q 'app_net' .infra/docker-compose.yml; then \
		echo "ERROR: app_net missing."; \
		exit 1; \
	fi

	@if ! grep -q 'data_net' .infra/docker-compose.yml; then \
		echo "ERROR: data_net missing."; \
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
		-e CI=1 \
		mcr.microsoft.com/playwright:v1.50.1-jammy \
		sh -lc "cd /repo/tests/e2e && npm ci --no-audit --no-fund && npx playwright test --config=playwright.config.js"

.test-k8s:
	@echo "Checking local k3s and demo app..."
	@bash .infra/test-k8s.sh
