#!/usr/bin/env bash

set -euo pipefail

fail() {
  echo "AUTHENTIK ADMIN INGRESS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating authentik admin ingress configuration"

AUTHENTIK_ROOT="src/apps/authentik"
AUTHENTIK_K8S_DIR="$AUTHENTIK_ROOT/k8s"
AUTHENTIK_README="$AUTHENTIK_ROOT/README.md"
PRODUCT_CONTEXT_DOC=".ai/context/PRODUCT.md"
MAKEFILE_PATH="Makefile"

if [ ! -d "$AUTHENTIK_K8S_DIR" ]; then
  fail "Missing authentik manifests directory: $AUTHENTIK_K8S_DIR"
fi

echo "      - checking ingress host is authentik.kosmos.local"
if ! grep -R --include="*.yaml" --include="*.yml" -Eq 'authentik\.kosmos\.local|Host\(`?authentik\.kosmos\.local`?\)' "$AUTHENTIK_K8S_DIR"; then
  fail "No ingress host rule found for authentik.kosmos.local under $AUTHENTIK_K8S_DIR"
fi

echo "      - checking service exposure is ingress-only"
if ! grep -R --include="*.yaml" --include="*.yml" -Eq 'kind:[[:space:]]*Service' "$AUTHENTIK_K8S_DIR"; then
  fail "No Service manifest found under $AUTHENTIK_K8S_DIR"
fi

if ! grep -R --include="*.yaml" --include="*.yml" -Eq 'kind:[[:space:]]*Service([[:space:]]|$)(.|\n)*type:[[:space:]]*ClusterIP' "$AUTHENTIK_K8S_DIR"; then
  if ! grep -R --include="*.yaml" --include="*.yml" -Eq 'type:[[:space:]]*ClusterIP([[:space:]]|$)' "$AUTHENTIK_K8S_DIR"; then
    fail "Authentik Service is not configured as ClusterIP"
  fi
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'type:[[:space:]]*(NodePort|LoadBalancer)([[:space:]]|$)' "$AUTHENTIK_K8S_DIR"; then
  fail "Found forbidden Service type NodePort/LoadBalancer for authentik"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'externalIPs:[[:space:]]*|externalName:[[:space:]]*' "$AUTHENTIK_K8S_DIR"; then
  fail "Found forbidden external Service exposure for authentik"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'hostPort:[[:space:]]*[0-9]+' "$AUTHENTIK_K8S_DIR"; then
  fail "Found forbidden hostPort exposure for authentik"
fi

echo "      - checking ingress TLS configuration is present"
if ! grep -R --include="*.yaml" --include="*.yml" -Eq 'kind:[[:space:]]*(Ingress|IngressRoute)([[:space:]]|$)' "$AUTHENTIK_K8S_DIR"; then
  fail "No Ingress/IngressRoute manifest found under $AUTHENTIK_K8S_DIR"
fi

if ! grep -R --include="*.yaml" --include="*.yml" -Eq 'websecure|router\.entrypoints:[[:space:]]*websecure|entryPoints:[[:space:]]*(\n|\r\n)?([[:space:]]*-[[:space:]]*websecure|[[:space:]]*websecure)|tls:[[:space:]]*|router\.tls:[[:space:]]*"?true"?' "$AUTHENTIK_K8S_DIR"; then
  fail "No TLS/websecure ingress configuration found for authentik"
fi

echo "      - checking admin service documentation"
if [ ! -f "$AUTHENTIK_README" ]; then
  fail "Missing authentik README: $AUTHENTIK_README"
fi

if ! grep -Eq 'admin service|admin stack|administration stack' "$AUTHENTIK_README"; then
  fail "Authentik README does not classify authentik as an admin service"
fi

if [ ! -f "$PRODUCT_CONTEXT_DOC" ]; then
  fail "Missing product context doc: $PRODUCT_CONTEXT_DOC"
fi

if ! grep -Eq '^\*[[:space:]]+authentik$' "$PRODUCT_CONTEXT_DOC"; then
  fail "Product context does not list authentik as an admin service"
fi

echo "      - checking make up / make apply compatibility hooks"
if [ ! -f "$MAKEFILE_PATH" ]; then
  fail "Missing Makefile"
fi

if ! grep -Eq '^up:' "$MAKEFILE_PATH"; then
  fail "Makefile is missing up target"
fi

if ! grep -Eq '^apply:' "$MAKEFILE_PATH"; then
  fail "Makefile is missing apply target"
fi

if ! grep -Eq 'src/apps/\$\(APP\)/k8s' "$MAKEFILE_PATH"; then
  fail "Makefile apply flow is not APP-compatible for src/apps/<app>/k8s"
fi

if [ ! -x "$AUTHENTIK_ROOT/scripts/set-secrets.sh" ]; then
  fail "Missing executable script hook: $AUTHENTIK_ROOT/scripts/set-secrets.sh"
fi

echo "      - checking hardening baseline"
if ! grep -R --include="*.yaml" --include="*.yml" -Eq '^[[:space:]]*(startupProbe|readinessProbe|livenessProbe):' "$AUTHENTIK_K8S_DIR"; then
  fail "No health probes found in authentik workload manifests"
fi

if ! grep -R --include="*.yaml" --include="*.yml" -Eq '^[[:space:]]*resources:' "$AUTHENTIK_K8S_DIR"; then
  fail "No resources section found in authentik workload manifests"
fi

if ! grep -R --include="*.yaml" --include="*.yml" -Eq '^[[:space:]]*limits:' "$AUTHENTIK_K8S_DIR"; then
  fail "No resource limits found in authentik workload manifests"
fi

has_non_root="false"
has_read_only_root_fs="false"
has_cap_drop="false"

if grep -R --include="*.yaml" --include="*.yml" -Eq 'runAsNonRoot:[[:space:]]*true' "$AUTHENTIK_K8S_DIR"; then
  has_non_root="true"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'readOnlyRootFilesystem:[[:space:]]*true' "$AUTHENTIK_K8S_DIR"; then
  has_read_only_root_fs="true"
fi

if grep -R --include="*.yaml" --include="*.yml" -Eq 'capabilities:[[:space:]]*(\n|\r\n)?[[:space:]]*drop:[[:space:]]*(\n|\r\n)?[[:space:]]*-[[:space:]]*ALL' "$AUTHENTIK_K8S_DIR"; then
  has_cap_drop="true"
fi

if [ "$has_non_root" = "false" ] || [ "$has_read_only_root_fs" = "false" ] || [ "$has_cap_drop" = "false" ]; then
  if ! grep -Eq 'runAsNonRoot|readOnlyRootFilesystem|capabilities' "$AUTHENTIK_README"; then
    fail "Least-privilege exception docs must name missing controls in $AUTHENTIK_README"
  fi

  if ! grep -Eq 'https://docs\.goauthentik\.io/compose\.yml|upstream' "$AUTHENTIK_README"; then
    fail "Least-privilege exception docs must include upstream evidence in $AUTHENTIK_README"
  fi

  if ! grep -Eq 'image compatibility|incompatible|runtime failure|uncertainty' "$AUTHENTIK_README"; then
    fail "Least-privilege controls are incomplete and no documented exception evidence exists in $AUTHENTIK_README"
  fi
fi

echo "    - authentik admin ingress configuration is valid"
