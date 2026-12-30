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

echo "    - validating that every PVC names its own PV"

python3 - <<'PY' || fail "every PVC must name its own PV"
import glob, os, re, sys


def documents(path):
    for doc in re.split(r"(?m)^---\s*$", open(path).read()):
        yield doc


def objects(paths):
    """PVs (name -> capacity) and PVCs (name, volumeName, request) in the files."""
    pvs, pvcs = {}, []
    for path in paths:
        for doc in documents(path):
            kind = re.search(r"(?m)^kind:\s*(\S+)", doc)
            name = re.search(r"(?ms)^metadata:\n.*?^  name:\s*(\S+)", doc)
            if not kind or not name:
                continue
            if kind.group(1) == "PersistentVolume":
                cap = re.search(r"(?ms)^  capacity:\n\s+storage:\s*(\S+)", doc)
                pvs[name.group(1)] = cap.group(1) if cap else None
            elif kind.group(1) == "PersistentVolumeClaim":
                volume = re.search(r"(?m)^  volumeName:\s*(\S+)", doc)
                request = re.search(r"(?ms)^  resources:\n\s+requests:\n\s+storage:\s*(\S+)", doc)
                pvcs.append((path, name.group(1),
                             volume.group(1) if volume else None,
                             request.group(1) if request else None))
    return pvs, pvcs


def overlay_sources(env):
    """Every manifest an environment's overlays reference, plus its own files."""
    base = f"gitops/{env}/manifests"
    files = set(glob.glob(f"{base}/**/*.yaml", recursive=True))
    for kust in glob.glob(f"{base}/**/kustomization.yaml", recursive=True):
        for res in re.findall(r"(?m)^  - (\S+\.ya?ml)\s*$", open(kust).read()):
            path = os.path.normpath(os.path.join(os.path.dirname(kust), res))
            if os.path.exists(path):
                files.add(path)
    return sorted(files)


# Each environment has its own cluster, so the same pair repeated in the demo,
# staging and prod overlays is not a collision. The base manifests no overlay
# references are checked together as their own scope.
scopes = {}
for env in sorted(os.listdir("gitops")):
    if os.path.isdir(f"gitops/{env}/manifests"):
        scopes[env] = overlay_sources(env)
seen = {f for files in scopes.values() for f in files}
scopes["base"] = sorted(set(glob.glob("src/apps/*/k8s/*.yaml")) - seen)

errors, checked = [], 0
for scope, files in scopes.items():
    pvs, pvcs = objects(files)
    owners = {}
    for path, name, volume, request in pvcs:
        checked += 1
        if not volume:
            errors.append(f"{scope}: {path}: PVC {name} has no volumeName")
            continue
        if volume not in pvs:
            errors.append(f"{scope}: {path}: PVC {name} names PV {volume}, which its manifests do not declare")
            continue
        # A claim and its volume share a stem: <stem>-pvc <-> <stem>-pv.
        stem = name[:-4] if name.endswith("-pvc") else name
        if volume != stem + "-pv":
            errors.append(f"{scope}: {path}: PVC {name} names PV {volume}; the pair must be {stem}-pv")
        if volume in owners:
            errors.append(f"{scope}: {path}: PVC {name} and {owners[volume]} both name PV {volume}")
        owners[volume] = name
        if request and pvs[volume] and request != pvs[volume]:
            errors.append(f"{scope}: {path}: PVC {name} requests {request} but PV {volume} is {pvs[volume]}")
if not checked:
    errors.append("no PVC found")
if errors:
    print("\n".join(errors), file=sys.stderr)
    sys.exit(1)
print(f"      - {checked} PVC checks across {len(scopes)} scopes name their own PV")
PY

echo "    - every PVC names its own PV"
