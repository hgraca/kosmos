#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "TALK MANIFEST TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the Talk high-performance backend and TURN manifests"

WORKLOAD="src/apps/talk/k8s/workload.yaml"
INGRESS="src/apps/talk/k8s/ingress.yaml"
MAKEFILE="Makefile"
[ -f "$WORKLOAD" ] || fail "missing $WORKLOAD"
[ -f "$INGRESS" ] || fail "missing $INGRESS"
workload="$(cat "$WORKLOAD")"

doc() { # <kind> <name>
  awk -v kind="$1" -v name="$2" 'BEGIN{RS="---"} index($0, "kind: " kind) && index($0, "name: " name "\n") {print}' "$WORKLOAD"
}

talk_doc="$(doc Deployment talk)"
turn_doc="$(doc Deployment talk-turn)"
turn_svc="$(doc Service talk-turn)"
[ -n "$talk_doc" ] || fail "missing the talk Deployment"
[ -n "$turn_doc" ] || fail "missing the talk-turn Deployment"
[ -n "$turn_svc" ] || fail "missing the talk-turn Service"

env_block() { # <doc> <env-name>
  awk -v name="$2" '$0 ~ "- name: " name "$" {f=1;next} f && /- name:/{exit} f' <<<"$1"
}

echo "      - checking the images are pinned to a version and a digest"
grep -Eq 'image: ghcr\.io/nextcloud-releases/aio-talk:[0-9]{8}_[0-9]{6}@sha256:[0-9a-f]{64}' <<<"$talk_doc" ||
  fail "the talk high-performance backend must be pinned by date tag and digest"
grep -Eq 'image: coturn/coturn:[0-9.]+-r[0-9]+@sha256:[0-9a-f]{64}' <<<"$turn_doc" ||
  fail "coturn must be pinned by version tag and digest"
if grep -Eq '(aio-talk|coturn):(latest|stable|develop|nightly)' <<<"$workload"; then
  fail "a floating tag is not a pin"
fi
if [ "$(grep -c 'imagePullPolicy: IfNotPresent' <<<"$workload")" -lt 2 ]; then
  fail "the images are pinned, so they are not pulled again on every start"
fi

echo "      - checking the backend points at Nextcloud, this host and the TURN port"
grep -A1 'name: NC_DOMAIN' <<<"$talk_doc" | grep -Fq 'value: cloud.${PLATFORM_DOMAIN}' ||
  fail "the backend must call the drive by its public hostname"
grep -A1 'name: TALK_HOST' <<<"$talk_doc" | grep -Fq 'value: signaling.${PLATFORM_DOMAIN}' ||
  fail "the backend must name the host the TURN server is reachable on"
grep -A1 'name: TALK_PORT' <<<"$talk_doc" | grep -Fq 'value: "3478"' ||
  fail "the TURN port is 3478"
grep -A1 'name: SKIP_CERT_VERIFY' <<<"$talk_doc" | grep -Fq 'value: "false"' ||
  fail "the backend must verify the drive's certificate against the platform CA"
grep -Fq 'name: mkcert-ca' <<<"$talk_doc" || fail "the platform CA must be mounted"
grep -Fq 'mountPath: /usr/local/share/ca-certificates' <<<"$talk_doc" ||
  fail "the backend trusts an extra CA only from /usr/local/share/ca-certificates"

echo "      - checking every shared secret comes from the module's own Secret"
for pair in TURN_SECRET:turn-secret SIGNALING_SECRET:signaling-secret INTERNAL_SECRET:internal-secret; do
  env_name="${pair%%:*}"
  key="${pair##*:}"
  block="$(env_block "$talk_doc" "$env_name")"
  grep -Fq 'name: talk-credentials' <<<"$block" ||
    fail "$env_name must come from talk-credentials, written by set-secrets"
  grep -Fq "key: $key" <<<"$block" || fail "$env_name must use key $key"
  if grep -Fq 'value:' <<<"$block"; then
    fail "$env_name must never be a literal in the manifest"
  fi
done
turn_secret_env="$(env_block "$turn_doc" TURN_SECRET)"
grep -Fq 'name: talk-credentials' <<<"$turn_secret_env" &&
  grep -Fq 'key: turn-secret' <<<"$turn_secret_env" ||
  fail "coturn must read the shared TURN secret from talk-credentials"
if grep -Fq 'value:' <<<"$turn_secret_env"; then
  fail "the TURN secret must never be a literal in the manifest"
fi
pod_ip_env="$(env_block "$turn_doc" POD_IP)"
grep -Fq 'fieldPath: status.podIP' <<<"$pod_ip_env" ||
  fail "coturn must know its pod address for the external-ip mapping"

echo "      - checking the media path: Janus allocates its relay on coturn"
startup_doc="$(doc ConfigMap talk-startup)"
[ -n "$startup_doc" ] || fail "missing the talk-startup ConfigMap"
grep -Fq '[turn]' <<<"$startup_doc" ||
  fail "the signal config must carry a TURN section for the MCU"
grep -Fq 'apikey = ${INTERNAL_SECRET}' <<<"$startup_doc" ||
  fail "the TURN REST API must be protected by the internal secret"
grep -Fq 'secret = ${TURN_SECRET}' <<<"$startup_doc" ||
  fail "the TURN REST API must mint credentials with the TURN secret"
grep -Fq 'servers = turn:talk-turn:3478?transport=udp' <<<"$startup_doc" ||
  fail "the MCU must be told the TURN service over UDP"
grep -Fq 'exec dinit --system --container nats-server eturnal janus signaling' <<<"$startup_doc" ||
  fail "the wrapper must start the same bundled services as the image"
grep -A2 'args:' <<<"$talk_doc" | grep -Fq '/etc/talos-cloud/entrypoint.sh' ||
  fail "the container must run the TURN wrapper after the vendor start script"
grep -Fq 'name: talk-startup' <<<"$talk_doc" ||
  fail "the wrapper ConfigMap must be mounted into the backend"
grep -Fq 'mountPath: /etc/talos-cloud' <<<"$talk_doc" ||
  fail "the wrapper is read from /etc/talos-cloud"
grep -Fq 'mountPath: /etc/janus/janus.jcfg' <<<"$talk_doc" &&
  grep -Fq 'subPath: janus.jcfg' <<<"$talk_doc" &&
  grep -Fq 'secretName: talk-janus-config' <<<"$talk_doc" ||
  fail "the rendered Janus config must replace /etc/janus/janus.jcfg"
janus_config="$(cat src/apps/talk/config/janus.jcfg)"
grep -Fq 'turn_rest_api = "http://localhost:8081/turn/credentials"' <<<"$janus_config" ||
  fail "Janus must request TURN credentials from the signaling server"
grep -Fq 'turn_rest_api_key = "${INTERNAL_SECRET}"' <<<"$janus_config" ||
  fail "Janus must authenticate to the TURN REST API with the internal secret"
grep -Fq 'turn_rest_api_method = "GET"' <<<"$janus_config" ||
  fail "the TURN REST API method is GET"
grep -Fq 'configs_folder = "/etc/janus"' <<<"$janus_config" &&
  grep -Fq 'plugins_folder = "/usr/lib/janus/plugins"' <<<"$janus_config" ||
  fail "the Janus config must keep the image's plugin and config folders"
grep -Fq 'NET_BIND_SERVICE' <<<"$turn_doc" ||
  fail "coturn's binary needs NET_BIND_SERVICE in the bounding set to exec"

echo "      - checking coturn authenticates with the shared secret and maps its relay address"
grep -Fq -- '--use-auth-secret' <<<"$turn_doc" ||
  fail "Talk generates TURN credentials with the shared secret"
grep -Fq -- '--static-auth-secret=$(TURN_SECRET)' <<<"$turn_doc" ||
  fail "coturn's shared secret must come from the Secret, not the manifest"
grep -Fq -- '--external-ip=${K3D_API_HOST}/$(POD_IP)' <<<"$turn_doc" ||
  fail "relay candidates must name the host alias reachable from browsers, mapped to the pod"
grep -Fq '"--external-ip=127.0.0.2/$(POD_IP)"' gitops/local/manifests/talos-cloud/talk/kustomization.yaml ||
  fail "the local GitOps overlay must resolve the TURN manifest's host alias"
grep -Fq -- '--realm=${PLATFORM_DOMAIN}' <<<"$turn_doc" || fail "the TURN realm is the platform domain"
grep -Fq -- '--listening-port=3478' <<<"$turn_doc" || fail "coturn listens on 3478"
range_first="$(sed -n 's/.*--min-port=\([0-9]*\).*/\1/p' <<<"$turn_doc")"
range_last="$(sed -n 's/.*--max-port=\([0-9]*\).*/\1/p' <<<"$turn_doc")"
[ "$range_first" = 49160 ] && [ "$range_last" = 49191 ] ||
  fail "coturn's relay range must match the ports the Service and k3d publish"
grep -Fq -- '--allow-loopback-peers' <<<"$turn_doc" ||
  fail "the default relay alias is loopback, so coturn must admit loopback peers"
grep -Fq -- '--max-allocate-lifetime=120' <<<"$turn_doc" ||
  fail "abandoned allocations must release their bounded relay port"
grep -Fq -- '--no-tcp' <<<"$turn_doc" ||
  fail "TURN is advertised over UDP only, so coturn must not listen on TCP"
grep -Fq -- '--no-tls' <<<"$turn_doc" || fail "TLS termination stays at Traefik; coturn has no certificate"
grep -Eq '^[[:space:]]*- -n$|^[[:space:]]*- "-n"$' <<<"$turn_doc" ||
  fail "coturn takes all parameters from the command line, not a config file"

echo "      - checking the services expose the backend and every relay port"
grep -Fq 'containerPort: 8081' <<<"$talk_doc" || fail "the signaling server listens on 8081"
grep -Fq 'type: LoadBalancer' <<<"$turn_svc" ||
  fail "the TURN service is a LoadBalancer so klipper gives it node ports"
grep -Fq 'name: turn-udp' <<<"$turn_svc" && grep -Fq 'port: 3478' <<<"$turn_svc" &&
  grep -Fq 'protocol: UDP' <<<"$turn_svc" ||
  fail "the TURN Service must expose 3478 over UDP"
if grep -Fq 'protocol: TCP' <<<"$turn_svc"; then
  fail "the TURN Service must not expose a TCP port when TURN is UDP-only"
fi
for port in $(seq "$range_first" "$range_last"); do
  grep -Fq "name: relay-$port" <<<"$turn_svc" &&
    grep -Fq "port: $port" <<<"$turn_svc" &&
    grep -Fq 'protocol: UDP' <<<"$turn_svc" ||
    fail "the TURN Service must expose relay port $port over UDP"
done

echo "      - checking the probes and hardening"
grep -Fq 'path: /api/v1/welcome' <<<"$talk_doc" ||
  fail "the backend's own welcome endpoint is its health check"
for doc_name in talk_doc turn_doc; do
  doc_body="${!doc_name}"
  grep -Fq 'seccompProfile:' <<<"$doc_body" || fail "$doc_name must declare a seccomp profile"
  grep -Fq 'runAsNonRoot: true' <<<"$doc_body" || fail "$doc_name must run as non-root"
  grep -Fq 'allowPrivilegeEscalation: false' <<<"$doc_body" ||
    fail "$doc_name must disable privilege escalation"
  grep -Fq 'readOnlyRootFilesystem: true' <<<"$doc_body" ||
    fail "$doc_name must keep its root filesystem read-only"
done
if [ "$(grep -c 'Probe:' <<<"$talk_doc")" -lt 3 ]; then
  fail "the backend needs startup, readiness and liveness probes"
fi
for probe in startupProbe readinessProbe livenessProbe; do
  grep -Fq "$probe:" <<<"$turn_doc" || fail "coturn needs a $probe"
done
[ "$(grep -c 'turnutils_stunclient' <<<"$turn_doc")" -ge 3 ] ||
  fail "coturn's UDP-only service must be probed with a STUN request"
if grep -Fq 'tcpSocket' <<<"$turn_doc"; then
  fail "coturn listens on UDP only; a TCP socket probe would never pass"
fi
if grep -Eq 'memory: ([3-9][0-9]*|1[0-9]+)Gi' <<<"$workload"; then
  fail "anything above the LimitRange maximum is rejected by the API, not scheduled"
fi

echo "      - checking the backend is served on the platform's hostname"
grep -Fq 'host: signaling.${PLATFORM_DOMAIN}' "$INGRESS" ||
  fail "the signaling server answers at signaling.talos-cloud.local"
backend="$(sed -n '/backend:/,$p' "$INGRESS")"
grep -Fq 'name: talk' <<<"$backend" || fail "the route's backend must be the module's Service"
grep -Fq 'number: 8081' <<<"$backend" || fail "the backend port is the signaling server's 8081"
grep -Fq 'traefik.ingress.kubernetes.io/router.entrypoints: websecure' "$INGRESS" ||
  fail "the route is TLS-only, like every other host"
grep -Fq 'talos-cloud-security-headers@kubernetescrd' "$INGRESS" ||
  fail "the route carries the platform's security headers"

echo "      - checking the relay range is one value across every place that repeats it"
policy="$(cat src/apps/talk/k8s/network-policy.yaml)"
grep -Fq "port: ${range_first}" <<<"$policy" &&
  grep -Fq "port: ${range_last}" <<<"$policy" ||
  fail "the TURN ingress must admit the relay range $range_first-$range_last"
grep -Fq "TALK_TURN_RELAY_FIRST := ${range_first}" "$MAKEFILE" &&
  grep -Fq "TALK_TURN_RELAY_LAST := ${range_last}" "$MAKEFILE" ||
  fail "the Makefile relay range must match the manifest's"

echo "      - checking make up publishes the TURN ports for browsers"
grep -Fq 'TALK_TURN_PORT_MAPS :=' "$MAKEFILE" ||
  fail "the TURN host mappings must be named once in the Makefile"
grep -Fq -- '3478:3478/udp@loadbalancer' "$MAKEFILE" ||
  fail "make up must publish the TURN listener over UDP"
if grep -Fq -- '3478:3478@loadbalancer' "$MAKEFILE"; then
  fail "make up must not publish a TCP TURN listener"
fi
grep -Fq '$(foreach port,$(shell seq $(TALK_TURN_RELAY_FIRST) $(TALK_TURN_RELAY_LAST)),$(port):$(port)/udp@loadbalancer)' "$MAKEFILE" ||
  fail "make up must publish the relay range from its one range definition"
grep -Fq '$(foreach mapping,$(TALK_TURN_PORT_MAPS),--port "$(K3D_API_HOST):$(mapping)")' "$MAKEFILE" ||
  fail "a new cluster must publish the TURN port mappings from the one list"
grep -Fq '$(foreach mapping,$(TALK_TURN_PORT_MAPS),--port-add "$(K3D_API_HOST):$(mapping)")' "$MAKEFILE" ||
  fail "an existing cluster must receive the TURN port mappings on the next make up"

echo "    - the talk manifests are valid"
