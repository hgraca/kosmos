#!/usr/bin/env bash
# The platform's name is one declaration: the local domain, the issuer, the
# realm, the namespace and the cluster are derived from PLATFORM_NAME, so a
# rename changes one value instead of every literal.

set -euo pipefail

fail() {
  echo "PLATFORM NAME DERIVATION TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the single platform-name declaration"

declared="$(sed -n 's/^PLATFORM_NAME=//p' .env.dist)"
[ -n "$declared" ] || fail ".env.dist must declare PLATFORM_NAME as the one source of the name"
if grep -Eq '^TALOS_CLOUD_ISSUER=' .env.dist; then
  fail ".env.dist must not restate the issuer: it derives from PLATFORM_NAME"
fi

echo "      - checking the Makefile derives domain, issuer, namespace and cluster"
# A make that invoked this test exports the derived values it computed; clear
# them so the override is the only input.
out="$(env -u TALOS_CLOUD_ISSUER -u TALOS_CLOUD_ISSUER_REALM -u TALOS_CLOUD_NAMESPACE -u TALOS_CLOUD_ENV \
  -u TALOS_CLOUD_PUBLIC_DOMAIN -u PLATFORM_DOMAIN -u K3D_CLUSTER \
  make --no-print-directory PLATFORM_NAME=example \
  --eval='_show: ; @printf "%s|%s|%s|%s|%s\n" "$(PLATFORM_NAME)" "$(PLATFORM_DOMAIN)" "$(TALOS_CLOUD_ISSUER)" "$(TALOS_CLOUD_NAMESPACE)" "$(K3D_CLUSTER)"' \
  _show)"
[ "$out" = "example|example.local|https://auth.example.local/realms/example|example|example" ] ||
  fail "the Makefile must derive domain, issuer, namespace and cluster from PLATFORM_NAME (got: $out)"

echo "      - checking load-env.sh derives the same for a script run without make"
out="$(env -i PATH="$PATH" HOME="$HOME" PLATFORM_NAME=example \
  bash -c '. src/scripts/load-env.sh .; printf "%s|%s|%s|%s|%s\n" "$PLATFORM_DOMAIN" "$TALOS_CLOUD_ISSUER" "$TALOS_CLOUD_NAMESPACE" "$KEYCLOAK_REALM_ADMIN_USERNAME" "$KEYCLOAK_USER_USERNAME"')"
[ "$out" = "example.local|https://auth.example.local/realms/example|example|example-admin@example.local|user1@example.local" ] ||
  fail "load-env.sh must derive domain, issuer, namespace and declared logins from PLATFORM_NAME (got: $out)"

echo "      - checking the realm template renders its name and domain from the declaration"
rendered="$(mktemp)"
trap 'rm -f "$rendered"' EXIT
env -i PATH="$PATH" HOME="$HOME" \
  TALOS_CLOUD_ENV=local \
  PLATFORM_NAME=example TALOS_CLOUD_ISSUER_REALM=example PLATFORM_DOMAIN=example.local \
  KEYCLOAK_ADMIN_USERNAME=admin KEYCLOAK_ADMIN_PASSWORD=admin \
  KEYCLOAK_ADMIN_EMAIL=admin@example.local \
  KEYCLOAK_REALM_ADMIN_USERNAME=example-admin KEYCLOAK_REALM_ADMIN_PASSWORD=realm-secret \
  KEYCLOAK_REALM_ADMIN_EMAIL=example-admin@example.local \
  KEYCLOAK_USER_USERNAME=user1 KEYCLOAK_USER_PASSWORD=user-secret \
  KEYCLOAK_USER_EMAIL=user1@example.local \
  KEYCLOAK_USER2_USERNAME=user2 KEYCLOAK_USER2_PASSWORD=user2-secret \
  KEYCLOAK_USER2_EMAIL=user2@example.local \
  FORGEJO_OIDC_CLIENT_SECRET=forgejo-secret \
  OAUTH2_PROXY_CLIENT_SECRET=oauth2-secret \
  NEXTCLOUD_OIDC_CLIENT_SECRET=nextcloud-secret \
  ARGOCD_OIDC_CLIENT_SECRET=argocd-secret \
  bash src/apps/keycloak/scripts/render-realm.sh "$rendered" >/dev/null ||
  fail "the realm template must render from the platform's name"
[ "$(jq -r '.realm' "$rendered")" = "example" ] ||
  fail "the rendered realm must be named after PLATFORM_NAME"
[ "$(jq -r '.loginTheme' "$rendered")" = "example" ] ||
  fail "the rendered theme must follow the realm name"
[ "$(jq -r '.groups[].name' "$rendered" | grep -cx 'example-admins')" -eq 1 ] ||
  fail "the realm's groups must be named after the realm"
if ! jq -r '.clients[] | select(.clientId == "forgejo") | .redirectUris[]' "$rendered" |
  grep -Fq 'https://git.example.local/user/oauth2/'; then
  fail "the rendered redirect URIs must use the derived domain"
fi
[ "$(jq -r '.clients[] | select(.clientId == "sites") | .attributes["backchannel.logout.url"]' "$rendered")" = \
  "https://example.local/admin/auth/backchannel" ] ||
  fail "the rendered CMS back-channel URL must use the derived domain"
if grep -Fq '__REALM__' "$rendered" || grep -Fq '__DOMAIN__' "$rendered"; then
  fail "no placeholder may survive the render"
fi

echo "      - checking the host DNS setup derives the domain and the file names"
out="$(env -i PATH="$PATH" HOME="$HOME" PLATFORM_NAME=example PLATFORM_DOMAIN=example.local \
  bash scripts/install-host-dns.sh --print)"
grep -Fq '==> /etc/dnsmasq.d/example.conf' <<<"$out" ||
  fail "the dnsmasq drop-in must be named after PLATFORM_NAME"
grep -Fq 'address=/.example.local/' <<<"$out" ||
  fail "dnsmasq must answer the derived domain"
grep -Fq 'Domains=~example.local' <<<"$out" ||
  fail "systemd-resolved must delegate the derived domain"

echo "      - checking the namespace and host manifests read the derived values"
grep -Fq 'name: ${TALOS_CLOUD_NAMESPACE}' src/platform/k8s/namespace.yaml ||
  fail "the namespace manifest must take its name from TALOS_CLOUD_NAMESPACE"
grep -Fq 'templatefile(' src/platform/tofu/env/argocd/main.tf ||
  fail "the demo baseline must render the templated namespace manifest"
grep -Fq ".${declared}.svc.cluster.local" src/apps/traefik/k8s/security-middlewares.yaml ||
  fail "service DNS names must carry the declared namespace"
grep -Fq '${PLATFORM_DOMAIN}' src/apps/sites/k8s/sites.yaml ||
  fail "ingress and env hostnames must take the domain from PLATFORM_DOMAIN"

echo "      - checking the entrypoint middleware chain is not tied to the name"
for mw in security-blocklist security-reputation security-crowdsec; do
  grep -Fq "kube-system-${mw}@kubernetescrd" src/apps/traefik/k8s/helmchart.yaml ||
    fail "the websecure chain must reference kube-system-${mw}@kubernetescrd, not the platform namespace"
done
if grep -Fq 'namespace: talos-cloud' src/apps/traefik/k8s/security-middlewares.yaml; then
  fail "the entrypoint middlewares must live in kube-system beside Traefik"
fi
# The base manifests are also consumed raw by the demo Kustomize overlays, so
# their namespace stays a literal guarded against the declaration.
bad_ns="$(grep -rnE '^[[:space:]]*namespace:' src/apps/*/k8s/*.yaml src/apps/*/k8s/*.yml \
  2>/dev/null | grep -v "/helmchart" \
  | grep -vE "namespace: (${declared}|kube-system|argocd)$" || true)"
[ -z "$bad_ns" ] ||
  fail "a base manifest namespace does not match the declared name ${declared}: ${bad_ns}"

echo "      - checking HelmChart literals match the declared name"
# HelmChart CRs are applied as-is, so their hostnames cannot be envsubst
# placeholders: this guard fails, naming the files, when the name changes and
# they were not updated with it. The Kubernetes DNS suffixes (cluster.local and
# svc.cluster.local) are the cluster's own, not the platform's domain.
for chart in src/apps/*/k8s/helmchart*.yaml; do
  [ -f "$chart" ] || continue
  while IFS= read -r host; do
    [ -n "$host" ] || continue
    case "$host" in
      "${declared}.local" | *.${declared}.local | *.svc.cluster.local | cluster.local | svc.cluster.local) ;;
      *) fail "${chart} still names ${host}; HelmCharts are applied as-is, update the literal for ${declared}.local" ;;
    esac
  done < <(grep -oE '[a-z0-9][a-z0-9.-]*\.local' "$chart" | sort -u)
done

echo "    platform-name derivation is valid"
