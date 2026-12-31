#!/usr/bin/env bash
# The local environment is GitOps-managed after a bootstrap: Argo CD syncs
# gitops/local for every app, its secrets are SOPS-encrypted to the local age
# key, and the old per-app apply hooks are retired.

set -euo pipefail

fail() {
  echo "LOCAL GITOPS TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the local GitOps tree and bootstrap"

BOOTSTRAP="src/scripts/local-bootstrap.sh"

echo "      - checking the bootstrap script and Makefile wiring"
[ -f "$BOOTSTRAP" ] || fail "missing $BOOTSTRAP"
[ -x "$BOOTSTRAP" ] || fail "$BOOTSTRAP must be executable"
[ -x src/scripts/local-secrets.sh ] || fail "src/scripts/local-secrets.sh must be executable"
grep -Fq 'src/scripts/local-bootstrap.sh' Makefile ||
  fail "the Makefile bootstrap must run the local bootstrap script"
grep -Fq -- '--volume "$(TALOS_CLOUD_PROJECT_ROOT)/storage:/var/lib/talos-cloud/storage@server:0"' Makefile ||
  fail "k3d must mount storage at the fixed /var/lib/talos-cloud/storage path"
grep -Fq 'gitops/local/apps' "$BOOTSTRAP" || fail "the root Application must point at gitops/local/apps"
grep -Fq 'gitops/local/manifests/*/*' "$BOOTSTRAP" || fail "the ApplicationSet must discover gitops/local/manifests/*/*"
grep -Fq 'talos-cloud-local-root' "$BOOTSTRAP" || fail "the local root Application must be named talos-cloud-local-root"
grep -Fq 'mkcert-ca' "$BOOTSTRAP" ||
  fail "the bootstrap must create the mkcert-ca ConfigMap in the argocd namespace too"
grep -Fq 'sops -d' "$BOOTSTRAP" ||
  fail "the bootstrap must prove the age key decrypts gitops/local before writing it"
grep -Fq 'local-manifests' "$BOOTSTRAP" || fail "the local ApplicationSet must be named local-manifests"
grep -Fq 'TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE' .env.dist ||
  fail ".env.dist must document TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE"
grep -Fq 'ARGOCD_OIDC_CLIENT_SECRET' .env.dist ||
  fail ".env.dist must declare ARGOCD_OIDC_CLIENT_SECRET"

echo "      - checking the SOPS rule encrypts gitops/local to the local key"
local_rule="$(awk '/creation_rules:/{f=1;next} f && /^  - path_regex:/{print NR": "$0; n++} n==2{exit}' .sops.yaml | head -1)"
grep -Eq '^[0-9]+: +- path_regex: \^gitops/local/' <<<"$local_rule" ||
  fail "the first creation rule in .sops.yaml must match ^gitops/local/ before the generic rule"
grep -A3 'path_regex: \^gitops/local/' .sops.yaml | grep -Eq 'age: age1[0-9a-z]{20,}' ||
  fail "the gitops/local rule must carry an age recipient"

echo "      - checking the local overlay tree and its secrets"
[ -d gitops/local/manifests ] || fail "missing gitops/local/manifests"
[ -f gitops/local/apps/traefik.yaml ] || fail "missing the local Traefik chart Application"
[ -f gitops/local/manifests/argocd/argocd/kustomization.yaml ] ||
  fail "missing the local argocd overlay"
[ -f gitops/local/manifests/talos-cloud/keycloak/bootstrap-job.yaml ] ||
  fail "missing the keycloak bootstrap Job (realm attributes, signup policy, theme hash)"
grep -Fq 'bootstrap-job.yaml' gitops/local/manifests/talos-cloud/keycloak/kustomization.yaml ||
  fail "the keycloak overlay must run its bootstrap Job"
grep -Fq 'src/apps/keycloak/scripts/bootstrap.sh' gitops/local/manifests/talos-cloud/keycloak/bootstrap-job.yaml ||
  fail "the keycloak bootstrap Job must run the app module's bootstrap script"
if sed -n '/^  template:/,$p' gitops/local/manifests/talos-cloud/keycloak/bootstrap-job.yaml |
  grep -Eq '^[[:space:]]+app\.kubernetes\.io/name: keycloak[[:space:]]*$'; then
  fail "the keycloak bootstrap Job pod must not carry the app label the server NetworkPolicy selects"
fi
grep -Fq 'realm-attributes.sh' src/apps/seeder/Dockerfile ||
  fail "the seeder image must carry the keycloak bootstrap helper the Job runs"
[ -f gitops/local/manifests/kube-system/coredns/coredns-hosts-cronjob.yaml ] ||
  fail "missing the in-cluster CoreDNS hosts refresh"
[ -f gitops/local/README.md ] || fail "missing gitops/local/README.md"

for secret in \
  talos-cloud/postgresql/postgresql-credentials \
  talos-cloud/keycloak/keycloak-realm \
  talos-cloud/forgejo/forgejo-config \
  talos-cloud/nextcloud/nextcloud-credentials \
  talos-cloud/sites/sites-core-db \
  talos-cloud/oauth2-proxy/oauth2-proxy-secrets \
  talos-cloud/seeder/seeder-env \
  talos-cloud/garage/garage-credentials \
  talos-cloud/valkey/valkey-acl \
  talos-cloud/talk/talk-credentials \
  kube-system/traefik/traefik-dashboard-basic-auth \
  argocd/argocd/argocd-oidc; do
  file="gitops/local/manifests/${secret}.sops.yaml"
  [ -f "$file" ] || fail "missing local SOPS file: $file"
  grep -Fq 'ENC[AES256_GCM,' "$file" || fail "$file must be SOPS-encrypted"
done
if grep -rn 'ENC\[AES256_GCM' gitops/local/manifests >/dev/null; then
  # A file encrypted to another recipient would fail KSOPS in the local
  # repo-server: every local secret must carry the local rule's recipient and
  # no other.
  local_rule_recipient="$(awk -v pat='^gitops/local/' '
    /^[[:space:]]*#/ { next }
    /path_regex:/ { active = index($0, pat) > 0; next }
    active && /age:/ {
      sub(/.*age:[[:space:]]*/, "")
      gsub(/["'\''[:space:]]/, "")
      print
      exit
    }
  ' .sops.yaml)"
  grep -Eq '^age1[0-9a-z]{20,}$' <<<"$local_rule_recipient" ||
    fail "the gitops/local rule must carry an age recipient"
  while IFS= read -r sops_file; do
    [ -n "$sops_file" ] || continue
    recipients="$(sed -n -E 's/^[[:space:]]*(-[[:space:]]+)?recipient:[[:space:]]*//p' "$sops_file" |
      tr -d "\"'" | sed 's/[[:space:]]*$//' | sort -u)"
    [ -n "$recipients" ] || fail "$sops_file has no age recipient"
    while IFS= read -r recipient; do
      [ -n "$recipient" ] || continue
      [ "$recipient" = "$local_rule_recipient" ] ||
        fail "$sops_file is encrypted to $recipient, not the local rule's recipient; re-run src/scripts/local-secrets.sh"
    done <<<"$recipients"
  done <<<"$(find gitops/local -name '*.sops.yaml')"
fi

echo "      - checking the committed local realm declares the argocd client when the key is present"
if [ -n "${TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE:-}" ] && [ -r "${TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE:-}" ] && command -v sops >/dev/null 2>&1; then
  for sops_file in \
    gitops/local/manifests/talos-cloud/keycloak/keycloak-realm.sops.yaml \
    gitops/local/manifests/talos-cloud/nextcloud/nextcloud-credentials.sops.yaml \
    gitops/local/manifests/talos-cloud/seeder/seeder-env.sops.yaml; do
    SOPS_AGE_KEY_FILE="$TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE" sops -d "$sops_file" >/dev/null ||
      fail "$sops_file cannot be decrypted with TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE; re-encrypt it"
  done
  SOPS_AGE_KEY_FILE="$TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE" sops -d \
    gitops/local/manifests/talos-cloud/keycloak/keycloak-realm.sops.yaml |
    grep -Fq '"clientId": "argocd"' ||
    fail "gitops/local keycloak-realm.sops.yaml predates the argocd client; re-render it"
fi

echo "      - checking the local overlays carry the environment values"
grep -Fq 'talos-cloud.local' gitops/local/manifests/talos-cloud/sites/kustomization.yaml ||
  fail "the sites overlay must resolve the local domain"
grep -Fq '/var/lib/talos-cloud/storage' gitops/local/manifests/talos-cloud/postgresql/kustomization.yaml ||
  fail "the postgresql overlay must resolve the fixed storage path"
grep -Fq 'local' gitops/local/manifests/talos-cloud/sites/kustomization.yaml ||
  fail "the sites overlay must resolve TALOS_CLOUD_ENV=local"
if find gitops/local/manifests -name '*env-patch*' | grep -q .; then
  fail "the local overlays resolve placeholders with the generated patches, not a second patch layer"
fi

echo "      - checking no per-app apply loop remains in the Makefile"
if grep -Fq 'for app_k8s_dir' Makefile; then
  fail "the Makefile must not carry the old per-app apply loop"
fi
if grep -Fq 'apply APP=' Makefile; then
  fail "the Makefile must not apply a single app imperatively"
fi
grep -Fq 'apply: bootstrap' Makefile || fail "make apply must be the bootstrap target"

echo "      - checking the local render scripts cover every environment"
for script in src/scripts/demo-keycloak-realm.sh src/scripts/demo-forgejo-config.sh; do
  grep -Fq 'local' "$script" || fail "$script must render the local overlay too"
done
grep -Fq 'src/scripts/local-secrets.sh' gitops/local/README.md ||
  fail "gitops/local/README.md must say how the secrets are rendered"

echo "      - checking the env index patches name the variable the value is for"
python3 - <<'PYCHECK' || fail "an env index patch in gitops/local is stale against its base manifest"
import glob, os, re, sys

# Local overlays resolve environment values with JSON6902 patches that address
# env entries by index. Adding an env var to a base manifest shifts every
# index after it: the wrong entry takes the value, or the patch lands on a
# valueFrom entry and the API server rejects the Deployment.
EXPECTED = {
    ("drawio", "drawio.talos-cloud.local"): "PUBLIC_DNS",
    ("drawio", "https://drawio.talos-cloud.local"): "DRAWIO_BASE_URL",
    ("keycloak", "https://auth.talos-cloud.local"): "KC_HOSTNAME",
    ("keycloak", "/"): "KC_HTTP_RELATIVE_PATH",
    ("s3-gateway", "local"): "TALOS_CLOUD_ENV",
    ("talk", "cloud.talos-cloud.local"): "NC_DOMAIN",
    ("talk", "signaling.talos-cloud.local"): "TALK_HOST",
    ("whiteboard", "https://cloud.talos-cloud.local"): "NEXTCLOUD_URL",
    ("sites", "https://git.talos-cloud.local"): "FORGEJO_URL",
    ("sites", "local"): "TALOS_CLOUD_ENV",
    ("sites", "talos-cloud.local"): "PLATFORM_DOMAIN",
    ("sites", "https://auth.talos-cloud.local/realms/talos-cloud"): "KC_ISSUER",
    ("sites", "Talos Cloud <no-reply@talos-cloud.local>"): "MAIL_FROM",
    ("sites", "talos-cloud-admin@talos-cloud.local"): "PLATFORM_ADMIN_LOGIN",
    ("sites", "talos-cloud-admins"): "ADMIN_GROUP",
    ("sites", "talos-cloud"): "PLATFORM_ORG",
    ("sites", "talos-cloud.local,www.talos-cloud.local"): "PLATFORM_HOSTS",
    ("sites", "hallo@talos-cloud.eu"): "PUBLIC_CONTROLLER_CONTACT",
    ("sites", "privacy@talos-cloud.eu"): "PUBLIC_PRIVACY_CONTACT",
    ("sites-sessions", "https://auth.talos-cloud.local/realms/talos-cloud"): "KC_ISSUER",
    ("sites-importer", "talos-cloud"): "TALOS_CLOUD_NAMESPACE",
    ("sites-importer", "Talos Cloud <no-reply@talos-cloud.local>"): "MAIL_FROM",
    ("sites-sync", "https://git.talos-cloud.local"): "FORGEJO_URL",
    ("sites-sync", "talos-cloud.local"): "PLATFORM_DOMAIN",
    ("sites-sync", "talos-cloud"): "PLATFORM_ORG",
    ("sites-sync", "hallo@talos-cloud.eu"): "PUBLIC_CONTROLLER_CONTACT",
    ("sites-sync", "privacy@talos-cloud.eu"): "PUBLIC_PRIVACY_CONTACT",
}


def parse_deployments(path):
    docs, cur = [], []
    for line in open(path):
        if re.match(r"^---\s*$", line):
            docs.append(cur)
            cur = []
        else:
            cur.append(line)
    docs.append(cur)
    out = {}
    for block in docs:
        if not any(re.match(r"^kind:\s*Deployment\s*$", l) for l in block):
            continue
        name, env, in_meta, in_env = None, [], False, False
        for line in block:
            if re.match(r"^metadata:\s*$", line):
                in_meta = True
                continue
            if in_meta and re.match(r"^  name:\s*\S+", line):
                name = line.split(":", 1)[1].strip()
                in_meta = False
                continue
            if re.match(r"^          env:\s*$", line):
                in_env = True
                continue
            if not in_env:
                continue
            m = re.match(r"^            - name:\s*(\S+)", line)
            if m:
                env.append(m.group(1))
            elif re.match(r"^            \S", line):
                continue
            elif re.match(r"^          \S", line) or not line.startswith("          "):
                in_env = False
        if name:
            out[name] = env
    return out


errors, checked = [], 0
for kust in sorted(glob.glob("gitops/local/manifests/**/kustomization.yaml", recursive=True)):
    text = open(kust).read()
    if "containers/0/env/" not in text:
        continue
    base = os.path.dirname(kust)
    envs = {}
    for res in re.findall(r"(?m)^  - (\S+\.yaml)\s*$", text):
        path = os.path.normpath(os.path.join(base, res))
        if os.path.exists(path):
            envs.update(parse_deployments(path))
    target, index = None, None
    for line in text.splitlines():
        m = re.match(r"^      name:\s*(\S+)\s*$", line)
        if m:
            target = m.group(1)
            continue
        m = re.match(r'^\s+path:\s*"/spec/template/spec/containers/0/env/(\d+)/value"\s*$', line)
        if m:
            index = int(m.group(1))
            continue
        m = re.match(r'^\s+value:\s*"(.*)"\s*$', line)
        if not (m and index is not None):
            continue
        value, index = m.group(1), index
        checked += 1
        env = envs.get(target)
        if env is None:
            errors.append(f"{kust}: no Deployment {target} in the overlay's resources")
        elif index >= len(env):
            errors.append(f"{kust}: {target} env/{index} is past its {len(env)} entries")
        elif (target, value) not in EXPECTED:
            errors.append(
                f"{kust}: {target} env/{index} value {value!r} has no expected variable; add it to the check")
        elif env[index] != EXPECTED[(target, value)]:
            errors.append(
                f"{kust}: {target} env/{index} is {env[index]}, but value {value!r} is for {EXPECTED[(target, value)]}")
        index = None

if not checked:
    errors.append("no env patches found in the local overlays")
if errors:
    print("\n".join(errors), file=sys.stderr)
    sys.exit(1)
print(f"      - {checked} env index patches across the local overlays name the right variables")
PYCHECK

echo "    - the local GitOps tree is valid"
