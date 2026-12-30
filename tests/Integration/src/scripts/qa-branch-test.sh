#!/usr/bin/env bash
# `make qa <branch>` boots the branch's own instance from its worktree, and the
# main checkout is never touched. These are the contracts that make that true —
# where the branch is put, what it is allowed to touch, and in which order.
set -euo pipefail

fail() {
    echo "QA BRANCH TEST FAILED: $1" >&2
    exit 1
}

echo "    - validating the qa target contract"

MAKEFILE="Makefile"
SCRIPT="src/scripts/qa-branch.sh"

[ -f "$MAKEFILE" ] || fail "missing $MAKEFILE"
[ -f "$SCRIPT" ] || fail "missing $SCRIPT"
[ -x "$SCRIPT" ] || fail "$SCRIPT must be executable"
bash -n "$SCRIPT" || fail "$SCRIPT does not parse"

echo "      - checking the make target wires the branch through"
grep -Fq 'qa:' "$MAKEFILE" || fail "the Makefile must offer a qa target"
grep -Fq 'src/scripts/qa-branch.sh' "$MAKEFILE" ||
    fail "qa must delegate to src/scripts/qa-branch.sh"
grep -Fq 'BRANCH' "$MAKEFILE" || fail "qa must accept BRANCH=<branch>"
grep -Fq 'MAKECMDGOALS' "$MAKEFILE" ||
    fail "qa must accept the branch as a goal: make qa <branch>"
grep -Fq 'export QA_BRANCH' "$MAKEFILE" ||
    fail "the branch must be exported, not substituted into the recipe"

echo "      - checking it refuses to guess a branch"
if out="$(bash "$SCRIPT" 2>&1)"; then
    fail "the script must refuse to run without a branch"
fi
case "$out" in
    *usage*) ;;
    *) fail "the refusal must say how to call it, got: $out" ;;
esac

echo "      - checking it refuses a malformed issuer"
if out="$(TALOS_CLOUD_ISSUER=https://auth.example.com bash "$SCRIPT" qa/issuer-probe 2>&1)"; then
    fail "the script must refuse an issuer that names no realm"
fi
case "$out" in
    *"must be a realm issuer"*) ;;
    *) fail "the refusal must name the issuer shape, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER=/realms/talos-cloud bash "$SCRIPT" qa/issuer-probe 2>&1)"; then
    fail "the script must refuse an issuer with no scheme"
fi
case "$out" in
    *"must be an absolute URL"*) ;;
    *) fail "the refusal must name the scheme rule, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER='https://auth.talos-cloud.local/realms/talos-cloud?x=1' bash "$SCRIPT" qa/issuer-probe 2>&1)"; then
    fail "the script must refuse an issuer carrying a query"
fi
case "$out" in
    *"query or fragment"*) ;;
    *) fail "the refusal must name the query rule, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER='ftp://auth.talos-cloud.local/realms/talos-cloud' bash "$SCRIPT" qa/issuer-probe 2>&1)"; then
    fail "the script must refuse a non-http(s) issuer"
fi
case "$out" in
    *"must be an absolute URL"*) ;;
    *) fail "the refusal must name the scheme rule, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER='https://auth.talos-cloud.local/a/../realms/talos-cloud' bash "$SCRIPT" qa/issuer-probe 2>&1)"; then
    fail "the script must refuse dot segments"
fi
case "$out" in
    *"dot segments"*) ;;
    *) fail "the refusal must name the dot-segment rule, got: $out" ;;
esac
if out="$(TALOS_CLOUD_ISSUER='https://x /realms/talos-cloud' bash "$SCRIPT" qa/issuer-probe 2>&1)"; then
    fail "the script must refuse whitespace in the authority"
fi
case "$out" in
    *"must be an absolute URL"*) ;;
    *) fail "the refusal must name the scheme rule, got: $out" ;;
esac

# The script reads the main checkout's .env, and a sourced assignment would
# replace an inherited one: the caller's value has to survive that read. A
# throwaway checkout is the only way to have the file carry the key without
# depending on the machine's own .env.
echo "      - checking an explicit issuer wins over the checkout's .env"
probe="$(mktemp -d)"
trap 'rm -rf "$probe"' EXIT
mkdir -p "$probe/src/scripts/qa"
cp "$SCRIPT" "$probe/src/scripts/"
cp src/scripts/load-env.sh src/scripts/merge-env.sh "$probe/src/scripts/"
cp src/scripts/qa/slug.sh "$probe/src/scripts/qa/"
git -C "$probe" init -q
printf 'TALOS_CLOUD_ENV=local\n' >"$probe/.env.dist"
printf 'TALOS_CLOUD_ISSUER=https://auth.talos-cloud.local/realms/talos-cloud\n' >"$probe/.env"
if out="$(TALOS_CLOUD_ISSUER=https://auth.example.com bash "$probe/src/scripts/qa-branch.sh" qa/probe 2>&1)"; then
    fail "an explicit issuer must not be replaced by the checkout's .env"
fi
case "$out" in
    *"must be a realm issuer"*"https://auth.example.com"*) ;;
    *) fail "the refusal must quote the caller's issuer, got: $out" ;;
esac
# An explicit empty value is still the caller's choice, not a reason to read
# the checkout's default.
echo "      - checking an explicitly empty issuer is not replaced"
if out="$(TALOS_CLOUD_ISSUER= bash "$probe/src/scripts/qa-branch.sh" qa/probe 2>&1)"; then
    fail "an explicitly empty issuer must not be replaced by .env"
fi
case "$out" in
    *"must be set"*) ;;
    *) fail "the refusal must say the issuer is missing, got: $out" ;;
esac

echo "      - checking the main checkout is left where it is"
if grep -Fq 'checkout --quiet "$BRANCH"' "$SCRIPT"; then
    fail "the branch must never be checked out on the main checkout"
fi
if grep -Fq 'worktree remove' "$SCRIPT"; then
    fail "a QA run must not take a worktree away from whoever is using it"
fi
grep -Fq 'worktree add' "$SCRIPT" || fail "the branch needs a worktree of its own"
grep -Fq 'is checked out in the main checkout' "$SCRIPT" ||
    fail "a branch held by the main checkout has to be refused, not moved"
grep -Fq 'export TALOS_CLOUD_PROJECT_ROOT="$ROOT"' "$SCRIPT" ||
    fail "an invoking worktree must not lend its storage to the instance"

echo "      - checking a checkout-only run stays possible"
grep -Fq 'QA_NO_DEPLOY' "$SCRIPT" || fail "the worktree half must be runnable alone"

echo "      - checking the instance is isolated by namespace and host"
grep -Fq 'NAMESPACE="qa-${SLUG}"' "$SCRIPT" || fail "each branch needs a namespace of its own"
grep -Fq 'HOST="${SLUG}.${PLATFORM_DOMAIN}"' "$SCRIPT" || fail "each branch needs a host of its own"
grep -Fq '${PLATFORM_DOMAIN}/qa=${SLUG}' "$SCRIPT" ||
    fail "the instance must be findable by its slug, for the teardown and the cert"
grep -Fq 'ingress.yaml.tmpl' "$SCRIPT" || fail "the branch host needs a route to its own site"

echo "      - checking an unowned namespace is never adopted, nor later deleted"
grep -Fq -- '--arg key "${PLATFORM_DOMAIN}/qa"' "$SCRIPT" &&
    grep -Fq '.metadata.labels[$key]' "$SCRIPT" ||
    fail "an existing namespace must prove it is this instance's"
grep -Fq 'shares its' "$SCRIPT" || fail "an unowned or foreign namespace must be refused"

echo "      - checking a worktree never lends another cluster's kubeconfig"
grep -Fq 'points at another cluster' "$SCRIPT" ||
    fail "an existing .kube must be checked, not trusted or replaced"

echo "      - checking a worktree is never mutated or deployed dirty"
grep -Fq 'has uncommitted changes' "$SCRIPT" ||
    fail "what is deployed has to be what was diffed"
grep -Fq 'is not this tooling' "$SCRIPT" ||
    fail "a worktree this tooling did not create must not be fast-forwarded"

echo "      - checking a duplicated app cannot route a shared host"
grep -Fq 'belongs in SHARED_APPS' "$SCRIPT" ||
    fail "an app whose ingress names a shared host must be refused"

echo "      - checking the baseline is refreshed with the branch"
grep -Fq 'refs/heads/main:refs/remotes/origin/main' "$SCRIPT" ||
    fail "a stale origin/main would name the wrong apps"

echo "      - checking a dropped workload is found by its own file"
grep -Fq 'sites-sync) file=sync.yaml' "$SCRIPT" ||
    fail "the network policies name the same workloads: the file is the test"

echo "      - checking a dropped workload leaves nothing behind"
grep -Fq 'deployment,serviceaccount,role,rolebinding,networkpolicy,service' "$SCRIPT" ||
    fail "pruning only the Deployment leaves its roles and routes behind"

echo "      - checking a branch cannot take a host the platform serves"
grep -Fq 'qa_reserved_slug' "$SCRIPT" || fail "the boot must refuse a shared host"
grep -Fq 'a host the platform already serves' "$SCRIPT" ||
    fail "the refusal must say why the name is unavailable"

echo "      - checking one slug cannot be two branches' instance"
grep -Fq '${PLATFORM_DOMAIN}/branch=' "$SCRIPT" || fail "the instance records which branch it is"
grep -Fq 'shares its' "$SCRIPT" ||
    fail "a second branch with the same slug must be refused, not served"

echo "      - checking a branch that predates branch instances says so, at once"
grep -Fq 'predates' "$SCRIPT" ||
    fail "a branch whose manifests name no branch host must fail immediately"

echo "      - checking the branch's own changes are what decide the apps"
grep -Fq "diff --name-only \"\${baseline}\" HEAD -- src/apps" "$SCRIPT" ||
    fail "the apps must come from the branch's own diff"
grep -Fq "'origin/main^{commit}'" "$SCRIPT" ||
    fail "the baseline is what the shared instance runs: the default branch"

echo "      - checking the shared data plane is shared"
grep -Fq 'SHARED_APPS="' "$SCRIPT" || fail "the apps that must not be duplicated are named"
grep -Fq 's3-gateway' "$SCRIPT" || fail "the S3 gateway must be a shared app, not duplicated"
for app in keycloak forgejo garage postgresql drawio maps-routing talk whiteboard; do
    grep -Fq " ${app} " "$SCRIPT" || fail "${app} is the platform's, not the branch's"
done

echo "      - checking a branch cannot claim a platform host"
# shellcheck source=src/scripts/qa/slug.sh
. src/scripts/qa/slug.sh
for host in cloud office drawio routing auth git mail-admin talos-cloud; do
    qa_reserved_slug "$host" || fail "the branch slug ${host} would take a platform host"
done
grep -Fq 'qa-realm.sh' "$SCRIPT" || fail "the branch host has to be allowed to sign in"
# A shared app the branch changed is QA'd against yesterday's version unless the
# instance says so.
grep -Fq 'this branch'"'"'s version is NOT deployed' "$SCRIPT" ||
    fail "a shared app the branch changed must say its version is not what runs"

echo "      - checking the steps run in the order that makes them correct"
line_of() { grep -nF -- "$1" "$SCRIPT" | head -1 | cut -d: -f1 || true; }
worktree="$(line_of 'worktree add')"
image="$(line_of 'build-image.sh')"
publish="$(line_of 'publish --ref')"
render="$(line_of 'render_and_apply "$app"')"
wait="$(line_of 'waiting for')"

for step in "$worktree" "$image" "$publish" "$render" "$wait"; do
    [ -n "$step" ] || fail "the script is missing one of its steps"
done
[ "$worktree" -lt "$image" ] || fail "the worktree must exist before its code is built"
[ "$image" -lt "$publish" ] || fail "the image must be rebuilt before the site is published"
[ "$publish" -lt "$render" ] || fail "the site must be published before its instance applies"
[ "$render" -lt "$wait" ] || fail "the instance is applied before the wait can succeed"

echo "      - checking a dirty worktree is refused before anything is deployed"
grep -Fq 'git -C "$WORKTREE" status --porcelain' "$SCRIPT" ||
    fail "uncommitted changes must block the run: the apps come from HEAD"

echo "      - checking the readiness gate compares the whole page"
grep -Fq 'sha256sum "$1"' "$SCRIPT" || fail "the gate must hash the served page itself"
grep -Fq 'shasum -a 256' "$SCRIPT" || fail "the gate needs a portable hash"

echo "    qa target contract is valid"
