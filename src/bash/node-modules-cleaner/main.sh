#!/usr/bin/env bash
# ==============================================================================
# node-modules-cleaner.sh
#
# Version: 1.0.1
# Runtime: Bash
# Platform: Linux (tested)
#
# Description:
#   Safely find, inspect, filter, and interactively remove selected node_modules
#   directories below a user-provided scan root.
#
# Safety Architecture:
#   - Execution as root or via sudo is rejected.
#   - Filesystem root (/) and direct node_modules directories are rejected as scan root.
#   - Nested node_modules directories are pruned and ignored during scanning.
#   - Symlinks are never traversed; symlink targets are rejected.
#   - Re-validates targets immediately before permanent deletion.
#   - Requires interactive confirmation by typing 'DELETE' in all caps.
# ==============================================================================

set -u
set -o pipefail

readonly SCRIPT_NAME="${SCRIPT_NAME_OVERRIDE:-node-modules-cleaner.sh}"
readonly SCRIPT_VERSION="1.0.1"

# Source dependencies if executed directly from src/ during development
if ! declare -f human_size >/dev/null 2>&1; then
    _SRC_LIB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../_lib" 2>/dev/null && pwd -P)"
    if [[ -n "$_SRC_LIB_DIR" && -d "$_SRC_LIB_DIR" ]]; then
        # shellcheck source=/dev/null
        [[ -f "$_SRC_LIB_DIR/colors.sh" ]] && source "$_SRC_LIB_DIR/colors.sh"
        # shellcheck source=/dev/null
        [[ -f "$_SRC_LIB_DIR/format.sh" ]] && source "$_SRC_LIB_DIR/format.sh"
        # shellcheck source=/dev/null
        [[ -f "$_SRC_LIB_DIR/picker.sh" ]] && source "$_SRC_LIB_DIR/picker.sh"
    fi
fi

# Paths of all node_modules directories found by the scan
NODE_MODULES=()

# CLI Options & Paths
LIST_FILE=""
SCAN_ROOT=""
SCAN_ROOT_ABS=""
MODE="interactive"
SORT_MODE="default"

# ------------------------------------------------------------------------------
# Cleanup & Traps
# ------------------------------------------------------------------------------

# Remove temporary files on script exit
cleanup() {
    if [[ -n "$LIST_FILE" && -e "$LIST_FILE" ]]; then
        rm -f -- "$LIST_FILE"
    fi
}

on_interrupt() {
    cleanup
    printf '%s\n' "${RESET:-}"
    exit 130
}

trap cleanup EXIT
trap on_interrupt INT TERM

# ------------------------------------------------------------------------------
# Usage & Help Documentation
# ------------------------------------------------------------------------------

usage() {
    cat <<EOF
Usage:
  $SCRIPT_NAME [OPTIONS] SCAN_ROOT

Options:
  -h, --help            Show this help message and exit.
  -v, --version         Show the script version and exit.
  -l, --list, --dry-run List discovered node_modules without interactive deletion.
  -s, --sort <MODE>     Sort results by size, name, or default (default: default).

Arguments:
  SCAN_ROOT             Existing directory to scan recursively. It may contain one
                        or more projects, but must not itself be node_modules.

Description:
  Find node_modules directories below SCAN_ROOT, show a size summary,
  and open an interactive selector so you can choose which ones to remove.

  When a node_modules directory is found, its contents are pruned from the
  scan. This means nested node_modules directories are intentionally ignored.

Workflow:
  1. Scan SCAN_ROOT and show every eligible node_modules directory.
  2. Select one or more directories in the interactive selector.
  3. Review the selected paths and type DELETE to confirm permanent deletion.

Requirements:
  Bash, standard Unix utilities (find, rm, du, mktemp, awk, sort, basename,
  and dirname), and a TTY terminal for interactive mode. No Node.js or package
  manager is needed.

Examples:
  # Scan the current directory recursively.
  $SCRIPT_NAME .

  # Scan non-interactively and list disk space usage (dry-run).
  $SCRIPT_NAME --list "\$HOME/Projects"

  # Scan with initial sorting by largest size first.
  $SCRIPT_NAME --sort size "\$HOME/Projects"

  # Scan one project or a path containing spaces.
  $SCRIPT_NAME "\$HOME/Projects/my-app"
  $SCRIPT_NAME "\$HOME/Archived Projects"

Selector controls:
  Up/Down or j/k        Move between items.
  PgUp/PgDn             Move page by page.
  Space                 Toggle the current item.
  a                     Select all items currently visible.
  n                     Clear all selections currently visible.
  s                     Cycle sort mode (size -> name -> default).
  /                     Filter projects by keyword (Esc to clear).
  Enter                 Continue to the deletion review.
  q or Esc              Cancel and exit.

Safety behavior:
  - Running without arguments shows this help and makes no changes.
  - Only directories named exactly node_modules below SCAN_ROOT are eligible.
  - Symlinks are not followed during scanning and symlink targets are rejected.
  - Scanning stops at each node_modules directory; nested copies are ignored.
  - No deletion happens without interactive selection and an explicit DELETE.
  - The script refuses to run as root or through sudo.
  - SCAN_ROOT itself cannot be a node_modules directory.
  - The filesystem root (/) is rejected as SCAN_ROOT; choose a narrower path.
  - GNU rm --one-file-system is used when available to avoid crossing mount points.
  - Deletion is permanent; node_modules can be regenerated with your package
    manager (for example: npm install, pnpm install, yarn install, or bun install).

Version: $SCRIPT_VERSION
EOF
}

die() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

warn() {
    printf 'Warning: %s\n' "$*" >&2
}

# ------------------------------------------------------------------------------
# Argument Parsing
# ------------------------------------------------------------------------------

if (( $# == 0 )); then
    usage
    exit 0
fi

while (( $# > 0 )); do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        -v|--version)
            printf '%s %s\n' "$SCRIPT_NAME" "$SCRIPT_VERSION"
            exit 0
            ;;
        -l|--list|--dry-run)
            MODE="list"
            shift
            ;;
        -s|--sort)
            if (( $# < 2 )); then
                die "option '$1' requires a mode: size, name, or default"
            fi
            SORT_MODE="$2"
            shift 2
            ;;
        --sort=*)
            SORT_MODE="${1#*=}"
            shift
            ;;
        --)
            shift
            break
            ;;
        -*)
            die "unknown option: $1"
            ;;
        *)
            if [[ -n "$SCAN_ROOT" ]]; then
                die "unexpected extra argument: $1"
            fi
            SCAN_ROOT="$1"
            shift
            ;;
    esac
done

if [[ -z "$SCAN_ROOT" ]]; then
    usage
    exit 0
fi

case "$SORT_MODE" in
    size|name|default) ;;
    *)
        die "invalid sort mode '$SORT_MODE' (must be: size, name, or default)"
        ;;
esac

# ------------------------------------------------------------------------------
# Pre-Flight Safety Checks
# ------------------------------------------------------------------------------

# Root / Sudo Guard
if (( EUID == 0 )) || [[ -n "${SUDO_USER:-}" || -n "${SUDO_UID:-}" ]]; then
    die "for safety, this script must not be run as root or through sudo"
fi

# Directory verification
[[ -d "$SCAN_ROOT" ]] || die "scan root is not an existing directory: $(printable "$SCAN_ROOT")"

# Resolve absolute path safely without changing working directory
SCAN_ROOT_ABS=$(cd -- "$SCAN_ROOT" 2>/dev/null && pwd -P) || {
    die "cannot access scan root: $(printable "$SCAN_ROOT")"
}

# Prevent scanning a node_modules directory itself
if [[ "${SCAN_ROOT_ABS##*/}" == 'node_modules' ]]; then
    die "scan root cannot itself be a node_modules directory; use its project directory parent"
fi

# Prevent scanning system filesystem root
if [[ "$SCAN_ROOT_ABS" == "/" ]]; then
    die "refusing to scan the filesystem root (/); choose a narrower project directory"
fi

# Ensure required core utilities are available
for required_command in find rm du mktemp awk sort basename dirname; do
    command -v "$required_command" >/dev/null 2>&1 || \
        die "command '$required_command' was not found"
done

# Check mount-point boundary support in rm
RM_OPTIONS=()
if command -v grep >/dev/null 2>&1 && rm --help 2>&1 | grep -q -- '--one-file-system'; then
    RM_OPTIONS+=(--one-file-system)
fi

# Interactive mode requires a valid TTY
if [[ "$MODE" == "interactive" ]]; then
    [[ -t 0 && -t 1 ]] || die "the interactive selector requires stdin and stdout to be a TTY"
fi

# ------------------------------------------------------------------------------
# Filesystem Scanning
# ------------------------------------------------------------------------------

LIST_FILE=$(mktemp "${TMPDIR:-/tmp}/node-modules-cleaner.XXXXXX") || {
    die "failed to create a temporary file for scan results"
}

printf 'Scanning recursively from: %s\n' "$(printable "$SCAN_ROOT_ABS")"
printf 'Rule: each node_modules directory is pruned from the scan;\n'
printf '      node_modules directories inside it will not be scanned.\n\n'

# -P prevents following symlinks.
# -prune avoids descending into nested node_modules.
# -print0 separates filenames with NUL characters for safe special character handling.
if ! find -P "$SCAN_ROOT_ABS" -type d -name node_modules -prune -print0 >"$LIST_FILE"; then
    die "scan failed or a directory could not be read; nothing was deleted"
fi

while IFS= read -r -d '' path; do
    NODE_MODULES+=("$path")
done <"$LIST_FILE"

if (( ${#NODE_MODULES[@]} == 0 )); then
    printf 'No node_modules directories found below %s.\n' "$(printable "$SCAN_ROOT_ABS")"
    exit 0
fi

printf 'Found %d eligible node_modules directories. Calculating sizes...\n\n' "${#NODE_MODULES[@]}"

for path in "${NODE_MODULES[@]}"; do
    picker_add "${path%/*}" "$(human_size "$path")" "$(kb_size "$path")" "$path"
done
picker_sort "$SORT_MODE"

# ------------------------------------------------------------------------------
# Summary Table Display (CLI Table or Non-Interactive Exit)
# ------------------------------------------------------------------------------

printf '%-5s %-10s %s\n' 'No.' 'Size' 'Project directory'
printf '%-5s %-10s %s\n' '----' '----------' '------------------'
for ((i = 0; i < ${#PICKER_LABELS[@]}; i++)); do
    printf '%-5d %-10s %s\n' "$((i + 1))" "${PICKER_SIZES[i]}" "$(printable "${PICKER_LABELS[i]}")"
done
printf '\nEstimated space that can be freed: %s\n' "$(total_size "${NODE_MODULES[@]}")"

# Non-interactive list / dry-run mode completes here
if [[ "$MODE" == "list" ]]; then
    exit 0
fi

# ------------------------------------------------------------------------------
# Interactive Selection
# ------------------------------------------------------------------------------

if ! picker_run 'Select node_modules directories to remove' \
    "Scan root: $(printable "$SCAN_ROOT_ABS")"; then
    clear_screen
    printf 'Cancelled. Nothing was deleted.\n'
    exit 0
fi

clear_screen

# ------------------------------------------------------------------------------
# Deletion Confirmation Review
# ------------------------------------------------------------------------------

SELECTED_PATHS=()
SELECTED_SIZES=()
for ((i = 0; i < ${#PICKER_VALUES[@]}; i++)); do
    if (( PICKER_SELECTED[i] == 1 )); then
        SELECTED_PATHS+=("${PICKER_VALUES[i]}")
        SELECTED_SIZES+=("${PICKER_SIZES[i]}")
    fi
done

if (( ${#SELECTED_PATHS[@]} == 0 )); then
    printf 'No items selected. Nothing was deleted.\n'
    exit 0
fi

printf '%sDeletion review%s\n\n' "$BOLD" "$RESET"
for ((i = 0; i < ${#SELECTED_PATHS[@]}; i++)); do
    printf '  [%s] %s\n' "${SELECTED_SIZES[i]}" "$(printable "${SELECTED_PATHS[i]}")"
done

printf '\nTotal: %d directories, approximately %s\n' \
    "${#SELECTED_PATHS[@]}" "$(total_size "${SELECTED_PATHS[@]}")"
printf '\nThe directories above will be permanently deleted.\n'
printf 'Type exactly %sDELETE%s and press Enter to continue: ' "$BOLD" "$RESET"

confirmation=''
IFS= read -r confirmation || confirmation=''
if [[ "$confirmation" != 'DELETE' ]]; then
    printf '\nCancelled. Nothing was deleted.\n'
    exit 0
fi

# ------------------------------------------------------------------------------
# Pre-Deletion Re-Validation (TOCTOU Defense)
# ------------------------------------------------------------------------------

printf '\nRe-validating targets before deletion...\n'

is_below_scan_root() {
    local candidate=$1

    if [[ "$SCAN_ROOT_ABS" == "/" ]]; then
        [[ "$candidate" == /* && "$candidate" != "/" ]]
    else
        [[ "$candidate" == "$SCAN_ROOT_ABS"/* ]]
    fi
}

for path in "${SELECTED_PATHS[@]}"; do
    is_below_scan_root "$path" || die "target is outside the scan root; aborting: $(printable "$path")"

    [[ "$(basename -- "$path")" == 'node_modules' ]] || \
        die "target name is invalid; aborting: $(printable "$path")"
    [[ -d "$path" && ! -L "$path" ]] || \
        die "target is not a regular directory or has changed; aborting: $(printable "$path")"
done

# ------------------------------------------------------------------------------
# Permanent Deletion Execution
# ------------------------------------------------------------------------------

removed=0
failed=0
total_to_remove=${#SELECTED_PATHS[@]}
for ((i = 0; i < total_to_remove; i++)); do
    path="${SELECTED_PATHS[i]}"
    printf '[%d/%d] Removing: %s\n' "$((i + 1))" "$total_to_remove" "$(printable "$path")"
    if rm -rf "${RM_OPTIONS[@]}" -- "$path"; then
        ((removed++))
    else
        printf 'Failed to remove: %s\n' "$(printable "$path")" >&2
        ((failed++))
    fi
done

printf '\nDone. Successfully removed: %d' "$removed"
if (( failed > 0 )); then
    printf ', failed: %d' "$failed"
fi
printf '.\n'

if (( failed > 0 )); then
    exit 1
fi
