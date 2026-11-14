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
if ! grep -Fq 'image: codeberg.org/forgejo/forgejo:17.0.1' "$WORKLOAD"; then
  fail "forgejo must run the pinned codeberg.org/forgejo/forgejo:17.0.1 image"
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
if ! grep -Fq '${KOSMOS_PROJECT_ROOT}/storage/databases/forgejo' "$STORAGE"; then
  fail "forgejo must persist under \${KOSMOS_PROJECT_ROOT}/storage/databases/forgejo"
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
if ! grep -Fq 'host: forgejo.kosmos.local' "$INGRESS"; then
  fail "ingress must route forgejo.kosmos.local"
fi
if ! grep -Fq 'ingressClassName: traefik' "$INGRESS"; then
  fail "ingress must use the traefik class"
fi

echo "      - checking SSH is not exposed yet"
if ! grep -Fq 'containerPort: 3000' "$WORKLOAD"; then
  fail "forgejo must expose its HTTP port"
fi
if grep -Eq 'containerPort: 22([^0-9]|$)' "$WORKLOAD"; then
  fail "SSH is out of scope for this task and must not be exposed"
fi

echo "    - forgejo manifests are valid"
