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

reset: purge up apply test creds

up:
	@printf "\n==> Bringing cluster up\n"
	sudo systemctl start k3s
	@printf "Waiting for Kubernetes API and core services...\n"
	for i in {1..60}; do kubectl --kubeconfig ".kube/config" get nodes >/dev/null 2>&1 && break; sleep 2; done
	kubectl --kubeconfig ".kube/config" get nodes >/dev/null 2>&1 || (printf "K3s API did not become ready in time\n"; exit 1)
	kubectl --kubeconfig ".kube/config" wait --for=condition=Ready node --all --timeout=180s
	$(MAKE) .wait-traefik
	$(MAKE) wait-ready
	@printf "Cluster is up and all services are ready\n"

.wait-traefik:
	for i in {1..90}; do \
		if kubectl --kubeconfig ".kube/config" -n kube-system get deployment traefik >/dev/null 2>&1; then \
			break; \
		fi; \
		sleep 2; \
	done
	kubectl --kubeconfig ".kube/config" -n kube-system get deployment traefik >/dev/null 2>&1 || (printf "Traefik deployment did not appear in time\n"; exit 1)
	kubectl --kubeconfig ".kube/config" wait --for=condition=Available -n kube-system deployment/traefik --timeout=180s
	kubectl --kubeconfig ".kube/config" rollout status -n kube-system deployment/traefik --timeout=180s

wait-ready:
	@printf "Waiting for cluster health checks to pass...\n"
	for i in {1..60}; do \
		if $(MAKE) .cluster-health-check >/dev/null 2>&1; then \
			printf "Cluster health checks passed\n"; \
			exit 0; \
		fi; \
		sleep 5; \
	done; \
	printf "Cluster did not become healthy in time\n"; \
	$(MAKE) .cluster-health-check || true; \
	exit 1

test: integration

.cluster-health-check:
	bash "tests/Integration/cluster-services-valid-state.sh"

integration:
	@printf "\n==> Running integration tests\n"
	shopt -s nullglob globstar; test_scripts=(tests/Integration/**/*.sh); if [ "$${#test_scripts[@]}" -eq 0 ]; then printf "No integration tests found under tests/Integration\n"; exit 1; fi; for test_script in "$${test_scripts[@]}"; do printf -- "- %s\n" "$$test_script"; bash "$$test_script"; done

down:
	@printf "\n==> Bringing cluster down\n"
	sudo systemctl stop k3s
	if [ -x /usr/local/bin/k3s-killall.sh ]; then mkdir -p storage/logs && if ! sudo /usr/local/bin/k3s-killall.sh > storage/logs/k3s-killall-down.log 2>&1; then printf "k3s-killall.sh failed, check storage/logs/k3s-killall-down.log\n"; exit 1; fi; fi
	@printf "Systemd k3s is down\n"
	@printf "k3s-killall output saved to storage/logs/k3s-killall.log\n"
	if command -v k3d >/dev/null 2>&1; then k3d cluster delete kosmos-local >/dev/null 2>&1 || true; fi
	ids="$$(docker ps -aq --filter 'name=^k3d-kosmos-local-')"; if [ -n "$$ids" ]; then docker rm -f $$ids >/dev/null 2>&1 || true; fi
	docker rm -f registry >/dev/null 2>&1 || true
	@printf "Project cluster and related runtimes are down\n"

purge:
	@printf "\n==> Purging the cluster\n"
	$(MAKE) down
	@printf "\n"
	if [ -d /var/lib/rancher/k3s/server/db ] || [ -d /var/lib/rancher/k3s/storage ]; then sudo rm -rf /var/lib/rancher/k3s/server/db /var/lib/rancher/k3s/storage; fi
	if [ -d /var/lib/rancher/k3s/agent/containerd ]; then sudo rm -rf /var/lib/rancher/k3s/agent/containerd; fi
	@printf "Cluster state has been purged\n"
	sudo rm -rf storage/*
	@printf "Cluster local artifacts has been purged\n"
	@printf "Done! Run 'make up' to start with a clean cluster\n"

apply:
	@printf "\n==> Applying manifests to the cluster\n"
	$(MAKE) set-openbao-env-secret
	if [[ ! -f .certs/kosmos.local-cert.pem ]]; then $(MAKE) certificates; fi
	$(MAKE) set-certificates-secret
ifeq ($(strip $(APP)),)
	for app_k8s_dir in src/apps/*/k8s; do \
		[ -d "$$app_k8s_dir" ] || continue; \
		app="$${app_k8s_dir#src/apps/}"; \
		app="$${app%/k8s}"; \
		if [ "$$app" = "_template" ]; then continue; fi; \
		$(MAKE) .apply APP="$$app"; \
	done
else
	$(MAKE) .apply APP="$(APP)"
endif
	if kubectl --kubeconfig ".kube/config" get statefulset openbao >/dev/null 2>&1; then $(MAKE) .bootstrap-openbao; fi
	$(MAKE) .wait-traefik
	@printf "K3s configs applied\n"

info:
	echo "======"
	echo
	echo "=== Cluster Info ==="
	echo
	kubectl --kubeconfig ".kube/config" cluster-info
	echo
	echo "=== Nodes ==="
	echo
	kubectl --kubeconfig ".kube/config" get nodes
	echo
	echo "=== namespaces ==="
	echo
	kubectl --kubeconfig ".kube/config" get namespaces
	echo
	echo "=== deployments ==="
	echo
	kubectl --kubeconfig ".kube/config" get deployments -A
	echo
	echo "=== services ==="
	echo
	kubectl --kubeconfig ".kube/config" get services -A
	echo
	echo "=== pods ==="
	echo
	kubectl --kubeconfig ".kube/config" get pods -A
	echo
	echo "======"

creds:
	@if [ ! -x "src/apps/wordpress/scripts/show-credentials.sh" ]; then printf "Missing WordPress credentials script\n"; exit 1; fi; \
	src/apps/wordpress/scripts/show-credentials.sh

.apply:
	if [ -z "$(APP)" ]; then printf "APP is required\n"; exit 1; fi
	@printf "Applying manifests for $(APP)... "
	if [ ! -d "src/apps/$(APP)/k8s" ]; then printf "Missing app k8s directory: src/apps/$(APP)/k8s\n"; exit 1; fi
	mkdir -p storage/logs
	log_file="storage/logs/apply-$(APP).log"; : > "$$log_file"; if ! $(MAKE) .set-app-secrets APP="$(APP)" >> "$$log_file" 2>&1; then printf "failed (check %s)\n" "$$log_file"; exit 1; fi
	log_file="storage/logs/apply-$(APP).log"; if ! kubectl --kubeconfig ".kube/config" apply -f "src/apps/$(APP)/k8s" >> "$$log_file" 2>&1; then printf "failed (check %s)\n" "$$log_file"; exit 1; fi
	log_file="storage/logs/apply-$(APP).log"; if [ "$(APP)" = "openbao" ] && ! $(MAKE) .bootstrap-openbao >> "$$log_file" 2>&1; then printf "failed (check %s)\n" "$$log_file"; exit 1; fi
	log_file="storage/logs/apply-$(APP).log"; if [ "$(APP)" = "wordpress" ] && ! $(MAKE) .seed-wordpress >> "$$log_file" 2>&1; then printf "failed (check %s)\n" "$$log_file"; exit 1; fi
	@printf "done\n"

.delete:
	if [ -z "$(APP)" ]; then printf "APP is required\n"; exit 1; fi
	@printf "Deleting manifests for $(APP)... "
	if [ ! -d "src/apps/$(APP)/k8s" ]; then printf "Missing app k8s directory: src/apps/$(APP)/k8s\n"; exit 1; fi
	mkdir -p storage/logs
	log_file="storage/logs/delete-$(APP).log"; : > "$$log_file"; if ! kubectl --kubeconfig ".kube/config" delete -f "src/apps/$(APP)/k8s" --ignore-not-found=true >> "$$log_file" 2>&1; then printf "failed (check %s)\n" "$$log_file"; exit 1; fi
	@printf "done\n"

certificates:
	mkdir -p ".certs"
	rm -f .certs/*.pem
	mkcert -install
	mkcert -cert-file ".certs/kosmos.local-cert.pem" -key-file ".certs/kosmos.local-key.pem" *.kosmos.local localhost2 127.0.0.2

set-certificates-secret:
	kubectl --kubeconfig ".kube/config" -n kube-system create secret tls traefik-dashboard-tls --cert=".certs/kosmos.local-cert.pem" --key=".certs/kosmos.local-key.pem" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
	@printf "Added certificates as a secret\n"

.set-app-secrets:
	if [ -z "$(APP)" ]; then echo "APP is required"; exit 1; fi
	case "$(APP)" in \
		mariadb) $(MAKE) set-mariadb-secrets ;; \
		openbao) $(MAKE) set-openbao-secrets ;; \
		valkey) $(MAKE) set-valkey-secrets ;; \
		wordpress) $(MAKE) set-wordpress-secrets ;; \
		*) true ;; \
	esac
	if [ "$(APP)" != "valkey" ]; then $(MAKE) .set-app-valkey-secrets APP="$(APP)"; fi

set-openbao-secrets:
	$(MAKE) set-openbao-env-secret
	@printf "Prepared OpenBao bootstrap secrets\n"

set-openbao-env-secret:
	@if [ ! -x "src/apps/openbao/scripts/set-env-secret.sh" ]; then printf "Missing OpenBao env secret script\n"; exit 1; fi; \
	src/apps/openbao/scripts/set-env-secret.sh

.bootstrap-openbao:
	@if [ ! -x "src/apps/openbao/scripts/bootstrap.sh" ]; then printf "Missing OpenBao bootstrap script\n"; exit 1; fi; \
	src/apps/openbao/scripts/bootstrap.sh

set-mariadb-secrets:
	@if [ ! -x "src/apps/mariadb/scripts/set-secrets.sh" ]; then printf "Missing MariaDB secrets script\n"; exit 1; fi; \
	src/apps/mariadb/scripts/set-secrets.sh

set-wordpress-secrets:
	@if [ ! -x "src/apps/wordpress/scripts/set-secrets.sh" ]; then printf "Missing WordPress secrets script\n"; exit 1; fi; \
	src/apps/wordpress/scripts/set-secrets.sh

set-wordpress-php-config:
	@if [ ! -x "src/apps/wordpress/scripts/set-php-config.sh" ]; then printf "Missing WordPress PHP config script\n"; exit 1; fi; \
	src/apps/wordpress/scripts/set-php-config.sh

.seed-wordpress:
	@if [ ! -x "src/apps/wordpress/scripts/seed.sh" ]; then printf "Missing WordPress seed script\n"; exit 1; fi; \
	src/apps/wordpress/scripts/seed.sh
	
set-valkey-secrets:
	@if [ ! -x "src/apps/valkey/scripts/set-secrets.sh" ]; then printf "Missing Valkey secrets script\n"; exit 1; fi; \
	src/apps/valkey/scripts/set-secrets.sh

.set-app-valkey-secrets:
	@if [ ! -x "src/apps/valkey/scripts/set-app-secrets.sh" ]; then printf "Missing Valkey app secrets script\n"; exit 1; fi; \
	APP="$(APP)" src/apps/valkey/scripts/set-app-secrets.sh
