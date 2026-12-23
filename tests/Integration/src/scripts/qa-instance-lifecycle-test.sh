#!/usr/bin/env bash
# An instance that cannot be taken down is a leak. These are the rules that make
# a teardown complete — and that keep it from touching what it does not own.
set -euo pipefail

fail() {
    echo "QA INSTANCE LIFECYCLE TEST FAILED: $1" >&2
    exit 1
}

echo "    - validating branch instance lifecycle"

DOWN="src/scripts/qa-down.sh"
LIST="src/scripts/qa-list.sh"
MAKEFILE="Makefile"

for script in "$DOWN" "$LIST"; do
    [ -x "$script" ] || fail "missing or not executable: $script"
    bash -n "$script" || fail "$script does not parse"
done

echo "      - checking both reach the cluster through the make targets"
for target in qa-down qa-list; do
    grep -Eq "^${target}:" "$MAKEFILE" || fail "the Makefile must offer ${target}"
done
grep -Fq 'src/scripts/qa-down.sh' "$MAKEFILE" || fail "qa-down must delegate to its script"
grep -Fq 'src/scripts/qa-list.sh' "$MAKEFILE" || fail "qa-list must delegate to its script"
grep -Fq 'qa_targets := qa qa-down qa-list' "$MAKEFILE" ||
    fail "a branch goal has to be swallowed for every qa target, not only qa"

echo "      - checking the teardown is complete"
grep -Fq 'delete namespace' "$DOWN" || fail "the instance namespace must be deleted"
grep -Fq 'qa-realm.sh" remove' "$DOWN" || fail "the branch host must leave the realm"
grep -Fq 'qa-cert.sh' "$DOWN" || fail "the certificate must be re-issued without the branch"
grep -Fq 'set-coredns-hosts.sh' "$DOWN" || fail "in-cluster resolution must be refreshed"
grep -Fq 'storage/qa/${SLUG}' "$DOWN" || fail "the instance's own data must go with it"
grep -Fq 'delete pv' "$DOWN" ||
    fail "a cluster-scoped volume outlives its namespace and must be removed"
grep -Fq 'QA_KEEP_WORKTREE' "$DOWN" || fail "the worktree must be keepable on request"
grep -Fq 'cannot read the cluster' "$DOWN" ||
    fail "a failed volume listing must fail, never read as nothing to remove"
grep -Fq 'qa-${SLUG}' "$DOWN" || fail "the instance ref must leave the forge"
grep -Fq 'image rm' "$DOWN" || fail "the instance image tag must go too"
grep -Fq 'QA_FORCE' "$DOWN" ||
    fail "with no namespace there is no owner: a recovery has to be asked for"
grep -Fq 'storage/qa/"${SLUG}"' "$DOWN" ||
    fail "a volume is deleted only when its path says it is this instance's"
grep -Fq 'QA_REF' "$DOWN" && ! grep -Fq 'generate-access-token' "$DOWN" ||
    fail "the ref must be dropped with the existing credential, not a new token"
# The realm step runs last; a malformed issuer must stop the run before the
# namespace and the data are already gone.
guard_line="$(grep -n 'must be an absolute URL' "$DOWN" | cut -d: -f1 | head -1)"
delete_line="$(grep -n 'delete namespace' "$DOWN" | cut -d: -f1 | head -1)"
if [ -z "$guard_line" ] || [ -z "$delete_line" ] || [ "$guard_line" -ge "$delete_line" ]; then
    fail "the issuer guard must precede the namespace deletion"
fi
# A caller's issuer must survive the .env read, or teardown can hit another realm.
grep -Fq 'caller_issuer="${TALOS_CLOUD_ISSUER:-}"' "$DOWN" ||
    fail "an explicit issuer must be remembered before sourcing .env"
grep -Fq 'issuer_set="${TALOS_CLOUD_ISSUER+x}"' "$DOWN" ||
    fail "an explicitly empty issuer must be preserved, not read from .env"
grep -Fq 'export TALOS_CLOUD_ISSUER="${caller_issuer}"' "$DOWN" ||
    fail "an explicit issuer must win over the checkout's .env"
grep -Fq '^https?://[^/[:space:]]+(/|$)' "$DOWN" ||
    fail "the issuer guard must reject whitespace in the authority"

echo "      - checking the teardown refuses to guess"
if out="$(bash "$DOWN" 2>&1)"; then
    fail "the teardown must refuse to run without a branch"
fi
case "$out" in
    *usage*) ;;
    *) fail "the refusal must say how to call it, got: $out" ;;
esac

echo "      - checking it refuses an instance that is another branch's"
grep -Fq -- '--arg key "${PLATFORM_DOMAIN}/branch"' "$DOWN" &&
    grep -Fq '.metadata.annotations[$key]' "$DOWN" ||
    fail "the teardown must read who owns the namespace through a jq argument"
grep -Fq 'refusing to remove it' "$DOWN" ||
    fail "a namespace owned by another branch must not be deleted"
grep -Fq -- '--ignore-not-found' "$DOWN" ||
    fail "a failed namespace read must not read as a missing namespace"

echo "      - checking it only removes the worktree it owns"
grep -Fq 'status --porcelain' "$DOWN" || fail "a worktree with changes must be kept"
grep -Fq 'dirname "$holder"' "$DOWN" ||
    fail "a worktree outside the managed directory belongs to someone else"

echo "      - checking the list reflects the cluster"
grep -Fq '${PLATFORM_DOMAIN}/qa' "$LIST" || fail "the list must come from the namespace label"
grep -Fq 'no branch instances are up' "$LIST" || fail "an empty cluster must say so"
grep -Fq 'cannot read the cluster' "$LIST" ||
    fail "a failed listing must fail, never read as an empty cluster"

echo "      - checking the owner read resolves the derived label key"
stub_dir="$(mktemp -d)"
trap 'rm -rf "$stub_dir"' EXIT
mkdir -p "$stub_dir/bin"
cat > "$stub_dir/bin/kubectl" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *"get namespace qa-feat-x"*) printf '%s' "${STUB_NAMESPACE_JSON}" ;;
  *"delete namespace qa-feat-x"*) exit 1 ;;
  *) echo "unexpected kubectl: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$stub_dir/bin/kubectl"
run_qa_down() { # <namespace json>
    PATH="$stub_dir/bin:$PATH" \
        PLATFORM_NAME=talos-cloud PLATFORM_DOMAIN=talos-cloud.local \
        TALOS_CLOUD_NAMESPACE=talos-cloud \
        TALOS_CLOUD_ISSUER="https://auth.talos-cloud.local/realms/talos-cloud" \
        STUB_NAMESPACE_JSON="$1" \
        bash "$DOWN" feat/x 2>&1 || true
}
foreign="$(run_qa_down '{"metadata":{"labels":{"talos-cloud.local/qa":"other"},"annotations":{"talos-cloud.local/branch":"other"}}}')"
case "$foreign" in
    *"belongs to other"*) ;;
    *) fail "a foreign namespace must be refused by its own label, got: $foreign" ;;
esac
own="$(run_qa_down '{"metadata":{"labels":{"talos-cloud.local/qa":"feat-x"},"annotations":{"talos-cloud.local/branch":"feat/x"}}}')"
case "$own" in
    *"could not delete qa-feat-x"*) ;;
    *) fail "the branch's own namespace must pass the ownership read, got: $own" ;;
esac

echo "    branch instance lifecycle is valid"
