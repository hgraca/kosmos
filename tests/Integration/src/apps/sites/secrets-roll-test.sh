#!/usr/bin/env bash
# Sites reads sites-core-db and sites-mail as env vars, captured at container
# start; the PostSync Job rolls each consumer Deployment when either Secret
# changes.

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
  *" get secret sites-mail "*)
    printf '%s' "${STUB_MAIL:-}"
    ;;
  *" get deployment "*)
    name=""
    prev=""
    for arg in "$@"; do
      [ "$prev" = "deployment" ] && { name="$arg"; break; }
      prev="$arg"
    done
    case "${STUB_DEPLOYMENTS:-sites sites-importer}" in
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
    STUB_CORE="${CASE_CORE:-}" STUB_MAIL="${CASE_MAIL:-}" \
    STUB_DEPLOYMENTS="${CASE_DEPLOYMENTS:-sites sites-importer}" \
    STUB_DEPLOYMENT_JSON="${CASE_DEPLOYMENT_JSON:-}" \
    STUB_CORE_ERROR="${CASE_CORE_ERROR:-}" \
    STUB_ROLLOUT_FAIL="${CASE_ROLLOUT_FAIL:-}" \
    bash "$SCRIPT" >"$TESTDIR/out" 2>&1
}

core_json='{"data":{"host":"cG9zdGdyZXNxbA==","database":"dGFsb3MtY2xvdWQtY29yZQ==","username":"dGFsb3NfY2xvdWRfY29yZQ==","password":"bmV3LXBhc3N3b3Jk"}}'
mail_json='{"data":{"host":"c210cDRkZXY=","port":"MTAyNQ==","secure":"ZmFsc2U=","user":"","password":""}}'
core_hash="$(printf '%s' "$core_json" | jq -S -c '.data' | sha256sum | cut -c1-16)"
mail_hash="$(printf '%s' "$mail_json" | jq -S -c '.data' | sha256sum | cut -c1-16)"

echo "      - checking a changed Secret patches the consumer Deployments"
CASE_CORE="$core_json" CASE_MAIL="$mail_json" run_roll ||
  fail "the roll should succeed with both Secrets present: $(cat "$TESTDIR/out")"
grep -Fq "talos-cloud-sites-core-db-hash" "$TESTDIR/patches" ||
  fail "a changed sites-core-db must annotate the sites Deployment"
grep -Fq "$core_hash" "$TESTDIR/patches" ||
  fail "the sites-core-db hash must be the Secret data's hash"
grep -Fq "talos-cloud-sites-mail-hash" "$TESTDIR/patches" ||
  fail "a changed sites-mail must annotate the consumer Deployments"
[ "$(grep -Fc "$mail_hash" "$TESTDIR/patches")" -eq 2 ] ||
  fail "both sites and sites-importer must roll onto the new sites-mail"
[ "$(grep -Fc 'rollout status' "$TESTDIR/log")" -eq 2 ] ||
  fail "each rolled Deployment must wait for its rollout"

echo "      - checking unchanged Secrets do not roll"
CASE_CORE="$core_json" CASE_MAIL="$mail_json" \
  CASE_DEPLOYMENT_JSON="{\"metadata\":{\"name\":\"sites\"},\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"talos-cloud-sites-core-db-hash\":\"${core_hash}\",\"talos-cloud-sites-mail-hash\":\"${mail_hash}\"}}}}}" \
  run_roll || fail "the roll should succeed when unchanged: $(cat "$TESTDIR/out")"
if [ -s "$TESTDIR/patches" ]; then
  fail "an unchanged Secret must not patch a Deployment"
fi

echo "      - checking an unhealthy Deployment fails the Job"
if CASE_CORE="$core_json" CASE_MAIL="$mail_json" \
  CASE_DEPLOYMENT_JSON="{\"metadata\":{\"name\":\"sites\"},\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"talos-cloud-sites-core-db-hash\":\"${core_hash}\",\"talos-cloud-sites-mail-hash\":\"${mail_hash}\"}}}}}" \
  CASE_ROLLOUT_FAIL=sites run_roll; then
  fail "a Deployment that is not ready on the current secret must fail the Job"
fi
grep -Fq 'Sites secrets roll: sites is not ready on the current secret' "$TESTDIR/out" ||
  fail "the Job must report the unhealthy Deployment"

echo "      - checking a missing sites-mail is skipped, not fatal"
CASE_CORE="$core_json" CASE_MAIL="" run_roll ||
  fail "a missing sites-mail must be skipped before the seeder runs"
grep -Fq "talos-cloud-sites-core-db-hash" "$TESTDIR/patches" ||
  fail "sites-core-db must still roll when sites-mail is absent"
if grep -Fq "talos-cloud-sites-mail-hash" "$TESTDIR/patches"; then
  fail "a missing sites-mail must not roll the mail consumers"
fi

echo "      - checking a missing Deployment is skipped"
CASE_CORE="$core_json" CASE_MAIL="$mail_json" CASE_DEPLOYMENTS="sites" run_roll ||
  fail "a missing sites-importer must not fail the roll"
if grep -Fq 'patch deployment sites-importer' "$TESTDIR/log"; then
  fail "a missing Deployment must not be patched"
fi

echo "      - checking a Secret read error fails"
if CASE_CORE_ERROR=1 run_roll; then
  fail "a Secret read error must fail the Job"
fi
grep -Fq 'Sites secrets roll: could not read sites-core-db' "$TESTDIR/out" ||
  fail "the Job must say which Secret it could not read"

echo "      - checking the Job is wired into the local sites overlay only"
overlay="gitops/local/manifests/talos-cloud/sites"
[ -f "$overlay/secrets-roll-job.yaml" ] || fail "missing $overlay/secrets-roll-job.yaml"
[ -f "$overlay/secrets-roll-rbac.yaml" ] || fail "missing $overlay/secrets-roll-rbac.yaml"
grep -Fq 'secrets-roll-job.yaml' "$overlay/kustomization.yaml" ||
  fail "the local sites overlay must run the secrets roll Job"
grep -Fq 'secrets-roll-rbac.yaml' "$overlay/kustomization.yaml" ||
  fail "the local sites overlay must carry the secrets roll RBAC"
grep -Fq 'argocd.argoproj.io/hook: PostSync' "$overlay/secrets-roll-job.yaml" ||
  fail "the secrets roll Job must run after the sync"
grep -Fq 'src/apps/sites/scripts/roll-secrets.sh' "$overlay/secrets-roll-job.yaml" ||
  fail "the secrets roll Job must run the module script"
if sed -n '/^  template:/,$p' "$overlay/secrets-roll-job.yaml" |
  grep -Eq '^[[:space:]]+app\.kubernetes\.io/name: sites[[:space:]]*$'; then
  fail "the secrets roll Job pod must not carry the label the sites policies select"
fi
for env in demo staging prod; do
  [ ! -e "gitops/$env/manifests/talos-cloud/sites/secrets-roll-job.yaml" ] ||
    fail "$env must not roll sites-mail again: the seeder owns it there"
done
grep -Fq 'roll-secrets.sh' src/apps/seeder/Dockerfile ||
  fail "the seeder image must carry the sites secrets roll script"
grep -Fq 'talos-cloud-sites-core-db-hash' src/scripts/local-bootstrap.sh &&
  grep -Fq 'talos-cloud-sites-mail-hash' src/scripts/local-bootstrap.sh &&
  grep -Fq 'talos-cloud-sites-core-db-hash' src/platform/tofu/env/argocd/main.tf &&
  grep -Fq 'RespectIgnoreDifferences=true' src/platform/tofu/env/argocd/main.tf ||
  fail "the ApplicationSets must ignore the runtime sites hash annotations"

echo "    - the sites secrets restart-on-change is valid"
