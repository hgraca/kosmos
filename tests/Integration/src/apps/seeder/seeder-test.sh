#!/usr/bin/env bash
# An account created without a workstation still has to reach the forge, the site
# and the bucket: the seed runs in-cluster on a timer, with only the privileges it
# needs.

set -euo pipefail

fail() {
  echo "SEEDER TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the in-cluster seeder"

CRONJOB="src/apps/seeder/k8s/cronjob.yaml"
RBAC="src/apps/seeder/k8s/rbac.yaml"
DOCKERFILE="src/apps/seeder/Dockerfile"
BUILD="src/apps/seeder/scripts/build-image.sh"
SECRETS="src/apps/seeder/scripts/set-secrets.sh"
IGNORE=".dockerignore"
SEED="src/scripts/seed-platform.sh"

for f in "$CRONJOB" "$RBAC" "$DOCKERFILE" "$BUILD" "$SECRETS" "$IGNORE" "$SEED"; do
  [ -f "$f" ] || fail "missing $f"
done

echo "      - checking the seed runs on a timer, one run at a time"
if ! grep -Fq 'schedule: "*/1 * * * *"' "$CRONJOB"; then
  fail "the seeder must reconcile every minute"
fi
if ! grep -Fq 'concurrencyPolicy: Forbid' "$CRONJOB"; then
  fail "two seeds on one cluster must never overlap"
fi
if ! grep -Fq 'serviceAccountName: seeder' "$CRONJOB"; then
  fail "the CronJob must run as its own service account"
fi

echo "      - checking it carries the seed and the template it writes"
# The lock the seed takes is a sourced sibling: an image without it starts
# and dies on the first line, so it is part of what the image carries.
for path in 'src/scripts/seed-platform.sh' 'src/scripts/lease-lock.sh' 'src/scripts/template-secrets.sh' 'src/apps/sites/template' 'src/apps/sites/platform' 'src/design-system'; do
  if ! grep -Fq "COPY $path" "$DOCKERFILE"; then
    fail "the image must carry $path"
  fi
done
# The platform site builds against the design system it is copied with; the seed
# skips a missing shared directory silently, and then never repairs the repo.
if ! grep -Fq 'COPY src/design-system' "$DOCKERFILE"; then
  fail "the image must carry the design system the platform site is seeded with"
fi
# The shared lock stops a run's children on lease loss; the image must carry the
# process-control utility its own base image does not guarantee.
if ! grep -Fq 'procps' "$DOCKERFILE"; then
  fail "the image must carry the process-control utility the lock needs"
fi
if ! grep -Fq '**/node_modules' "$IGNORE"; then
  fail "a root-context build must not carry every node_modules tree"
fi
if ! grep -Fq '.age' "$IGNORE"; then
  fail "a root-context build must not carry the operator age keys"
fi
if ! grep -Fq 'docker build -f src/apps/seeder/Dockerfile' "$BUILD"; then
  fail "the image must be built from the repository root"
fi
# The script sources app-applies.sh relative to its own directory, so the image
# needs the copy beside /app/seed-platform.sh too, not only under /app/src/scripts.
if grep -Fq 'BASH_SOURCE[0]}")/app-applies.sh' "$SEED"; then
  grep -Fq 'COPY src/scripts/app-applies.sh /app/app-applies.sh' "$DOCKERFILE" ||
    fail "the image must carry app-applies.sh beside seed-platform.sh for its own source path"
fi
[ "$(grep -c 'COPY src/scripts/app-applies.sh /app/' "$DOCKERFILE")" -ge 2 ] ||
  fail "app-applies.sh must keep both copies beside the script and under src/scripts"

echo "      - checking the seeder knows where each mail server runs"
grep -Fq 'COPY src/apps/smtp4dev' "$DOCKERFILE" ||
  fail "the image must carry the smtp4dev module markers the shared rule reads"
grep -Fq 'COPY src/apps/inbuxa' "$DOCKERFILE" ||
  fail "the image must carry the inbuxa module markers the shared rule reads"
probe="$(mktemp -d)"
trap 'rm -rf "$probe"' EXIT
mkdir -p "$probe/src/scripts" "$probe/src/apps/smtp4dev" "$probe/src/apps/inbuxa"
cp src/scripts/app-applies.sh "$probe/src/scripts/"
cp src/apps/smtp4dev/ENVIRONMENTS "$probe/src/apps/smtp4dev/"
cp src/apps/inbuxa/ENVIRONMENTS "$probe/src/apps/inbuxa/"
available() { # <env>
  (cd "$probe" && TALOS_CLOUD_ENV="$1" bash -c '. src/scripts/app-applies.sh && smtp4dev_available') </dev/null
}
inbuxa_available() { # <env>
  (cd "$probe" && TALOS_CLOUD_ENV="$1" bash -c '. src/scripts/app-applies.sh && inbuxa_available') </dev/null
}
if ! available local; then
  fail "smtp4dev must be available in local inside the seeder layout"
fi
for env in staging prod; do
  if available "$env"; then
    fail "smtp4dev must not be available in $env inside the seeder layout"
  fi
  inbuxa_available "$env" || fail "inbuxa must be available in $env inside the seeder layout"
done
for env in local demo; do
  if inbuxa_available "$env"; then
    fail "inbuxa must not be available in $env inside the seeder layout"
  fi
done
echo "      - checking the seeder provisions Inbuxa mailboxes and knows the environment domain"
grep -Fq 'inbuxa_ensure_accounts' "$SEED" ||
  fail "the seed must reconcile the member mailboxes"
grep -Fq "jq -ce '.methodResponses'" "$SEED" ||
  fail "the JMAP helper must unwrap methodResponses for its callers"
grep -Fq 'inbuxa_response_ok' "$SEED" ||
  fail "a failed or error JMAP lookup must not read as an absent account"
grep -Fq 'inbuxa_delete_account' "$SEED" ||
  fail "the seed must remove the mailbox when the account is removed"
grep -Fq 'inbuxa_reconcile_domain_records' "$SEED" &&
  grep -Fq 'dnsManagement/publishRecords' "$SEED" ||
  fail "the seed must reconcile publishRecords on already-seeded stores"
grep -Fq 'inbuxa_reconcile_http_forwarded' "$SEED" &&
  grep -Fq 'x:Http/set' "$SEED" &&
  grep -Fq 'useXForwarded' "$SEED" ||
  fail "the seed must reconcile HTTP useXForwarded on already-seeded stores"
grep -Fq 'inbuxa_reconcile_allowed_ip' "$SEED" &&
  grep -Fq 'x:AllowedIp/set' "$SEED" &&
  grep -Fq '10.42.0.0/16' "$SEED" ||
  fail "the seed must allow the pod network on already-seeded stores"
grep -Fq 'http://inbuxa-admin-api:8080' "$SEED" ||
  fail "the seed must reach the recovery admin path through the inbuxa-admin-api Service"
grep -Fq 'inbuxa_reconcile_pop3s_listener' "$SEED" &&
  grep -Fq 'x:NetworkListener/set' "$SEED" ||
  fail "the seed must add the pop3s listener to a store seeded without one"
grep -Fq 'http://inbuxa-admin:8080' "$SEED" ||
  fail "the seed must map the old inbuxa-admin URL to the renamed admin Service"
grep -Fq 'inbuxa_available' "$SEED" ||
  fail "mailbox provisioning belongs to the environments that run inbuxa"
grep -Fq 'TALOS_CLOUD_DOMAIN="${issuer_host#*.}"' "$SEED" ||
  fail "the seeder must read the environment domain from auth.<domain>, not the last two labels"
grep -Fq 'inbuxa_sign_in' "$SEED" &&
  grep -Fq '/api/auth' "$SEED" &&
  grep -Fq '.client_code' "$SEED" &&
  grep -Fq '/auth/token' "$SEED" &&
  grep -Fq 'code_verifier' "$SEED" &&
  grep -Fq 'Authorization: Bearer %s' "$SEED" ||
  fail "the seed must sign in for a bearer token, not use HTTP Basic"
if grep -Eq 'INBUXA_MAIL_DERIVATION_KEY|INBUXA_MAIL_PASSWORD' "$SECRETS"; then
  fail "the seeder secret must not carry a shared mailbox password or derivation key"
fi
grep -Fq 'inbuxa_create_app_password' "$SEED" &&
  grep -Fq 'x:AppPassword/set' "$SEED" ||
  fail "the seed must create and rotate Inbuxa app passwords"
grep -Fq 'inbuxa_reconcile_sender' "$SEED" &&
  grep -Fq 'keycloak_reconcile_smtp_password' "$SEED" &&
  grep -Fq 'reconcile_sites_mail_secret' "$SEED" ||
  fail "the seed must reconcile and distribute the sender app password"
grep -Fq 'inbuxa_reconcile_directory' "$SEED" &&
  grep -Fq 'x:Directory/get' "$SEED" &&
  grep -Fq 'x:Directory/set' "$SEED" &&
  grep -Fq '"ids": null' "$SEED" &&
  grep -Fq 'requireAudience' "$SEED" &&
  grep -Fq 'claimGroups' "$SEED" ||
  fail "the seed must reconcile the Keycloak OIDC directory by listing x:Directory/get ids null"
grep -Fq 'inbuxa_directory_sso_enabled' "$SEED" &&
  grep -Fq 'INBUXA_DIRECTORY_SSO="${INBUXA_DIRECTORY_SSO:-0}"' "$SEED" &&
  grep -Fq 'directoryId: null' "$SEED" &&
  grep -Fq 'from-literal=INBUXA_DIRECTORY_SSO="${INBUXA_DIRECTORY_SSO:-0}"' "$SECRETS" ||
  fail "the directory switch must default off and roll back the domain directoryId to null"
grep -Fq 'inbuxa_ensure_seeder_account' "$SEED" &&
  grep -Fq 'service-account-inbuxa-seeder' "$SEED" &&
  grep -Fq 'inbuxa_seeder_token' "$SEED" &&
  grep -Fq 'client_credentials' "$SEED" &&
  grep -Fq 'protocol/openid-connect/token' "$SEED" &&
  grep -Fq 'inbuxa_authenticate' "$SEED" &&
  grep -Fq "secret_value_or_fail inbuxa-seeder client-secret" "$SEED" ||
  fail "the seed must authenticate with the inbuxa-seeder service token and pre-create its Admin account"
grep -Fq 'inbuxa_admin_logins' "$SEED" &&
  grep -Fq 'groups/${gid}/members' "$SEED" &&
  grep -Fq 'inbuxa_reconcile_account_role' "$SEED" ||
  fail "the seed must map talos-cloud-admins membership to the Inbuxa Admin role"

echo "      - checking the seed reconciles the Inbuxa and console clients"
panel_block="$(awk '/panel_body=/{found=1} found{print} found && /\}.*\)"/{exit}' "$SEED")"
console_block="$(awk '/console_body=/{found=1} found{print} found && /\}.*\)"/{exit}' "$SEED")"
seeder_block="$(awk '/seeder_body=/{found=1} found{print} found && /\}.*\)"/{exit}' "$SEED")"
[ -n "$panel_block" ] || fail "the seed must declare the oauth2-proxy client body"
[ -n "$console_block" ] || fail "the seed must declare the inbuxa-admin client body"
[ -n "$seeder_block" ] || fail "the seed must declare the inbuxa-seeder client body"
printf '%s\n' "$panel_block" | grep -Fq 'https://mail-admin.\($domain)/oauth2/callback' ||
  fail "the seed must extend the oauth2-proxy client with the console's callback"
printf '%s\n' "$panel_block" | grep -Fq '"https://mail-admin.\($domain)"' ||
  fail "the seed must allow the console origin on the oauth2-proxy client"
grep -Fq 'clients/${panel_id}/client-secret' "$SEED" ||
  fail "the seed must preserve an existing oauth2-proxy secret when the env omits it"
grep -Fq 'secret_value oauth2-proxy-secrets client-secret' "$SEED" ||
  fail "the seed must fall back to the proxies' secret when creating a missing client"
printf '%s\n' "$console_block" | grep -Fq 'clientId: "inbuxa-admin"' ||
  fail "the seed must reconcile the public inbuxa-admin client"
printf '%s\n' "$console_block" | grep -Fq 'publicClient: true' ||
  fail "the seed must keep inbuxa-admin a public client"
printf '%s\n' "$console_block" | grep -Fq 'directAccessGrantsEnabled: false' ||
  fail "the seed must not allow the password grant on inbuxa-admin"
printf '%s\n' "$console_block" | grep -Fq 'https://mail-admin.\($domain)/oauth/callback' ||
  fail "the seed must give inbuxa-admin its console callback"
printf '%s\n' "$console_block" | grep -Fq '"pkce.code.challenge.method": "S256"' ||
  fail "the seed must require PKCE S256 on inbuxa-admin"
printf '%s\n' "$console_block" | grep -Fq 'defaultClientScopes: ["profile", "email", "groups", "openid", "offline_access"]' ||
  fail "the seed must attach the console client's default scopes"
printf '%s\n' "$console_block" | grep -Fq 'included.custom.audience": "inbuxa"' ||
  fail "the seed must add the inbuxa audience to inbuxa-admin"
printf '%s\n' "$seeder_block" | grep -Fq 'clientId: "inbuxa-seeder"' ||
  fail "the seed must reconcile the inbuxa-seeder service account"
printf '%s\n' "$seeder_block" | grep -Fq 'publicClient: false' ||
  fail "the seed must keep inbuxa-seeder a confidential client"
printf '%s\n' "$seeder_block" | grep -Fq 'serviceAccountsEnabled: true' ||
  fail "the seed must keep the inbuxa-seeder client a service account"
printf '%s\n' "$seeder_block" | grep -Fq 'standardFlowEnabled: false' ||
  fail "the seed must keep inbuxa-seeder out of the sign-in flow"
printf '%s\n' "$seeder_block" | grep -Fq 'directAccessGrantsEnabled: false' ||
  fail "the seed must not allow the password grant on inbuxa-seeder"
printf '%s\n' "$seeder_block" | grep -Fq 'defaultClientScopes: ["openid", "email", "profile"]' ||
  fail "the seed must attach the seeder client's default scopes (profile gives preferred_username)"
printf '%s\n' "$seeder_block" | grep -Fq 'included.custom.audience": "inbuxa"' ||
  fail "the seed must add the inbuxa audience to inbuxa-seeder"
printf '%s\n' "$seeder_block" | grep -Fq 'oidc-hardcoded-claim-mapper' &&
  printf '%s\n' "$seeder_block" | grep -Fq '"claim.name": "upn"' &&
  printf '%s\n' "$seeder_block" | grep -Fq 'service-account-inbuxa-seeder@\($domain)' ||
  fail "the seeder token must carry address service-account-inbuxa-seeder@<domain> so Inbuxa picks the domain directory"
grep -Fq 'created the openid client scope' "$SEED" ||
  fail "the seed must ensure an imported realm has the openid client scope"
grep -Fq 'WARN: attaching ${scope} to client' "$SEED" &&
  grep -Fq 'creating the inbuxa-admin client answered' "$SEED" ||
  fail "the seed must report a failed Keycloak client reconcile"
grep -Fq 'create secret generic inbuxa-seeder' "$SEED" &&
  grep -Fq 'from-literal=client-secret="${seeder_secret}"' "$SEED" ||
  fail "the seed must publish the inbuxa-seeder client secret for the SSO task"

echo "      - checking the privilege stays in the namespace and stays small"
for resource in 'pods/exec' 'secrets' 'configmaps' 'ingresses' 'deployments'; do
  if ! grep -Fq "\"$resource\"" "$RBAC"; then
    fail "the seeder needs $resource"
  fi
done
# One seed at a time: the CronJob shares a Lease with a workstation run, and a
# token minted twice would restart the sites deployment on every pass.
if ! grep -Fq 'coordination.k8s.io' "$RBAC" || ! grep -Fq 'resources: ["leases"]' "$RBAC"; then
  fail "the seeder needs leases to serialise its runs"
fi
# One cluster-wide grant exists — reading which branch instances are up, so
# their hosts can sign in — and it reaches nothing but namespaces, read-only.
cluster="$(awk '/kind: ClusterRole$/,/^---$/' "$RBAC")"
[ -n "$cluster" ] || fail "the seed has to see the branch instances' namespaces"
printf '%s' "$cluster" | grep -Fq 'resources: ["namespaces"]' ||
  fail "the one cluster-wide grant is for namespaces"
printf '%s' "$cluster" | grep -Fq 'verbs: ["get", "list"]' ||
  fail "the cluster-wide grant must be read-only"
for forbidden in '"secrets"' '"pods/exec"' '"ingresses"' '"deployments"'; do
  if printf '%s' "$cluster" | grep -Fq "$forbidden"; then
    fail "cluster-wide privilege must stop at namespaces, not reach $forbidden"
  fi
done
# `rollout status` is a ListWatch: a Role that grants only list leaves the seed
# blocked on its first command, every minute.
for verb_list in '"get", "list", "watch"' '"get", "list", "watch", "patch", "update"'; do
  if ! grep -Fq "verbs: [$verb_list]" "$RBAC"; then
    fail "the seeder needs watch on what it rolls out ($verb_list)"
  fi
done
if ! grep -Fq '"replicasets"' "$RBAC"; then
  fail "a deployment's rollout status watches its replicasets"
fi

echo "      - checking a branch instance's hosts can sign in"
grep -Fq '${TALOS_CLOUD_DOMAIN}/qa' "$SEED" ||
  fail "the seed must list the branch instances' namespaces"
grep -Fq 'qa-hosts.sh' "$SEED" ||
  fail "the branch URLs must come from the helper its own test exercises"
for kind in admin login logout; do
  grep -Fq "\"\${QA_HOSTS}\" ${kind}" "$SEED" ||
    fail "the seed must ask for the ${kind} URLs"
done
grep -Fq 'qa_ok=no' "$SEED" ||
  fail "a failed listing must leave the client alone, not empty it"
grep -Fq '[ "${qa_ok}" = yes ]' "$SEED" ||
  fail "the client must not be rewritten from a list it could not read"

echo "      - checking the credentials come from a secret, not the manifest"
if ! grep -Fq 'name: seeder-env' "$CRONJOB"; then
  fail "the CronJob must read its environment from the seeder-env secret"
fi
if ! grep -Fq 'create secret generic seeder-env' "$SECRETS"; then
  fail "the app must write the secret it reads"
fi
# The CronJob runs the same seed as a workstation with no .env to read, so the
# issuer has to travel through the secret the manifest already mounts.
if ! grep -Fq 'from-literal=TALOS_CLOUD_ISSUER="${TALOS_CLOUD_ISSUER}"' "$SECRETS"; then
  fail "the in-cluster seed must receive TALOS_CLOUD_ISSUER, or it reconciles a stale host"
fi
if grep -Fq 'KEYCLOAK_ADMIN_PASSWORD:' "$CRONJOB"; then
  fail "no credential may be written into the manifest"
fi

echo "      - checking the platform CA is the only bundle it trusts"
if ! grep -Fq 'mkcert-ca' "$CRONJOB"; then
  fail "the seed reaches the platform by its own hostnames and needs its CA"
fi

echo "      - checking the realm is read page by page"
grep -Fq 'kc_all()' "$SEED" ||
  fail "the seed must walk every page of the realm's lists"
grep -Fq 'first=${first}&max=200' "$SEED" ||
  fail "the seed must ask for the next page, not stop at the first"
for capped in 'groups?briefRepresentation=true&max=200' 'members?briefRepresentation=true'; do
  if grep -Fq "$capped" "$SEED"; then
    fail "a single page must not stand in for the realm's list: $capped"
  fi
done

echo "    seeder contract is valid"
