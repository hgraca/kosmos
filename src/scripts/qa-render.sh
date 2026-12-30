#!/usr/bin/env bash
# Renders an app's manifests into a branch's own namespace and hosts.
#
#   qa-render.sh <slug> < manifest
#
# The app's manifests stay the single source of what it deploys: this is the one
# place that turns them into a branch instance, so no app carries a second copy
# for QA. What changes is what identifies the instance — its namespace, its
# hosts, its image tag and its own storage — never what the app does.
set -euo pipefail

SLUG="${1:-}"
if [ -z "$SLUG" ]; then
  echo "usage: qa-render.sh <slug> < manifest" >&2
  exit 2
fi
case "$SLUG" in
  *[!a-z0-9-]* | -* | *-)
    echo "not a branch slug: ${SLUG}" >&2
    exit 2
    ;;
esac

NAMESPACE="qa-${SLUG}"
IMAGE="talos-cloud-sites:${NAMESPACE}"
PLATFORM_NS="${TALOS_CLOUD_NAMESPACE:-talos-cloud}"
DOMAIN="${PLATFORM_DOMAIN:-${PLATFORM_NAME:-talos-cloud}.local}"
DOMAIN_RE="$(printf '%s' "$DOMAIN" | sed 's/\./\\./g')"

sed -E \
  -e "s/\\\$\\{TALOS_CLOUD_NAMESPACE\\}/${NAMESPACE}/g" \
  -e "s/(^|[^.A-Za-z0-9_-])www\.\\\$\\{PLATFORM_DOMAIN\\}/\1www.${SLUG}.${DOMAIN}/g" \
  -e "s/(^|[^.A-Za-z0-9_-])\\\$\\{PLATFORM_DOMAIN\\}/\1${SLUG}.${DOMAIN}/g" \
  -e "s/(^|[^.A-Za-z0-9_-])www\.${DOMAIN_RE}/\1www.${SLUG}.${DOMAIN}/g" \
  -e "s/(^|[^.A-Za-z0-9_-])${DOMAIN_RE}/\1${SLUG}.${DOMAIN}/g" |
awk -v ns="$NAMESPACE" -v pns="$PLATFORM_NS" -v slug="$SLUG" -v image="$IMAGE" '
  # Which env var the following `value:` line belongs to.
  /- name: [A-Za-z0-9_]+/ {
    name = $0
    sub(/.*- name: /, "", name)
    sub(/[ \t].*$/, "", name)
  }

  # A manifest that was rendered before this ran already names the platform.
  $0 ~ ("^[ \t]*namespace: " pns "[ \t]*$") { sub(/namespace: .*/, "namespace: " ns) }

  # A PersistentVolume is cluster-scoped, so its name is per instance.
  $0 ~ /^[ \t]*name: [a-z0-9-]+-pv[ \t]*$/ { sub(/[ \t]*$/, "-" slug) }
  # The claim that names the PV has to move with it.
  $0 ~ /^[ \t]*volumeName: [a-z0-9-]+-pv[ \t]*$/ { sub(/[ \t]*$/, "-" slug) }

  # Data lands outside the shared instance tree, whether the root is still a
  # placeholder or was substituted before this ran.
  $0 ~ /(hostPath|path): .*\/storage\/.*[^/]$/ && $0 !~ /\/storage\/qa\// {
    sub(/(hostPath|path): (.*\/storage\/)/, "&qa/" slug "/")
  }

  # A rebuilt image is a new tag, and a new tag is what restarts a pod.
  $0 ~ /(image|value): talos-cloud-sites:local$/ { sub(/talos-cloud-sites:local$/, image) }

  name == "NAMESPACE" && $0 ~ ("^[ \t]*value: " pns "[ \t]*$") { sub(/value: .*/, "value: " ns) }
  # The ref the publish writes for this instance, which is its namespace.
  name == "PLATFORM_REF" && $0 ~ /^[ \t]*value: (HEAD|main)[ \t]*$/ {
    sub(/value: (HEAD|main)[ \t]*$/, "value: " ns)
  }

  { print }
'
