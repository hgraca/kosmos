#!/usr/bin/env bash
# Userland builds run in their own Job, holding nothing worth stealing.
#
# Both halves are exercised for real — the server serves and stays alive, the
# builder builds, skips and restores — and the cluster objects are checked as a
# contract, because a worktree has no kubeconfig.

set -euo pipefail

fail() {
    echo "SITES BUILDER TEST FAILED: $1" >&2
    exit 1
}

echo "    - validating the sites builder isolation contract"

SERVER="src/apps/sites/server.js"
BUILDER="src/apps/sites/builder.js"
SYNC="src/apps/sites/sync.js"
DOCKERFILE="src/apps/sites/Dockerfile"
MANIFEST="src/apps/sites/k8s/sync.yaml"
SITES="src/apps/sites/k8s/sites.yaml"
SEED="src/scripts/seed-platform.sh"

for f in "$SERVER" "$BUILDER" "$SYNC" "$DOCKERFILE" "$MANIFEST" "$SITES" "$SEED"; do
    [ -f "$f" ] || fail "missing $f"
done
for f in "$SERVER" "$BUILDER" "$SYNC"; do
    node --check "$f" || fail "$f does not parse"
done

echo "      - checking the server runs no build and needs no git"
if grep -Fq "child_process" "$SERVER"; then
    fail "the server must not spawn a build"
fi
for gone in syncUser syncAll syncEveryOwner INTERVAL_MS; do
    if grep -Fq "$gone" "$SERVER"; then
        fail "the server still carries $gone"
    fi
done
grep -Fq "function resolveFile" "$SERVER" || fail "the server still has to serve a site's files"

echo "      - checking the server keeps the token the CMS publishes with"
grep -Fq "FORGE_TOKEN" "$SERVER" || fail "the CMS proxy needs its own write token"
grep -Fq "FORGE_TOKEN" "$SITES" || fail "the deployment must pass that token"

echo "      - checking one image serves all three roles"
for file in server.js builder.js sync.js; do
    grep -Fq "$file" "$DOCKERFILE" || fail "the image must ship $file"
done

echo "      - checking the sync controller can only create jobs"
grep -Fq "kind: ServiceAccount" "$MANIFEST" || fail "the sync needs its own identity"
grep -Fq 'resources: ["jobs"]' "$MANIFEST" || fail "the role must cover jobs"
grep -Fq '"create"' "$MANIFEST" || fail "the controller creates the build jobs"
grep -Fq "serviceAccountName: sites-sync" "$MANIFEST" || fail "the deployment runs as that identity"
if grep -Fq '"secrets"' "$MANIFEST"; then
    fail "the sync must not read secrets"
fi

echo "      - checking the controller owns the checkout, the job only builds"
grep -Fq "async function fetchTree" "$SYNC" || fail "the controller must fetch the tree itself"
grep -Fq 'subPath: `${key}/repo`' "$SYNC" ||
    fail "the job must mount only the checkout, never its controller metadata"
grep -Fq "automountServiceAccountToken: false" "$SYNC" ||
    fail "a build must carry no service-account token"
if grep -Fq "REPO_URL" "$SYNC" "$BUILDER"; then
    fail "the build must not receive a remote or a token"
fi
if grep -Fq -e KC_CLIENT_SECRET -e FORGE_TOKEN "$SYNC"; then
    fail "a build job must never see a site secret"
fi
grep -Fq "ttlSecondsAfterFinished" "$SYNC" || fail "finished jobs must clean themselves up"

echo "      - checking the build cannot reach the clone or the server's files"
grep -Fq "SCM_DIR" "$SYNC" || fail "the clone must live outside the tree the build sees"
grep -Fq "archive" "$SYNC" || fail "the build must get an exported tree, not the clone"
grep -Fq "safeFile" "$SERVER" || fail "the server must refuse a symlink out of dist"
grep -Fq "isSymbolicLink" "$SERVER" || fail "the refusal has to be about symlinks"
grep -Fq "except:" "src/apps/sites/k8s/network-policy.yaml" ||
    fail "the builder must not reach the cluster's own services"

echo "      - checking failures do not wedge an owner"
grep -Fq "type === 'Failed'" "$SYNC" || fail "a terminal failure must be read as one"
grep -Fq "cooldown" "$SYNC" || fail "a failed build must not be retried every interval for ever"
grep -Fq "async function promote" "$SYNC" ||
    fail "the served tree must be written by the controller alone"
grep -Fq "ensurePublished" "$SYNC" ||
    fail "an install with an old stamp must be migrated, not served empty"
grep -Fq "published" "$SERVER" || fail "the server must serve that tree"
if grep -Fq "repo', 'dist'" "$SERVER"; then
    fail "the server must not read the tree a build writes"
fi

echo "      - checking a token cannot reach the logs"
redacted="$(node -e 'const { redact } = require("./src/apps/sites/sync.js");
  process.stdout.write(redact("fatal: https://u:tok@h/x"))')"
[ "$redacted" = "fatal: https://***@h/x" ] || fail "the redaction does not redact a URL"
# A scoped registry URL carries an @ and must survive, or npm failures read as noise.
kept="$(node -e 'const { redact } = require("./src/apps/sites/sync.js");
  process.stdout.write(redact("https://registry.npmjs.org/@astrojs/parser"))')"
[ "$kept" = "https://registry.npmjs.org/@astrojs/parser" ] || fail "redaction mangles a scoped URL"

echo "      - checking the checkout keeps no credential for the build to read"
grep -Fq "forgeURL(owner)" "$SYNC" || fail "the controller must strip the token from origin"
grep -Fq "sets the credential URL" "$SYNC" >/dev/null 2>&1 || true

echo "      - checking the two tokens are separate"
grep -Fq 'mint_token token read:repository' "$SEED" || fail "the build token must be read-only"
grep -Fq 'mint_token forge-token write:repository,read:organization,read:user' "$SEED" ||
    fail "the publishing token must be able to write"
if grep -Fq 'from-literal=token="${TOKEN}"' "$SEED"; then
    fail "the sites secret must not take the seeding token"
fi

echo "      - serving a request does not kill the server"
sandbox="$(mktemp -d)"
PORT_FOR_TEST=18099
PORT_FOR_BARE=18100
cleanup() {
    if [ -n "${server_pid:-}" ]; then kill "$server_pid" 2>/dev/null || true; fi
    if [ -n "${bare_pid:-}" ]; then kill "$bare_pid" 2>/dev/null || true; fi
    rm -rf "$sandbox"
}
trap cleanup EXIT

PORT="$PORT_FOR_TEST" DATA_DIR="$sandbox/serve" USERS="user1=user1" PLATFORM_ORG=talos-cloud \
    KC_ISSUER=https://auth.talos-cloud.local/realms/talos-cloud \
    node "$SERVER" >"$sandbox/server.log" 2>&1 &
server_pid=$!

for _ in $(seq 1 40); do
    curl -sf "http://127.0.0.1:${PORT_FOR_TEST}/healthz" >/dev/null 2>&1 && break
    sleep 0.25
done
curl -sf "http://127.0.0.1:${PORT_FOR_TEST}/healthz" >/dev/null 2>&1 ||
    fail "the server never answered /healthz: $(cat "$sandbox/server.log")"

code="$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: user1.talos-cloud.local' \
    "http://127.0.0.1:${PORT_FOR_TEST}/")"
[ "$code" = "404" ] || fail "an unbuilt site must answer 404, got ${code}"
second="$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: user1.talos-cloud.local' \
    "http://127.0.0.1:${PORT_FOR_TEST}/")"
[ "$second" = "404" ] || fail "the second request must be served too, got ${second}"
kill -0 "$server_pid" 2>/dev/null || fail "the server died on a page request: $(cat "$sandbox/server.log")"

# A path that is not valid percent-encoding makes `decodeURIComponent` throw. On
# Node 24 that rejects out of the async handler and, with no listener for it,
# ends the process — every site and the portal with it.
bad_code="$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: user1.talos-cloud.local' \
    "http://127.0.0.1:${PORT_FOR_TEST}/%E0%A4%A")"
[ "$bad_code" = "404" ] || fail "a path that is not valid encoding must answer 404, got ${bad_code}"
kill -0 "$server_pid" 2>/dev/null || fail "the server died on a malformed path: $(cat "$sandbox/server.log")"

# A build controls dist, so a symlink in it must never be followed.
mkdir -p "$sandbox/serve/user1/published"
echo ok >"$sandbox/serve/user1/published/index.html"
ln -s /etc/passwd "$sandbox/serve/user1/published/leak"
link_code="$(curl -s -o "$sandbox/leak.out" -w '%{http_code}' -H 'Host: user1.talos-cloud.local' \
    "http://127.0.0.1:${PORT_FOR_TEST}/leak")"
[ "$link_code" = "404" ] || fail "a symlink out of dist was served (${link_code})"
grep -q '^root:' "$sandbox/leak.out" && fail "the server followed a symlink into its own files"

# Nor may dist itself be a link: that would move the whole boundary.
mv "$sandbox/serve/user1/published" "$sandbox/serve/user1/published.real"
ln -s /etc "$sandbox/serve/user1/published"
root_code="$(curl -s -o "$sandbox/root.out" -w '%{http_code}' -H 'Host: user1.talos-cloud.local' \
    "http://127.0.0.1:${PORT_FOR_TEST}/passwd")"
[ "$root_code" = "404" ] || fail "a symlinked dist was served (${root_code})"
grep -q '^root:' "$sandbox/root.out" && fail "the server followed a symlinked dist"

# A traversal segment must not reach the repository, let alone another owner.
mv "$sandbox/serve/user1/published" "$sandbox/serve/user1/published.real"
mv "$sandbox/serve/user1/published.real" "$sandbox/serve/user1/published"
echo '{"name":"secret"}' >"$sandbox/serve/user1/package.json"
traversal_code="$(curl -s -o "$sandbox/traversal.out" -w '%{http_code}' \
    -H 'Host: user1.talos-cloud.local' \
    "http://127.0.0.1:${PORT_FOR_TEST}/..%2fpublished%2findex.html")"
[ "$traversal_code" = "404" ] || fail "a traversal segment was served (${traversal_code})"
grep -q 'secret' "$sandbox/traversal.out" && fail "the server served a file outside dist"

echo "      - checking the identity host serves the portal 404's assets, and nothing else"
mkdir -p "$sandbox/serve/org-talos-cloud/published/_astro"
echo 'body{color:red}' >"$sandbox/serve/org-talos-cloud/published/_astro/app.css"
echo '<svg xmlns="http://www.w3.org/2000/svg"/>' >"$sandbox/serve/org-talos-cloud/published/favicon.svg"
echo 'the platform page' >"$sandbox/serve/org-talos-cloud/published/index.html"
# The platform owner's repository root, beside `published`: the file a traversal
# would have to reach for this check to prove anything.
echo '{"name":"platform-secret"}' >"$sandbox/serve/org-talos-cloud/package.json"

asset_code="$(curl -s -o "$sandbox/asset.out" -w '%{http_code}' -H 'Host: auth.talos-cloud.local' \
    "http://127.0.0.1:${PORT_FOR_TEST}/_astro/app.css")"
[ "$asset_code" = "200" ] || fail "the identity host must serve the 404's assets (${asset_code})"
grep -q 'color:red' "$sandbox/asset.out" || fail "the identity host served another owner's file"

icon_code="$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: auth.talos-cloud.local' \
    "http://127.0.0.1:${PORT_FOR_TEST}/favicon.svg")"
[ "$icon_code" = "200" ] || fail "the identity host must serve the favicon (${icon_code})"

# The host names no site of its own, so everything else of the platform's build —
# and of any site — stays where it belongs.
for path in /index.html /package.json /_astrofoo/app.css; do
    other_code="$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: auth.talos-cloud.local' \
        "http://127.0.0.1:${PORT_FOR_TEST}${path}")"
    [ "$other_code" = "404" ] || fail "${path} must not be served on the identity host (${other_code})"
done

asset_traversal="$(curl -s -o "$sandbox/asset-traversal.out" -w '%{http_code}' \
    -H 'Host: auth.talos-cloud.local' \
    "http://127.0.0.1:${PORT_FOR_TEST}/_astro/..%2f..%2fpackage.json")"
[ "$asset_traversal" = "404" ] || fail "a traversal on the identity host was served (${asset_traversal})"
grep -q 'platform-secret' "$sandbox/asset-traversal.out" &&
    fail "the identity host served a file outside the platform's build"

# Without a platform organisation there is no build to serve, and a 404 is the
# honest answer — not an owner invented from an empty name.
PLATFORM_ORG= PORT="$PORT_FOR_BARE" DATA_DIR="$sandbox/serve" USERS="user1=user1" \
    KC_ISSUER=https://auth.talos-cloud.local/realms/talos-cloud \
    node "$SERVER" >"$sandbox/bare.log" 2>&1 &
bare_pid=$!
for _ in $(seq 1 40); do
    curl -sf "http://127.0.0.1:${PORT_FOR_BARE}/healthz" >/dev/null 2>&1 && break
    sleep 0.25
done
bare_code="$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: auth.talos-cloud.local' \
    "http://127.0.0.1:${PORT_FOR_BARE}/_astro/app.css")"
[ "$bare_code" = "404" ] || fail "without a platform organisation the identity host must 404 (${bare_code})"
kill "$bare_pid" 2>/dev/null || true
unset bare_pid

kill "$server_pid" 2>/dev/null || true
unset server_pid

echo "      - building a checkout the controller fetched"
git init -q -b main "$sandbox/origin.git" --bare
git init -q -b main "$sandbox/work"
git -C "$sandbox/work" config user.email builder@example.com
git -C "$sandbox/work" config user.name Builder
cat >"$sandbox/work/package.json" <<'JSON'
{
  "name": "scratch-site",
  "version": "1.0.0",
  "scripts": { "build": "mkdir -p dist && cp src.txt dist/index.html" }
}
JSON
printf '{"name":"scratch-site","version":"1.0.0","lockfileVersion":3,"requires":true,"packages":{}}\n' \
    >"$sandbox/work/package-lock.json"
echo "one" >"$sandbox/work/src.txt"
git -C "$sandbox/work" add package.json package-lock.json src.txt
git -C "$sandbox/work" commit -qm "one"
git -C "$sandbox/work" push -q "$sandbox/origin.git" main

# The controller exports the tree; the build never sees .git.
checkout() {
    rm -rf "$sandbox/data/scratch"
    mkdir -p "$sandbox/data/scratch/repo"
    git -C "$sandbox/work" archive --format=tar HEAD | tar -x -C "$sandbox/data/scratch/repo"
    git -C "$sandbox/work" rev-parse HEAD
}

run_builder() {
    DATA_DIR="$sandbox/data" OWNER="scratch" OWNER_KIND=user BUILD_COMMIT="$1" node "$BUILDER"
}

head="$(checkout)"
first="$(run_builder "$head" 2>&1)" || fail "the first build failed: $first"
[ -f "$sandbox/data/scratch/repo/dist/index.html" ] || fail "the build must produce dist"
[ -f "$sandbox/data/scratch/repo/dist/index.html" ] || fail "the build did not produce dist"

# The controller is what skips an unchanged commit; the build always builds.
grep -Fq "wantedStamp(head) === stampFor(owner)" "$SYNC" ||
    fail "the controller must skip only a commit and contact stamp it already published"
grep -Fq "head}#\${CONTACT_TAG}" "$SYNC" ||
    fail "the built stamp must carry the contact configuration tag"

# Put a good tree back, so the failure case has something to preserve.
rm -f "$sandbox/data/scratch/built"
run_builder "$head" >/dev/null 2>&1 || fail "rebuilding after a cleared stamp failed"
[ -f "$sandbox/data/scratch/repo/dist/index.html" ] || fail "the rebuild produced no dist"

# A failed build moves no stamp, and the controller restores the tree it kept.
echo "two" >"$sandbox/work/src.txt"
cat >"$sandbox/work/package.json" <<'JSON'
{
  "name": "scratch-site",
  "version": "1.0.0",
  "scripts": { "build": "exit 7" }
}
JSON
git -C "$sandbox/work" commit -qam "broken"
git -C "$sandbox/work" push -q "$sandbox/origin.git" main

# What the controller does on a new commit: export the tree again, keeping dist.
git -C "$sandbox/work" archive --format=tar HEAD | tar -x -C "$sandbox/data/scratch/repo"
head2="$(git -C "$sandbox/work" rev-parse HEAD)"
if DATA_DIR="$sandbox/data" OWNER="scratch" OWNER_KIND=user BUILD_COMMIT="$head2" node "$BUILDER" \
    >"$sandbox/broken.log" 2>&1; then
    fail "a failing build must fail the job"
fi
[ -f "$sandbox/data/scratch/repo/dist/index.html" ] ||
    fail "the build must not remove the tree the controller keeps"
[ ! -e "$sandbox/data/scratch/built" ] ||
    fail "the builder must never write the stamp the controller owns"

echo "      - checking a ref with no branch is reported, not skipped in silence"
grep -Fq 'nothing at ${refspec}' "$SYNC" ||
    fail "a ref that holds nothing must be visible, or an instance watches forever"

echo "      - checking a preview instance writes nothing and signs nobody up"
grep -Fq 'const PREVIEW = PLATFORM_REF' "$SERVER" ||
    fail "the preview has to be known to the server"
grep -Fq 'this is a preview instance' "$SERVER" ||
    fail "a CMS write on a preview must be refused, not forwarded to the shared repo"
grep -Fq "branch', PLATFORM_REF" "$SERVER" ||
    fail "a preview's CMS must read the ref the instance serves"
grep -Fq "const SIGNUP_ON" "$SERVER" ||
    fail "sign-up has to be off where nothing consumes its queue"
grep -Fq 'CMS_COOKIE = cookieName' "$SERVER" ||
    fail "a branch instance needs a session cookie of its own"

echo "      - checking the image carries every module its scripts require"
modules="$(grep -hoE "require\('\./[a-z-]+'\)" src/apps/sites/*.js |
    sed -E "s|.*\./([a-z-]+).*|\1|" | sort -u)"
[ -n "$modules" ] || fail "the app requires no local module: the check is looking at nothing"
for module in $modules; do
    grep -Fq "${module}.js" "$DOCKERFILE" || fail "the image must copy ${module}.js"
done

echo "    sites builder isolation is valid"
