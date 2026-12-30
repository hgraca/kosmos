#!/usr/bin/env bash
# The PVs are pre-provisioned by name and nothing provisions a volumeClaim: a
# PVC without volumeName binds to whichever free PV matches its size, so two
# 5Gi volumes (forgejo, sites) or two 16Mi ones (sites-sessions,
# sites-storage-state) can bind to each other's hostPath.

set -euo pipefail

fail() {
  echo "VOLUME BINDING TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating that every PVC names its PV"

python3 - <<'PY' || fail "every PVC must name the PV it belongs to"
import glob, re, sys

MANIFESTS = sorted(set(glob.glob("src/apps/*/k8s/*.yaml") +
                       glob.glob("gitops/*/manifests/**/*.yaml", recursive=True)))

pv_names, pvcs = set(), []
for path in MANIFESTS:
    for doc in re.split(r"(?m)^---\s*$", open(path).read()):
        kind = re.search(r"(?m)^kind:\s*(\S+)", doc)
        name = re.search(r"(?ms)^metadata:\n.*?^  name:\s*(\S+)", doc)
        if not kind or not name:
            continue
        if kind.group(1) == "PersistentVolume":
            pv_names.add(name.group(1))
        elif kind.group(1) == "PersistentVolumeClaim":
            volume = re.search(r"(?m)^  volumeName:\s*(\S+)", doc)
            pvcs.append((path, name.group(1), volume.group(1) if volume else None))

errors = []
if not pvcs:
    errors.append("no PVC found")
for path, name, volume in pvcs:
    if not volume:
        errors.append(f"{path}: PVC {name} has no volumeName")
    elif volume not in pv_names:
        errors.append(f"{path}: PVC {name} names PV {volume}, which no manifest declares")
if errors:
    print("\n".join(errors), file=sys.stderr)
    sys.exit(1)
print(f"      - {len(pvcs)} PVCs bind their PV by name")
PY

echo "    - every PVC names its PV"
