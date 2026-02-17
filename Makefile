up:
	docker compose --env-file .env -f .infra/docker-compose.yml up -d
	sleep 3
	xdg-open "http://localhost:8080"
	sleep 1

down:
	docker compose --env-file .env -f .infra/docker-compose.yml down

purge:
	docker compose --env-file .env -f .infra/docker-compose.yml down -v

config:
	docker compose --env-file .env -f .infra/docker-compose.yml config
