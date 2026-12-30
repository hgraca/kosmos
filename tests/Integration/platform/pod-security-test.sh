#!/usr/bin/env bash
# The namespace's posture is a manifest, and a manifest nobody checks is a
# comment. This asserts the three documents and the containers that were
# hardened to live under them.

set -euo pipefail

fail() {
  echo "POD SECURITY TEST FAILED: $1" >&2
  exit 1
}

echo "    - validating the namespace's security posture"

NAMESPACE="src/platform/k8s/namespace.yaml"
[ -f "$NAMESPACE" ] || fail "missing $NAMESPACE — the namespace would be created bare"

echo "      - checking the namespace declares the posture"
for pair in \
  'pod-security.kubernetes.io/enforce: baseline' \
  'pod-security.kubernetes.io/audit: restricted' \
  'pod-security.kubernetes.io/warn: restricted'; do
  if ! grep -Fq "$pair" "$NAMESPACE"; then
    fail "the namespace must carry '$pair'"
  fi
done
# `restricted` is the target, not today's setting: four fix-permissions init
# containers must run as root because the volumes are static hostPath PVs where
# the kubelet applies no fsGroup.
if grep -Fq 'pod-security.kubernetes.io/enforce: restricted' "$NAMESPACE"; then
  fail "enforce must stay baseline until the storage migration retires the root init containers"
fi

echo "      - checking the namespace bounds what it runs"
for key in 'requests.cpu' 'requests.memory' 'limits.cpu' 'limits.memory' 'pods:' 'count/jobs.batch'; do
  if ! grep -Fq "$key" "$NAMESPACE"; then
    fail "the ResourceQuota must bound $key"
  fi
done
# Steady state holds about 13.7 CPU with Talk and Whiteboard included; a fresh
# seed adds the seeder (500m) and four 1-CPU site-build Jobs: 18.2 in all.
quota_cpu="$(awk '$1 == "limits.cpu:" { gsub(/"/, "", $2); print $2; exit }' "$NAMESPACE")"
[ -n "$quota_cpu" ] || fail "could not read the limits.cpu quota value"
[ "$quota_cpu" -ge 20 ] ||
  fail "limits.cpu $quota_cpu leaves no room for the seeder and concurrent site-build Jobs"
# Four 1-GiB build Jobs plus the seeder take the ~15.5Gi steady state to ~20Gi;
# the ceiling must cover them.
quota_memory="$(awk '$1 == "limits.memory:" { gsub(/[^0-9]/, "", $2); print $2; exit }' "$NAMESPACE")"
[ -n "$quota_memory" ] || fail "could not read the limits.memory quota value"
[ "$quota_memory" -ge 22 ] ||
  fail "limits.memory ${quota_memory}Gi leaves no room for the seeder and concurrent site-build Jobs"
# A quota on these would turn a normal sign-up or a page edit into a failure.
for unbounded in 'secrets:' 'services:' 'persistentvolumeclaims:'; do
  if grep -Fq "    $unbounded" "$NAMESPACE"; then
    fail "the quota must not bound $unbounded: the seeder and the build jobs create them normally"
  fi
done

echo "      - checking a container that says nothing is still admitted"
for key in 'default:' 'defaultRequest:' 'max:'; do
  if ! grep -Fq "$key" "$NAMESPACE"; then
    fail "the LimitRange must declare $key, or the quota rejects a container that declares no resources"
  fi
done

echo "      - checking the makefile owns the namespace"
if ! grep -Fq "envsubst '\$\$TALOS_CLOUD_NAMESPACE' < src/platform/k8s/namespace.yaml" Makefile; then
  fail "the namespace must be applied from its manifest, not created bare"
fi

echo "      - checking the init containers that had no posture gained one"
mapfile -t issuer_files < <(grep -rlE '^[[:space:]]*- name: wait-for-issuer[[:space:]]*$' src/apps/*/k8s/*.yaml)
[ "${#issuer_files[@]}" -gt 0 ] ||
  fail "expected a wait-for-issuer init container under src/apps/*/k8s/"
for file in "${issuer_files[@]}"; do
  issuer_block="$(awk '
    /^[[:space:]]*- name: wait-for-issuer[[:space:]]*$/ { f=1; print; next }
    f && (/^[[:space:]]*- name:/ || /^[[:space:]]*containers:/) { exit }
    f { print }
  ' "$file")"
  for check in 'runAsNonRoot: true' 'runAsUser: 65534' \
    'allowPrivilegeEscalation: false' 'readOnlyRootFilesystem: true' \
    'seccompProfile:' 'drop: [ALL]'; do
    grep -Fq "$check" <<<"$issuer_block" ||
      fail "$file's wait-for-issuer must carry '$check'"
  done
  for resource in 'cpu: 10m' 'memory: 16Mi' 'cpu: 100m' 'memory: 64Mi'; do
    grep -Fq "$resource" <<<"$issuer_block" ||
      fail "$file's wait-for-issuer must declare the resource '$resource'"
  done
  grep -Fq 'requests:' <<<"$issuer_block" && grep -Fq 'limits:' <<<"$issuer_block" ||
    fail "$file's wait-for-issuer must declare resource requests and limits"
done

echo "      - checking every pulled image names a digest"
# A tag can be repointed without a commit; a digest cannot. The images built on
# this machine keep their tag instead: sites/seeder/importer are pulled with `Never`,
# smtp4dev with `IfNotPresent`, and a digest would name nothing a registry has.
pulled="$(grep -rhoE 'image: +[^ ]+' src/apps/*/k8s/*.yaml | sed 's/^image: *//' | grep -vE '^talos-cloud-(sites|seeder|importer|s3-gateway):local$|^(docker\.io/library/)?talos-cloud-smtp4dev:[0-9]+\.[0-9]+\.[0-9]+$|^(docker\.io/library/)?talos-cloud-inbuxa-admin:[0-9]+\.[0-9]+-rc\.[0-9]+$' | sort -u)"
[ -n "$pulled" ] || fail "expected third-party images under src/apps/*/k8s/"
while IFS= read -r ref; do
  case "$ref" in
    *@sha256:*) ;;
    *) fail "$ref names a tag without a digest — a repointed tag changes what runs" ;;
  esac
done <<<"$pulled"
# A chart renders `<repository>:<tag>`, so the digest is folded into the tag and
# asserted where it lives. Every chart that names an image is covered except the
# one parked app, whose exception is asserted beside its tag below.
for chart in src/apps/*/k8s/helmchart*.yaml; do
  [ -f "$chart" ] || continue
  grep -Eq '^[[:space:]]+tag:' "$chart" || continue
  # OpenBao is the documented exception; the note beside its tag is what keeps
  # the skip from being silent, and the assertion below insists on the note.
  case "$chart" in src/apps/openbao/*) continue ;; esac
  # Our own images are built on the host and imported into the node; there is no
  # registry digest for them, and the tag is the identity the build script owns.
  if grep -Eq 'repository:[[:space:]]*(library/)?talos-cloud-' "$chart"; then continue; fi
  if ! grep -Eq 'tag:[[:space:]]*"?[^"]*@sha256:[0-9a-f]{64}"?' "$chart"; then
    fail "$(basename "$(dirname "$(dirname "$chart")")")'s chart must name a digest, or a repointed release slips in through it"
  fi
done
# OpenBao is the one exception, and it says why beside the tag: its release tag
# does not resolve in the registry, so a digest would have to be invented. The
# app is parked; the note is what keeps the exception from becoming silent.
if ! grep -Fq 'No digest: this tag does not resolve' src/apps/openbao/k8s/helmchart.yaml; then
  fail "an unpinned chart tag must stay documented beside it"
fi

echo "      - checking every pod declares the seccomp profile"
# `enforce: baseline` does not require it, so nothing else would notice if one
# workload lost it — and the audit label is only useful with the profile set.
missing=""
for manifest in src/apps/*/k8s/*.yaml; do
  case "$(basename "$manifest")" in *helmchart* | *network-policy* | *ingress* | *middleware* | *storage*) continue ;; esac
  grep -Eq 'kind: (Deployment|StatefulSet|DaemonSet|CronJob|Job)' "$manifest" || continue
  grep -Fq 'seccompProfile:' "$manifest" || missing="$missing $manifest"
done
[ -z "$missing" ] || fail "a workload carries no pod-level seccompProfile:$missing"
# The builder Job is created by the controller, so a manifest scan cannot see it.
if ! grep -Fq "seccompProfile: { type: 'RuntimeDefault' }" src/apps/sites/sync.js; then
  fail "the builder Job must carry the seccomp profile: it is the pod that runs user code"
fi

echo "    - the namespace posture is declared and guarded"
