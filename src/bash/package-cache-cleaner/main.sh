#!/usr/bin/env bash
# ==============================================================================
# package-cache-cleaner.sh
#
# Version: 1.1.0
# Runtime: Bash
# Platform: Linux (tested)
#
# Description:
#   Show how much disk space package manager caches use, and clean the ones the
#   user picks.
#
# Safety Architecture:
#   - Nothing is selected by default, and cleaning requires typing 'DELETE'.
#   - Cleaning as root or through sudo is not offered.
#   - A package manager only runs if the user picks its cache and confirms, never
#     while reporting. Launchers such as Corepack can download code, so commands
#     run outside any project and with Corepack downloads turned off.
#   - For tools without a usable command, only entries recognized as part of
#     that tool's cache are deleted. Anything else in the folder is kept.
#   - uv and Bun delete their whole cache folder, so it is only cleaned if
#     everything in it is recognized and no project is known to link into it.
#   - Targets are validated again immediately before cleaning.
# ==============================================================================

set -u
set -o pipefail

readonly SCRIPT_NAME="${SCRIPT_NAME_OVERRIDE:-package-cache-cleaner.sh}"
readonly SCRIPT_VERSION="1.1.0"

# Source dependencies if executed directly from src/ during development
if ! declare -f picker_run >/dev/null 2>&1; then
    _SRC_LIB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../_lib" 2>/dev/null && pwd -P)"
    for _lib in colors format picker; do
        # shellcheck source=/dev/null
        [[ -f "$_SRC_LIB_DIR/$_lib.sh" ]] && source "$_SRC_LIB_DIR/$_lib.sh"
    done
fi

# Parallel arrays, one entry per cache found
CACHE_TOOLS=()
CACHE_PATHS=()
RESOLVED_PATHS=()   # CACHE_PATHS with symlinks resolved
CACHE_KB=()

# Warnings from the report, shown again because the picker clears the screen
NOTES=()

LIST_ONLY=0

# Directories already reported as not accessible, one per line
HIDDEN_DIRS=$'\n'

usage() {
    cat <<EOF
Usage:
  $SCRIPT_NAME [OPTIONS]

Options:
  -h, --help       Show this help message and exit.
  -v, --version    Show the script version and exit.
  -l, --list       Only show the report. Never offer to clean anything.

Description:
  Find the package caches of npm, pnpm, Yarn, Bun, pip, uv, Cargo, and Gradle
  for the current user and show their sizes, largest first. Then pick which
  ones to clean.

  Without a terminal, for example in a pipe or a cron job, only the report is
  shown.

Workflow:
  1. Review the report.
  2. Select one or more caches. Nothing is selected at the start.
  3. Review what will be done to each cache and type DELETE to confirm.

How caches are cleaned:
  npm, pnpm, Bun, pip, and uv are cleaned with their own commands, so the tool
  must be installed. For Yarn, Cargo, and Gradle, only entries recognized as
  part of the cache are deleted. pnpm removes only packages that no project
  uses, because projects and global packages can link into its store.
  A cache that cannot be cleaned safely is skipped, and the reason is shown.

How caches are found:
  Each tool's environment variables are checked first, then its default
  location. Package managers are not run to find caches, so a location that is
  set only in a config file, such as .npmrc, is not detected.

Safety behavior:
  - Cleaning is permanent. Packages are downloaded again when needed.
  - Close running installs and builds first.
  - Cleaning is not offered to root or through sudo.

Requirements:
  Bash and standard Unix utilities (awk, dirname, du, mkdir, mktemp, rm, sort).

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

# Warn, and remember the text for the picker.
note() {
    NOTES+=("$(printable "$1")")
    warn "$(printable "$1")"
}

# Shorten paths inside the home directory for display.
display_path() {
    if [[ "$1" == "$HOME"/* ]]; then
        printf '%s/%s' '~' "${1#"$HOME"/}"
    else
        printf '%s' "$1"
    fi
}

# npm, pnpm, and pip expand a leading ~/ in their own settings. Others do not.
expand_home() {
    if [[ "$1" == \~/* ]]; then
        printf '%s/%s' "$HOME" "${1#\~/}"
    else
        printf '%s' "$1"
    fi
}

# Warn once when a directory's permissions hide whether a cache exists.
warn_if_hidden() {
    local parent=$1

    while [[ ! -e "$parent" && "$parent" != / && "$parent" != . ]]; do
        parent=$(dirname -- "$parent")
    done
    if [[ -d "$parent" && ! -x "$parent" && "$HIDDEN_DIRS" != *$'\n'"$parent"$'\n'* ]]; then
        HIDDEN_DIRS+="$parent"$'\n'
        note "cannot look inside $(display_path "$parent"), so caches there are not shown"
    fi
}

# CDPATH could send cd elsewhere and make it print the directory.
resolve_dir() {
    CDPATH='' cd -- "$1" >/dev/null 2>&1 && pwd -P
}

# Remember a cache if its directory exists and is not already on the list.
add_cache() {
    local tool=$1
    local path=$2
    local resolved known

    if [[ ! -d "$path" ]]; then
        warn_if_hidden "$path"
        return
    fi

    resolved=$(resolve_dir "$path") || resolved=$path
    for ((known = 0; known < ${#RESOLVED_PATHS[@]}; known++)); do
        [[ "${RESOLVED_PATHS[known]}" == "$resolved" ]] && return
    done
    CACHE_TOOLS+=("$tool")
    CACHE_PATHS+=("$path")
    RESOLVED_PATHS+=("$resolved")
}

find_caches() {
    local cache_home="${XDG_CACHE_HOME:-$HOME/.cache}"
    local data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
    local npm_cache="${npm_config_cache:-${NPM_CONFIG_CACHE:-$HOME/.npm}}"
    local pnpm_store="${pnpm_config_store_dir:-${PNPM_CONFIG_STORE_DIR:-}}"
    local old_pnpm_store="${npm_config_store_dir:-${NPM_CONFIG_STORE_DIR:-}}"
    local berry_home="$HOME/.yarn/berry"
    local bun_cache="${XDG_CACHE_HOME:-$HOME}/.bun/install/cache"
    local cargo_home="${CARGO_HOME:-$HOME/.cargo}"

    if [[ -n "${XDG_DATA_HOME:-}" ]]; then
        berry_home="$XDG_DATA_HOME/yarn/berry"
    fi
    if [[ -n "${BUN_INSTALL:-}" ]]; then
        bun_cache="$BUN_INSTALL/install/cache"
    fi

    add_cache 'npm' "$(expand_home "$npm_cache")/_cacache"
    if [[ -n "$pnpm_store" ]]; then
        add_cache 'pnpm' "$(expand_home "$pnpm_store")"
    else
        # Only older pnpm versions read npm_config_*, so check the default too.
        if [[ -n "$old_pnpm_store" ]]; then
            add_cache 'pnpm' "$(expand_home "$old_pnpm_store")"
        fi
        add_cache 'pnpm' "${PNPM_HOME:-$data_home/pnpm}/store"
    fi
    # Yarn 1 and Yarn 2+ use different locations. Yarn 2+ keeps its global
    # cache even when YARN_CACHE_FOLDER is set.
    add_cache 'Yarn' "${YARN_CACHE_FOLDER:-$cache_home/yarn}"
    add_cache 'Yarn 2+' "${YARN_GLOBAL_FOLDER:-$berry_home}/cache"
    add_cache 'Bun' "${BUN_INSTALL_CACHE_DIR:-$bun_cache}"
    add_cache 'pip' "$(expand_home "${PIP_CACHE_DIR:-$cache_home/pip}")"
    add_cache 'uv' "${UV_CACHE_DIR:-$cache_home/uv}"
    add_cache 'Cargo' "$cargo_home/registry"
    add_cache 'Cargo' "$cargo_home/git"
    add_cache 'Gradle' "${GRADLE_USER_HOME:-$HOME/.gradle}/caches"
}

# is_nested INDEX OTHER...: is the cache at INDEX inside one of the others?
is_nested() {
    local index=$1
    local other

    shift
    for other in "$@"; do
        [[ "${RESOLVED_PATHS[index]}" == "${RESOLVED_PATHS[other]}"/* ]] && return 0
    done
    return 1
}

# Large caches can take a while, so show progress when stderr is a terminal.
show_progress() {
    if [[ -t 2 ]]; then
        printf '\r\033[K%s' "$1" >&2
    fi
}

# Print the size of a directory in KB. Fails if some of it could not be read.
# Needs a resolved path: du reports the size of a symlink, not of its target.
measure_kb() {
    du -sk -- "$1" 2>/dev/null | awk '{ print $1 }'
}

format_kb() {
    awk -v size="$1" 'BEGIN {
        split("K M G T", units, " ")
        unit = 1
        while (size >= 1024 && unit < 4) { size /= 1024; unit++ }
        printf (unit > 1 && size < 10 ? "%.1f%s" : "%.0f%s"), size, units[unit]
    }'
}

# ------------------------------------------------------------------------------
# Cleaning
# ------------------------------------------------------------------------------

# has_child DIRECTORY PATTERN: does any entry of the directory match?
has_child() {
    local child

    # shellcheck disable=SC2231  # the pattern must expand
    for child in "$1"/$2; do
        [[ -e "$child" || -L "$child" ]] && return 0
    done
    return 1
}

# Is this entry of a cache folder part of the given tool's cache?
is_cache_entry() {
    local tool=$1
    local entry=$2
    local name=${entry##*/}
    local yarn_zip='-[0-9a-f]{10}-[^-]+\.zip$'
    local uv_bucket='^(archive|binaries|builds|built-wheels|environments|flat-index|git|interpreter|osv|python|sdists|simple|wheels)-v[0-9]+$'

    case "$tool" in
        npm)
            [[ "$name" == content-v[0-9]* || "$name" == index-v[0-9]* ]]
            ;;
        Yarn*)
            # YARN_CACHE_FOLDER is used by Yarn 1 and by Yarn 2+. A folder like
            # "v2" is only a Yarn 1 cache if it holds packages.
            [[ "$name" =~ $yarn_zip ]] ||
                { [[ "$tool" == Yarn && "$name" == v[0-9]* ]] && has_child "$entry" 'npm-*'; }
            ;;
        Bun)
            # "@t@" holds compiled files, and clean_problem checks "links". Other
            # folders list the cached versions of one package, or of one scope.
            [[ "$name" == *@@@[0-9]* || "$name" == *.npm || "$name" == @G@* ||
                "$name" == @t@ || "$name" == links ]] ||
                has_child "$entry" '*@@@[0-9]*' ||
                { [[ "$name" == @* ]] && has_child "$entry" '*/*@@@[0-9]*'; }
            ;;
        uv)
            [[ "$name" =~ $uv_bucket ]]
            ;;
        Cargo)
            [[ "$name" == index || "$name" == cache || "$name" == src ||
                "$name" == db || "$name" == checkouts ]]
            ;;
        Gradle)
            [[ "$name" == [0-9]*.[0-9]* || "$name" == build-cache-[0-9]* ||
                "$name" == jars-[0-9]* || "$name" == journal-[0-9]* ||
                "$name" == modules-[0-9]* || "$name" == transforms-[0-9]* ]]
            ;;
        *)
            return 1
            ;;
    esac
}

# Sort the contents of a cache folder into:
#   CACHE_ENTRIES   entries that belong to the tool's cache
#   LINKED_ENTRY    name of one that is a symlink: deleting it frees nothing
#   FOREIGN_ENTRY   name of something else that is in the folder
find_entries() {
    local tool=$1
    local path=$2
    local entry name

    CACHE_ENTRIES=()
    LINKED_ENTRY=''
    FOREIGN_ENTRY=''
    for entry in "$path"/* "$path"/.[!.]* "$path"/..?*; do
        [[ -e "$entry" || -L "$entry" ]] || continue
        name=${entry##*/}
        if is_cache_entry "$tool" "$entry"; then
            if [[ -L "$entry" ]]; then
                LINKED_ENTRY=$name
            else
                CACHE_ENTRIES+=("$entry")
            fi
        elif [[ "$name" != CACHEDIR.TAG && "$name" != .gitignore &&
            "$name" != .lock && "$name" != .tmp* ]]; then
            FOREIGN_ENTRY=$name
        fi
    done
}

# Set CLEAN_COMMAND to the tool's own command, or leave it empty if the cache
# has to be cleaned by deleting its entries.
find_command() {
    local tool=$1
    local path=$2
    local pip_name='pip3'

    command -v pip3 >/dev/null 2>&1 || pip_name='pip'
    case "$tool" in
        npm)  CLEAN_COMMAND=(npm cache clean --force --cache "${path%/*}") ;;
        pnpm) CLEAN_COMMAND=(pnpm store prune --store-dir "$path") ;;
        Bun)  CLEAN_COMMAND=(bun pm cache rm) ;;
        pip)  CLEAN_COMMAND=("$pip_name" cache purge --cache-dir "$path") ;;
        uv)   CLEAN_COMMAND=(uv cache clean --no-config --offline --cache-dir "$path") ;;
        *)    CLEAN_COMMAND=() ;;
    esac
}

# clean_problem INDEX: print why a cache cannot be cleaned safely, if it cannot.
clean_problem() {
    local tool=${CACHE_TOOLS[$1]}
    local path=${RESOLVED_PATHS[$1]}
    local home

    home=$(resolve_dir "$HOME") || home=$HOME
    if [[ "$path" == / || "$home/" == "$path"/* ]]; then
        printf 'this folder contains your home directory'
        return
    fi
    if [[ ! -r "$path" || ! -w "$path" || ! -x "$path" ]]; then
        printf 'you do not have permission to clean this folder'
        return
    fi

    find_command "$tool" "$path"
    if (( ${#CLEAN_COMMAND[@]} > 0 )) && ! command -v "${CLEAN_COMMAND[0]}" >/dev/null 2>&1; then
        printf '%s is not installed' "$tool"
        return
    fi
    if [[ "$tool" == pnpm || "$tool" == pip ]]; then
        return   # their commands only remove their own files
    fi
    if [[ "$tool" == npm && "${path##*/}" != _cacache ]]; then
        # npm looks for this name, so it would only remove the link.
        printf 'npm cannot clean a _cacache folder that links to another name'
        return
    fi

    if [[ "$tool" == Bun ]] && has_child "$path/links" '*@*-*'; then
        printf 'projects that use the global store of Bun link into this folder and would break'
        return
    fi
    if [[ "$tool" == uv && "${UV_LINK_MODE:-}" == symlink ]]; then
        printf 'UV_LINK_MODE is symlink, so installed environments link into this folder and would break'
        return
    fi

    find_entries "$tool" "$path"
    if [[ -n "$LINKED_ENTRY" ]] && (( ${#CLEAN_COMMAND[@]} > 0 || ${#CACHE_ENTRIES[@]} == 0 )); then
        printf '%s is a link, so its files would be left behind' "$(printable "$LINKED_ENTRY")"
    elif [[ "$tool" == npm ]]; then
        return   # the whole _cacache folder belongs to npm
    elif (( ${#CACHE_ENTRIES[@]} == 0 )); then
        printf 'nothing in this folder looks like a %s cache' "$tool"
    elif (( ${#CLEAN_COMMAND[@]} > 0 )) && [[ -n "$FOREIGN_ENTRY" ]]; then
        printf '%s would also delete files here that are not part of its cache, such as %s' \
            "$tool" "$(printable "$FOREIGN_ENTRY")"
    fi
}

# Print what cleaning does, one line per remark.
describe_cleaning() {
    local tool=$1
    local path=$2

    find_command "$tool" "$path"
    if (( ${#CLEAN_COMMAND[@]} > 0 )); then
        printf 'Run: %s\n' "$(printable "${CLEAN_COMMAND[*]}")"
    else
        printf 'Delete the cached files in this folder.\n'
        find_entries "$tool" "$path"
        if [[ -n "$LINKED_ENTRY" ]]; then
            printf 'Keeps entries that are links, such as %s.\n' "$(printable "$LINKED_ENTRY")"
        fi
    fi
    case "$tool" in
        pnpm)
            printf 'Removes only packages that no project uses, so it can free much less.\n'
            ;;
        Bun)
            printf 'Also removes packages cached by bunx.\n'
            ;;
        uv)
            printf 'Also removes project environments that uv keeps here. uv recreates them.\n'
            printf 'Breaks environments that were installed with the symlink link mode.\n'
            ;;
        Yarn*)
            if [[ "${CACHE_ENTRIES[0]:-}" == *.zip ]]; then
                printf "Plug'n'Play projects load packages from here. Run yarn install in them after.\\n"
            fi
            ;;
    esac
}

# Run a package manager outside any project, without prompts or side downloads.
run_command() {
    local path=$1
    local work_dir=/
    local status=0
    local temp_dir=''

    if [[ "${CLEAN_COMMAND[0]}" == bun ]]; then
        # Bun refuses to clean its cache outside a project.
        temp_dir=$(mktemp -d "${TMPDIR:-/tmp}/package-cache-cleaner.XXXXXX") || return 1
        printf '{}\n' >"$temp_dir/package.json"
        work_dir=$temp_dir
    fi
    (
        cd -- "$work_dir" || exit 1
        # These make uv ignore the cache folder it is given.
        unset UV_NO_CACHE UV_CONFIG_FILE
        export COREPACK_ENABLE_NETWORK=0
        export BUN_INSTALL_CACHE_DIR="$path"
        export npm_config_update_notifier=false
        export pnpm_config_update_notifier=false
        export PIP_DISABLE_PIP_VERSION_CHECK=1
        "${CLEAN_COMMAND[@]}" </dev/null
    ) || status=$?
    if [[ -n "$temp_dir" ]]; then
        rm -f -- "$temp_dir/package.json"
        rmdir -- "$temp_dir" 2>/dev/null || true
    fi
    return "$status"
}

# clean_cache INDEX
clean_cache() {
    local tool=${CACHE_TOOLS[$1]}
    local path=${RESOLVED_PATHS[$1]}
    local status=0
    local start

    find_command "$tool" "$path"
    if (( ${#CLEAN_COMMAND[@]} > 0 )); then
        run_command "$path" || status=$?
        # npm and Bun delete the folder itself. If a link leads to it, put it
        # back: npm fails on a link to nothing.
        if [[ ! -d "$path" && "${CACHE_PATHS[$1]}" != "$path" ]]; then
            mkdir -- "$path" || return 1
        fi
        # Do not trust the exit status alone where the result is easy to check.
        if (( status == 0 )) && [[ "$tool" == npm || "$tool" == Bun || "$tool" == uv ]]; then
            find_entries "$tool" "$path"
            (( ${#CACHE_ENTRIES[@]} == 0 )) || return 1
        fi
        return "$status"
    fi

    # Delete in groups, because a cache can hold more files than fit in one call.
    find_entries "$tool" "$path"
    for ((start = 0; start < ${#CACHE_ENTRIES[@]}; start += 500)); do
        rm -rf ${RM_OPTIONS[@]+"${RM_OPTIONS[@]}"} -- "${CACHE_ENTRIES[@]:start:500}" || return 1
    done
}

# ------------------------------------------------------------------------------
# Argument Parsing
# ------------------------------------------------------------------------------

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
        -l|--list)
            LIST_ONLY=1
            shift
            ;;
        -*)
            die "unknown option: $1"
            ;;
        *)
            die "unexpected argument: $1"
            ;;
    esac
done

[[ -n "${HOME:-}" ]] || die "HOME is not set, so package caches cannot be located"

for required_command in awk dirname du mkdir mktemp rm sort; do
    command -v "$required_command" >/dev/null 2>&1 || \
        die "command '$required_command' was not found"
done

# ------------------------------------------------------------------------------
# Report
# ------------------------------------------------------------------------------

find_caches
count=${#CACHE_PATHS[@]}

if (( count == 0 )); then
    printf 'No package caches found.\n'
    exit 0
fi

if (( count == 1 )); then
    printf 'Found 1 package cache. Calculating its size...\n\n'
else
    printf 'Found %d package caches. Calculating sizes...\n\n' "$count"
fi

total_kb=0
overlap=0
for ((i = 0; i < count; i++)); do
    show_progress "Measuring ${CACHE_TOOLS[i]} ($((i + 1)) of $count)..."
    if ! size_kb=$(measure_kb "${RESOLVED_PATHS[i]}"); then
        show_progress ''
        note "some files could not be read, so this size is incomplete: $(display_path "${CACHE_PATHS[i]}")"
    fi
    [[ "$size_kb" =~ ^[0-9]+$ ]] || size_kb=0
    if is_nested "$i" "${!RESOLVED_PATHS[@]}"; then
        overlap=1
    else
        (( total_kb += size_kb ))
    fi
    CACHE_KB+=("$size_kb")
    label=$(printf '%-9s %s' "${CACHE_TOOLS[i]}" "$(display_path "${CACHE_PATHS[i]}")")
    picker_add "$label" "$(format_kb "$size_kb")" "$size_kb" "$i"
done
show_progress ''

print_report() {
    local row

    printf '%-5s %-10s %-9s %s\n' 'No.' 'Size' 'Tool' 'Location'
    printf '%-5s %-10s %-9s %s\n' '----' '----------' '--------' '------------------'
    picker_sort size
    for ((row = 0; row < count; row++)); do
        printf '%-5d %-10s %s\n' "$((row + 1))" "${PICKER_SIZES[row]}" "$(printable "${PICKER_LABELS[row]}")"
    done
    printf '\nEstimated total: %s\n' "$(format_kb "$total_kb")"
    if (( overlap )); then
        printf 'Some caches are inside others. The total counts them once.\n'
    fi
}

print_report

if (( LIST_ONLY )) || [[ ! -t 0 || ! -t 1 ]]; then
    printf 'Nothing was changed.\n'
    exit 0
fi
if (( EUID == 0 )) || [[ -n "${SUDO_USER:-}" || -n "${SUDO_UID:-}" ]]; then
    printf 'Nothing was changed. For safety, cleaning is not offered to root or through sudo.\n'
    exit 0
fi

# ------------------------------------------------------------------------------
# Selection and Review
# ------------------------------------------------------------------------------

# The picker cleared the report from the screen, so show it again and stop.
stop_after_picker() {
    local text

    print_report
    for text in ${NOTES[@]+"${NOTES[@]}"}; do
        printf 'Warning: %s\n' "$text"
    done
    printf '\n%s\n' "$1"
    exit 0
}

trap 'printf "%s\n" "$RESET"; exit 130' INT TERM

context=''
for text in ${NOTES[@]+"${NOTES[@]}"}; do
    context+="Warning: $text"$'\n'
done
context+="Caches found: $count | Estimated total: $(format_kb "$total_kb")"

picked=1
picker_run 'Select package caches to clean' "$context" || picked=0
clear_screen
(( picked )) || stop_after_picker 'Cancelled. Nothing was changed.'

TARGETS=()   # indexes into the CACHE_* arrays
SKIPPED=()
SKIP_REASONS=()
for ((row = 0; row < count; row++)); do
    (( PICKER_SELECTED[row] == 1 )) || continue
    i=${PICKER_VALUES[row]}
    problem=$(clean_problem "$i")
    if [[ -n "$problem" ]]; then
        SKIPPED+=("$i")
        SKIP_REASONS+=("$problem")
    else
        TARGETS+=("$i")
    fi
done

if (( ${#TARGETS[@]} + ${#SKIPPED[@]} == 0 )); then
    stop_after_picker 'No caches selected. Nothing was changed.'
fi

if (( ${#SKIPPED[@]} > 0 )); then
    printf '%sCannot be cleaned, will be skipped%s\n\n' "$BOLD" "$RESET"
    for ((row = 0; row < ${#SKIPPED[@]}; row++)); do
        i=${SKIPPED[row]}
        printf '  %s: %s\n      Reason: %s\n' "${CACHE_TOOLS[i]}" \
            "$(printable "$(display_path "${CACHE_PATHS[i]}")")" \
            "${SKIP_REASONS[row]}"
    done
    printf '\n'
fi
if (( ${#TARGETS[@]} == 0 )); then
    printf 'Nothing was changed.\n'
    exit 0
fi

printf '%sCleaning review%s\n\n' "$BOLD" "$RESET"
for i in "${TARGETS[@]}"; do
    printf '  [%s] %s: %s\n' "$(format_kb "${CACHE_KB[i]}")" "${CACHE_TOOLS[i]}" \
        "$(printable "$(display_path "${CACHE_PATHS[i]}")")"
    if [[ "${CACHE_PATHS[i]}" != "${RESOLVED_PATHS[i]}" ]]; then
        printf '      Real location: %s\n' "$(printable "${RESOLVED_PATHS[i]}")"
    fi
    while IFS= read -r line; do
        printf '      %s\n' "$line"
    done < <(describe_cleaning "${CACHE_TOOLS[i]}" "${RESOLVED_PATHS[i]}")
done
printf '\nClose running installs and builds first. This cannot be undone, but packages\n'
printf 'are downloaded again when needed.\n'
printf 'Type exactly %sDELETE%s and press Enter to continue: ' "$BOLD" "$RESET"

confirmation=''
IFS= read -r confirmation || confirmation=''
if [[ "$confirmation" != 'DELETE' ]]; then
    printf '\nCancelled. Nothing was changed.\n'
    exit 0
fi

# ------------------------------------------------------------------------------
# Validation and Cleaning
# ------------------------------------------------------------------------------

# The user may have taken a while to confirm, so check every target again.
for i in "${TARGETS[@]}"; do
    if [[ "$(resolve_dir "${CACHE_PATHS[i]}")" != "${RESOLVED_PATHS[i]}" ||
        -n "$(clean_problem "$i")" ]]; then
        die "cache has changed, nothing was cleaned: $(printable "${CACHE_PATHS[i]}")"
    fi
done

RM_OPTIONS=()
if rm --help 2>&1 | awk '/--one-file-system/ { found = 1 } END { exit !found }'; then
    RM_OPTIONS+=(--one-file-system)
fi

freed_kb=0
failed=0
step=0
for i in "${TARGETS[@]}"; do
    (( step += 1 ))
    printf '\n[%d/%d] Cleaning %s: %s\n' "$step" "${#TARGETS[@]}" "${CACHE_TOOLS[i]}" \
        "$(printable "$(display_path "${CACHE_PATHS[i]}")")"
    if ! clean_cache "$i"; then
        warn "cleaning ${CACHE_TOOLS[i]} failed or was incomplete"
        (( failed += 1 ))
    fi
    if ! is_nested "$i" "${TARGETS[@]}"; then
        left_kb=$(measure_kb "${RESOLVED_PATHS[i]}") || true
        [[ "$left_kb" =~ ^[0-9]+$ ]] || left_kb=0
        (( left_kb < CACHE_KB[i] )) && (( freed_kb += CACHE_KB[i] - left_kb ))
    fi
done

printf '\nDone. The cleaned caches are about %s smaller.\n' "$(format_kb "$freed_kb")"
if (( failed > 0 )); then
    printf 'Failed or incomplete: %d\n' "$failed" >&2
    exit 1
fi
