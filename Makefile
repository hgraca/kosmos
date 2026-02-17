up:
	docker compose --env-file .env -f .infra/docker-compose.yml up -d --wait
	xdg-open "http://localhost"
	sleep 1

down:
	docker compose --env-file .env -f .infra/docker-compose.yml down

purge:
	docker compose --env-file .env -f .infra/docker-compose.yml down -v

config:
	docker compose --env-file .env -f .infra/docker-compose.yml config
