#!/usr/bin/env bash
# ==============================================================================
# tests/bash/node-modules-cleaner.test.sh
#
# Integration and unit test suite for node-modules-cleaner.
# Uses tests/_lib/assert.sh and tests/_lib/pty_runner.py.
# ==============================================================================

set -Eeuo pipefail

TEST_ROOT="$(cd -- "$(dirname -- "$0")/../.." && pwd -P)"
readonly TEST_ROOT
readonly SCRIPT="$TEST_ROOT/scripts/bash/node-modules-cleaner.sh"

# shellcheck source=/dev/null
source "$TEST_ROOT/tests/_lib/assert.sh"

test_suite "node-modules-cleaner Validation & CLI Options"

test_case "published artifact exists and is executable"
assert_file_exists "$SCRIPT"
[[ -x "$SCRIPT" ]] || fail "artifact is not executable"
pass

test_case "source and artifact bash syntax check"
bash -n "$TEST_ROOT/src/bash/node-modules-cleaner/main.sh"
bash -n "$SCRIPT"
pass

test_case "CLI --help flag output"
help_output=$("$SCRIPT" --help)
assert_contains "$help_output" "Usage:"
assert_contains "$help_output" "SCAN_ROOT"
# shellcheck disable=SC2016
assert_contains "$help_output" '"$HOME/Projects"'
assert_contains "$help_output" "--list"
assert_contains "$help_output" "--sort"
assert_contains "$help_output" "Selector controls:"
assert_not_contains "$help_output" "home/"
pass

test_case "no arguments displays help and exits 0"
no_arg_output=$("$SCRIPT")
assert_contains "$no_arg_output" "Usage:"
pass

test_case "CLI --version and -v flags"
version_output=$("$SCRIPT" --version)
assert_contains "$version_output" "node-modules-cleaner.sh 1.0.1"
short_version_output=$("$SCRIPT" -v)
assert_contains "$short_version_output" "node-modules-cleaner.sh 1.0.1"
pass

# Setup fixture workspace
fixture=$(mktemp -d "${TMPDIR:-/tmp}/fiscripts-nm-test.XXXXXX")
trap 'rm -rf -- "$fixture"' EXIT
scan_root="$fixture/project root"

mkdir -p \
    "$scan_root/project-alpha/node_modules/pkg/hidden-pkg/node_modules" \
    "$scan_root/project-beta/node_modules" \
    "$scan_root/service-gamma/node_modules"
ln -s "$scan_root/project-beta" "$scan_root/project-link"

test_suite "Safety Guards & Input Validation"

test_case "reject scan when scan_root is node_modules itself"
invalid_output=$("$SCRIPT" "$scan_root/project-alpha/node_modules" 2>&1 || true)
assert_contains "$invalid_output" "scan root cannot itself be a node_modules directory"
pass

test_case "reject scan when scan_root does not exist"
missing_output=$("$SCRIPT" "$scan_root/nonexistent" 2>&1 || true)
assert_contains "$missing_output" "not an existing directory"
pass

test_case "reject execution as root or sudo"
sudo_output=$(SUDO_USER=fixture-user SUDO_UID=1234 "$SCRIPT" "$scan_root" 2>&1 || true)
assert_contains "$sudo_output" "must not be run as root or through sudo"
pass

test_case "reject scan of filesystem root (/)"
root_scan_output=$("$SCRIPT" / 2>&1 || true)
assert_contains "$root_scan_output" "refusing to scan the filesystem root"
pass

test_suite "Non-Interactive Scan & Sorting"

test_case "--list non-interactive mode"
list_output=$("$SCRIPT" --list "$scan_root")
assert_contains "$list_output" "Found 3 eligible node_modules directories."
assert_contains "$list_output" "Estimated space that can be freed:"
assert_dir_exists "$scan_root/project-alpha/node_modules"
assert_dir_exists "$scan_root/project-beta/node_modules"
assert_dir_exists "$scan_root/service-gamma/node_modules"
pass

test_case "--dry-run alias mode"
dry_output=$("$SCRIPT" --dry-run "$scan_root")
assert_contains "$dry_output" "Estimated space that can be freed:"
pass

test_case "--sort size mode"
sort_size_output=$("$SCRIPT" --list --sort size "$scan_root")
assert_contains "$sort_size_output" "Estimated space that can be freed:"
pass

test_case "--sort name mode"
sort_name_output=$("$SCRIPT" --list --sort name "$scan_root")
assert_contains "$sort_name_output" "Estimated space that can be freed:"
pass

test_case "--sort name treats directory names as text"
names_root="$fixture/names"
mkdir -p \
    "$names_root/b-plain/node_modules" \
    "$names_root/a-tab"$'\tEUID[$(touch NAME_WAS_RUN)]/node_modules' \
    "$names_root/c-line"$'\n0\tEUID[$(touch NAME_WAS_RUN)]/node_modules'
names_output=$(cd "$fixture" && "$SCRIPT" --list --sort name "$names_root" 2>&1)
assert_file_not_exists "$fixture/NAME_WAS_RUN" "a directory name was run as code"
assert_matches "$names_output" '1 .*/a-tab.*2 .*/b-plain.*3 .*/c-line'
pass

test_case "sizes are correct for names containing a newline"
size_root="$fixture/sizes"
mkdir -p "$size_root/first"$'\n999999999\t/node_modules'
head -c 3000000 /dev/urandom >"$size_root/first"$'\n999999999\t/node_modules/data'
size_output=$("$SCRIPT" --list "$size_root")
assert_matches "$size_output" '1 +(2\.9|3\.0)M '
assert_contains "$size_output" "can be freed: 2.9 MB"
pass

test_suite "Interactive Selector, Filtering & Deletion via PTY"

test_case "interactive cancel flow (q key)"
python3 - "$SCRIPT" "$scan_root" "$TEST_ROOT/tests/_lib" <<'PY'
from __future__ import annotations

import sys
from pathlib import Path

script, fixture, lib_dir = sys.argv[1:4]
sys.path.insert(0, lib_dir)
from pty_runner import run_interactive_flow

steps = [
    ("Selected: 0/3", "q"),
]
code, output = run_interactive_flow([script, fixture], steps)
assert code == 0, f"Expected code 0, got {code}"
assert "Cancelled. Nothing was deleted." in output, "Expected cancellation message"
assert "hidden-pkg" not in output, "Nested node_modules must be pruned from scan"
PY
pass

test_case "selector paging and sorting keep the right item selected"
many_root="$fixture/many"
for number in {01..25}; do
    mkdir -p "$many_root/item-$number/node_modules"
done
python3 - "$SCRIPT" "$many_root" "$TEST_ROOT/tests/_lib" <<'PY'
from __future__ import annotations

import sys

script, fixture, lib_dir = sys.argv[1:4]
sys.path.insert(0, lib_dir)
from pty_runner import run_interactive_flow

# A page holds 15 items, so Page Down moves from the first item to the 16th.
steps = [
    ("Page 1/2 (showing items 1-15 of 25)", "\x1b[6~"),
    ("Page 2/2 (showing items 16-25 of 25)", " "),
    ("Selected: 1/25", "s"),
    ("Sort: default", "s"),
    ("Sort: size", "\r"),
    ("Type exactly", "no\r"),
]
code, output = run_interactive_flow([script, "--sort", "name", fixture], steps)
assert code == 0, f"Expected code 0, got {code}"
review = output.split("Deletion review")[1]
assert "/item-16/node_modules" in review, f"Wrong item selected: {review}"
assert "Total: 1 directories" in review, f"Wrong number selected: {review}"
assert "Cancelled. Nothing was deleted." in review
PY
pass

test_case "Escape clears the filter first, then cancels"
python3 - "$SCRIPT" "$many_root" "$TEST_ROOT/tests/_lib" <<'PY'
from __future__ import annotations

import sys

script, fixture, lib_dir = sys.argv[1:4]
sys.path.insert(0, lib_dir)
from pty_runner import PTYSession

session = PTYSession([script, "--sort", "name", fixture])
for expected, keys in [
    ("Selected: 0/25", "/"),
    ("Enter filter query", "ITEM-2\r"),
    ("(6 matching of 25 total)", "a"),
]:
    assert session.expect(expected), f"Missing {expected!r}"
    session.send(keys)
assert session.expect("Selected: 6/25"), "Filtered items were not selected"

session.output.clear()
session.send("\x1b")
assert session.expect("Selected: 6/25"), "Escape did not return to the list"
assert "(showing items 1-15 of 25)" in session.get_output_text(), "Filter was not cleared"

session.send("\x1b")
assert session.wait_for_exit() == 0
assert "Cancelled. Nothing was deleted." in session.get_output_text()
PY
pass

test_case "control characters in names cannot alter the deletion review"
control_root="$fixture/control"
mkdir -p "$control_root/evil"$'\033[31m\nFORGED LINE/node_modules' "$control_root/plain/node_modules"
python3 - "$SCRIPT" "$control_root" "$TEST_ROOT/tests/_lib" <<'PY'
from __future__ import annotations

import os
import sys

script, fixture, lib_dir = sys.argv[1:4]
sys.path.insert(0, lib_dir)
from pty_runner import run_interactive_flow

steps = [
    ("Selected: 0/2", "/"),
    ("Enter filter query", "evil\r"),
    ("Filter: \"evil\"", "a"),
    ("Selected: 1/2", "\r"),
    ("Type exactly", "DELETE\r"),
]
code, output = run_interactive_flow([script, fixture], steps)
assert code == 0, f"Expected code 0, got {code}"
assert "\x1b[31m" not in output, "Raw escape sequence reached the terminal"
assert "\nFORGED" not in output, "A directory name forged an output line"
assert "FORGED LINE/node_modules" in output, "Escaped path is missing"
assert "Successfully removed: 1" in output, f"Unexpected summary: {output}"
assert os.path.isdir(os.path.join(fixture, "plain", "node_modules")), "wrong directory deleted"
assert not os.path.exists(os.path.join(fixture, "evil\x1b[31m\nFORGED LINE", "node_modules"))
PY
pass

test_case "interactive search/filter and deletion flow"
python3 - "$SCRIPT" "$scan_root" "$TEST_ROOT/tests/_lib" <<'PY'
from __future__ import annotations

import os
import sys

script, fixture, lib_dir = sys.argv[1:4]
sys.path.insert(0, lib_dir)
from pty_runner import run_interactive_flow

# Step 1: Filter for 'beta' -> select all visible -> press enter -> confirm DELETE
steps = [
    ("Selected: 0/3", "/"),
    ("Enter filter query", "beta\r"),
    ("Filter: \"beta\"", "a"),
    ("Selected: 1/3", "\r"),
    ("Deletion review", ""),
    ("Type exactly", "DELETE\r"),
]
code, output = run_interactive_flow([script, fixture], steps)
assert code == 0, f"Expected code 0, got {code}"
assert "Successfully removed: 1" in output, f"Unexpected deletion summary: {output}"
assert not os.path.exists(os.path.join(fixture, "project-beta", "node_modules")), "project-beta was not deleted"
assert os.path.exists(os.path.join(fixture, "project-alpha", "node_modules")), "project-alpha should not be deleted"
assert os.path.exists(os.path.join(fixture, "service-gamma", "node_modules")), "service-gamma should not be deleted"
assert os.path.islink(os.path.join(fixture, "project-link")), "symlink was corrupted"
PY
pass

report_and_exit
