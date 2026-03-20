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
	sudo systemctl start k3s
	echo "K3s is up, waiting for all services to be running..."
	for i in {1..60}; do kubectl --kubeconfig ".kube/config" get nodes >/dev/null 2>&1 && break; sleep 2; done
	kubectl --kubeconfig ".kube/config" get nodes >/dev/null 2>&1 || (echo "K3s API did not become ready in time"; exit 1)
	kubectl --kubeconfig ".kube/config" wait --for=condition=Ready node --all --timeout=180s
	kubectl --kubeconfig ".kube/config" wait --for=condition=Available -n kube-system deployment/traefik --timeout=180s
	kubectl --kubeconfig ".kube/config" rollout status -n kube-system deployment/traefik --timeout=180s
	echo "K3s is up and all services are ready"

down:
	sudo systemctl stop k3s
	if [ -x /usr/local/bin/k3s-killall.sh ]; then mkdir -p storage/logs && if ! sudo /usr/local/bin/k3s-killall.sh > storage/logs/k3s-killall-down.log 2>&1; then echo "k3s-killall.sh failed, check storage/logs/k3s-killall-down.log"; exit 1; fi; fi
	echo "Systemd k3s is down"
	if command -v k3d >/dev/null 2>&1; then k3d cluster delete kosmos-local >/dev/null 2>&1 || true; fi
	ids="$$(docker ps -aq --filter 'name=^k3d-kosmos-local-')"; if [ -n "$$ids" ]; then docker rm -f $$ids >/dev/null 2>&1 || true; fi
	docker rm -f registry >/dev/null 2>&1 || true
	echo "Project cluster and related runtimes are down"

purge:
	sudo systemctl stop k3s
	if command -v k3s-killall.sh >/dev/null 2>&1; then mkdir -p storage/logs && if ! sudo k3s-killall.sh > storage/logs/k3s-killall.log 2>&1; then echo "k3s-killall.sh failed, check storage/logs/k3s-killall.log"; exit 1; fi; fi
	echo "k3s-killall output saved to storage/logs/k3s-killall.log"
	echo "Systemd k3s and remaining k3s processes are down"

apply:
	kubectl --kubeconfig ".kube/config" wait --for=condition=Available -n kube-system deployment/traefik --timeout=180s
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
	kubectl --kubeconfig ".kube/config" rollout status -n kube-system deployment/traefik --timeout=180s
	echo "K3s configs applied"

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

.apply:
	if [ -z "$(APP)" ]; then echo "APP is required"; exit 1; fi
	if [ ! -d "src/apps/$(APP)/k8s" ]; then echo "Missing app k8s directory: src/apps/$(APP)/k8s"; exit 1; fi
	kubectl --kubeconfig ".kube/config" apply -f "src/apps/$(APP)/k8s"

.delete:
	if [ -z "$(APP)" ]; then echo "APP is required"; exit 1; fi
	if [ ! -d "src/apps/$(APP)/k8s" ]; then echo "Missing app k8s directory: src/apps/$(APP)/k8s"; exit 1; fi
	kubectl --kubeconfig ".kube/config" delete -f "src/apps/$(APP)/k8s" --ignore-not-found=true

certificates:
	mkdir -p ".certs"
	rm -f .certs/*.pem
	mkcert -install
	mkcert -cert-file ".certs/kosmos.local-cert.pem" -key-file ".certs/kosmos.local-key.pem" *.kosmos.local localhost2 127.0.0.2

set-certificates-secret:
	kubectl --kubeconfig ".kube/config" -n kube-system create secret tls traefik-dashboard-tls --cert=".certs/kosmos.local-cert.pem" --key=".certs/kosmos.local-key.pem" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
	echo "Added certificates as a secret"
