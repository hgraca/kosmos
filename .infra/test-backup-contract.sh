#!/usr/bin/env bash
set -euo pipefail

expected_tools=(
  mariadb
  postgresql
  redis
  minio
  registry
  k3s
  traefik
  crowdsec
  vector
  ofelia
  openbao
  openbao-sso-launcher
  ip-reputation-filter
  mailpit
  nextcloud
  wordpress
  authentik
  forgejo
  coolify
  minio-sso-launcher
)

for tool in "${expected_tools[@]}"; do
  if ! make -n "backup-${tool}" >/dev/null; then
    echo "ERROR: Missing backup target: backup-${tool}" >&2
    exit 1
  fi
  if ! make -n "restore-${tool}" BACKUP_DIR="backups/20000101T000000Z" >/dev/null; then
    echo "ERROR: Missing restore target: restore-${tool}" >&2
    exit 1
  fi
done

if ! grep -Eq '^backups/$' .gitignore; then
  echo "ERROR: .gitignore must include backups/." >&2
  exit 1
fi

make backup-all >/dev/null

shopt -s nullglob
backup_dirs=(backups/*)
if [ "${#backup_dirs[@]}" -eq 0 ]; then
  echo "ERROR: backup-all did not create a timestamped backup directory." >&2
  exit 1
fi

backup_dir="${backup_dirs[-1]}"
backup_stamp="$(basename "${backup_dir}")"
if [[ ! "${backup_stamp}" =~ ^[0-9]{8}T[0-9]{6}Z$ ]]; then
  echo "ERROR: Backup directory format invalid: ${backup_stamp}" >&2
  exit 1
fi

manifest_path="${backup_dir}/manifest.txt"
if [ ! -s "${manifest_path}" ]; then
  echo "ERROR: Missing or empty manifest: ${manifest_path}" >&2
  exit 1
fi

gz_files=("${backup_dir}"/*.gz)
if [ "${#gz_files[@]}" -ne "${#expected_tools[@]}" ]; then
  echo "ERROR: Expected ${#expected_tools[@]} .gz artifacts, found ${#gz_files[@]} in ${backup_dir}." >&2
  exit 1
fi

for tool in "${expected_tools[@]}"; do
  artifact="${backup_dir}/${tool}.gz"
  if [ ! -s "${artifact}" ]; then
    echo "ERROR: Missing expected artifact: ${artifact}" >&2
    exit 1
  fi
done

rm -rf "${backup_dir}"

echo "OK: backup contract checks passed."
