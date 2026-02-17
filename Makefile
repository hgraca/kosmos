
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

	docker compose --env-file .env -f .infra/docker-compose.yml up -d --wait
	xdg-open "http://localhost"
	sleep 1

down:
	docker compose --env-file .env -f .infra/docker-compose.yml down

purge:
	docker compose --env-file .env -f .infra/docker-compose.yml down -v
	sudo rm -rf ./storage/*

config:
	docker compose --env-file .env -f .infra/docker-compose.yml config
