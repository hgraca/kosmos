#!/usr/bin/env bash
# Sites reads sites-core-db as env vars, captured at container start; the
# PostSync Job rolls the portal Deployment when that Secret changes. The
# seeder owns sites-mail in every environment and rolls its consumers itself.

set -euo pipefail

fail() {
  echo "SITES SECRETS ROLL TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the sites secrets restart-on-change"

SCRIPT="src/apps/sites/scripts/roll-secrets.sh"
[ -x "$SCRIPT" ] || fail "missing or not executable: $SCRIPT"

TESTDIR="$(mktemp -d)"
trap 'rm -r "$TESTDIR"' EXIT
mkdir -p "$TESTDIR/bin"

cat >"$TESTDIR/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
case " $* " in
  *" get secret sites-core-db "*)
    if [ -n "${STUB_CORE_ERROR:-}" ]; then
      echo "connection refused" >&2
      exit 1
    fi
    printf '%s' "${STUB_CORE:-}"
    ;;
  *" get deployment "*)
    name=""
    prev=""
    for arg in "$@"; do
      [ "$prev" = "deployment" ] && { name="$arg"; break; }
      prev="$arg"
    done
    case "${STUB_DEPLOYMENTS:-sites}" in
      *"$name"*) ;;
      *) echo "Error from server (NotFound): deployments.apps \"$name\" not found" >&2; exit 1 ;;
    esac
    case " $* " in
      *" -o json "*)
        json="${STUB_DEPLOYMENT_JSON:-}"
        if [ -z "$json" ]; then
          json="{\"metadata\":{\"name\":\"${name}\"},\"spec\":{\"template\":{\"metadata\":{\"annotations\":{}}}}}"
        fi
        printf '%s' "$json"
        ;;
      *)
        printf 'deployment.apps/%s\n' "$name"
        ;;
    esac
    ;;
  *" patch deployment "*)
    for arg in "$@"; do
      case "$arg" in
        *talos-cloud-sites-*) printf '%s\n' "$arg" >> "$STUB_PATCHES" ;;
      esac
    done
    ;;
  *" rollout status "*)
    if [ -n "${STUB_ROLLOUT_FAIL:-}" ] && [[ "$*" == *"${STUB_ROLLOUT_FAIL}"* ]]; then
      echo "error: deployment \"${STUB_ROLLOUT_FAIL}\" exceeded its progress deadline" >&2
      exit 1
    fi
    ;;
esac
exit 0
STUB
chmod +x "$TESTDIR/bin/kubectl"

run_roll() {
  : >"$TESTDIR/log"
  : >"$TESTDIR/patches"
  PATH="$TESTDIR/bin:$PATH" \
    STUB_LOG="$TESTDIR/log" STUB_PATCHES="$TESTDIR/patches" \
    TALOS_CLOUD_NAMESPACE=talos-cloud \
    STUB_CORE="${CASE_CORE:-}" \
    STUB_DEPLOYMENTS="${CASE_DEPLOYMENTS:-sites}" \
    STUB_DEPLOYMENT_JSON="${CASE_DEPLOYMENT_JSON:-}" \
    STUB_CORE_ERROR="${CASE_CORE_ERROR:-}" \
    STUB_ROLLOUT_FAIL="${CASE_ROLLOUT_FAIL:-}" \
    bash "$SCRIPT" >"$TESTDIR/out" 2>&1
}

core_json='{"data":{"host":"cG9zdGdyZXNxbA==","database":"dGFsb3MtY2xvdWQtY29yZQ==","username":"dGFsb3NfY2xvdWRfY29yZQ==","password":"bmV3LXBhc3N3b3Jk"}}'
core_hash="$(printf '%s' "$core_json" | jq -S -c '.data' | sha256sum | cut -c1-16)"

echo "      - checking a changed Secret patches the consumer Deployment"
CASE_CORE="$core_json" run_roll ||
  fail "the roll should succeed with sites-core-db present: $(cat "$TESTDIR/out")"
grep -Fq "talos-cloud-sites-core-db-hash" "$TESTDIR/patches" ||
  fail "a changed sites-core-db must annotate the sites Deployment"
grep -Fq "$core_hash" "$TESTDIR/patches" ||
  fail "the sites-core-db hash must be the Secret data's hash"
grep -Fq 'rollout status deployment/sites' "$TESTDIR/log" ||
  fail "the rolled Deployment must wait for its rollout"

echo "      - checking unchanged Secrets do not roll"
CASE_CORE="$core_json" \
  CASE_DEPLOYMENT_JSON="{\"metadata\":{\"name\":\"sites\"},\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"talos-cloud-sites-core-db-hash\":\"${core_hash}\"}}}}}" \
  run_roll || fail "the roll should succeed when unchanged: $(cat "$TESTDIR/out")"
if [ -s "$TESTDIR/patches" ]; then
  fail "an unchanged Secret must not patch a Deployment"
fi

echo "      - checking an unhealthy Deployment fails the Job"
if CASE_CORE="$core_json" \
  CASE_DEPLOYMENT_JSON="{\"metadata\":{\"name\":\"sites\"},\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"talos-cloud-sites-core-db-hash\":\"${core_hash}\"}}}}}" \
  CASE_ROLLOUT_FAIL=sites run_roll; then
  fail "a Deployment that is not ready on the current secret must fail the Job"
fi
grep -Fq 'Sites secrets roll: sites is not ready on the current secret' "$TESTDIR/out" ||
  fail "the Job must report the unhealthy Deployment"

echo "      - checking a missing Secret is skipped"
CASE_CORE="" run_roll || fail "a missing sites-core-db must be skipped: $(cat "$TESTDIR/out")"
if [ -s "$TESTDIR/patches" ]; then
  fail "a missing Secret must not patch a Deployment"
fi

echo "      - checking a missing Deployment is skipped"
CASE_CORE="$core_json" CASE_DEPLOYMENTS="none" run_roll ||
  fail "a missing sites Deployment must not fail the roll"
if grep -Fq 'patch deployment sites' "$TESTDIR/log"; then
  fail "a missing Deployment must not be patched"
fi

echo "      - checking a Secret read error fails"
if CASE_CORE_ERROR=1 run_roll; then
  fail "a Secret read error must fail the Job"
fi
grep -Fq 'Sites secrets roll: could not read sites-core-db' "$TESTDIR/out" ||
  fail "the Job must say which Secret it could not read"

echo "      - checking the Job is wired into every sites overlay"
env_overlays=(gitops/*/manifests/talos-cloud/sites)
[ "${#env_overlays[@]}" -eq 4 ] ||
  fail "expected 4 sites env overlays, found ${#env_overlays[@]}"
for overlay in "${env_overlays[@]}"; do
  env_dir="${overlay%/manifests/talos-cloud/sites}"
  env="${env_dir#gitops/}"
  [ -f "$overlay/secrets-roll-job.yaml" ] || fail "missing $overlay/secrets-roll-job.yaml"
  [ -f "$overlay/secrets-roll-rbac.yaml" ] || fail "missing $overlay/secrets-roll-rbac.yaml"
  grep -Fq 'secrets-roll-job.yaml' "$overlay/kustomization.yaml" ||
    fail "$env sites overlay must run the secrets roll Job"
  grep -Fq 'secrets-roll-rbac.yaml' "$overlay/kustomization.yaml" ||
    fail "$env sites overlay must carry the secrets roll RBAC"
  grep -Fq 'argocd.argoproj.io/hook: PostSync' "$overlay/secrets-roll-job.yaml" ||
    fail "$env secrets roll Job must run after the sync"
  grep -Fq 'src/apps/sites/scripts/roll-secrets.sh' "$overlay/secrets-roll-job.yaml" ||
    fail "$env secrets roll Job must run the module script"
  sed -n '/^  template:/,$p' "$overlay/secrets-roll-job.yaml" >"$TESTDIR/template"
  if grep -Eq '^[[:space:]]+app\.kubernetes\.io/name: sites[[:space:]]*$' "$TESTDIR/template"; then
    fail "$env secrets roll Job pod must not carry the label the sites policies select"
  fi
  grep -v '^[[:space:]]*#' "$overlay/secrets-roll-job.yaml" "$overlay/secrets-roll-rbac.yaml" >"$TESTDIR/stripped"
  if grep -Fq 'sites-mail' "$TESTDIR/stripped"; then
    fail "$env sites-mail is seeder-owned and must stay out of the roll Job"
  fi
done
grep -Fq 'roll-secrets.sh' src/apps/seeder/Dockerfile ||
  fail "the seeder image must carry the sites secrets roll script"
grep -Fq 'talos-cloud-sites-core-db-hash' src/scripts/local-bootstrap.sh &&
  grep -Fq 'talos-cloud-sites-core-db-hash' src/platform/tofu/env/argocd/main.tf &&
  grep -Fq 'RespectIgnoreDifferences=true' src/platform/tofu/env/argocd/main.tf ||
  fail "the ApplicationSets must ignore the runtime sites hash annotation"

echo "      - checking sites-mail is seeder-owned in every overlay"
for overlay in "${env_overlays[@]}"; do
  env_dir="${overlay%/manifests/talos-cloud/sites}"
  env="${env_dir#gitops/}"
  if grep -Fq 'sites-mail.sops.yaml' "$overlay/secret-generator.yaml" ||
    [ -e "$overlay/sites-mail.sops.yaml" ]; then
    fail "$env must not own sites-mail from SOPS; the seeder owns it"
  fi
done
if grep -Fq 'sites-mail' src/scripts/local-secrets.sh; then
  fail "local-secrets.sh must not render a sites-mail Secret; the seeder owns it"
fi
if grep -v '^[[:space:]]*#' src/apps/sites/scripts/set-secrets.sh >"$TESTDIR/set-secrets" &&
  grep -Fq 'sites-mail' "$TESTDIR/set-secrets"; then
  fail "set-secrets.sh must not write sites-mail; the seeder owns it"
fi
grep -Fq 'SITES_MAIL_CHANGED' src/scripts/seed-platform.sh &&
  grep -Fq 'for workload in sites sites-importer; do' src/scripts/seed-platform.sh ||
  fail "the seeder must roll the local mail consumers on a sites-mail change"

echo "    - the sites secrets restart-on-change is valid"
