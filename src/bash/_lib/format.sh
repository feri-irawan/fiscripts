#!/usr/bin/env bash
# ==============================================================================
# src/bash/_lib/format.sh
#
# Filesystem formatting and size calculation utilities.
# Portable across Linux (GNU coreutils) and macOS/BSD systems.
#
# du prints the path after the size, so a path containing a newline produces
# extra lines. Only the first line for a path holds its size.
# ==============================================================================

# Calculate human-readable disk size of a given path.
human_size() {
    local target_path=$1
    local formatted_size

    formatted_size=$(du -sh -- "$target_path" 2>/dev/null | awk 'NR == 1 {print $1}')
    if [[ -n "$formatted_size" ]]; then
        printf '%s' "$formatted_size"
    else
        printf '%s' 'unknown'
    fi
}

# Calculate exact integer size in Kilobytes for sorting and arithmetic.
kb_size() {
    local target_path=$1
    local numeric_kb

    numeric_kb=$(du -sk -- "$target_path" 2>/dev/null | awk 'NR == 1 {print $1}')
    if [[ "$numeric_kb" =~ ^[0-9]+$ ]]; then
        printf '%s' "$numeric_kb"
    else
        printf '0'
    fi
}

# Sum and format total disk size from a list of paths portably without GNU du -c.
total_size() {
    if (( $# == 0 )); then
        printf '0 B'
        return
    fi

    local total_kb=0
    local current_kb
    local path
    local single_line_paths=()
    for path in "$@"; do
        if [[ "$path" == *$'\n'* ]]; then
            (( total_kb += $(kb_size "$path") ))
        else
            single_line_paths+=("$path")
        fi
    done

    # Measure these together, so du counts files they share only once.
    if (( ${#single_line_paths[@]} > 0 )); then
        while read -r current_kb _; do
            if [[ "$current_kb" =~ ^[0-9]+$ ]]; then
                (( total_kb += current_kb ))
            fi
        done < <(du -sk -- "${single_line_paths[@]}" 2>/dev/null)
    fi

    if (( total_kb >= 1048576 )); then
        awk -v kb="$total_kb" 'BEGIN { printf "%.1f GB", kb / 1048576 }'
    elif (( total_kb >= 1024 )); then
        awk -v kb="$total_kb" 'BEGIN { printf "%.1f MB", kb / 1024 }'
    else
        printf '%d KB' "$total_kb"
    fi
}

# Escape a path for display if it contains control characters. Otherwise a
# directory name could move the cursor or forge lines in the deletion review.
printable() {
    if [[ "$1" == *[[:cntrl:]]* ]]; then
        printf '%q' "$1"
    else
        printf '%s' "$1"
    fi
}
