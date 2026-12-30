#!/usr/bin/env bash
# ==============================================================================
# tests/bash/package-cache-cleaner.test.sh
#
# Integration tests for package-cache-cleaner. Every run uses a temporary HOME
# and a clean environment, so real package caches are never read or cleaned.
# Cleaning tests use fake package managers and cannot reach the real ones.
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
assert_contains "$help_output" "--list"
assert_contains "$help_output" "type DELETE to confirm"
assert_eq "$help_output" "$("$SCRIPT" -h)"
pass

test_case "CLI --version and -v flags"
assert_eq "package-cache-cleaner.sh 1.1.0" "$("$SCRIPT" --version)"
assert_eq "package-cache-cleaner.sh 1.1.0" "$("$SCRIPT" -v)"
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

test_suite "Reporting Changes Nothing"

test_case "package managers are not run while reporting"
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

test_suite "Picking and Cleaning via PTY"

# Only these commands are reachable, plus the fake package managers below.
tools="$fixture/tools"
mkdir "$tools"
for name in awk bash dirname du mkdir mktemp rm rmdir sort tput; do
    if command_path=$(command -v "$name"); then
        ln -s "$command_path" "$tools/$name"
    fi
done

# fake_tool NAME SHELL_CODE: record how the tool is run, then run the code.
fake_tool() {
    # shellcheck disable=SC2016
    printf '#!/bin/sh\necho "$PWD|corepack=$COREPACK_ENABLE_NETWORK|%s $*" >>"%s/calls"\n%s\n' \
        "$1" "$fixture" "$2" >"$tools/$1"
    chmod +x "$tools/$1"
}
# shellcheck disable=SC2016
{
    fake_tool npm 'rm -rf "$5/_cacache"'
    fake_tool pnpm ':'
    fake_tool pip3 'rm -rf "$4/http-v2"'
    fake_tool uv '[ -n "$UV_NO_CACHE$UV_CONFIG_FILE" ] || rm -rf "$6/archive-v0"'
    fake_tool bun '[ -f package.json ] && rm -rf "$BUN_INSTALL_CACHE_DIR"'
}
export PATH="$tools:$PATH"

# make_home DIRECTORY: a home with one realistic cache for every tool.
make_home() {
    make_cache "$1/.npm/_cacache/content-v2" 20
    make_cache "$1/.local/share/pnpm/store/v11" 20
    make_cache "$1/.cache/yarn/v6/npm-left-pad-1.3.0" 20
    make_cache "$1/.yarn/berry/cache" 20
    mv "$1/.yarn/berry/cache/data" "$1/.yarn/berry/cache/left-pad-npm-1.3.0-32a70a7a80-10c0.zip"
    make_cache "$1/.bun/install/cache/left-pad@1.3.0@@@1" 20
    make_cache "$1/.cache/pip/http-v2" 20
    make_cache "$1/.cache/uv/archive-v0" 20
    make_cache "$1/.cargo/registry/cache" 20
    make_cache "$1/.cargo/git/db" 20
    make_cache "$1/.gradle/caches/modules-2" 2000
}

# interactive HOME STEPS [NAME=VALUE...]: run in a terminal. STEPS is a Python
# list of (text to wait for, keys to send). Prints the output and exit status.
interactive() {
    local home=$1
    local steps=$2
    shift 2
    python3 - "$TEST_ROOT/tests/_lib" "$steps" "$tools/bash" "$SCRIPT" \
        PATH="$tools" HOME="$home" TMPDIR="$fixture" TERM=dumb "$@" <<'PY'
import ast
import sys

sys.path.insert(0, sys.argv[1])
from pty_runner import run_interactive_flow

options = [item for item in sys.argv[5:] if item.startswith("--")]
variables = [item for item in sys.argv[5:] if not item.startswith("--")]
command = ["/usr/bin/env", "-i", *variables, *sys.argv[3:5], *options]
code, output = run_interactive_flow(command, ast.literal_eval(sys.argv[2]))
print(output.replace("\r\n", "\n"))
print(f"exit={code}")
PY
}

snapshot() {
    (cd "$1" && find . -exec ls -ld {} + | sort)
}

pick_all='("Selected: 0/", "a"), ("Selected: 10/10", "\r")'
clean_only='[("Selected: 0/1", "a"), ("Selected: 1/1", "\r"), ("Type exactly", "DELETE\r")]'
skip_only='[("Selected: 0/1", "a"), ("Selected: 1/1", "\r"), ("Nothing was changed.", "")]'

# assert_skipped HOME REASON [NAME=VALUE...]: the only cache there is refused.
assert_skipped() {
    local home=$1
    local reason=$2
    local before
    shift 2
    before=$(snapshot "$home")
    output=$(interactive "$home" "$skip_only" "$@")
    assert_contains "$output" "Reason: $reason"
    assert_contains "$output" "exit=0"
    assert_eq "$before" "$(snapshot "$home")" "a skipped cache was changed"
}

test_case "--list in a terminal only reports"
make_home "$fixture/keep"
before=$(snapshot "$fixture/keep")
output=$(interactive "$fixture/keep" '[("Nothing was changed.", "")]' --list)
assert_not_contains "$output" "Select package caches"
assert_contains "$output" "exit=0"
pass

test_case "cancelling or a wrong confirmation changes nothing"
output=$(interactive "$fixture/keep" '[("Selected: 0/10", "q")]')
assert_contains "$output" "Cancelled. Nothing was changed."
output=$(interactive "$fixture/keep" '[("Selected: 0/10", "\r")]')
assert_contains "$output" "No caches selected. Nothing was changed."
output=$(interactive "$fixture/keep" "[$pick_all, ('Type exactly', 'delete\r')]")
assert_contains "$output" "Cancelled. Nothing was changed."
assert_eq "$before" "$(snapshot "$fixture/keep")"
assert_file_not_exists "$fixture/calls" "a package manager was run"
pass

test_case "total and warnings stay visible after the screen is cleared"
make_cache "$fixture/visible/.cache/pip/http-v2" 2000
mkdir "$fixture/visible/.cache/pip/private"
chmod 000 "$fixture/visible/.cache/pip/private"
for keys in q '\r'; do
    output=$(interactive "$fixture/visible" "[('Selected: 0/1', '$keys')]")
    after_report=${output#*Select package caches to clean}
    assert_contains "${after_report%%Selected: 0/1*}" "Estimated total: 2.0M"
    last_screen=${output##*$'\033[2J'}
    assert_contains "$last_screen" "Estimated total: 2.0M"
    assert_contains "$last_screen" "Nothing was changed."
    if (( EUID != 0 )); then
        assert_contains "${after_report%%Selected: 0/1*}" "Warning: some files could not be read"
        assert_contains "$last_screen" "Warning: some files could not be read"
    fi
done
chmod 700 "$fixture/visible/.cache/pip/private"
pass

test_case "cleaning is not offered through sudo"
output=$(interactive "$fixture/keep" '[("Nothing was changed.", "")]' SUDO_USER=fixture-user)
assert_contains "$output" "cleaning is not offered to root or through sudo"
assert_not_contains "$output" "Select package caches"
pass

test_case "only the picked cache is cleaned"
make_home "$fixture/one"
touch "$fixture/one/.gradle/caches/my-notes.txt"
output=$(interactive "$fixture/one" '[("Selected: 0/10", " "), ("Selected: 1/10", "\r"),
    ("Type exactly", "DELETE\r")]')
assert_contains "$output" "[1/1] Cleaning Gradle: ~/.gradle/caches"
assert_contains "$output" "about 2.0M smaller"
assert_contains "$output" "exit=0"
assert_dir_not_exists "$fixture/one/.gradle/caches/modules-2"
assert_file_exists "$fixture/one/.gradle/caches/my-notes.txt" "an unrelated file was deleted"
rm -rf "$fixture/one/.gradle" "$fixture/keep/.gradle"
assert_eq "$(cd "$fixture/keep" && find . -type f | sort)" \
    "$(cd "$fixture/one" && find . -type f | sort)" "another cache was changed"
assert_file_not_exists "$fixture/calls" "a package manager was run"
pass

test_case "every cache is cleaned the intended way"
make_home "$fixture/all"
output=$(interactive "$fixture/all" "[$pick_all, ('Type exactly', 'DELETE\r')]")
assert_contains "$output" "[10/10] Cleaning"
assert_contains "$output" "Also removes packages cached by bunx."
assert_contains "$output" "Removes only packages that no project uses"
assert_contains "$output" "exit=0"
real_home=$(cd "$fixture/all" && pwd -P)
calls=$(<"$fixture/calls")
assert_contains "$calls" "/|corepack=0|npm cache clean --force --cache $real_home/.npm"
assert_contains "$calls" "/|corepack=0|pnpm store prune --store-dir $real_home/.local/share/pnpm/store"
assert_contains "$calls" "/|corepack=0|pip3 cache purge --cache-dir $real_home/.cache/pip"
assert_contains "$calls" "/|corepack=0|uv cache clean --no-config --offline --cache-dir $real_home/.cache/uv"
assert_matches "$calls" 'package-cache-cleaner\.[A-Za-z0-9]+\|corepack=0\|bun pm cache rm'
assert_eq 5 "$(wc -l <"$fixture/calls" | tr -d ' ')" "unexpected number of commands"
assert_eq "./.local/share/pnpm/store/v11/data" "$(cd "$fixture/all" && find . -type f)" \
    "only the pnpm store should be left"
assert_empty "$(find "$fixture" -maxdepth 1 -name 'package-cache-cleaner.*')" "temporary folder was left behind"
pass

test_case "missing tools and unrecognized folders are skipped"
make_home "$fixture/skip"
mkdir "$fixture/skip/projects"
touch "$fixture/skip/projects/work.txt"
mv "$tools/pnpm" "$fixture/pnpm.off"
before=$(snapshot "$fixture/skip/projects")
output=$(interactive "$fixture/skip" "[$pick_all, ('Type exactly', 'DELETE\r')]" \
    YARN_CACHE_FOLDER="$fixture/skip/projects" UV_CACHE_DIR="$fixture/skip")
mv "$fixture/pnpm.off" "$tools/pnpm"
assert_contains "$output" "Reason: pnpm is not installed"
assert_contains "$output" "Reason: nothing in this folder looks like a Yarn cache"
assert_contains "$output" "Reason: this folder contains your home directory"
assert_contains "$output" "[7/7] Cleaning"
assert_eq "$before" "$(snapshot "$fixture/skip/projects")"
assert_dir_exists "$fixture/skip/.local/share/pnpm/store/v11"
assert_dir_exists "$fixture/skip/.cache/uv/archive-v0"
pass

test_case "symlinked cache is cleaned and the link is kept"
make_cache "$fixture/other-drive/modules-2" 20
mkdir -p "$fixture/link/.gradle"
ln -s "$fixture/other-drive" "$fixture/link/.gradle/caches"
output=$(interactive "$fixture/link" '[("Selected: 0/1", "a"), ("Selected: 1/1", "\r"),
    ("Type exactly", "DELETE\r")]')
assert_contains "$output" "Real location: "
assert_symlink "$fixture/link/.gradle/caches"
assert_dir_exists "$fixture/other-drive"
assert_dir_not_exists "$fixture/other-drive/modules-2"
pass

test_case "linked npm and Bun folders still exist after cleaning"
make_cache "$fixture/big/_cacache/content-v2" 20
make_cache "$fixture/big/bun/left-pad@1.3.0@@@1" 20
mkdir -p "$fixture/relink/.npm" "$fixture/relink/.bun/install"
ln -s "$fixture/big/_cacache" "$fixture/relink/.npm/_cacache"
ln -s "$fixture/big/bun" "$fixture/relink/.bun/install/cache"
output=$(interactive "$fixture/relink" '[("Selected: 0/2", "a"), ("Selected: 2/2", "\r"),
    ("Type exactly", "DELETE\r")]')
assert_contains "$output" "exit=0"
for link in .npm/_cacache .bun/install/cache; do
    assert_symlink "$fixture/relink/$link"
    assert_dir_exists "$fixture/relink/$link" "the link leads nowhere"
    assert_empty "$(ls -A "$fixture/relink/$link/")"
done
pass

test_case "uv and Bun folders holding other files are skipped"
make_cache "$fixture/mixed-uv/.cache/uv/archive-v0" 20
touch "$fixture/mixed-uv/.cache/uv/CACHEDIR.TAG" "$fixture/mixed-uv/.cache/uv/.lock"
make_cache "$fixture/mixed-uv/.cache/uv/api-v2" 20
assert_skipped "$fixture/mixed-uv" "uv would also delete files here that are not part of its cache, such as api-v2"
make_cache "$fixture/mixed-bun/.bun/install/cache/left-pad@1.3.0@@@1" 20
make_cache "$fixture/mixed-bun/.bun/install/cache/.hidden-notes" 20
assert_skipped "$fixture/mixed-bun" "Bun would also delete files here that are not part of its cache, such as .hidden-notes"
pass

test_case "every kind of Bun cache entry is recognized"
bun_cache="$fixture/full-bun/.bun/install/cache"
make_cache "$bun_cache/left-pad@1.3.0@@@1" 20
mkdir -p "$bun_cache/left-pad" "$bun_cache/@scope/tool@1.0.0@@@1" "$bun_cache/@scope/tool" \
    "$bun_cache/@only/tool/1.0.0@@@1" "$bun_cache/.tmp/x" "$bun_cache/@t@" "$bun_cache/@G@0a1b" "$bun_cache/links"
ln -s ../left-pad@1.3.0@@@1 "$bun_cache/left-pad/1.3.0@@@1"
touch "$bun_cache/0a1b2c.npm" "$bun_cache/@t@/0a1b.pile"
output=$(interactive "$fixture/full-bun" "$clean_only")
assert_contains "$output" "exit=0"
assert_dir_not_exists "$bun_cache"
pass

test_case "caches that installed projects link into are skipped"
make_cache "$fixture/uv-links/.cache/uv/archive-v0" 20
assert_skipped "$fixture/uv-links" "UV_LINK_MODE is symlink" UV_LINK_MODE=symlink
make_cache "$fixture/bun-links/.bun/install/cache/left-pad@1.3.0@@@1" 20
make_cache "$fixture/bun-links/.bun/install/cache/links/left-pad@1.3.0-adfbcf5cddc769df" 20
assert_skipped "$fixture/bun-links" "projects that use the global store of Bun"
pass

test_case "uv settings that turn the cache off do not prevent cleaning"
make_cache "$fixture/no-cache/.cache/uv/archive-v0" 20
output=$(interactive "$fixture/no-cache" "$clean_only" UV_NO_CACHE=1 UV_CONFIG_FILE=/uv.toml)
assert_contains "$output" "exit=0"
assert_dir_not_exists "$fixture/no-cache/.cache/uv/archive-v0"
pass

test_case "linked entries are kept, and skipped if nothing else is there"
make_cache "$fixture/big/modules-2" 20
make_cache "$fixture/part/.gradle/caches/8.10" 20
ln -s "$fixture/big/modules-2" "$fixture/part/.gradle/caches/modules-2"
output=$(interactive "$fixture/part" "$clean_only")
assert_contains "$output" "Keeps entries that are links, such as modules-2."
assert_contains "$output" "exit=0"
assert_dir_not_exists "$fixture/part/.gradle/caches/8.10"
assert_symlink "$fixture/part/.gradle/caches/modules-2"
assert_skipped "$fixture/part" "modules-2 is a link, so its files would be left behind"
mkdir -p "$fixture/uv-part/.cache/uv"
make_cache "$fixture/uv-part/.cache/uv/wheels-v5" 20
ln -s "$fixture/big/modules-2" "$fixture/uv-part/.cache/uv/archive-v0"
assert_skipped "$fixture/uv-part" "archive-v0 is a link"
assert_file_exists "$fixture/big/modules-2/data"
pass

test_case "Yarn 2+ cache in YARN_CACHE_FOLDER is cleaned"
yarn_cache="$fixture/yarn-folder/.yarn/berry/cache"
mkdir -p "$yarn_cache"
touch "$yarn_cache/left-pad-npm-1.3.0-32a70a7a80-3fb59c76e2.zip" "$yarn_cache/holiday-photos.zip"
output=$(interactive "$fixture/yarn-folder" "$clean_only" YARN_CACHE_FOLDER="$yarn_cache")
assert_contains "$output" "Run yarn install in them after."
assert_contains "$output" "exit=0"
assert_eq "holiday-photos.zip" "$(ls -A "$yarn_cache")"
pass

if (( EUID != 0 )); then
    test_case "folder without permission does not stop the others"
    make_cache "$fixture/denied/.cache/pip/http-v2" 20
    make_cache "$fixture/denied/.gradle/caches/modules-2" 20
    chmod 000 "$fixture/denied/.cache/pip"
    output=$(interactive "$fixture/denied" '[("Selected: 0/2", "a"), ("Selected: 2/2", "\r"),
        ("Type exactly", "DELETE\r")]')
    chmod 700 "$fixture/denied/.cache/pip"
    assert_contains "$output" "Reason: you do not have permission to clean this folder"
    assert_contains "$output" "exit=0"
    assert_dir_not_exists "$fixture/denied/.gradle/caches/modules-2"
    pass
fi

test_case "cache changed during the review is not cleaned"
make_cache "$fixture/swap/.gradle/caches/modules-2" 20
make_cache "$fixture/swap-target/modules-2" 20
output=$(python3 - "$TEST_ROOT/tests/_lib" "$fixture/swap" "$fixture/swap-target" "$tools" "$SCRIPT" <<'PY'
import os
import sys

sys.path.insert(0, sys.argv[1])
from pty_runner import PTYSession

home, target, tools, script = sys.argv[2:6]
session = PTYSession(["/usr/bin/env", "-i", f"PATH={tools}", f"HOME={home}", "TERM=dumb", f"{tools}/bash", script])
for expected, keys in [("Selected: 0/1", "a"), ("Selected: 1/1", "\r"), ("Type exactly", "")]:
    assert session.expect(expected), expected
    session.send(keys)
caches = os.path.join(home, ".gradle", "caches")
os.rename(caches, caches + ".old")
os.symlink(target, caches)
session.send("DELETE\r")
print(f"exit={session.wait_for_exit()}", session.get_output_text())
PY
)
assert_contains "$output" "cache has changed, nothing was cleaned"
assert_contains "$output" "exit=1"
assert_file_exists "$fixture/swap-target/modules-2/data"
pass

test_case "command that leaves the cache in place is reported"
fake_tool uv 'echo "No cache entries found"'
make_cache "$fixture/noop/.cache/uv/archive-v0" 20
output=$(interactive "$fixture/noop" "$clean_only")
assert_contains "$output" "Warning: cleaning uv failed or was incomplete"
assert_contains "$output" "exit=1"
pass

test_case "failing command is reported"
fake_tool pip3 'echo "pip is broken" >&2; exit 3'
make_cache "$fixture/fail/.cache/pip/http-v2" 20
output=$(interactive "$fixture/fail" '[("Selected: 0/1", "a"), ("Selected: 1/1", "\r"),
    ("Type exactly", "DELETE\r")]')
assert_contains "$output" "pip is broken"
assert_contains "$output" "Warning: cleaning pip failed or was incomplete"
assert_contains "$output" "exit=1"
pass

report_and_exit
