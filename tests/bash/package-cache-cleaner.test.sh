#!/usr/bin/env bash
# ==============================================================================
# tests/bash/package-cache-cleaner.test.sh
#
# Integration tests for package-cache-cleaner. Every report uses a temporary
# HOME and a clean environment, so real package caches are never read.
# ==============================================================================

set -Eeuo pipefail

TEST_ROOT="$(cd -- "$(dirname -- "$0")/../.." && pwd -P)"
readonly TEST_ROOT
readonly SCRIPT="$TEST_ROOT/scripts/bash/package-cache-cleaner.sh"

# shellcheck source=/dev/null
source "$TEST_ROOT/tests/_lib/assert.sh"

fixture=$(mktemp -d "${TMPDIR:-/tmp}/fiscripts-pkg-cache-test.XXXXXX")
trap 'chmod -R u+rwx -- "$fixture"; rm -rf -- "$fixture"' EXIT

# run_script HOME [NAME=VALUE...]: report on a fixture home, stderr included.
run_script() {
    local home=$1
    shift
    env -i PATH="$PATH" HOME="$home" "$@" bash "$SCRIPT" 2>&1
}

# make_cache DIRECTORY KILOBYTES
make_cache() {
    mkdir -p "$1"
    head -c "$(($2 * 1024))" /dev/urandom >"$1/data"
}

test_suite "package-cache-cleaner Validation & CLI Options"

test_case "published artifact exists and is executable"
assert_file_exists "$SCRIPT"
[[ -x "$SCRIPT" ]] || fail "artifact is not executable"
pass

test_case "source and artifact bash syntax check"
bash -n "$TEST_ROOT/src/bash/package-cache-cleaner/main.sh"
bash -n "$SCRIPT"
pass

test_case "CLI --help and -h flags"
help_output=$("$SCRIPT" --help)
assert_contains "$help_output" "Usage:"
assert_contains "$help_output" "never deletes or changes anything"
assert_eq "$help_output" "$("$SCRIPT" -h)"
pass

test_case "CLI --version and -v flags"
assert_eq "package-cache-cleaner.sh 1.0.0" "$("$SCRIPT" --version)"
assert_eq "package-cache-cleaner.sh 1.0.0" "$("$SCRIPT" -v)"
pass

test_case "unknown options and arguments are rejected"
status=0
output=$("$SCRIPT" --delete 2>&1) || status=$?
assert_exit_code 1 "$status"
assert_contains "$output" "unknown option: --delete"
status=0
output=$("$SCRIPT" extra 2>&1) || status=$?
assert_exit_code 1 "$status"
assert_contains "$output" "unexpected argument: extra"
pass

test_case "missing HOME is rejected"
status=0
output=$(env -i PATH="$PATH" bash "$SCRIPT" 2>&1) || status=$?
assert_exit_code 1 "$status"
assert_contains "$output" "HOME is not set"
pass

test_suite "Cache Discovery"

test_case "home without caches"
mkdir "$fixture/empty"
assert_eq "No package caches found." "$(run_script "$fixture/empty")"
pass

home="$fixture/home with spaces"
make_cache "$home/.npm/_cacache" 300
make_cache "$home/.local/share/pnpm/store" 40
make_cache "$home/.cache/yarn" 40
make_cache "$home/.yarn/berry/cache" 40
make_cache "$home/.bun/install/cache" 40
make_cache "$home/.cache/pip" 40
make_cache "$home/.cache/uv" 40
make_cache "$home/.cargo/registry" 40
make_cache "$home/.cargo/git" 40
make_cache "$home/.gradle/caches" 3000

test_case "default locations, largest first"
output=$(run_script "$home")
assert_contains "$output" "Found 10 package caches."
assert_matches "$output" '1 +2\.9M +Gradle +~/\.gradle/caches'
assert_matches "$output" '2 +3[0-9][0-9]K +npm +~/\.npm/_cacache'
for path in .local/share/pnpm/store .cache/yarn .yarn/berry/cache \
    .bun/install/cache .cache/pip .cache/uv .cargo/registry .cargo/git; do
    # shellcheck disable=SC2088
    assert_contains "$output" "~/$path"
done
assert_contains "$output" "Estimated total: 3."
assert_not_contains "$output" "Warning"
assert_not_contains "$output" "Measuring" "progress must only appear on a terminal"
pass

test_case "environment variables override default locations"
custom="$fixture/custom"
custom_caches=(npm/_cacache pnpm yarn berry/cache bun pip uv cargo/registry
    cargo/git gradle/caches)
for name in "${custom_caches[@]}"; do
    make_cache "$custom/$name" 8
done
output=$(run_script "$home" npm_config_cache="$custom/npm" \
    pnpm_config_store_dir="$custom/pnpm" YARN_CACHE_FOLDER="$custom/yarn" \
    YARN_GLOBAL_FOLDER="$custom/berry" \
    BUN_INSTALL_CACHE_DIR="$custom/bun" PIP_CACHE_DIR="$custom/pip" \
    UV_CACHE_DIR="$custom/uv" CARGO_HOME="$custom/cargo" \
    GRADLE_USER_HOME="$custom/gradle")
assert_contains "$output" "Found 10 package caches."
for name in "${custom_caches[@]}"; do
    assert_contains "$output" "$custom/$name"
done
# shellcheck disable=SC2088
assert_not_contains "$output" "~/"
pass

test_case "Yarn 2+ cache is listed when YARN_CACHE_FOLDER is set"
output=$(run_script "$home" YARN_CACHE_FOLDER="$custom/yarn")
assert_contains "$output" "$custom/yarn"
assert_contains "$output" ".yarn/berry/cache"
pass

test_case "pnpm store variables of old and new versions"
output=$(run_script "$home" npm_config_store_dir="$custom/pnpm")
assert_contains "$output" "$custom/pnpm"
assert_contains "$output" ".local/share/pnpm/store"
output=$(run_script "$fixture/empty" npm_config_store_dir="$custom/yarn" \
    pnpm_config_store_dir="$custom/pnpm")
assert_contains "$output" "Found 1 package cache."
assert_contains "$output" "$custom/pnpm"
pass

test_case "XDG base directories are respected"
make_cache "$fixture/xdg/cache/pip" 8
make_cache "$fixture/xdg/cache/.bun/install/cache" 8
make_cache "$fixture/xdg/data/pnpm/store" 8
make_cache "$fixture/xdg/data/yarn/berry/cache" 8
output=$(run_script "$fixture/empty" XDG_CACHE_HOME="$fixture/xdg/cache" \
    XDG_DATA_HOME="$fixture/xdg/data")
assert_contains "$output" "Found 4 package caches."
assert_contains "$output" "xdg/cache/.bun/install/cache"
pass

test_case "leading ~/ is expanded only for tools that expand it"
make_cache "$fixture/tilde/a/_cacache" 8
make_cache "$fixture/tilde/b" 8
# shellcheck disable=SC2088
output=$(run_script "$fixture/tilde" npm_config_cache='~/a' \
    pnpm_config_store_dir='~/b')
assert_contains "$output" "Found 2 package caches."
# shellcheck disable=SC2088
output=$(run_script "$fixture/tilde" PIP_CACHE_DIR='~/b' UV_CACHE_DIR='~/a')
assert_contains "$output" "Found 1 package cache."
assert_contains "$output" "pip"
pass

test_case "relative path works when CDPATH is set"
output=$(cd "$custom" && run_script "$fixture/empty" CDPATH=".:$fixture" \
    YARN_CACHE_FOLDER=yarn)
assert_matches "$output" '1 +[1-9][0-9]*K +Yarn +yarn'
assert_not_contains "$output" "Warning"
pass

test_case "caches sharing one directory are listed once"
output=$(run_script "$fixture/empty" PIP_CACHE_DIR="$custom/pip" \
    UV_CACHE_DIR="$custom/pip")
assert_contains "$output" "Found 1 package cache."
pass

test_case "nested caches are counted once in the total"
make_cache "$fixture/nested/yarn/cache" 3000
output=$(run_script "$fixture/empty" YARN_CACHE_FOLDER="$fixture/nested/yarn" \
    YARN_GLOBAL_FOLDER="$fixture/nested/yarn")
assert_contains "$output" "Found 2 package caches."
assert_contains "$output" "Estimated total: 2.9M"
assert_contains "$output" "The total counts them once."
pass

test_case "symlinked cache reports the size of its target"
mkdir -p "$fixture/linked/.gradle"
ln -s "$home/.gradle/caches" "$fixture/linked/.gradle/caches"
output=$(run_script "$fixture/linked")
assert_contains "$output" "Found 1 package cache."
assert_matches "$output" '1 +2\.9M +Gradle'
pass

test_suite "Read-Only Guarantees"

test_case "package managers are never run"
mkdir "$fixture/bin"
for tool in npm npx pnpm yarn corepack bun pip pip3 uv cargo gradle; do
    printf '#!/bin/sh\necho "%s" >>"%s/tools-run"\n' "$tool" "$fixture" >"$fixture/bin/$tool"
    chmod +x "$fixture/bin/$tool"
done
run_script "$home" PATH="$fixture/bin:$PATH" >/dev/null
assert_file_not_exists "$fixture/tools-run" "a package manager was run"
pass

test_case "report changes no files"
before=$(cd "$home" && find . -type f -exec cksum {} + | sort)
run_script "$home" >/dev/null
after=$(cd "$home" && find . -type f -exec cksum {} + | sort)
assert_eq "$before" "$after"
pass

if (( EUID != 0 )); then
    test_case "unreadable files produce a warning"
    make_cache "$fixture/locked/.cache/pip/private" 8
    chmod 000 "$fixture/locked/.cache/pip/private"
    output=$(run_script "$fixture/locked")
    assert_contains "$output" "this size is incomplete: ~/.cache/pip"
    assert_contains "$output" "Estimated total:"
    pass

    test_case "directory that cannot be entered produces one warning"
    make_cache "$fixture/hidden/.cache/pip" 8
    chmod 000 "$fixture/hidden/.cache"
    output=$(run_script "$fixture/hidden")
    assert_eq 1 "$(grep -c 'cannot look inside ~/.cache,' <<<"$output")"
    pass
fi

report_and_exit
