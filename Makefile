# Mute all `make` specific output. Comment this out to get some debug information.
# The list is a variable so `qa` can tell a branch name from a target it would
# otherwise shadow.
# Remote environments: the lifecycle verbs with the environment appended.
REMOTE_ENVS := demo staging prod
REMOTE_TARGETS := $(foreach env,$(REMOTE_ENVS),up-$(env) down-$(env) purge-$(env) reset-$(env) rebuild-$(env) images-$(env))
PROJECT_TARGETS := reset up rebuild bootstrap wait-ready test unit integration e2e ci-unit ci-integration down purge apply seed info creds \
	host-dns host-dns-check sites-publish sites-rebuild qa qa-down qa-list qa-website qa-website-stop \
	sites-dev sites-dev-stop sites-dev-logs sites-dev-status \
	reset-credentials certificates set-certificates-secret set-secrets set-configs $(REMOTE_TARGETS)

.PHONY: $(PROJECT_TARGETS) \
	seed .wait-traefik .apply .delete .cluster-health-check .ensure-talos-cloud-namespace \
	.apply-app-secrets .apply-app-configs .apply-app-bootstrap .apply-app-seed .run-app-script \
	.require-app-applies .require-real-secrets

.SILENT:
MAKEFLAGS += --no-print-directory
SHELL=/bin/bash
EXEC_SHELL=/bin/bash
# if there is a file or folder with the name of the target, add to the phony list:
#.PHONY:
## SECONDEXPANSION is needed to be able to resolve `psr4: .docker-wrap-$$@` to `psr4: .docker-wrap-psr4`
#.SECONDEXPANSION:

# The platform's name: the one declaration `.env.dist` sets, and the domain,
# the issuer default, the realm, the namespace and the cluster all derive from
# it. The default keeps a checkout working before the file is read.
PLATFORM_NAME ?= talos-cloud

# Freeze command-line values before any $(shell).
$(foreach key,$(filter-out .%,$(.VARIABLES)),$(if $(filter command line,$(origin $(key))),$(eval override $(key) := $$(value $(key)))))
# Caller environment beats the files.
ENV_FILE_KEYS := $(shell cat .env.dist .env 2>/dev/null | sed -n 's/^[[:space:]]*\(export[[:space:]]\{1,\}\)\{0,1\}\([A-Za-z_][A-Za-z0-9_]*\)=.*/\2/p' | sort -u)
$(foreach key,$(ENV_FILE_KEYS),$(if $(filter environment,$(origin $(key))),$(eval _ENV_PRESENT_$(key) := 1)$(eval _ENV_SAVED_$(key) := $$(value $(key)))))
# Layer: .env.dist defaults, then .env overrides.
ifeq (,$(wildcard .env.dist))
$(error .env.dist is missing; run make from the checkout root)
endif
include .env.dist
ifneq (,$(wildcard .env))
	include .env
endif
export
$(foreach key,$(ENV_FILE_KEYS),$(if $(_ENV_PRESENT_$(key)),$(eval override $(key) := $$(_ENV_SAVED_$(key)))))
# A nested make inherits its parent's exported derived values; recompute them
# for this invocation's own TALOS_CLOUD_ENV instead of taking them as overrides.
ifneq ($(MAKELEVEL),0)
$(foreach v,PLATFORM_DOMAIN TALOS_CLOUD_PUBLIC_DOMAIN TALOS_CLOUD_ISSUER TALOS_CLOUD_NAMESPACE KEYCLOAK_REALM_ADMIN_USERNAME KEYCLOAK_USER_USERNAME KEYCLOAK_USER2_USERNAME K3D_CLUSTER,$(if $(filter environment,$(origin $(v))),$(eval undefine $(v))))
endif
# local | demo | staging | prod — an app's ENVIRONMENTS file limits where it is applied.
TALOS_CLOUD_ENV ?= local
# An empty value means the default, as it does in the scripts; override so a
# command-line `TALOS_CLOUD_ENV=` arrives at the same default.
ifeq ($(strip $(TALOS_CLOUD_ENV)),)
override TALOS_CLOUD_ENV := local
endif
# One domain per environment, declared once in src/scripts/env-domain.sh, found
# beside this Makefile so `make -C <dir> -f <path>` works. Both values reach the
# shell quoted, and $(value) keeps them unexpanded, so neither can smuggle a
# quote or a Make function into the lookup. A failed lookup is an error, never
# a silent fallback: an unknown environment must not resolve to a domain.
TALOS_CLOUD_ENV_DOMAIN_SCRIPT := $(wildcard $(dir $(firstword $(MAKEFILE_LIST)))src/scripts/env-domain.sh)
ifeq ($(TALOS_CLOUD_ENV_DOMAIN_SCRIPT),)
$(error src/scripts/env-domain.sh is missing beside the Makefile: the environment domain cannot be derived)
endif
TALOS_CLOUD_ENV_SH := $(subst ','\'',$(value TALOS_CLOUD_ENV))
PLATFORM_NAME_SH := $(subst ','\'',$(value PLATFORM_NAME))
TALOS_CLOUD_ENV_DOMAIN := $(shell bash '$(TALOS_CLOUD_ENV_DOMAIN_SCRIPT)' '$(TALOS_CLOUD_ENV_SH)' '$(PLATFORM_NAME_SH)' 2>/dev/null)
ifeq ($(strip $(TALOS_CLOUD_ENV_DOMAIN)),)
$(error TALOS_CLOUD_ENV must be local, demo, staging or prod: $(value TALOS_CLOUD_ENV))
endif
# The domain is data that reaches a shell regex: read it raw, quote it for the
# shell, and refuse anything outside a bare hostname grammar.
TALOS_CLOUD_ENV_DOMAIN_SH := $(subst ','\'',$(value TALOS_CLOUD_ENV_DOMAIN))
TALOS_CLOUD_ENV_DOMAIN_VALID := $(shell printf '%s\n' '$(TALOS_CLOUD_ENV_DOMAIN_SH)' | grep -Eq '^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]*[a-z0-9])?$$' && echo yes)
ifeq ($(TALOS_CLOUD_ENV_DOMAIN_VALID),)
$(error the environment domain must be a bare domain name: $(value TALOS_CLOUD_ENV_DOMAIN))
endif
# `.env` may pin the domain for a local run; every other environment serves on
# the domain its name declares, so a second answer is refused.
ifeq ($(origin PLATFORM_DOMAIN),undefined)
PLATFORM_DOMAIN := $(TALOS_CLOUD_ENV_DOMAIN)
endif
ifneq ($(TALOS_CLOUD_ENV),local)
ifneq ($(PLATFORM_DOMAIN),$(TALOS_CLOUD_ENV_DOMAIN))
$(error PLATFORM_DOMAIN must be $(TALOS_CLOUD_ENV_DOMAIN) for TALOS_CLOUD_ENV=$(TALOS_CLOUD_ENV): $(value PLATFORM_DOMAIN))
endif
endif
# The environment's public domain — the name the remote-environment scripts use.
TALOS_CLOUD_PUBLIC_DOMAIN := $(PLATFORM_DOMAIN)
# The domain escaped for a regex, for manifests that match a hostname.
PLATFORM_DOMAIN_RE := $(subst .,\.,$(value PLATFORM_DOMAIN))
# The realm's public issuer. `.env` wins when it sets one; the default derives
# from the platform's name, so a checkout without one still renders a value.
TALOS_CLOUD_ISSUER ?= https://auth.$(PLATFORM_DOMAIN)/realms/$(PLATFORM_NAME)
# Expand once and freeze: a recursive default or an override reaches the shell
# as plain text, never as a Make expression.
override TALOS_CLOUD_ISSUER := $(TALOS_CLOUD_ISSUER)
export TALOS_CLOUD_ISSUER
# Refuse a malformed issuer here: it must never reach a rendered manifest.
# The value is quoted for the shell (a single quote is escaped) so an override
# can never become a command.
TALOS_CLOUD_ISSUER_SH := $(subst ','\'',$(TALOS_CLOUD_ISSUER))
TALOS_CLOUD_ISSUER_RE := ^https://[a-z0-9]([a-z0-9-]*[a-z0-9])?\.$(PLATFORM_DOMAIN_RE)(/[A-Za-z0-9_~-][A-Za-z0-9._~-]*)*/realms/$(PLATFORM_NAME)$$
TALOS_CLOUD_ISSUER_VALID := $(shell printf '%s\n' '$(TALOS_CLOUD_ISSUER_SH)' | grep -Eq '$(TALOS_CLOUD_ISSUER_RE)' && echo yes)
ifeq ($(TALOS_CLOUD_ISSUER_VALID),)
$(error TALOS_CLOUD_ISSUER must be https://<host>.$(PLATFORM_DOMAIN)[/<prefix>]/realms/$(PLATFORM_NAME): $(value TALOS_CLOUD_ISSUER))
endif
# Still one declaration: Keycloak's host and the routes are derived from it, so
# an override cannot leave them publishing the old address.
TALOS_CLOUD_ISSUER_REALM := $(lastword $(subst /, ,$(value TALOS_CLOUD_ISSUER)))
# Scheme and host only; the path prefix travels separately.
TALOS_CLOUD_ISSUER_ORIGIN := $(shell printf '%s\n' '$(TALOS_CLOUD_ISSUER_SH)' | sed -E 's#^([A-Za-z][A-Za-z0-9+.-]*://[^/]+).*#\1#')
TALOS_CLOUD_ISSUER_HOST := $(lastword $(subst ://, ,$(TALOS_CLOUD_ISSUER_ORIGIN)))
TALOS_CLOUD_ISSUER_PATH := $(shell printf '%s\n' '$(TALOS_CLOUD_ISSUER_SH)' | sed -E 's#^[A-Za-z][A-Za-z0-9+.-]*://[^/]+##')
TALOS_CLOUD_ISSUER_PREFIX := $(patsubst %/realms/$(TALOS_CLOUD_ISSUER_REALM),%,$(TALOS_CLOUD_ISSUER_PATH))
# Keycloak serves under the prefix the proxy forwards unchanged.
TALOS_CLOUD_ISSUER_HTTP_PATH := $(if $(TALOS_CLOUD_ISSUER_PREFIX),$(TALOS_CLOUD_ISSUER_PREFIX),/)

TALOS_CLOUD_NAMESPACE ?= $(PLATFORM_NAME)
# The declared realm logins follow the platform's name and domain.
KEYCLOAK_REALM_ADMIN_USERNAME ?= $(PLATFORM_NAME)-admin@$(PLATFORM_DOMAIN)
KEYCLOAK_USER_USERNAME ?= user1@$(PLATFORM_DOMAIN)
KEYCLOAK_USER2_USERNAME ?= user2@$(PLATFORM_DOMAIN)
# The forge's OIDC source name: registration and the
# proxy login redirect both carry it.
FORGEJO_IDENTITY_NAME ?= TalosCloud
export FORGEJO_IDENTITY_NAME
# Root is the main checkout, never the worktree.
TALOS_CLOUD_GIT_COMMON_DIR := $(shell git rev-parse --git-common-dir 2>/dev/null)
TALOS_CLOUD_PROJECT_ROOT ?= $(if $(TALOS_CLOUD_GIT_COMMON_DIR),$(abspath $(TALOS_CLOUD_GIT_COMMON_DIR)/..),$(CURDIR))

# The platform site's own Astro project, and where its dev server listens.
SITE_PROJECT ?= src/apps/sites/platform
SITE_DEV_HOST ?= 127.0.0.1
SITE_DEV_PORT ?= 4321

# The cluster is a k3d cluster: k3s in Docker, so the HelmChart CRs, the bundled
# Traefik and CoreDNS all behave as they did under the old systemd install.
K3D_CLUSTER ?= $(PLATFORM_NAME)
K3D_API_HOST ?= 127.0.0.2
# Extra host address the ingress (80/443) is published on, for devices on the
# LAN; empty publishes on the loopback alias alone. A host equal to the loopback
# alias would map the same port twice, so it maps nothing.
K3D_LAN_HOST ?=
K3D_API_PORT ?= 6443
K3D_LAN_PORT_MAPS := $(if $(filter-out $(K3D_API_HOST),$(K3D_LAN_HOST)),--port "$(K3D_LAN_HOST):80:80@loadbalancer" --port "$(K3D_LAN_HOST):443:443@loadbalancer")
# The cluster's Docker network. Kept out of Docker's default 172.16/12 pool on
# purpose: that is where most VPNs live, and a bridge landing on a VPN subnet
# makes the VPN's hosts unreachable. 198.18.0.0/15 is reserved for benchmarking,
# so it collides with nothing in practice; override it if it ever does.
K3D_SUBNET ?= 198.18.0.0/16

# The cluster's address ranges, named once because a NetworkPolicy has to state
# them and a k3s or k3d change moves them silently.
TALOS_CLOUD_CLUSTER_CIDR ?= 10.42.0.0/16
TALOS_CLOUD_SERVICE_CIDR ?= 10.43.0.0/16
TALOS_CLOUD_NODE_CIDR ?= 172.31.0.0/16
TALOS_CLOUD_EDGE_CIDR ?= 198.18.0.0/15

# The Talk TURN server's host port mappings: its UDP listener and a bounded
# relay range, one mapping each because every relay port also needs a Service
# port. The talk module's manifest carries the same range.
TALK_TURN_RELAY_FIRST := 49160
TALK_TURN_RELAY_LAST := 49191
TALK_TURN_PORT_MAPS := 3478:3478/udp@loadbalancer \
	$(foreach port,$(shell seq $(TALK_TURN_RELAY_FIRST) $(TALK_TURN_RELAY_LAST)),$(port):$(port)/udp@loadbalancer)

reset: purge up test creds

up:
	@printf "\n==> Bringing cluster up\n"
	mkdir -p storage/logs .kube
	# The node shares the host filesystem, so kubelet's 85% image-GC ceiling
	# prunes the locally imported images on a busy disk; keep them until 95%.
	if k3d cluster list --no-headers "$(K3D_CLUSTER)" 2>/dev/null | grep -q "$(K3D_CLUSTER)"; then \
		node_cmd="$$(docker inspect "k3d-$(K3D_CLUSTER)-server-0" --format '{{json .Config.Cmd}}' 2>/dev/null || true)"; \
		if ! grep -Fq -- 'image-gc-high-threshold=95' <<< "$$node_cmd" || ! grep -Fq -- 'image-gc-low-threshold=90' <<< "$$node_cmd"; then \
			printf "Cluster %s predates the kubelet image-GC fix; run 'make purge && make up' to recreate it\n" "$(K3D_CLUSTER)"; \
			exit 1; \
		fi; \
		k3d cluster start "$(K3D_CLUSTER)"; \
		# A cluster created before the SSH mapping existed gets it added here; \
		# a duplicate add is refused and harmless. \
		k3d cluster edit "$(K3D_CLUSTER)" --port-add "$(K3D_API_HOST):2222:22@loadbalancer" >/dev/null 2>&1 || true; \
		# The Talk TURN listener and relay ports get the same backfill in one edit. \
		k3d cluster edit "$(K3D_CLUSTER)" $(foreach mapping,$(TALK_TURN_PORT_MAPS),--port-add "$(K3D_API_HOST):$(mapping)") >/dev/null 2>&1 || true; \
		# A configured LAN publish host gets the ingress mapped the same way, \
		# skipped when the load balancer already publishes it; a refused edit \
		# re-creates the proxy, and a real failure stops the run. \
		if [ -n "$(K3D_LAN_HOST)" ] && [ "$(K3D_LAN_HOST)" != "$(K3D_API_HOST)" ]; then \
			mapped="$$(docker port "k3d-$(K3D_CLUSTER)-serverlb" 2>/dev/null || true)"; \
			if ! grep -Fq -- "-> $(K3D_LAN_HOST):80" <<<"$$mapped" || ! grep -Fq -- "-> $(K3D_LAN_HOST):443" <<<"$$mapped"; then \
				k3d cluster edit "$(K3D_CLUSTER)" --port-add "$(K3D_LAN_HOST):80:80@loadbalancer" --port-add "$(K3D_LAN_HOST):443:443@loadbalancer"; \
			fi; \
		fi; \
	else \
		bash scripts/check-subnet.sh "$(K3D_SUBNET)" "$(K3D_CLUSTER)" || exit 1; \
		k3d cluster create "$(K3D_CLUSTER)" \
			--subnet "$(K3D_SUBNET)" \
			--api-port "$(K3D_API_HOST):$(K3D_API_PORT)" \
			--port "$(K3D_API_HOST):80:80@loadbalancer" \
			--port "$(K3D_API_HOST):443:443@loadbalancer" \
			$(K3D_LAN_PORT_MAPS) \
			--port "$(K3D_API_HOST):2222:22@loadbalancer" \
			$(foreach mapping,$(TALK_TURN_PORT_MAPS),--port "$(K3D_API_HOST):$(mapping)") \
			--volume "$(TALOS_CLOUD_PROJECT_ROOT)/storage:$(TALOS_CLOUD_PROJECT_ROOT)/storage@server:0" \
			--k3s-arg "--disable=traefik@server:0" \
			--k3s-arg "--kubelet-arg=image-gc-high-threshold=95@server:0" \
			--k3s-arg "--kubelet-arg=image-gc-low-threshold=90@server:0" \
			--wait; \
	fi
	k3d kubeconfig get "$(K3D_CLUSTER)" > .kube/config
	chmod 600 .kube/config
	@printf "Waiting for Kubernetes API and core services...\n"
	# On a cold start the load balancer can exit while k3s is still initialising,
	# leaving no API endpoint. A second helper start brings it back — measured at
	# ~6s from the restart to a reachable API.
	@ready=0; for attempt in 1 2 3; do \
	  for i in $$(seq 1 30); do \
	    if kubectl --kubeconfig ".kube/config" get nodes >/dev/null 2>&1; then ready=1; break; fi; \
	    sleep 2; \
	  done; \
	  if [ "$$ready" = 1 ]; then break; fi; \
	  printf "  API not reachable yet; restarting the cluster's helpers\n"; \
	  k3d cluster start "$(K3D_CLUSTER)" >/dev/null 2>&1 || true; \
	done; \
	if [ "$$ready" != 1 ]; then printf "K3d API did not become ready in time\n"; exit 1; fi
	kubectl --kubeconfig ".kube/config" wait --for=condition=Ready node --all --timeout=180s
	# The namespace needs a live API, so it comes after the wait: on a restart the
	# API takes a few seconds longer than the container reports "started".
	$(MAKE) .ensure-talos-cloud-namespace
	$(MAKE) .wait-traefik
	$(MAKE) wait-ready
	@if ! (cd tests/e2e && node -e "require('playwright')" ) 2>/dev/null; then printf "e2e: run \"cd tests/e2e && npm ci && npx playwright install chromium\"\n"; fi
	# Images built on the host do not survive a purge: the cluster's image store
	# goes with it, so every app that ships a build script is re-imported here.
	for app_dir in src/apps/*/; do \
		app="$${app_dir#src/apps/}"; app="$${app%/}"; \
		if [ -x "src/apps/$$app/scripts/build-image.sh" ]; then \
			src/apps/$$app/scripts/build-image.sh; \
		fi; \
	done
	# A cluster created from nothing holds no pods, so up finishes the job; a
	# restarted cluster keeps them and skips this. A probe that fails must fail
	# up, or an unreachable API would read as an empty cluster.
	@workloads="$$(kubectl --kubeconfig ".kube/config" -n "$(TALOS_CLOUD_NAMESPACE)" get pods --no-headers 2>/dev/null)" \
		|| { printf "Cannot read the cluster's workloads\n"; exit 1; }; \
	if [ -z "$$workloads" ]; then \
		printf "\n==> Cluster is empty; applying manifests and seeding\n"; \
		$(MAKE) bootstrap; \
	fi
	@printf "Cluster is up and all services are ready\n"

# postgresql and valkey come before the rest in the apply loop too, so a plain
# `make apply` reaches them first; this pass applies them before anything is
# seeded, and asserts readiness again before the loop reads them.
bootstrap:
	$(MAKE) apply APP=postgresql
	$(MAKE) apply APP=valkey
	$(MAKE) apply
	$(MAKE) seed
	$(MAKE) wait-ready

.wait-traefik:
	# k3s ships Traefik 2.x, so the cluster is created with it disabled and the
	# app's own HelmChart is the only ingress controller. Installing it here keeps
	# `make up` self-sufficient: a fresh cluster has an ingress before any apply.
	# The pod mounts the CrowdSec bouncer key, so the secret must exist before the
	# chart does — a fresh cluster has no apply loop before this point.
	TALOS_CLOUD_NAMESPACE="$(TALOS_CLOUD_NAMESPACE)" TALOS_CLOUD_ENV="$(TALOS_CLOUD_ENV)" src/apps/traefik/scripts/set-secrets.sh
	kubectl --kubeconfig ".kube/config" apply -f src/apps/traefik/k8s/helmchart.yaml
	# HelmController must pull the chart, render templates, and create the
	# Deployment. This polling loop (up to 180s) is necessary for boot resilience.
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

test: unit integration e2e

# The sign-up form's own logic — what a login may be, and the account it creates —
# against a stubbed provider: no cluster, no browser. Every shell file is parsed
# here too: a syntax error in a script is invisible to the greps above it.
unit:
	@printf "\n==> Running unit tests\n"
	@for script in $$(git ls-files '*.sh'); do bash -n "$$script" || { printf "shell syntax error: %s\n" "$$script"; exit 1; }; done
	@for script in $$(git ls-files '*.js' '*.mjs' '*.cjs'); do node --check "$$script" || { printf "JavaScript syntax error: %s\n" "$$script"; exit 1; }; done
	@node --test src/apps/sites/test/*.test.js src/apps/s3-gateway/test/*.test.js src/design-system/test/*.test.js tests/e2e/helpers/totp.test.js
	@PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s src/apps/nextcloud/app/export -p 'test_*.py'

.cluster-health-check:
	bash "tests/Integration/cluster-services-valid-state.sh"

integration:
	@printf "\n==> Running integration tests\n"
ifeq ($(strip $(FILE)),)
	@shopt -s nullglob globstar; test_scripts=(tests/Integration/**/*.sh); if [ "$${#test_scripts[@]}" -eq 0 ]; then printf "No integration tests found under tests/Integration\n"; exit 1; fi; failed=(); for test_script in "$${test_scripts[@]}"; do printf -- "- %s\n" "$$test_script"; started=$$(date +%s); bash "$$test_script"; rc=$$?; printf "  done in %ss\n" "$$(( $$(date +%s) - started ))"; if [ "$$rc" -ne 0 ]; then failed+=("$$test_script"); fi; done; if [ "$${#failed[@]}" -gt 0 ]; then printf "\n%d integration test(s) failed:\n" "$${#failed[@]}"; printf "  - %s\n" "$${failed[@]}"; exit 1; fi
else
	@if [ ! -f "$(FILE)" ]; then printf "Error: Test file '%s' does not exist\n" "$(FILE)"; exit 1; fi
	@printf -- "- %s\n" "$(FILE)"
	@bash "$(FILE)"
endif

# What CI can run: GitHub-hosted runners have no cluster, so the integration
# tests that declare `# requires-cluster` stay behind. Everything else, and the
# unit suite, needs no cluster at all. `make test` still runs the whole suite.
ci-unit: unit

ci-integration:
	@printf "\n==> Running integration tests that need no cluster\n"
	@shopt -s nullglob globstar; test_scripts=(tests/Integration/**/*.sh); if [ "$${#test_scripts[@]}" -eq 0 ]; then printf "No integration tests found under tests/Integration\n"; exit 1; fi; failed=(); for test_script in "$${test_scripts[@]}"; do if grep -qE '^# requires-cluster' "$$test_script"; then printf -- "- %s (skipped: requires a cluster)\n" "$$test_script"; continue; fi; printf -- "- %s\n" "$$test_script"; started=$$(date +%s); bash "$$test_script"; rc=$$?; printf "  done in %ss\n" "$$(( $$(date +%s) - started ))"; if [ "$$rc" -ne 0 ]; then failed+=("$$test_script"); fi; done; if [ "$${#failed[@]}" -gt 0 ]; then printf "\n%d integration test(s) failed:\n" "$${#failed[@]}"; printf "  - %s\n" "$${failed[@]}"; exit 1; fi

e2e:
	@printf "\n==> Running e2e tests\n"
ifeq ($(strip $(FILE)),)
	@cd tests/e2e && npx playwright test
else
	@if [ -f "tests/e2e/$(FILE)" ]; then target="tests/e2e/$(FILE)"; \
	elif [ -f "$(FILE)" ]; then target="$(FILE)"; \
	else printf "Error: Test file '%s' does not exist\n" "$(FILE)"; exit 1; fi; \
	rel="$$(realpath --relative-to="$(CURDIR)/tests/e2e" "$$target")"; \
	case "$$rel" in \
		../*|..|"") printf "Error: Test file '%s' is outside tests/e2e\n" "$(FILE)"; exit 1 ;; \
	esac; \
	cd tests/e2e && npx playwright test "$$rel"
endif

down:
	@printf "\n==> Bringing cluster down\n"
	if k3d cluster list --no-headers "$(K3D_CLUSTER)" 2>/dev/null | grep -q "$(K3D_CLUSTER)"; then k3d cluster stop "$(K3D_CLUSTER)"; fi
	@printf "Cluster %s is stopped; state is kept for the next 'make up'\n" "$(K3D_CLUSTER)"

purge:
	@printf "\n==> Purging the cluster\n"
	$(MAKE) down
	if k3d cluster list --no-headers "$(K3D_CLUSTER)" 2>/dev/null | grep -q "$(K3D_CLUSTER)"; then k3d cluster delete "$(K3D_CLUSTER)"; fi
	@printf "Cluster state has been purged\n"
	rm -rf .kube
	# The node writes its persistent data as root through the bind mount, so the
	# host user cannot remove it. A throwaway container can, without root on the host.
	docker run --rm -v "$(TALOS_CLOUD_PROJECT_ROOT)/storage:/storage" busybox:latest sh -c 'rm -rf /storage/*'
	@printf "Cluster local artifacts has been purged\n"
	@printf "Done! Run 'make up' to start with a clean cluster\n"

# Local rebuild: wipe the cluster but keep the storage/ data, then bring it up.
rebuild: down
	@printf "\n==> Rebuilding the cluster (keeping storage data)\n"
	if k3d cluster list --no-headers "$(K3D_CLUSTER)" 2>/dev/null | grep -q "$(K3D_CLUSTER)"; then k3d cluster delete "$(K3D_CLUSTER)"; fi
	rm -rf .kube
	@printf "Cluster wiped; storage/ is kept for the next 'make up'\n"
	$(MAKE) up

# Remote environments: one recipe per verb, each handed the environment as
# TALOS_CLOUD_ENV. up provisions or starts, down stops keeping state, rebuild
# replaces the server keeping its volume and data, purge destroys everything
# including data, reset is purge + up. See src/platform/tofu/env/README.md.
define REMOTE_ENV_RULES
up-$(1): ; TALOS_CLOUD_ENV=$(1) src/scripts/env-up.sh
down-$(1): ; TALOS_CLOUD_ENV=$(1) src/scripts/env-down.sh
purge-$(1): ; TALOS_CLOUD_ENV=$(1) src/scripts/env-purge.sh
reset-$(1): ; $(MAKE) purge-$(1) && $(MAKE) up-$(1)
rebuild-$(1): ; TALOS_CLOUD_ENV=$(1) src/scripts/env-rebuild.sh
images-$(1): ; TALOS_CLOUD_ENV=$(1) src/scripts/env-images.sh
endef
$(foreach env,$(REMOTE_ENVS),$(eval $(call REMOTE_ENV_RULES,$(env))))

# Watched before any hook runs: a credential still holding its .env.dist
# placeholder is refused, whatever script would have written it. The "generate
# and keep" secrets are excepted: their placeholder is the documented signal.
.require-real-secrets:
	@env_name="$(TALOS_CLOUD_ENV)"; env_name="$${env_name:-local}"; \
	if [ "$$env_name" != "local" ]; then \
		offenders="$$(env | grep -E '^[A-Z0-9_]+_(PASSWORD|SECRET|TOKEN|KEY)=CHANGE_ME' | cut -d= -f1 | grep -vxE 'EURO_OFFICE_JWT_SECRET|CROWDSEC_BOUNCER_KEY|TALK_SIGNALING_SECRET|TALK_TURN_SECRET|TALK_INTERNAL_SECRET|WHITEBOARD_JWT_SECRET' | sort)"; \
		if [ -n "$$offenders" ]; then \
			printf 'refused: template credentials still set in %s:\n%s\n' "$$env_name" "$$offenders" >&2; \
			exit 1; \
		fi; \
	fi

apply: .require-real-secrets
	@printf "\n==> Applying manifests to the cluster\n"
ifneq ($(strip $(APP)),)
	$(MAKE) .require-app-applies APP="$(APP)"
endif
	if [[ ! -f .certs/$(PLATFORM_DOMAIN)-cert.pem ]]; then $(MAKE) certificates; fi
	$(MAKE) set-certificates-secret
ifeq ($(strip $(APP)),)
	# postgresql, valkey, talk and whiteboard are named before the glob because
	# every consumer reads a Secret or a database this loop creates: the glob
	# alone sorts euro-office and nextcloud ahead of them.
	seen=""; for app_k8s_dir in src/apps/postgresql/k8s src/apps/valkey/k8s src/apps/talk/k8s src/apps/whiteboard/k8s src/apps/*/k8s; do \
		[ -d "$$app_k8s_dir" ] || continue; \
		app="$${app_k8s_dir#src/apps/}"; \
		app="$${app%/k8s}"; \
		case "$$seen " in *" $$app "*) continue ;; esac; \
		seen="$$seen$$app "; \
		if [ "$$app" = "_template" ]; then continue; fi; \
		. src/scripts/app-applies.sh; \
		if ! app_applies "$$app"; then continue; fi; \
		$(MAKE) .apply APP="$$app" || exit 1; \
	done
else
	$(MAKE) .apply APP="$(APP)"
endif
	$(MAKE) .wait-traefik
	if [ -x "src/apps/coredns/scripts/set-coredns-hosts.sh" ]; then log_file="storage/logs/apply-coredns.log"; if ! src/apps/coredns/scripts/set-coredns-hosts.sh >> "$$log_file" 2>&1; then printf "CoreDNS hosts update failed (check %s)\n" "$$log_file"; exit 1; fi; fi
	# Forgejo's OIDC source needs the CoreDNS hosts block above: its discovery
	# URL is the public Keycloak host, which only resolves after that refresh.
	if { [ -z "$(APP)" ] || [ "$(APP)" = "forgejo" ]; } && [ -x "src/apps/forgejo/scripts/register-oidc.sh" ]; then log_file="storage/logs/apply-forgejo-oidc.log"; if ! TALOS_CLOUD_ENV="$(TALOS_CLOUD_ENV)" src/apps/forgejo/scripts/register-oidc.sh >> "$$log_file" 2>&1; then printf "Forgejo OIDC registration failed (check %s)\n" "$$log_file"; exit 1; fi; fi
	@printf "Talos Cloud configs applied\n"
	$(MAKE) creds

host-dns:
	@printf "Teaching the host to resolve *.$(PLATFORM_DOMAIN) needs root, so run:\n"
	@printf "  sudo PLATFORM_NAME=%s K3D_API_HOST=%s%s bash scripts/install-host-dns.sh\n" "$(PLATFORM_NAME)" "$(K3D_API_HOST)" "$(if $(K3D_LAN_HOST), K3D_LAN_HOST=$(K3D_LAN_HOST))"
	@printf "\nCurrent state:\n"
	@bash scripts/check-host-dns.sh || true

host-dns-check:
	@bash scripts/check-host-dns.sh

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

# The cluster is disposable; its data is not. These are the four stores a manifest
# cannot bring back: the databases, the forge, the drive and Garage's object store.
backup:
	TALOS_CLOUD_NAMESPACE="$(TALOS_CLOUD_NAMESPACE)" src/scripts/backup.sh $(if $(DEST),$(DEST),)

restore:
ifndef BACKUP
	$(error BACKUP is required: make restore BACKUP=storage/backups/<stamp> [VERIFY=1])
endif
	TALOS_CLOUD_NAMESPACE="$(TALOS_CLOUD_NAMESPACE)" src/scripts/restore.sh $(if $(VERIFY),--verify,--all) "$(BACKUP)"

creds:
	@if [ ! -x "src/scripts/show-credentials.sh" ]; then printf "Missing consolidated credentials script\n"; exit 1; fi; \
	src/scripts/show-credentials.sh

reset-credentials: .require-real-secrets
	@if [ ! -x "src/scripts/reset-credentials.sh" ]; then printf "Missing reset credentials script\n"; exit 1; fi; \
	TALOS_CLOUD_NAMESPACE="$(TALOS_CLOUD_NAMESPACE)" TALOS_CLOUD_ENV="$(TALOS_CLOUD_ENV)" src/scripts/reset-credentials.sh

.require-app-applies:
	if [ -z "$(APP)" ]; then printf "APP is required\n"; exit 1; fi
	if ! ( . src/scripts/app-applies.sh && app_applies "$(APP)" ); then printf "refused: %s is not applied in %s (see src/apps/%s/DISABLED and ENVIRONMENTS)\n" "$(APP)" "$(TALOS_CLOUD_ENV)" "$(APP)"; exit 1; fi

.apply: .require-app-applies
	if [ ! -d "src/apps/$(APP)/k8s" ]; then printf "Missing app k8s directory: src/apps/$(APP)/k8s\n"; exit 1; fi
	@printf "Applying manifests for $(APP)... "
	$(MAKE) .ensure-talos-cloud-namespace
	mkdir -p storage/logs
	log_file="storage/logs/apply-$(APP).log"; : > "$$log_file"
	log_file="storage/logs/apply-$(APP).log"; if ! $(MAKE) .apply-app-secrets APP="$(APP)" >> "$$log_file" 2>&1; then printf "failed (check %s)\n" "$$log_file"; exit 1; fi
	log_file="storage/logs/apply-$(APP).log"; if ! $(MAKE) .apply-app-configs APP="$(APP)" >> "$$log_file" 2>&1; then printf "failed (check %s)\n" "$$log_file"; exit 1; fi
	log_file="storage/logs/apply-$(APP).log"; if ! (shopt -s nullglob; helm_crds=("src/apps/$(APP)/k8s"/helmchart*.yaml "src/apps/$(APP)/k8s"/helmchart*.yml); for hc in "$${helm_crds[@]}"; do kubectl --kubeconfig ".kube/config" apply -f "$$hc"; done) >> "$$log_file" 2>&1; then printf "failed (check %s)\n" "$$log_file"; exit 1; fi
	log_file="storage/logs/apply-$(APP).log"; if ! (shopt -s nullglob; raw_manifests=(); for f in "src/apps/$(APP)/k8s"/*.yaml "src/apps/$(APP)/k8s"/*.yml; do case "$${f##*/}" in helmchart*) ;; *) raw_manifests+=("$$f") ;; esac; done; helm_crd_count=0; for _hc in "src/apps/$(APP)/k8s"/helmchart*.yaml "src/apps/$(APP)/k8s"/helmchart*.yml; do helm_crd_count=1; break; done; if [ "$${#raw_manifests[@]}" -eq 0 ] && [ "$$helm_crd_count" -eq 0 ]; then printf "No manifests found under src/apps/$(APP)/k8s\n"; exit 1; fi; for manifest in "$${raw_manifests[@]}"; do TALOS_CLOUD_PROJECT_ROOT="$(TALOS_CLOUD_PROJECT_ROOT)" TALOS_CLOUD_CLUSTER_CIDR="$(TALOS_CLOUD_CLUSTER_CIDR)" TALOS_CLOUD_SERVICE_CIDR="$(TALOS_CLOUD_SERVICE_CIDR)" TALOS_CLOUD_NODE_CIDR="$(TALOS_CLOUD_NODE_CIDR)" TALOS_CLOUD_EDGE_CIDR="$(TALOS_CLOUD_EDGE_CIDR)" K3D_API_HOST="$(K3D_API_HOST)" TALOS_CLOUD_ISSUER="$(TALOS_CLOUD_ISSUER)" TALOS_CLOUD_ISSUER_REALM="$(TALOS_CLOUD_ISSUER_REALM)" TALOS_CLOUD_ISSUER_ORIGIN="$(TALOS_CLOUD_ISSUER_ORIGIN)" TALOS_CLOUD_ISSUER_HOST="$(TALOS_CLOUD_ISSUER_HOST)" TALOS_CLOUD_ISSUER_PREFIX="$(TALOS_CLOUD_ISSUER_PREFIX)" TALOS_CLOUD_ISSUER_HTTP_PATH="$(TALOS_CLOUD_ISSUER_HTTP_PATH)" PLATFORM_NAME="$(PLATFORM_NAME)" PLATFORM_DOMAIN="$(PLATFORM_DOMAIN)" PLATFORM_DOMAIN_RE="$(PLATFORM_DOMAIN_RE)" TALOS_CLOUD_NAMESPACE="$(TALOS_CLOUD_NAMESPACE)" FORGEJO_IDENTITY_NAME="$(FORGEJO_IDENTITY_NAME)" PUBLIC_CONTROLLER_CONTACT="$(PUBLIC_CONTROLLER_CONTACT)" PUBLIC_PRIVACY_CONTACT="$(PUBLIC_PRIVACY_CONTACT)" TALOS_CLOUD_ENV="$(TALOS_CLOUD_ENV)" KEYCLOAK_REALM_ADMIN_USERNAME="$(KEYCLOAK_REALM_ADMIN_USERNAME)" envsubst '$$TALOS_CLOUD_PROJECT_ROOT $$TALOS_CLOUD_CLUSTER_CIDR $$TALOS_CLOUD_SERVICE_CIDR $$TALOS_CLOUD_NODE_CIDR $$TALOS_CLOUD_EDGE_CIDR $$K3D_API_HOST $$TALOS_CLOUD_ISSUER $$TALOS_CLOUD_ISSUER_REALM $$TALOS_CLOUD_ISSUER_ORIGIN $$TALOS_CLOUD_ISSUER_HOST $$TALOS_CLOUD_ISSUER_PREFIX $$TALOS_CLOUD_ISSUER_HTTP_PATH $$PLATFORM_NAME $$PLATFORM_DOMAIN $$PLATFORM_DOMAIN_RE $$TALOS_CLOUD_NAMESPACE $$FORGEJO_IDENTITY_NAME $$PUBLIC_CONTROLLER_CONTACT $$PUBLIC_PRIVACY_CONTACT $$TALOS_CLOUD_ENV $$KEYCLOAK_REALM_ADMIN_USERNAME' < "$$manifest" | kubectl --kubeconfig ".kube/config" apply -f -; done) >> "$$log_file" 2>&1; then printf "failed (check %s)\n" "$$log_file"; exit 1; fi
	log_file="storage/logs/apply-$(APP).log"; if ! $(MAKE) .apply-app-bootstrap APP="$(APP)" >> "$$log_file" 2>&1; then printf "failed (check %s)\n" "$$log_file"; exit 1; fi
	log_file="storage/logs/apply-$(APP).log"; if ! $(MAKE) .apply-app-seed APP="$(APP)" >> "$$log_file" 2>&1; then printf "failed (check %s)\n" "$$log_file"; exit 1; fi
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
	# Installing the CA needs root on Linux. When the trust store already accepts
	# it, this is a no-op — and that is the only reason an apply ever needed sudo.
	if ! openssl verify "$$(mkcert -CAROOT)/rootCA.pem" >/dev/null 2>&1; then mkcert -install; fi
	mkcert -cert-file ".certs/$(PLATFORM_DOMAIN)-cert.pem" -key-file ".certs/$(PLATFORM_DOMAIN)-key.pem" "*.$(PLATFORM_DOMAIN)" "$(PLATFORM_DOMAIN)" localhost2 127.0.0.2

set-certificates-secret:
	kubectl --kubeconfig ".kube/config" -n kube-system create secret tls traefik-dashboard-tls --cert=".certs/$(PLATFORM_DOMAIN)-cert.pem" --key=".certs/$(PLATFORM_DOMAIN)-key.pem" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
	kubectl --kubeconfig ".kube/config" -n "$(TALOS_CLOUD_NAMESPACE)" create configmap mkcert-ca --from-file=rootCA.pem="$$(mkcert -CAROOT)/rootCA.pem" --dry-run=client -o yaml | kubectl --kubeconfig ".kube/config" apply -f -
	@printf "Added certificates as a secret\n"

.ensure-talos-cloud-namespace:
	TALOS_CLOUD_NAMESPACE="$(TALOS_CLOUD_NAMESPACE)" envsubst '$$TALOS_CLOUD_NAMESPACE' < src/platform/k8s/namespace.yaml | kubectl --kubeconfig ".kube/config" apply -f - >/dev/null

.apply-app-secrets:
	if [ -z "$(APP)" ]; then printf "APP is required\n"; exit 1; fi
	$(MAKE) .run-app-script APP="$(APP)" SCRIPT="set-secrets.sh"
	if [ "$(APP)" != "valkey" ] && [ ! -f "src/apps/valkey/DISABLED" ] && [ -x "src/apps/valkey/scripts/set-app-secrets.sh" ]; then APP="$(APP)" TALOS_CLOUD_NAMESPACE="$(TALOS_CLOUD_NAMESPACE)" TALOS_CLOUD_ENV="$(TALOS_CLOUD_ENV)" src/apps/valkey/scripts/set-app-secrets.sh; fi

set-secrets: .require-real-secrets
	$(MAKE) .apply-app-secrets APP="$(APP)"

.apply-app-configs:
	@if [ -z "$(APP)" ]; then printf "APP is required\n"; exit 1; fi; \
	for script_name in set-config.sh set-configs.sh set-php-config.sh; do \
		script_path="src/apps/$(APP)/scripts/$$script_name"; \
		if [ -x "$$script_path" ]; then APP="$(APP)" TALOS_CLOUD_NAMESPACE="$(TALOS_CLOUD_NAMESPACE)" TALOS_CLOUD_ENV="$(TALOS_CLOUD_ENV)" "$$script_path"; break; fi; \
	done

set-configs: .require-real-secrets
	$(MAKE) .apply-app-configs APP="$(APP)"

.apply-app-bootstrap:
	if [ -z "$(APP)" ]; then printf "APP is required\n"; exit 1; fi
	$(MAKE) .run-app-script APP="$(APP)" SCRIPT="bootstrap.sh"

.apply-app-seed:
	if [ -z "$(APP)" ]; then printf "APP is required\n"; exit 1; fi
	$(MAKE) .run-app-script APP="$(APP)" SCRIPT="seed.sh"

# Publishes the platform project and the design system into talos-cloud/website. Seeding
# runs once per site, so this is the path a later site change takes to the cluster.
sites-publish:
	@if [ ! -x "src/scripts/publish-platform-site.sh" ]; then printf "Missing publish script\n"; exit 1; fi; \
	TALOS_CLOUD_NAMESPACE="$(TALOS_CLOUD_NAMESPACE)" src/scripts/publish-platform-site.sh publish $(if $(CONTENT),--with-content,)

# Rebuilds the image this app runs and replaces the pods that run it. The tag is
# pulled never, so without the restart a source change stays invisible.
sites-rebuild:
	@if [ ! -x "src/apps/sites/scripts/rebuild.sh" ]; then printf "Missing rebuild script\n"; exit 1; fi; \
	TALOS_CLOUD_NAMESPACE="$(TALOS_CLOUD_NAMESPACE)" K3D_CLUSTER="$(K3D_CLUSTER)" \
		src/apps/sites/scripts/rebuild.sh

# A branch's website on a port of its own, for a look before it merges. The
# branch is put in a worktree if it is not in one, and the port is remembered so
# several branches can be up at once without fighting over 4321.
QA_HOST ?= 127.0.0.1
QA_PORT_BASE ?= 4321

qa-website:
	@if [ -z "$(BRANCH)" ]; then printf "BRANCH is required: make qa-website BRANCH=<branch>\n"; exit 1; fi
	@QA_HOST="$(QA_HOST)" QA_PORT_BASE="$(QA_PORT_BASE)" src/scripts/qa-website.sh start "$(BRANCH)"

qa-website-stop:
	@if [ -z "$(BRANCH)" ]; then printf "BRANCH is required: make qa-website-stop BRANCH=<branch>\n"; exit 1; fi
	@src/scripts/qa-website.sh stop "$(BRANCH)"

# The platform site's own dev server, so a change is visible before it is published.
# Astro runs it in the background; these targets, its three controls.
sites-dev:
	@if [ ! -d "$(SITE_PROJECT)/node_modules" ]; then printf "No dependencies; run \"cd $(SITE_PROJECT) && npm ci\"\n"; exit 1; fi
	cd "$(SITE_PROJECT)" && npm run dev -- --host $(SITE_DEV_HOST) --port $(SITE_DEV_PORT) --background

sites-dev-stop:
	cd "$(SITE_PROJECT)" && npx astro dev stop

sites-dev-logs:
	cd "$(SITE_PROJECT)" && npx astro dev logs $(if $(FOLLOW),--follow,)

sites-dev-status:
	cd "$(SITE_PROJECT)" && npx astro dev status

# A branch's own instance, booted from its worktree; the main checkout is left
# exactly where it is.
#
# `make qa <branch>` or `make qa BRANCH=<branch>`: the branch is put in a
# worktree if it has none, its own namespace and hosts are created, and its site
# is built, published onto the branch's ref and served at `<branch>.talos-cloud.local`
# while the shared instance keeps serving its own. `make qa-down <branch>` takes
# all of it away again; `make qa-list` shows what is up.
qa_targets := qa qa-down qa-list
qa_goals := $(filter $(qa_targets),$(MAKECMDGOALS))
qa_branch_goal := $(firstword $(filter-out $(qa_targets),$(MAKECMDGOALS)))

ifneq ($(qa_goals),)
# The branch reaches the recipe through the environment, never through the shell:
# substituted into the recipe, a quote in a branch name would run commands.
export QA_BRANCH := $(strip $(BRANCH))
export QA_BRANCH_GOAL := $(qa_branch_goal)
endif

qa:
	@branch="$${QA_BRANCH:-$$QA_BRANCH_GOAL}"; \
	if [ -z "$$branch" ]; then printf 'usage: make qa <branch> | make qa BRANCH=<branch>\n'; exit 1; fi; \
	TALOS_CLOUD_NAMESPACE="$(TALOS_CLOUD_NAMESPACE)" src/scripts/qa-branch.sh "$$branch"

qa-down:
	@branch="$${QA_BRANCH:-$$QA_BRANCH_GOAL}"; \
	if [ -z "$$branch" ]; then printf 'usage: make qa-down <branch> | make qa-down BRANCH=<branch>\n'; exit 1; fi; \
	TALOS_CLOUD_NAMESPACE="$(TALOS_CLOUD_NAMESPACE)" src/scripts/qa-down.sh "$$branch"

qa-list:
	@src/scripts/qa-list.sh

# `make qa <branch>` names the branch as a goal; swallow it so make does not look
# for a target by that name. Only when BRANCH= is not given, or `make qa BRANCH=x
# test` would quietly replace the real target. A branch named like a target needs
# BRANCH=; a goal that is not a branch name is a make error, never a QA run.
ifeq ($(strip $(BRANCH)),)
ifneq ($(qa_goals),)
ifneq ($(strip $(qa_branch_goal)),)
# A goal that is already a target would keep its own recipe and prerequisites —
# `make qa reset` would purge the cluster before QA ran.
ifneq ($(filter $(qa_branch_goal),$(PROJECT_TARGETS)),)
$(error make qa <branch>: '$(qa_branch_goal)' is a make target, use BRANCH=$(qa_branch_goal))
endif
$(qa_branch_goal):
	@:
endif
endif
endif

seed: .require-real-secrets
ifeq ($(strip $(APP)),)
	@if [ ! -x "src/scripts/seed-platform.sh" ]; then printf "Missing platform seed script\n"; exit 1; fi; \
	TALOS_CLOUD_NAMESPACE="$(TALOS_CLOUD_NAMESPACE)" DELETION_DIR="$(TALOS_CLOUD_PROJECT_ROOT)/storage/sites/deletions" TALOS_CLOUD_ENV="$(TALOS_CLOUD_ENV)" src/scripts/seed-platform.sh
else
	$(MAKE) .apply-app-seed APP="$(APP)"
endif

.run-app-script:
	if [ -z "$(APP)" ]; then printf "APP is required\n"; exit 1; fi
	if [ -z "$(SCRIPT)" ]; then printf "SCRIPT is required\n"; exit 1; fi
	script="src/apps/$(APP)/scripts/$(SCRIPT)"; if [ -x "$$script" ]; then APP="$(APP)" TALOS_CLOUD_NAMESPACE="$(TALOS_CLOUD_NAMESPACE)" TALOS_CLOUD_ENV="$(TALOS_CLOUD_ENV)" "$$script"; fi
	true
