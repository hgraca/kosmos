up:
	docker compose -f .infra/docker-compose.yml up -d
	sleep 3
	xdg-open "http://localhost:8080"
	sleep 3

down:
	docker compose -f .infra/docker-compose.yml down

purge:
	docker compose -f .infra/docker-compose.yml down -v
