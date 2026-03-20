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
	@mkdir -p storage/logs
	@output_file="storage/logs/wordpress-credentials.txt"; \
	db_name="$$(kubectl --kubeconfig ".kube/config" get secret wordpress-db-credentials -o jsonpath='{.data.database}' 2>/dev/null | base64 -d || true)"; \
	db_user="$$(kubectl --kubeconfig ".kube/config" get secret wordpress-db-credentials -o jsonpath='{.data.username}' 2>/dev/null | base64 -d || true)"; \
	db_password="$$(kubectl --kubeconfig ".kube/config" get secret wordpress-db-credentials -o jsonpath='{.data.password}' 2>/dev/null | base64 -d || true)"; \
	valkey_username="$$(kubectl --kubeconfig ".kube/config" get secret wordpress-valkey-credentials -o jsonpath='{.data.username}' 2>/dev/null | base64 -d || true)"; \
	valkey_password="$$(kubectl --kubeconfig ".kube/config" get secret wordpress-valkey-credentials -o jsonpath='{.data.password}' 2>/dev/null | base64 -d || true)"; \
	if [ -z "$$db_name" ]; then db_name="$${WORDPRESS_DB_NAME:-}"; fi; \
	if [ -z "$$db_user" ]; then db_user="$${WORDPRESS_DB_USER:-}"; fi; \
	if [ -z "$$db_password" ]; then db_password="$${WORDPRESS_DB_PASSWORD:-}"; fi; \
	if [ -z "$$valkey_username" ]; then valkey_username="$${WORDPRESS_VALKEY_USERNAME:-}"; fi; \
	if [ -z "$$valkey_password" ]; then valkey_password="$${WORDPRESS_VALKEY_PASSWORD:-}"; fi; \
	printf "WordPress URL: https://www.kosmos.local\nWordPress Admin User: %s\nWordPress Admin Email: %s\nWordPress Admin Password: %s\nWordPress DB Name: %s\nWordPress DB User: %s\nWordPress DB Password: %s\nWordPress Valkey Username: %s\nWordPress Valkey Password: %s\n" "$${WORDPRESS_ADMIN_USER:-}" "$${WORDPRESS_ADMIN_EMAIL:-}" "$${WORDPRESS_ADMIN_PASSWORD:-}" "$$db_name" "$$db_user" "$$db_password" "$$valkey_username" "$$valkey_password" > "$$output_file"; \
	printf "\n\nCredentials:\n"; \
	cat "$$output_file";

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
	if [ ! -f ".env" ]; then printf "Missing .env file\n"; exit 1; fi
	kubectl --kubeconfig ".kube/config" create secret generic openbao-env --from-env-file=".env" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
	@printf "Added .env as OpenBao injection secret\n"

.bootstrap-openbao:
	@set -euo pipefail; \
	kubectl --kubeconfig ".kube/config" delete pod openbao-0 --ignore-not-found=true >/dev/null; \
	kubectl --kubeconfig ".kube/config" rollout status statefulset/openbao --timeout=300s >/dev/null; \
	pod_name=""; \
	for i in {1..120}; do \
		pod_names="$$(kubectl --kubeconfig ".kube/config" get pods -l app.kubernetes.io/name=openbao --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.metadata.name}{" "}{end}')"; \
		pod_name="$${pod_names%% *}"; \
		if [ -n "$$pod_name" ]; then break; fi; \
		sleep 2; \
	done; \
	if [ -z "$$pod_name" ]; then printf "OpenBao running pod not found\n"; exit 1; fi; \
	status_json="$$(kubectl --kubeconfig ".kube/config" exec "$$pod_name" -- sh -lc 'BAO_ADDR=http://127.0.0.1:8200 bao status -format=json 2>/dev/null || true')"; \
	if printf '%s' "$$status_json" | grep -Eq '"initialized"[[:space:]]*:[[:space:]]*false'; then \
		init_json="$$(kubectl --kubeconfig ".kube/config" exec "$$pod_name" -- sh -lc 'BAO_ADDR=http://127.0.0.1:8200 bao operator init -key-shares=1 -key-threshold=1 -format=json')"; \
		unseal_key="$$(INIT_JSON="$$init_json" python -c 'import json,os;print(json.loads(os.environ["INIT_JSON"])["unseal_keys_b64"][0])')"; \
		root_token="$$(INIT_JSON="$$init_json" python -c 'import json,os;print(json.loads(os.environ["INIT_JSON"])["root_token"])')"; \
		kubectl --kubeconfig ".kube/config" create secret generic openbao-bootstrap --from-literal=unseal-key="$$unseal_key" --from-literal=root-token="$$root_token" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f - >/dev/null; \
		status_json='{"sealed":true}'; \
	fi; \
	unseal_key="$$(kubectl --kubeconfig ".kube/config" get secret openbao-bootstrap -o jsonpath='{.data.unseal-key}' 2>/dev/null | base64 -d || true)"; \
	root_token="$$(kubectl --kubeconfig ".kube/config" get secret openbao-bootstrap -o jsonpath='{.data.root-token}' 2>/dev/null | base64 -d || true)"; \
	if [ -z "$$unseal_key" ] || [ -z "$$root_token" ]; then printf "Missing OpenBao bootstrap credentials\n"; exit 1; fi; \
	if printf '%s' "$$status_json" | grep -Eq '"sealed"[[:space:]]*:[[:space:]]*true'; then \
		kubectl --kubeconfig ".kube/config" exec "$$pod_name" -- sh -lc "BAO_ADDR=http://127.0.0.1:8200 bao operator unseal '$$unseal_key' >/dev/null"; \
	fi; \
	kubectl --kubeconfig ".kube/config" exec "$$pod_name" -- sh -lc "BAO_ADDR=http://127.0.0.1:8200 BAO_TOKEN='$$root_token' bao secrets list -format=json | grep -q '\"kv/\"' || BAO_ADDR=http://127.0.0.1:8200 BAO_TOKEN='$$root_token' bao secrets enable -path=kv kv-v2 >/dev/null"; \
	kubectl --kubeconfig ".kube/config" cp ".env" "$$pod_name:/tmp/kosmos-openbao.env" >/dev/null; \
	kubectl --kubeconfig ".kube/config" exec "$$pod_name" -- env BAO_ADDR=http://127.0.0.1:8200 BAO_TOKEN="$$root_token" sh -lc 'set -euo pipefail; while IFS= read -r line; do case "$$line" in ""|\#*) continue ;; esac; key="$${line%%=*}"; value="$${line#*=}"; bao kv put "kv/kosmos/env/$$key" value="$$value" >/dev/null; done < /tmp/kosmos-openbao.env'; \
	existing_keys_json="$$(kubectl --kubeconfig ".kube/config" exec "$$pod_name" -- env BAO_ADDR=http://127.0.0.1:8200 BAO_TOKEN="$$root_token" sh -lc 'bao kv list -format=json kv/kosmos/env 2>/dev/null || printf "[]"')"; \
	desired_keys_json="$$(python -c 'import json; keys=[]; f=open(".env", encoding="utf-8"); [keys.append((line.strip().split("=", 1)[0])) for line in f if line.strip() and not line.strip().startswith("#") and "=" in line]; print(json.dumps(keys))')"; \
	stale_keys="$$(EXISTING_KEYS_JSON="$$existing_keys_json" DESIRED_KEYS_JSON="$$desired_keys_json" python -c 'import json, os; existing=set(json.loads(os.environ.get("EXISTING_KEYS_JSON", "[]") or "[]")); desired=set(json.loads(os.environ.get("DESIRED_KEYS_JSON", "[]") or "[]")); print("\\n".join(sorted(existing-desired)))')"; \
	if [ -n "$$stale_keys" ]; then \
		while IFS= read -r stale_key; do \
			[ -n "$$stale_key" ] || continue; \
			kubectl --kubeconfig ".kube/config" exec "$$pod_name" -- env BAO_ADDR=http://127.0.0.1:8200 BAO_TOKEN="$$root_token" bao kv metadata delete "kv/kosmos/env/$$stale_key" >/dev/null || true; \
		done <<< "$$stale_keys"; \
	fi; \
	printf "Loaded .env variables into OpenBao and synced service injection secret\n"

set-mariadb-secrets:
	root_password="$${MARIADB_ROOT_PASSWORD:-$${WORDPRESS_DB_ROOT_PASSWORD:-}}"; if [ -z "$$root_password" ]; then printf "MARIADB_ROOT_PASSWORD (or WORDPRESS_DB_ROOT_PASSWORD) must be set in .env\n"; exit 1; fi; kubectl --kubeconfig ".kube/config" create secret generic mariadb-root-credentials --from-literal=root-password="$$root_password" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
	@printf "Added MariaDB root credentials as a secret\n"

set-wordpress-secrets:
	if [ -z "$${WORDPRESS_DB_NAME}" ] || [ -z "$${WORDPRESS_DB_USER}" ] || [ -z "$${WORDPRESS_DB_PASSWORD}" ]; then printf "WORDPRESS_DB_NAME, WORDPRESS_DB_USER and WORDPRESS_DB_PASSWORD must be set in .env\n"; exit 1; fi
	if [ -z "$${WORDPRESS_ADMIN_USER}" ] || [ -z "$${WORDPRESS_ADMIN_PASSWORD}" ] || [ -z "$${WORDPRESS_ADMIN_EMAIL}" ]; then printf "WORDPRESS_ADMIN_USER, WORDPRESS_ADMIN_PASSWORD and WORDPRESS_ADMIN_EMAIL must be set in .env\n"; exit 1; fi
	if [[ "$${WORDPRESS_ADMIN_EMAIL}" != *@*.* ]]; then printf "WORDPRESS_ADMIN_EMAIL must be a valid email address\n"; exit 1; fi
	$(MAKE) set-wordpress-php-config
	kubectl --kubeconfig ".kube/config" create secret generic wordpress-db-credentials --from-literal=database="$${WORDPRESS_DB_NAME}" --from-literal=username="$${WORDPRESS_DB_USER}" --from-literal=password="$${WORDPRESS_DB_PASSWORD}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
	@printf "Added WordPress DB credentials as a secret\n"

set-wordpress-php-config:
	if [ ! -f ".ai/tmp/wordpress/php/kosmos.ini" ]; then printf "Missing WordPress PHP settings file at .ai/tmp/wordpress/php/kosmos.ini\n"; exit 1; fi
	kubectl --kubeconfig ".kube/config" create configmap wordpress-php-config --from-file=kosmos.ini=".ai/tmp/wordpress/php/kosmos.ini" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
	@printf "Added WordPress PHP settings as a configmap\n"

.seed-wordpress:
	if [ ! -f "src/apps/wordpress/bootstrap/seed-wordpress.php" ]; then printf "Missing WordPress seed script at src/apps/wordpress/bootstrap/seed-wordpress.php\n"; exit 1; fi
	if [ ! -f "src/apps/wordpress/bootstrap/repair-db.php" ]; then printf "Missing WordPress DB repair script at src/apps/wordpress/bootstrap/repair-db.php\n"; exit 1; fi
	if [ ! -d ".ai/tmp/wordpress/bootstrap/seed-content" ]; then printf "Missing WordPress seed content at .ai/tmp/wordpress/bootstrap/seed-content\n"; exit 1; fi
	kubectl --kubeconfig ".kube/config" rollout status statefulset/mariadb --timeout=300s >/dev/null
	kubectl --kubeconfig ".kube/config" wait --for=condition=Ready pod/mariadb-0 --timeout=180s >/dev/null
	pod_name=""; for i in {1..120}; do pod_names="$$(kubectl --kubeconfig ".kube/config" get pods -l app.kubernetes.io/name=wordpress --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.metadata.name}{" "}{end}')"; pod_name="$${pod_names%% *}"; if [ -n "$$pod_name" ]; then break; fi; sleep 2; done; if [ -z "$$pod_name" ]; then printf "WordPress running pod not found for seeding\n"; exit 1; fi; kubectl --kubeconfig ".kube/config" exec "$$pod_name" -- mkdir -p /tmp/kosmos-seed && kubectl --kubeconfig ".kube/config" cp "src/apps/wordpress/bootstrap/seed-wordpress.php" "$$pod_name:/tmp/kosmos-seed/seed-wordpress.php" && kubectl --kubeconfig ".kube/config" cp "src/apps/wordpress/bootstrap/repair-db.php" "$$pod_name:/tmp/kosmos-seed/repair-db.php" && kubectl --kubeconfig ".kube/config" cp ".ai/tmp/wordpress/bootstrap/seed-content" "$$pod_name:/tmp/kosmos-seed/seed-content" && kubectl --kubeconfig ".kube/config" exec "$$pod_name" -- env WORDPRESS_ADMIN_EMAIL="$${WORDPRESS_ADMIN_EMAIL}" WORDPRESS_ADMIN_PASSWORD="$${WORDPRESS_ADMIN_PASSWORD}" WORDPRESS_ADMIN_USER="$${WORDPRESS_ADMIN_USER}" WORDPRESS_DB_HOST="mariadb:3306" WORDPRESS_DB_NAME="$${WORDPRESS_DB_NAME}" WORDPRESS_DB_PASSWORD="$${WORDPRESS_DB_PASSWORD}" WORDPRESS_DB_USER="$${WORDPRESS_DB_USER}" WORDPRESS_SITE_TITLE="$${WORDPRESS_SITE_TITLE:-Kosmos}" WORDPRESS_SITE_URL="https://www.kosmos.local" bash -lc 'set -euo pipefail; wp_cli=/tmp/kosmos-seed/wp; if [ ! -x "$$wp_cli" ]; then curl -fsSL "https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar" -o "$$wp_cli"; chmod +x "$$wp_cli"; fi; wp_cmd() { php "$$wp_cli" --allow-root --path=/var/www/html "$$@"; }; if ! wp_cmd core is-installed >/dev/null 2>&1; then php /tmp/kosmos-seed/repair-db.php; wp_cmd core install --url="$${WORDPRESS_SITE_URL}" --title="$${WORDPRESS_SITE_TITLE}" --admin_user="$${WORDPRESS_ADMIN_USER}" --admin_password="$${WORDPRESS_ADMIN_PASSWORD}" --admin_email="$${WORDPRESS_ADMIN_EMAIL}" --skip-email; fi; php /tmp/kosmos-seed/seed-wordpress.php'
	kubectl --kubeconfig ".kube/config" rollout status deployment/wordpress --timeout=300s >/dev/null

set-valkey-secrets:
	if [ -z "$${VALKEY_ADMIN_PASSWORD}" ]; then printf "VALKEY_ADMIN_PASSWORD must be set in .env\n"; exit 1; fi
	acl_content="user default off"$$'\n'; \
	acl_content+="user admin on >$${VALKEY_ADMIN_PASSWORD} ~* &* +@all"$$'\n'; \
	for app_k8s_dir in src/apps/*/k8s; do \
		[ -d "$$app_k8s_dir" ] || continue; \
		app="$${app_k8s_dir#src/apps/}"; \
		app="$${app%/k8s}"; \
		if [ "$$app" = "_template" ] || [ "$$app" = "valkey" ]; then continue; fi; \
		app_upper="$$app"; \
		app_upper="$${app_upper^^}"; \
		app_upper="$${app_upper//-/_}"; \
		username_var="$${app_upper}_VALKEY_USERNAME"; \
		password_var="$${app_upper}_VALKEY_PASSWORD"; \
		prefix_var="$${app_upper}_VALKEY_PREFIX"; \
		username="$${!username_var:-$$app}"; \
		password="$${!password_var:-}"; \
		prefix="$${!prefix_var:-$$app:}"; \
		if [ -z "$$password" ]; then continue; fi; \
		acl_content+="user $$username on >$$password ~$$prefix* &* +@all"$$'\n'; \
	done; \
	kubectl --kubeconfig ".kube/config" create secret generic valkey-acl --from-literal=users.acl="$$acl_content" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
	kubectl --kubeconfig ".kube/config" create secret generic valkey-admin-credentials --from-literal=username="admin" --from-literal=password="$${VALKEY_ADMIN_PASSWORD}" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
	@printf "Added Valkey ACL and admin credentials as secrets\n"

.set-app-valkey-secrets:
	if [ -z "$(APP)" ]; then echo "APP is required"; exit 1; fi
	app_upper="$(APP)"; app_upper="$${app_upper^^}"; app_upper="$${app_upper//-/_}"; username_var="$${app_upper}_VALKEY_USERNAME"; password_var="$${app_upper}_VALKEY_PASSWORD"; database_var="$${app_upper}_VALKEY_DATABASE"; prefix_var="$${app_upper}_VALKEY_PREFIX"; username="$${!username_var:-$(APP)}"; password="$${!password_var:-}"; database="$${!database_var:-0}"; prefix="$${!prefix_var:-$(APP):}"; if [ -z "$$password" ]; then if [ "$(APP)" = "wordpress" ]; then echo "WORDPRESS_VALKEY_PASSWORD must be set in .env"; exit 1; fi; exit 0; fi; kubectl --kubeconfig ".kube/config" create secret generic "$(APP)-valkey-credentials" --from-literal=host="valkey" --from-literal=port="6379" --from-literal=username="$$username" --from-literal=password="$$password" --from-literal=database="$$database" --from-literal=prefix="$$prefix" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
	echo "Added $(APP) Valkey credentials as a secret"
