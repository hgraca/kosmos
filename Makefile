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

	if [ ! -d ${CERTIFICATES_LOCATION} ]; then \
		echo "Certificates don't exist, will create them at: ${CERTIFICATES_LOCATION}"; \
	    $(MAKE) generate-local-certificates; \
	else \
		echo "Certificates already exist at: ${CERTIFICATES_LOCATION}"; \
	fi

	docker compose --env-file .env -f .infra/docker-compose.yml up -d --wait
	xdg-open "http://traefik.kosmos.local"
	xdg-open "http://kosmos.local"
	sleep 1

down:
	docker compose --env-file .env -f .infra/docker-compose.yml down

purge:
	docker compose --env-file .env -f .infra/docker-compose.yml down -v
	sudo rm -rf ./storage/*
	rm -rf ${CERTIFICATES_LOCATION}

config:
	docker compose --env-file .env -f .infra/docker-compose.yml config

generate-local-certificates:  ## Generate local certificates
	rm -rf ${CERTIFICATES_LOCATION}
	mkdir -p ${CERTIFICATES_LOCATION}
	mkcert \
        -cert-file ${CERTIFICATES_LOCATION}/wildcard.local.pem \
        -key-file ${CERTIFICATES_LOCATION}/wildcard.local.key.pem \
        "kosmos.local" "*.kosmos.local"
	echo "Certificates created at: ${CERTIFICATES_LOCATION}"
