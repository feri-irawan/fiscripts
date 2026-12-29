#!/usr/bin/env bash
# ==============================================================================
# package-cache-cleaner.sh
#
# Version: 1.0.0
# Runtime: Bash
# Platform: Linux (tested)
#
# Description:
#   Show how much disk space package manager caches use, largest first.
#   This version only reports sizes. It never deletes or changes anything.
#
# Safety Architecture:
#   - Read-only: only reads directory sizes.
#   - Never runs a package manager, because launchers such as Corepack can
#     download code. Locations come from environment variables and defaults.
# ==============================================================================

set -u
set -o pipefail

readonly SCRIPT_NAME="${SCRIPT_NAME_OVERRIDE:-package-cache-cleaner.sh}"
readonly SCRIPT_VERSION="1.0.0"

# Parallel arrays, one entry per cache found
CACHE_TOOLS=()
CACHE_PATHS=()
RESOLVED_PATHS=()   # CACHE_PATHS with symlinks resolved

# Directories already reported as not accessible, one per line
HIDDEN_DIRS=$'\n'

usage() {
    cat <<EOF
Usage:
  $SCRIPT_NAME [OPTIONS]

Options:
  -h, --help       Show this help message and exit.
  -v, --version    Show the script version and exit.

Description:
  Find the package caches of npm, pnpm, Yarn, Bun, pip, uv, Cargo, and Gradle
  for the current user and show their sizes, largest first.

  This version only reports sizes. It never deletes or changes anything.

How caches are found:
  Each tool's environment variables are checked first, then its default
  location. Package managers are never run, so a location that is set only in a
  config file, such as .npmrc, is not detected.

Requirements:
  Bash and standard Unix utilities (awk, dirname, du, sort).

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
        warn "cannot look inside $(display_path "$parent"), so caches there are not shown"
    fi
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

    # CDPATH could send cd elsewhere and make it print the directory.
    resolved=$(CDPATH='' cd -- "$path" >/dev/null 2>&1 && pwd -P) || resolved=$path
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
    add_cache 'Yarn' "${YARN_GLOBAL_FOLDER:-$berry_home}/cache"
    add_cache 'Bun' "${BUN_INSTALL_CACHE_DIR:-$bun_cache}"
    add_cache 'pip' "$(expand_home "${PIP_CACHE_DIR:-$cache_home/pip}")"
    add_cache 'uv' "${UV_CACHE_DIR:-$cache_home/uv}"
    add_cache 'Cargo' "$cargo_home/registry"
    add_cache 'Cargo' "$cargo_home/git"
    add_cache 'Gradle' "${GRADLE_USER_HOME:-$HOME/.gradle}/caches"
}

# Is the cache at this index inside another cache on the list?
is_nested() {
    local index=$1
    local other

    for ((other = 0; other < ${#RESOLVED_PATHS[@]}; other++)); do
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
        -*)
            die "unknown option: $1"
            ;;
        *)
            die "unexpected argument: $1"
            ;;
    esac
done

[[ -n "${HOME:-}" ]] || die "HOME is not set, so package caches cannot be located"

for required_command in awk dirname du sort; do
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
sort_input=''
for ((i = 0; i < count; i++)); do
    show_progress "Measuring ${CACHE_TOOLS[i]} ($((i + 1)) of $count)..."
    if ! size_kb=$(measure_kb "${RESOLVED_PATHS[i]}"); then
        show_progress ''
        warn "some files could not be read, so this size is incomplete: $(display_path "${CACHE_PATHS[i]}")"
    fi
    [[ "$size_kb" =~ ^[0-9]+$ ]] || size_kb=0
    if is_nested "$i"; then
        overlap=1
    else
        (( total_kb += size_kb ))
    fi
    sort_input+="$size_kb $i"$'\n'
done
show_progress ''

printf '%-5s %-10s %-9s %s\n' 'No.' 'Size' 'Tool' 'Location'
printf '%-5s %-10s %-9s %s\n' '----' '----------' '--------' '------------------'
row=0
while read -r size_kb i; do
    (( row += 1 ))
    printf '%-5d %-10s %-9s %s\n' "$row" "$(format_kb "$size_kb")" \
        "${CACHE_TOOLS[i]}" "$(display_path "${CACHE_PATHS[i]}")"
done < <(printf '%s' "$sort_input" | sort -k1,1nr -k2,2n)

printf '\nEstimated total: %s\n' "$(format_kb "$total_kb")"
if (( overlap )); then
    printf 'Some caches are inside others. The total counts them once.\n'
fi
printf 'Nothing was changed. This version only reports sizes.\n'
