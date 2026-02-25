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

night-agent:
	opencode run --agent build " \
    You are working autonomously. Read TASKS.no-vcs.md and implement tasks in order. \
    After each task, run the project's tests and fix failures. \
    When a task tests run pass, commit the changes with the task title as the commit title \
    and the task description as the commit description. \
    Repeat this until there are no more tasks."

up:
	$(MAKE) .up
	xdg-open "http://kosmos.local"
	xdg-open "http://traefik.kosmos.local"
	xdg-open "http://authentik.kosmos.local"
	xdg-open "http://minio.kosmos.local"
	xdg-open "http://minio-api.kosmos.local"
	xdg-open "http://forgejo.kosmos.local"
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
	docker compose --env-file .env -f .infra/docker-compose.yml down -v --remove-orphans
	docker volume ls -q --filter label=com.docker.compose.project=kosmos | xargs -r docker volume rm -f
	docker run --rm -v ${STORAGE_PATH}:/storage alpine:3.20.3 sh -c 'rm -rf /storage/*'
	rm -rf ${CERTIFICATES_LOCATION}
	bash .infra/crowdsec/clear-crowdsec-bouncer-key.sh

test: purge .test-compose .test-policy .test-secrets .up .test-urls .test-nextcloud .test-sso .test-e2e

config:
	docker compose --env-file .env -f .infra/docker-compose.yml config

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
	$(MAKE) .init-db

	env -u CROWDSEC_BOUNCER_API_KEY docker compose --env-file .env -f .infra/docker-compose.yml up -d --wait
	$(MAKE) .init-sso
	$(MAKE) .init-nextcloud-mail
	$(MAKE) .init-nextcloud-calendar

.init-hosts: ## Set up project services in hosts file
	echo -e "\n\n====== Ensure the project hosts are in the hosts file ====== \n"
	@grep -qxF '127.0.0.2    kosmos.local' /etc/hosts || echo '127.0.0.2    kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    traefik.kosmos.local' /etc/hosts || echo '127.0.0.2    traefik.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    authentik.kosmos.local' /etc/hosts || echo '127.0.0.2    authentik.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    minio.kosmos.local' /etc/hosts || echo '127.0.0.2    minio.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    minio-api.kosmos.local' /etc/hosts || echo '127.0.0.2    minio-api.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    forgejo.kosmos.local' /etc/hosts || echo '127.0.0.2    forgejo.kosmos.local' | tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.2    mailpit.kosmos.local' /etc/hosts || echo '127.0.0.2    mailpit.kosmos.local' | tee -a /etc/hosts > /dev/null
	echo -e "Done! \n"

.init-folders:
	mkdir -p $(STORAGE_PATH)/nextcloud/html
	mkdir -p $(STORAGE_PATH)/nextcloud/config
	mkdir -p $(STORAGE_PATH)/nextcloud/apps
	mkdir -p $(STORAGE_PATH)/nextcloud/data

	mkdir -p $(STORAGE_PATH)/forgejo/data
	mkdir -p $(STORAGE_PATH)/forgejo/app_ini
	mkdir -p $(STORAGE_PATH)/forgejo/config

	mkdir -p $(STORAGE_PATH)/postgres

	mkdir -p $(STORAGE_PATH)/redis

	mkdir -p $(STORAGE_PATH)/minio

	mkdir -p $(STORAGE_PATH)/crowdsec/data
	mkdir -p $(STORAGE_PATH)/crowdsec/config

	mkdir -p $(STORAGE_PATH)/logs

.init-nextcloud-autoconfig:
	cp .infra/nextcloud/autoconfig.php $(STORAGE_PATH)/nextcloud/config/autoconfig.php

.init-nextcloud-config:
	cp .infra/nextcloud/kosmos.config.php $(STORAGE_PATH)/nextcloud/config/kosmos.config.php

.init-nextcloud-permissions:
	docker run --rm -v $(STORAGE_PATH)/nextcloud:/nextcloud alpine:3.20.3 \
		sh -c 'chown -R 82:82 /nextcloud/html /nextcloud/config /nextcloud/apps /nextcloud/data'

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

.init-sso:
	$(MAKE) .init-sso-authentik
	$(MAKE) .init-sso-forgejo
	$(MAKE) .init-sso-nextcloud

.init-sso-authentik:
	bash .infra/authentik/bootstrap-sso.sh

.init-sso-forgejo:
	bash .infra/forgejo/init-forgejo-oidc.sh

.init-sso-nextcloud:
	bash .infra/nextcloud/init-nextcloud-sso.sh

.init-nextcloud-mail:
	bash .infra/nextcloud/init-nextcloud-mail.sh

.init-nextcloud-calendar:
	bash .infra/nextcloud/init-nextcloud-calendar.sh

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
			target_url="$$url"; \
			if [ "$$host" = "minio-api.kosmos.local" ]; then \
				target_url="$$url/minio/health/live"; \
			fi; \
			code="000"; \
			for i in $$(seq 1 30); do \
				if [ "$$host" = "mailpit.kosmos.local" ]; then \
					if [ -z "$${MAILPIT_UI_USER:-}" ] || [ -z "$${MAILPIT_UI_PASSWORD:-}" ]; then \
						echo "ERROR: MAILPIT_UI_USER/MAILPIT_UI_PASSWORD are required to test $$url"; \
						exit 1; \
					fi; \
					auth_header=$$(printf '%s' "$${MAILPIT_UI_USER}:$${MAILPIT_UI_PASSWORD}" | base64 -w 0); \
					code=$$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --location --connect-timeout 5 --max-time 15 -H "Authorization: Basic $$auth_header" "$$target_url"); \
				else \
					code=$$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --location --connect-timeout 5 --max-time 15 "$$target_url"); \
				fi; \
				if [ "$$code" -eq 200 ]; then \
					break; \
				fi; \
				sleep 2; \
			done; \
			if [ "$$code" -ne 200 ]; then \
				echo "ERROR: $$target_url failed with HTTP $$code"; \
				exit 1; \
			fi; \
			echo "OK: $$target_url -> HTTP $$code"; \
		done

.test-nextcloud:
	@echo "Checking Nextcloud installation and admin login..."
	@set -euo pipefail; \
		if [ -z "$${NEXTCLOUD_ADMIN_USER:-}" ] || [ -z "$${NEXTCLOUD_ADMIN_PASSWORD:-}" ]; then \
			echo "ERROR: NEXTCLOUD_ADMIN_USER/NEXTCLOUD_ADMIN_PASSWORD are required"; \
			exit 1; \
		fi; \
		for i in $$(seq 1 30); do \
			status_json=$$(curl --silent --show-error --insecure --connect-timeout 5 --max-time 15 "https://kosmos.local/status.php" || true); \
			if printf '%s' "$$status_json" | grep -q '"installed":true'; then \
				break; \
			fi; \
			if [ "$$i" -eq 30 ]; then \
				echo "ERROR: Nextcloud is not installed after waiting."; \
				exit 1; \
			fi; \
			sleep 2; \
		done; \
		auth_header=$$(printf '%s' "$${NEXTCLOUD_ADMIN_USER}:$${NEXTCLOUD_ADMIN_PASSWORD}" | base64 -w 0); \
		code=$$(curl --silent --show-error --output /tmp/nextcloud-user.json --write-out "%{http_code}" --insecure --connect-timeout 5 --max-time 15 -H "Authorization: Basic $$auth_header" -H "OCS-APIRequest: true" "https://kosmos.local/ocs/v2.php/cloud/user?format=json"); \
		if [ "$$code" -ne 200 ]; then \
			echo "ERROR: Nextcloud admin login check failed with HTTP $$code"; \
			exit 1; \
		fi; \
		if ! grep -q "\"id\":\"$${NEXTCLOUD_ADMIN_USER}\"" /tmp/nextcloud-user.json; then \
			echo "ERROR: Nextcloud admin user response did not match expected id."; \
			exit 1; \
		fi; \
		if ! docker compose --env-file .env -f .infra/docker-compose.yml exec -T app php occ config:system:get overwriteprotocol | grep -qx "https"; then \
			echo "ERROR: Nextcloud overwriteprotocol is not configured as https."; \
			exit 1; \
		fi; \
		if ! docker compose --env-file .env -f .infra/docker-compose.yml exec -T app php occ config:system:get trusted_proxies 0 | grep -qx "web"; then \
			echo "ERROR: Nextcloud trusted_proxies does not include expected proxy 'web'."; \
			exit 1; \
		fi; \
		if ! docker compose --env-file .env -f .infra/docker-compose.yml exec -T app php occ config:system:get memcache.locking | grep -qx "\\\\OC\\\\Memcache\\\\Redis"; then \
			echo "ERROR: Nextcloud memcache.locking is not configured to Redis."; \
			exit 1; \
		fi; \
		dashboard_code=$$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --connect-timeout 5 --max-time 15 "https://kosmos.local/apps/dashboard/"); \
		if [ "$$dashboard_code" -eq 403 ]; then \
			echo "ERROR: Nextcloud route /apps/dashboard/ returned 403 (post-SSO redirect target is broken)."; \
			exit 1; \
		fi; \
		echo "OK: Nextcloud installed and admin authentication succeeded."

.test-sso:
	@echo "Checking Authentik-backed SSO bootstrap..."
	@set -euo pipefail; \
		nextcloud_redirect_uri="https%3A%2F%2Fkosmos.local%2Fapps%2Fsociallogin%2Fcustom_oidc%2Fauthentik"; \
		forgejo_redirect_uri="https%3A%2F%2Fforgejo.kosmos.local%2Fuser%2Foauth2%2Fauthentik%2Fcallback"; \
		if [ -z "$${KOSMOS_SSO_USER:-}" ]; then \
			echo "ERROR: KOSMOS_SSO_USER must be set."; \
			exit 1; \
		fi; \
		for discovery_url in \
			"https://authentik.kosmos.local/application/o/kosmos-forgejo/.well-known/openid-configuration" \
			"https://authentik.kosmos.local/application/o/kosmos-nextcloud/.well-known/openid-configuration" \
			"https://authentik.kosmos.local/application/o/kosmos-minio/.well-known/openid-configuration"; do \
			code=$$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --insecure --location --connect-timeout 5 --max-time 15 "$$discovery_url"); \
			if [ "$$code" -ne 200 ]; then \
				echo "ERROR: $$discovery_url failed with HTTP $$code"; \
				exit 1; \
			fi; \
		done; \
		if ! docker compose --env-file .env -f .infra/docker-compose.yml exec -T forgejo forgejo admin auth list --config /var/lib/gitea/custom/conf/app.ini | awk -F'\t' 'NR>1 && $$2=="authentik"{found=1} END{exit found?0:1}'; then \
			echo "ERROR: Forgejo is missing the Authentik OIDC source."; \
			exit 1; \
		fi; \
		if ! docker compose --env-file .env -f .infra/docker-compose.yml exec -T app php occ config:app:get sociallogin custom_providers | grep -q '"name":"authentik"'; then \
			echo "ERROR: Nextcloud Social Login is missing the Authentik OIDC provider."; \
			exit 1; \
		fi; \
		if ! docker compose --env-file .env -f .infra/docker-compose.yml exec -T authentik ak shell -c "from authentik.core.models import User; import os,sys; sys.exit(0 if User.objects.filter(username=os.environ['KOSMOS_SSO_USER']).exists() else 1)" >/dev/null; then \
			echo "ERROR: Authentik default SSO user is missing."; \
			exit 1; \
		fi; \
		nextcloud_location=$$(curl --silent --show-error --insecure --head "https://kosmos.local/apps/sociallogin/custom_oidc/authentik" | tr -d '\r' | awk 'tolower($$1)=="location:"{print $$2; exit}'); \
		if [ -z "$$nextcloud_location" ]; then \
			echo "ERROR: Nextcloud SSO endpoint did not return a redirect location."; \
			exit 1; \
		fi; \
		if [[ "$$nextcloud_location" != https://authentik.kosmos.local/application/o/authorize/* ]]; then \
			echo "ERROR: Nextcloud SSO did not redirect to public Authentik authorize URL."; \
			echo "Location: $$nextcloud_location"; \
			exit 1; \
		fi; \
		if [[ "$$nextcloud_location" != *"redirect_uri=$$nextcloud_redirect_uri"* ]]; then \
			echo "ERROR: Nextcloud SSO redirect_uri is not the expected callback."; \
			echo "Location: $$nextcloud_location"; \
			exit 1; \
		fi; \
		forgejo_location=$$(curl --silent --show-error --insecure --head "https://forgejo.kosmos.local/user/oauth2/authentik" | tr -d '\r' | awk 'tolower($$1)=="location:"{print $$2; exit}'); \
		if [ -z "$$forgejo_location" ]; then \
			echo "ERROR: Forgejo SSO endpoint did not return a redirect location."; \
			exit 1; \
		fi; \
		if [[ "$$forgejo_location" != https://authentik.kosmos.local/application/o/authorize/* ]]; then \
			echo "ERROR: Forgejo SSO did not redirect to public Authentik authorize URL."; \
			echo "Location: $$forgejo_location"; \
			exit 1; \
		fi; \
		if [[ "$$forgejo_location" != *"redirect_uri=$$forgejo_redirect_uri"* ]]; then \
			echo "ERROR: Forgejo SSO redirect_uri is not the expected callback."; \
			echo "Location: $$forgejo_location"; \
			exit 1; \
		fi; \
		nextcloud_body=$$(mktemp); \
		nextcloud_code=$$(curl --silent --show-error --insecure --location --connect-timeout 5 --max-time 15 --output "$$nextcloud_body" --write-out "%{http_code}" "https://kosmos.local/apps/sociallogin/custom_oidc/authentik"); \
		if [ "$$nextcloud_code" -ge 400 ]; then \
			echo "ERROR: Nextcloud SSO login flow returned HTTP $$nextcloud_code"; \
			rm -f "$$nextcloud_body"; \
			exit 1; \
		fi; \
		if grep -qi "missing, invalid, or mismatching redirection URI" "$$nextcloud_body"; then \
			echo "ERROR: Nextcloud SSO flow failed with redirect_uri mismatch."; \
			rm -f "$$nextcloud_body"; \
			exit 1; \
		fi; \
		rm -f "$$nextcloud_body"; \
		forgejo_body=$$(mktemp); \
		forgejo_code=$$(curl --silent --show-error --insecure --location --connect-timeout 5 --max-time 15 --output "$$forgejo_body" --write-out "%{http_code}" "https://forgejo.kosmos.local/user/oauth2/authentik"); \
		if [ "$$forgejo_code" -ge 400 ]; then \
			echo "ERROR: Forgejo SSO login flow returned HTTP $$forgejo_code"; \
			rm -f "$$forgejo_body"; \
			exit 1; \
		fi; \
		if grep -qi "missing, invalid, or mismatching redirection URI" "$$forgejo_body"; then \
			echo "ERROR: Forgejo SSO flow failed with redirect_uri mismatch."; \
			rm -f "$$forgejo_body"; \
			exit 1; \
		fi; \
		rm -f "$$forgejo_body"; \
		minio_login_json=$$(curl --silent --show-error --insecure --connect-timeout 5 --max-time 15 "https://minio.kosmos.local/api/v1/login"); \
		minio_login_unescaped=$$(printf '%s' "$$minio_login_json" | sed 's#\\\\/#/#g'); \
		if ! printf '%s' "$$minio_login_unescaped" | grep -Eq '"loginStrategy":"redirect(-service-account)?"'; then \
			echo "ERROR: MinIO is not exposing an SSO login strategy."; \
			echo "MinIO /api/v1/login payload: $$minio_login_json"; \
			exit 1; \
		fi; \
		minio_authorize_url=$$(printf '%s' "$$minio_login_unescaped" | grep -oE 'https://authentik\.kosmos\.local/application/o/authorize[^"]+' | head -n1); \
		if [ -z "$$minio_authorize_url" ]; then \
			echo "ERROR: MinIO login payload does not include an Authentik authorize URL."; \
			echo "MinIO /api/v1/login payload: $$minio_login_json"; \
			exit 1; \
		fi; \
		if [[ "$$minio_authorize_url" != *"redirect_uri=https%3A%2F%2Fminio.kosmos.local%2Foauth_callback"* ]]; then \
			echo "ERROR: MinIO SSO redirect_uri is not the expected callback."; \
			echo "Authorize URL: $$minio_authorize_url"; \
			exit 1; \
		fi; \
		minio_launch_location=$$(curl --silent --show-error --insecure --head "https://minio.kosmos.local/sso-login" | tr -d '\r' | awk 'tolower($$1)=="location:"{print $$2; exit}'); \
		if [ -z "$$minio_launch_location" ]; then \
			echo "ERROR: MinIO SSO launcher endpoint did not return a redirect location."; \
			exit 1; \
		fi; \
		if [[ "$$minio_launch_location" != https://authentik.kosmos.local/application/o/authorize/* ]]; then \
			echo "ERROR: MinIO SSO launcher did not redirect to Authentik authorize URL."; \
			echo "Location: $$minio_launch_location"; \
			exit 1; \
		fi; \
		if [[ "$$minio_launch_location" != *"redirect_uri=https%3A%2F%2Fminio.kosmos.local%2Foauth_callback"* ]]; then \
			echo "ERROR: MinIO SSO launcher redirect_uri is not the expected callback."; \
			echo "Location: $$minio_launch_location"; \
			exit 1; \
		fi; \
		minio_body=$$(mktemp); \
		minio_code=$$(curl --silent --show-error --insecure --location --connect-timeout 5 --max-time 15 --output "$$minio_body" --write-out "%{http_code}" "$$minio_authorize_url"); \
		if [ "$$minio_code" -ge 400 ]; then \
			echo "ERROR: MinIO SSO login flow returned HTTP $$minio_code"; \
			rm -f "$$minio_body"; \
			exit 1; \
		fi; \
		if grep -qi "missing, invalid, or mismatching redirection URI" "$$minio_body"; then \
			echo "ERROR: MinIO SSO flow failed with redirect_uri mismatch."; \
			rm -f "$$minio_body"; \
			exit 1; \
		fi; \
		rm -f "$$minio_body"; \
		minio_idp_resolution=$$(docker compose --env-file .env -f .infra/docker-compose.yml exec -T authentik getent hosts minio.kosmos.local | awk 'NR==1{print $$1}'); \
		if [ -z "$$minio_idp_resolution" ]; then \
			echo "ERROR: Authentik cannot resolve minio.kosmos.local."; \
			exit 1; \
		fi; \
		if [ "$$minio_idp_resolution" = "127.0.0.2" ] || [ "$$minio_idp_resolution" = "::1" ]; then \
			echo "ERROR: Authentik resolves minio.kosmos.local to loopback ($$minio_idp_resolution), which breaks MinIO SSO callback delivery."; \
			exit 1; \
		fi; \
		if ! docker compose --env-file .env -f .infra/docker-compose.yml exec -T authentik python -c "import ssl,urllib.request; ctx=ssl._create_unverified_context(); r=urllib.request.urlopen('https://minio.kosmos.local', timeout=5, context=ctx); raise SystemExit(0 if r.status in (200,302,307,308) else 1)"; then \
			echo "ERROR: Authentik cannot reach https://minio.kosmos.local (MinIO SSO callback target)."; \
			exit 1; \
		fi; \
		minio_sts_body=$$(mktemp); \
		minio_sts_code=$$(curl --silent --show-error --insecure --connect-timeout 5 --max-time 15 --output "$$minio_sts_body" --write-out "%{http_code}" "https://minio-api.kosmos.local/?Action=AssumeRoleWithWebIdentity&Version=2011-06-15&WebIdentityToken=invalid"); \
		if [ "$$minio_sts_code" -lt 400 ]; then \
			echo "ERROR: MinIO STS endpoint unexpectedly returned HTTP $$minio_sts_code for invalid web identity token."; \
			rm -f "$$minio_sts_body"; \
			exit 1; \
		fi; \
		if grep -qi "<html" "$$minio_sts_body"; then \
			echo "ERROR: MinIO STS endpoint returned HTML instead of XML (console and API routes are mixed)."; \
			rm -f "$$minio_sts_body"; \
			exit 1; \
		fi; \
		if ! grep -q "<Error>" "$$minio_sts_body"; then \
			echo "ERROR: MinIO STS endpoint did not return expected XML error payload."; \
			rm -f "$$minio_sts_body"; \
			exit 1; \
		fi; \
		rm -f "$$minio_sts_body"; \
		echo "OK: Authentik SSO bootstrap is configured for Forgejo, Nextcloud, and MinIO."

.test-e2e:
	@echo "Running Playwright end-to-end smoke tests..."
	@docker run --rm \
		-v "$(PWD):/repo" \
		-w /repo \
		--env-file .env \
		--network host \
		--add-host kosmos.local:127.0.0.2 \
		--add-host authentik.kosmos.local:127.0.0.2 \
		--add-host forgejo.kosmos.local:127.0.0.2 \
		--add-host minio.kosmos.local:127.0.0.2 \
		-e CI=1 \
		mcr.microsoft.com/playwright:v1.50.1-jammy \
		sh -lc "cd /repo/tests/e2e && npm ci --no-audit --no-fund && npx playwright test --config=playwright.config.js"
