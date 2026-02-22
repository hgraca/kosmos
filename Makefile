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

up:
	$(MAKE) .up
	xdg-open "http://kosmos.local"
	xdg-open "http://traefik.kosmos.local"
	xdg-open "http://minio.kosmos.local"
	xdg-open "http://forgejo.kosmos.local"
	@if [ -n "$${MAILPIT_UI_USER:-}" ] && [ -n "$${MAILPIT_UI_PASSWORD:-}" ]; then \
		xdg-open "https://$${MAILPIT_UI_USER}:$${MAILPIT_UI_PASSWORD}@mailpit.kosmos.local"; \
	else \
		xdg-open "https://mailpit.kosmos.local"; \
	fi
	sleep 3

down:
	docker compose --env-file .env -f .infra/docker-compose.yml down --remove-orphans

purge:
	docker compose --env-file .env -f .infra/docker-compose.yml down -v --remove-orphans
	docker volume ls -q --filter label=com.docker.compose.project=kosmos | xargs -r docker volume rm -f
	docker run --rm -v ${STORAGE_PATH}:/storage alpine:3.20.3 sh -c 'rm -rf /storage/*'
	rm -rf ${CERTIFICATES_LOCATION}
	bash .infra/crowdsec/clear-crowdsec-bouncer-key.sh

test: purge .test-compose .test-policy .test-secrets .up .test-urls

config:
	docker compose --env-file .env -f .infra/docker-compose.yml config

########################################################################################################################
# Hidden
#

.up:
	$(MAKE) .init-hosts
	$(MAKE) .init-folders
	$(MAKE) .init-local-certificates
	$(MAKE) .init-crowdsec-bouncer
	$(MAKE) .init-db

	env -u CROWDSEC_BOUNCER_API_KEY docker compose --env-file .env -f .infra/docker-compose.yml up -d --wait

.init-hosts: ## Set up project services in hosts file
	echo -e "\n\n====== Ensure the project hosts are in the hosts file ====== \n"
	@grep -qxF '127.0.0.1    kosmos.local' /etc/hosts || echo '127.0.0.1    kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.1    traefik.kosmos.local' /etc/hosts || echo '127.0.0.1    traefik.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.1    minio.kosmos.local' /etc/hosts || echo '127.0.0.1    minio.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.1    forgejo.kosmos.local' /etc/hosts || echo '127.0.0.1    forgejo.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.1    mailpit.kosmos.local' /etc/hosts || echo '127.0.0.1    mailpit.kosmos.local' | tee -a /etc/hosts > /dev/null
	echo -e "Done! \n"

.init-folders:
	mkdir -p $(STORAGE_PATH)/nextcloud/html
	mkdir -p $(STORAGE_PATH)/nextcloud/config
	mkdir -p $(STORAGE_PATH)/nextcloud/apps
	mkdir -p $(STORAGE_PATH)/nextcloud/data

	mkdir -p $(STORAGE_PATH)/forgejo/data
	mkdir -p $(STORAGE_PATH)/forgejo/config

	mkdir -p $(STORAGE_PATH)/postgres

	mkdir -p $(STORAGE_PATH)/redis

	mkdir -p $(STORAGE_PATH)/minio

	mkdir -p $(STORAGE_PATH)/crowdsec/data
	mkdir -p $(STORAGE_PATH)/crowdsec/config

	mkdir -p $(STORAGE_PATH)/logs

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
	$(MAKE) .init-db-forgejo

.init-db-forgejo:  ## Create DBs/users for forgejo if missing
	bash .infra/forgejo/init-forgejo-db.sh

.init-db-nextcloud:  ## Create DBs/users for Nextcloud if missing
	bash .infra/nextcloud/init-nextcloud-db.sh

.init-db-authentik:  ## Create DBs/users for Authentik if missing
	bash .infra/authentik/init-authentik-db.sh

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
		detect --source=/repo --no-git --redact --exit-code 1

.test-urls:
	@echo "Checking exposed URLs..."
	@set -euo pipefail; \
		mapfile -t hosts < <(grep -oE 'Host\(`[^`]+`\)' .infra/docker-compose.yml | sed -E 's/Host\(`([^`]+)`\)/\1/' | sort -u); \
		if [ $${#hosts[@]} -eq 0 ]; then \
			echo "ERROR: No exposed Host() rules found in compose labels."; \
			exit 1; \
		fi; \
		for host in "$${hosts[@]}"; do \
			url="https://$$host"; \
			if [ "$$host" = "mailpit.kosmos.local" ]; then \
				if [ -z "$${MAILPIT_UI_USER:-}" ] || [ -z "$${MAILPIT_UI_PASSWORD:-}" ]; then \
					echo "ERROR: MAILPIT_UI_USER/MAILPIT_UI_PASSWORD are required to test $$url"; \
					exit 1; \
				fi; \
				auth_header=$$(printf '%s' "$${MAILPIT_UI_USER}:$${MAILPIT_UI_PASSWORD}" | base64 -w 0); \
				code=$$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --location --connect-timeout 5 --max-time 15 -H "Authorization: Basic $$auth_header" "$$url"); \
			else \
				code=$$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --location --connect-timeout 5 --max-time 15 "$$url"); \
			fi; \
			if [ "$$code" -ne 200 ]; then \
				echo "ERROR: $$url failed with HTTP $$code"; \
				exit 1; \
			fi; \
			echo "OK: $$url -> HTTP $$code"; \
		done
