#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "FORGEJO MANIFEST TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating forgejo manifests"

WORKLOAD="src/apps/forgejo/k8s/forgejo.yaml"
INGRESS="src/apps/forgejo/k8s/ingress.yaml"
STORAGE="src/apps/forgejo/k8s/storage.yaml"

echo "      - checking the image is pinned"
if ! grep -Eq 'image:[[:space:]]*codeberg\.org/forgejo/forgejo:[0-9]+\.[0-9]+\.[0-9]+@sha256:[0-9a-f]{64}([[:space:]]|$)' "$WORKLOAD"; then
  fail "forgejo must run an explicitly pinned codeberg.org/forgejo/forgejo release — a floating tag can migrate the database"
fi

echo "      - checking the rendered config is mounted at the expected path"
if ! grep -Fq 'name: forgejo-config' "$WORKLOAD"; then
  fail "the forgejo-config ConfigMap must be mounted"
fi
if ! grep -Fq 'mountPath: /data/gitea/conf/app.ini' "$WORKLOAD"; then
  fail "app.ini must be mounted at /data/gitea/conf/app.ini"
fi

echo "      - checking the Keycloak CA is trusted"
if ! grep -Fq 'name: mkcert-ca' "$WORKLOAD"; then
  fail "forgejo must mount the mkcert-ca ConfigMap to trust the local issuer"
fi
if ! grep -Fq 'name: SSL_CERT_FILE' "$WORKLOAD"; then
  fail "forgejo must point SSL_CERT_FILE at the local CA"
fi

echo "      - checking the design-system theme is mounted where Forgejo serves it"
if ! grep -Fq 'name: forgejo-theme' "$WORKLOAD"; then
  fail "the forgejo-theme ConfigMap must be mounted"
fi
if ! grep -Fq 'mountPath: /data/gitea/templates/custom' "$WORKLOAD"; then
  fail "the template hook must land in Forgejo's custom template directory"
fi
if ! grep -Fq 'mountPath: /data/gitea/public/assets/css' "$WORKLOAD"; then
  fail "the theme stylesheets must land in the custom public assets Forgejo serves at /assets"
fi
if ! grep -Fq 'name: GITEA_CUSTOM' "$WORKLOAD" || ! grep -Fq 'value: /data/gitea' "$WORKLOAD"; then
  fail "GITEA_CUSTOM must be stated so the mounts follow the paths Forgejo reads"
fi

echo "      - checking persistence"
if ! grep -Fq 'mountPath: /data' "$WORKLOAD"; then
  fail "forgejo data must be mounted at /data"
fi
if ! grep -Fq 'claimName: forgejo-data-pvc' "$WORKLOAD"; then
  fail "forgejo must mount forgejo-data-pvc"
fi
if ! grep -Fq 'storageClassName: manual' "$STORAGE"; then
  fail "forgejo storage must use the manual storage class"
fi
if ! grep -Fq '${TALOS_CLOUD_PROJECT_ROOT}/storage/databases/forgejo' "$STORAGE"; then
  fail "forgejo must persist under \${TALOS_CLOUD_PROJECT_ROOT}/storage/databases/forgejo"
fi

echo "      - checking hardening and resource limits"
for check in 'runAsNonRoot: true' 'allowPrivilegeEscalation: false'; do
  if ! grep -Fq "$check" "$WORKLOAD"; then
    fail "missing hardening setting: $check"
  fi
done
if ! grep -Fq 'cpu: 500m' "$WORKLOAD" || ! grep -Fq 'memory: 512Mi' "$WORKLOAD"; then
  fail "forgejo must declare its resource limits"
fi

echo "      - checking the ingress"
if ! grep -Fq 'host: git.${PLATFORM_DOMAIN}' "$INGRESS"; then
  fail "ingress must route git.talos-cloud.local"
fi
if ! grep -Fq 'ingressClassName: traefik' "$INGRESS"; then
  fail "ingress must use the traefik class"
fi

echo "      - checking SSH is exposed on the pod and reachable through a LoadBalancer"
if ! grep -Fq 'containerPort: 3000' "$WORKLOAD"; then
  fail "forgejo must expose its HTTP port"
fi
if ! grep -Eq 'containerPort: 22([^0-9]|$)' "$WORKLOAD"; then
  fail "forgejo must expose its SSH port"
fi
if ! grep -Eq 'type: LoadBalancer' "$WORKLOAD"; then
  fail "the forgejo Service must be a LoadBalancer so k3d can reach the SSH port"
fi
if ! grep -Fq 'mountPath: /data' "$WORKLOAD"; then
  fail "the data volume carries the SSH host keys"
fi

echo "      - checking the network policy admits SSH"
if ! grep -Eq 'port: 22([^0-9]|$)' "src/apps/forgejo/k8s/network-policy.yaml"; then
  fail "the network policy must admit port 22"
fi

echo "      - checking the local OIDC registration Job trusts the local issuer CA"
REGISTER="gitops/local/manifests/talos-cloud/forgejo/register-oidc-job.yaml"
[ -f "$REGISTER" ] || fail "missing $REGISTER"
for line in 'name: SSL_CERT_FILE' 'value: /etc/ssl/certs/mkcert-rootCA.pem' \
  'name: mkcert-ca' 'mountPath: /etc/ssl/certs/mkcert-rootCA.pem' 'subPath: rootCA.pem'; do
  grep -Fq "$line" "$REGISTER" ||
    fail "the local register-oidc Job is missing '${line}' — it cannot auto-discover the mkcert-signed issuer"
done

echo "    - forgejo manifests are valid"
