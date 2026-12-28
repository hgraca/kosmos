#!/usr/bin/env bash
# Settings layer: env, then .env over .env.dist.
set -euo pipefail

fail() {
    echo "ENV MERGE TEST FAILED: $1" >&2
    exit 1
}

echo "    - validating environment file layering"

HELPER="src/scripts/merge-env.sh"
LOADER="src/scripts/load-env.sh"
[ -f "$HELPER" ] || fail "missing $HELPER"
[ -f "$LOADER" ] || fail "missing $LOADER"
bash -n "$HELPER" || fail "$HELPER does not parse"
bash -n "$LOADER" || fail "$LOADER does not parse"

probe="$(mktemp -d)"
trap 'rm -rf "$probe"' EXIT
printf 'A=dist-a\nB=dist-b\n# comment\n' >"$probe/.env.dist"
printf 'B=env-b\nexport C=env-c\n' >"$probe/.env"

echo "      - checking the merge takes .env over .env.dist"
merged="$(bash "$HELPER" "$probe/.env.dist" "$probe/.env")" ||
    fail "merge-env.sh failed on valid files"
expected="$(printf 'A=dist-a\nB=env-b\nC=env-c')"
[ "$merged" = "$expected" ] ||
    fail "the merged environment must carry dist defaults with .env overriding, got: $merged"

echo "      - checking the merge overlays the caller environment"
merged="$(B=caller bash "$HELPER" "$probe/.env.dist" "$probe/.env")" ||
    fail "merge-env.sh failed with a caller value"
[ "$merged" = "$(printf 'A=dist-a\nB=caller\nC=env-c')" ] ||
    fail "the merge must let the caller environment beat both files, got: $merged"
merged="$(B= bash "$HELPER" "$probe/.env.dist" "$probe/.env")" ||
    fail "merge-env.sh failed with an empty caller value"
[ "$merged" = "$(printf 'A=dist-a\nB=\nC=env-c')" ] ||
    fail "the merge must keep an explicitly empty caller value, got: $merged"

echo "      - checking missing files follow one contract"
if bash "$HELPER" "$probe/missing" "$probe/.env" >/dev/null 2>&1; then
    fail "merge-env.sh must refuse a missing .env.dist"
fi
merged="$(bash "$HELPER" "$probe/.env.dist" "$probe/missing")" ||
    fail "a missing .env is an empty override layer"
[ "$merged" = "$(printf 'A=dist-a\nB=dist-b')" ] ||
    fail "a missing .env must leave the .env.dist defaults, got: $merged"

echo "      - checking the shell loader applies the same order"
loaded="$(bash -c 'set -euo pipefail; . "$1" "$2"; printf "%s|%s|%s" "$A" "$B" "$C"' \
    _ "$LOADER" "$probe")" || fail "load-env.sh failed on valid files"
[ "$loaded" = "dist-a|env-b|env-c" ] ||
    fail "load-env.sh must apply .env over .env.dist, got: $loaded"

echo "      - checking the shell loader keeps caller values and empty ones"
loaded="$(env -i PATH="$PATH" B=caller bash -c '. "$1" "$2"; printf "%s|%s|%s" "$A" "$B" "$C"' \
    _ "$LOADER" "$probe")" || fail "load-env.sh failed with a caller value"
[ "$loaded" = "dist-a|caller|env-c" ] ||
    fail "the caller's value must beat both files, got: $loaded"
loaded="$(B= bash -c '. "$1" "$2"; printf "%s|%s|%s" "$A" "$B" "$C"' \
    _ "$LOADER" "$probe")" || fail "load-env.sh failed with an empty caller value"
[ "$loaded" = "dist-a||env-c" ] ||
    fail "an explicitly empty caller value must be preserved, got: $loaded"
nodist="$probe/nodist"
mkdir -p "$nodist"
if bash -c '. "$1" "$2"' _ "$LOADER" "$nodist" >/dev/null 2>&1; then
    fail "load-env.sh must refuse a missing .env.dist"
fi
distonly="$probe/distonly"
mkdir -p "$distonly"
printf 'ONLY=dist\n' >"$distonly/.env.dist"
loaded="$(bash -c '. "$1" "$2"; printf "%s" "$ONLY"' _ "$LOADER" "$distonly")" ||
    fail "load-env.sh must accept a missing .env"
[ "$loaded" = "dist" ] || fail "a missing .env must leave dist defaults, got: $loaded"
if [ "$(id -u)" -ne 0 ]; then
    locked="$probe/locked"
    mkdir -p "$locked"
    printf 'A=dist\n' >"$locked/.env.dist"
    printf 'B=env\n' >"$locked/.env"
    chmod 000 "$locked/.env.dist"
    if bash "$HELPER" "$locked/.env.dist" "$locked/missing" >/dev/null 2>&1; then
        fail "merge-env.sh must fail on an unreadable .env.dist"
    fi
    if bash -c '. "$1" "$2"' _ "$LOADER" "$locked" >/dev/null 2>&1; then
        fail "load-env.sh must fail on an unreadable .env.dist"
    fi
    chmod 600 "$locked/.env.dist"
    chmod 000 "$locked/.env"
    if bash "$HELPER" "$locked/.env.dist" "$locked/.env" >/dev/null 2>&1; then
        fail "merge-env.sh must fail on an unreadable .env"
    fi
    if bash -c '. "$1" "$2"' _ "$LOADER" "$locked" >/dev/null 2>&1; then
        fail "load-env.sh must fail on an unreadable .env"
    fi
    chmod 600 "$locked/.env"
fi

echo "      - checking the Makefile layers and keeps caller settings on top"
make_probe="$probe/make"
mkdir -p "$make_probe/src/scripts"
cp Makefile "$make_probe/Makefile"
cp src/scripts/env-domain.sh "$make_probe/src/scripts/env-domain.sh"
cat >"$make_probe/.env.dist" <<'DIST'
TALOS_CLOUD_ENV=staging
TALOS_CLOUD_ISSUER=https://auth.talos-cloud.local/realms/talos-cloud
PROBE_ONLY=dist
PROBE_OVERRIDE=dist
SPECIAL=dist-special
DIST
cat >"$make_probe/.env" <<'ENV'
TALOS_CLOUD_ENV=local
PROBE_OVERRIDE=env
SPECIAL=env-special
ENV
probe_target='probe: ; @printf "%s|%s|%s|%s\n" "$(TALOS_CLOUD_ISSUER)" "$(TALOS_CLOUD_ENV)" "$(PROBE_ONLY)" "$(PROBE_OVERRIDE)"'
got="$(env -i PATH="$PATH" make -s -C "$make_probe" --eval="$probe_target" probe)" ||
    fail "the Makefile must load .env.dist and .env together"
[ "$got" = "https://auth.talos-cloud.local/realms/talos-cloud|local|dist|env" ] ||
    fail "the Makefile must let .env override .env.dist, got: $got"
got="$(env -i PATH="$PATH" TALOS_CLOUD_ENV=staging \
    TALOS_CLOUD_ISSUER=https://login.stg.talos-cloud.eu/realms/talos-cloud \
    make -s -C "$make_probe" --eval="$probe_target" probe)" ||
    fail "the Makefile must accept caller-provided settings"
[ "$got" = "https://login.stg.talos-cloud.eu/realms/talos-cloud|staging|dist|env" ] ||
    fail "the caller's environment must win over the files, got: $got"
leak="$probe/pwn"
special='pa$$word${HOME} # tail $(shell touch '"$leak"')'
special_target='special: ; @printf "%s" "$$SPECIAL"'
got="$(env -i PATH="$PATH" SPECIAL="$special" \
    make -s -C "$make_probe" --eval="$special_target" special)" ||
    fail "the Makefile must accept a caller value with make syntax"
[ "$got" = "$special" ] ||
    fail "the Makefile must deliver caller values byte-identical, got: $got"
[ ! -e "$leak" ] || fail "the Makefile must not execute caller-provided make calls"
nodist_make="$probe/nodist-make"
mkdir -p "$nodist_make"
cp Makefile "$nodist_make/Makefile"
if env -i PATH="$PATH" make -s -C "$nodist_make" --eval='noop: ; @:' noop >/dev/null 2>&1; then
    fail "the Makefile must refuse a missing .env.dist"
fi

echo "    environment file layering is valid"
