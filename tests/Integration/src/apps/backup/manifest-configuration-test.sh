#!/usr/bin/env bash
# The daily off-site backup of staging and prod: a CronJob running the same
# backup.sh `make backup` runs, its in-cluster mode, uploading to the
# environment's Object Storage backups bucket with a bounded retention.

set -euo pipefail

fail() {
  echo "BACKUP MANIFEST TEST FAILED: $1" >&2
  exit 1
}

APP="src/apps/backup"
CRONJOB="$APP/k8s/cronjob.yaml"
RBAC="$APP/k8s/rbac.yaml"
SCRIPT="src/scripts/backup.sh"
OVERLAY="gitops/remote-template/manifests/talos-cloud/backup"
DOCKERFILE="src/apps/seeder/Dockerfile"

for f in "$APP/ENVIRONMENTS" "$APP/README.md" "$CRONJOB" "$RBAC" "$SCRIPT" \
  "$OVERLAY/kustomization.yaml" "$OVERLAY/secret-generator.yaml" \
  gitops/remote-template/NOTES.md; do
  [ -f "$f" ] || fail "missing $f"
done

echo "    - validating the backup CronJob manifests"

echo "      - checking it runs only where the shared environments are"
available() { # <env>
  (TALOS_CLOUD_ENV="$1" bash -c '. src/scripts/app-applies.sh && app_applies backup') </dev/null
}
for env in local demo; do
  if available "$env"; then
    fail "backup must not run in $env"
  fi
done
for env in staging prod; do
  available "$env" || fail "backup must run in $env"
done

echo "      - checking the CronJob is daily, locked and hardened"
grep -Fq 'schedule: "0 2 * * *"' "$CRONJOB" || fail "the backup runs daily at 02:00"
grep -Fq 'timeZone: "Etc/UTC"' "$CRONJOB" || fail "the schedule is pinned to UTC"
grep -Fq 'concurrencyPolicy: Forbid' "$CRONJOB" || fail "one backup at a time"
grep -Fq 'backoffLimit: 0' "$CRONJOB" || fail "a failed backup is not retried blindly"
grep -Fq 'serviceAccountName: backup' "$CRONJOB" || fail "it runs as the backup ServiceAccount"
grep -Fq 'image: talos-cloud-seeder:local' "$CRONJOB" || fail "it runs the seeder image"
grep -Fq '/app/src/scripts/backup.sh' "$CRONJOB" || fail "it runs backup.sh"
for check in 'runAsNonRoot: true' 'allowPrivilegeEscalation: false' 'readOnlyRootFilesystem: true' \
  'seccompProfile:' 'drop:'; do
  grep -Fq "$check" "$CRONJOB" || fail "missing hardening setting: $check"
done
grep -Fq 'sizeLimit: 50Gi' "$CRONJOB" ||
  fail "the staged snapshot must fit the claims of every store it dumps"
grep -A1 'name: BACKUP_LOCK_WAIT_SECONDS' "$CRONJOB" | grep -Fq 'value: "900"' ||
  fail "the CronJob must wait 900s for the seeder's lock, not fail on a collision"
grep -Fq 'name: backup-s3' "$CRONJOB" || fail "it reads the backup-s3 Secret"
for key in 'key: bucket' 'key: access-key' 'key: secret-key'; do
  grep -Fq "$key" "$CRONJOB" || fail "the backup-s3 Secret key is missing: $key"
done

echo "      - checking the rendered overlays carry the environment's name"
grep -Fq 'value: prod' gitops/prod/manifests/talos-cloud/backup/env-patch.yaml ||
  fail "prod's CronJob must carry TALOS_CLOUD_ENV=prod"
grep -Fq 'value: staging' gitops/staging/manifests/talos-cloud/backup/env-patch.yaml ||
  fail "staging's CronJob must carry TALOS_CLOUD_ENV=staging"
grep -Fq 'backup-s3' gitops/prod/SECRETS.md || fail "prod SECRETS.md must list backup-s3"
[ -f gitops/prod/manifests/talos-cloud/backup/backup-s3.sops.yaml ] ||
  fail "prod needs its encrypted backup-s3 Secret"
for env in prod staging; do
  src/scripts/gitops-env-render.sh --check "$env" >/dev/null ||
    fail "gitops/$env is out of date with the gitops templates"
done

echo "      - checking the RBAC grants only what the backup touches"
for rule in 'pods/exec' 'secrets' 'leases' 'deployments/scale' 'statefulsets'; do
  grep -Fq "$rule" "$RBAC" || fail "the backup Role lacks $rule"
done
grep -Fq '"create", "delete"' "$RBAC" || fail "the backup Role must create and delete its helper pods"
grep -Fq 'kind: RoleBinding' "$RBAC" || fail "the Role must be bound to the ServiceAccount"

echo "      - checking backup.sh runs in the cluster and copies off-site"
grep -Fq 'KUBERNETES_SERVICE_HOST' "$SCRIPT" || fail "backup.sh must detect an in-cluster run"
grep -Fq 'KUBECTL=(kubectl)' "$SCRIPT" || fail "an in-cluster run uses the ServiceAccount, not a kubeconfig"
grep -Fq 'BACKUP_S3_BUCKET' "$SCRIPT" || fail "backup.sh must upload when a bucket is configured"
grep -Fq 'BACKUP_RETENTION_COUNT' "$SCRIPT" || fail "backup.sh must bound the bucket's retention"
grep -Fq 's3 cp --recursive' "$SCRIPT" || fail "backup.sh must copy the snapshot to the bucket"
if grep -Fq -- '-T /dev/null' "$SCRIPT"; then
  fail "the audit fallback must not pass an empty file list: BusyBox tar fails on it"
fi

echo "      - checking the seeder image carries what the backup script reads"
for copied in 'src/scripts/backup.sh' 'src/scripts/restore.sh' 'src/scripts/lease-lock.sh' \
  'src/scripts/drive-fence.sh' 'src/scripts/garage-store.sh' 'src/scripts/s3-gateway-store.sh' \
  'src/scripts/object-backup.sh' 'src/scripts/backup-requests.sh' \
  'src/apps/s3-gateway/k8s/deployment.yaml' \
  'src/apps/garage/k8s/garage.yaml' 'src/apps/forgejo/k8s/forgejo.yaml' \
  'src/apps/nextcloud/k8s/helmchart.yaml'; do
  grep -Fq "COPY $copied" "$DOCKERFILE" || fail "the seeder image must copy $copied"
done
# Derived, not listed: every helper backup.sh and restore.sh source must be in
# the image, or the in-cluster run dies on the missing file. The scan asserts
# it read every source line, so a pattern that matches nothing cannot pass.
for script in src/scripts/backup.sh src/scripts/restore.sh src/scripts/backup-requests.sh; do
  sourced_lines="$(grep -c '^\. ' "$script" || true)"
  extracted="$(sed -n 's|^\. \(src/scripts/[^ ]*\.sh\)$|\1|p' "$script")"
  extracted_count="$(printf '%s\n' "$extracted" | grep -c . || true)"
  [ "${extracted_count:-0}" -gt 0 ] && [ "${extracted_count}" = "${sourced_lines}" ] ||
    fail "the sourced-helper scan read $(basename "$script") wrong: ${extracted_count:-0} of ${sourced_lines} lines"
  while IFS= read -r sourced; do
    [ -n "${sourced}" ] || continue
    grep -Fq "COPY ${sourced}" "$DOCKERFILE" ||
      fail "the seeder image must copy ${sourced}, which $(basename "$script") sources"
  done <<<"${extracted}"
done

echo "    backup manifests are valid"
