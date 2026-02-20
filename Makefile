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
	$(MAKE) init-hosts
	$(MAKE) init-folders
	$(MAKE) init-local-certificates
	$(MAKE) init-crowdsec-bouncer

	docker compose --env-file .env -f .infra/docker-compose.yml up -d --wait
	xdg-open "http://kosmos.local"
	xdg-open "http://traefik.kosmos.local"
	xdg-open "http://minio.kosmos.local"
	sleep 3

down:
	docker compose --env-file .env -f .infra/docker-compose.yml down

purge:
	docker compose --env-file .env -f .infra/docker-compose.yml down -v
	sudo rm -rf ./storage/*
	rm -rf ${CERTIFICATES_LOCATION}
	bash .infra/scripts/clear-crowdsec-bouncer-key.sh

config:
	docker compose --env-file .env -f .infra/docker-compose.yml config

init-hosts: ## Set up project services in hosts file
	echo -e "\n\n====== Ensure the project hosts are in the hosts file ====== \n"
	@grep -qxF '127.0.0.1    kosmos.local' /etc/hosts || echo '127.0.0.1    kosmos.local' | sudo tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.1    traefik.kosmos.local' /etc/hosts || echo '127.0.0.1    traefik.kosmos.local' | sudo tee -a /etc/hosts > /dev/null
	@grep -qxF '127.0.0.1    minio.kosmos.local' /etc/hosts || echo '127.0.0.1    minio.kosmos.local' | sudo tee -a /etc/hosts > /dev/null
	echo -e "Done! \n"

init-folders:
	mkdir -p $(STORAGE_PATH)/nextcloud/html
	sudo chown -R 33:33 $(STORAGE_PATH)/nextcloud/html
	mkdir -p $(STORAGE_PATH)/nextcloud/config
	sudo chown -R 33:33 $(STORAGE_PATH)/nextcloud/config
	mkdir -p $(STORAGE_PATH)/nextcloud/apps
	sudo chown -R 33:33 $(STORAGE_PATH)/nextcloud/apps
	mkdir -p $(STORAGE_PATH)/nextcloud/data
	sudo chown -R 33:33 $(STORAGE_PATH)/nextcloud/data

	mkdir -p $(STORAGE_PATH)/postgres
	sudo chown -R 999:999 $(STORAGE_PATH)/postgres

	mkdir -p $(STORAGE_PATH)/redis
	sudo chown -R 999:999 $(STORAGE_PATH)/redis

	mkdir -p $(STORAGE_PATH)/minio
	sudo chown -R 999:999 $(STORAGE_PATH)/minio

	mkdir -p $(STORAGE_PATH)/crowdsec/data
	sudo chown -R 999:999 $(STORAGE_PATH)/crowdsec/data
	mkdir -p $(STORAGE_PATH)/crowdsec/config
	sudo chown -R 999:999 $(STORAGE_PATH)/crowdsec/config

	mkdir -p $(STORAGE_PATH)/logs

init-local-certificates:  ## Generate local certificates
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

init-crowdsec-bouncer:  ## Generate CrowdSec bouncer API key if missing
	bash .infra/scripts/generate-crowdsec-bouncer-key.sh
