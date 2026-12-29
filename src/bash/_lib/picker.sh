#!/usr/bin/env bash
# ==============================================================================
# src/bash/_lib/picker.sh
#
# Interactive terminal picker for lists of directories with sizes.
# Requires colors.sh and format.sh.
#
# Usage:
#   picker_add LABEL SIZE KB VALUE   # once per item
#   picker_sort size                 # optional: size, name, or default
#   if picker_run TITLE CONTEXT; then ...
#
# TITLE and CONTEXT are shown above the list and must be safe to display.
# picker_run fails when the user cancels.
#
# Afterwards, item i is selected when PICKER_SELECTED[i] is 1. All PICKER_*
# item arrays share the same order, which changes when the list is sorted.
# ==============================================================================

# BOLD, REVERSE, RESET, and CLR_YELLOW are set by colors.sh.
# shellcheck disable=SC2154

PICKER_SORT='default'

PICKER_LABELS=()     # text to show, filter, and sort by name
PICKER_SIZES=()      # human-readable sizes
PICKER_KB=()         # sizes in KB, for sorting
PICKER_VALUES=()     # what the item stands for, such as a path to delete
PICKER_ORDER=()      # position in which the item was added
PICKER_SELECTED=()   # 1 when selected, otherwise 0

_PICKER_TITLE=''
_PICKER_CONTEXT=''
_PICKER_FILTER=''
_PICKER_VISIBLE=()   # indexes of the items that match the filter
_PICKER_CURSOR=0

picker_add() {
    PICKER_ORDER+=("${#PICKER_LABELS[@]}")
    PICKER_LABELS+=("$1")
    PICKER_SIZES+=("$2")
    PICKER_KB+=("$3")
    PICKER_VALUES+=("$4")
    PICKER_SELECTED+=(0)
}

# Reorder all items by size, name, or default (the order they were added in).
picker_sort() {
    local count=${#PICKER_LABELS[@]}
    local i

    PICKER_SORT=$1
    if (( count <= 1 )); then
        return
    fi

    # Bash evaluates array indexes as code, so text from a directory name must
    # never be read back as one. Put the index first and keep one line per item.
    local sort_input=''
    local sort_key
    local sort_order='-k2,2n'
    for ((i = 0; i < count; i++)); do
        case "$PICKER_SORT" in
            size) sort_key="${PICKER_KB[i]}" ;;
            name) sort_key="${PICKER_LABELS[i]//[$'\t\n']/ }" ;;
            *)    sort_key="${PICKER_ORDER[i]}" ;;
        esac
        sort_input+="${i}"$'\t'"${sort_key}"$'\n'
    done
    case "$PICKER_SORT" in
        size) sort_order='-k2,2nr' ;;
        name) sort_order='-k2,2' ;;
    esac

    # Snapshot current arrays before reordering
    local prev_labels=("${PICKER_LABELS[@]}")
    local prev_sizes=("${PICKER_SIZES[@]}")
    local prev_kb=("${PICKER_KB[@]}")
    local prev_values=("${PICKER_VALUES[@]}")
    local prev_order=("${PICKER_ORDER[@]}")
    local prev_selected=("${PICKER_SELECTED[@]}")

    PICKER_LABELS=()
    PICKER_SIZES=()
    PICKER_KB=()
    PICKER_VALUES=()
    PICKER_ORDER=()
    PICKER_SELECTED=()

    while IFS=$'\t' read -r i _; do
        [[ "$i" =~ ^[0-9]+$ ]] || continue
        PICKER_LABELS+=("${prev_labels[i]}")
        PICKER_SIZES+=("${prev_sizes[i]}")
        PICKER_KB+=("${prev_kb[i]}")
        PICKER_VALUES+=("${prev_values[i]}")
        PICKER_ORDER+=("${prev_order[i]}")
        PICKER_SELECTED+=("${prev_selected[i]}")
    done < <(printf '%s' "$sort_input" | sort -t $'\t' "$sort_order" -k1,1n)
}

_picker_update_visible() {
    local count=${#PICKER_LABELS[@]}
    local i
    local prev_nocasematch

    _PICKER_VISIBLE=()
    prev_nocasematch=$(shopt -p nocasematch 2>/dev/null || true)
    shopt -s nocasematch 2>/dev/null || true

    for ((i = 0; i < count; i++)); do
        if [[ -z "$_PICKER_FILTER" || "${PICKER_LABELS[i]}" == *"$_PICKER_FILTER"* ]]; then
            _PICKER_VISIBLE+=("$i")
        fi
    done

    if [[ "$prev_nocasematch" == *"shopt -u"* ]]; then
        shopt -u nocasematch 2>/dev/null || true
    fi
}

_picker_selected_count() {
    local count=0
    local value

    for value in "${PICKER_SELECTED[@]}"; do
        if (( value == 1 )); then
            ((count++))
        fi
    done
    printf '%d' "$count"
}

_picker_page_size() {
    local lines
    lines=$(tput lines 2>/dev/null || echo 24)
    if ! [[ "$lines" =~ ^[0-9]+$ ]] || (( lines < 12 )); then
        lines=24
    fi
    local page_size=$(( lines - 9 ))
    if (( page_size < 5 )); then
        page_size=5
    elif (( page_size > 20 )); then
        page_size=20
    fi
    printf '%d' "$page_size"
}

_picker_render() {
    local cursor=$_PICKER_CURSOR
    local visible_count=${#_PICKER_VISIBLE[@]}
    local total_count=${#PICKER_LABELS[@]}
    local page_size
    page_size=$(_picker_page_size)

    local page=0
    local total_pages=1
    local start_idx=0
    local end_idx=0
    local v

    if (( visible_count > 0 )); then
        page=$(( cursor / page_size ))
        total_pages=$(( (visible_count + page_size - 1) / page_size ))
        start_idx=$(( page * page_size ))
        end_idx=$(( start_idx + page_size ))
        (( end_idx > visible_count )) && end_idx=$visible_count
    fi

    clear_screen
    printf '%s%s%s\n' "$BOLD" "$_PICKER_TITLE" "$RESET"
    printf '%s | Sort: %s (s: cycle)\n' "$_PICKER_CONTEXT" "$PICKER_SORT"

    if [[ -n "$_PICKER_FILTER" ]]; then
        printf 'Filter: "%s" (%d matching of %d total) [Press / to edit]\n' \
            "$_PICKER_FILTER" "$visible_count" "$total_count"
    fi

    if (( visible_count == 0 )); then
        printf 'Page 0/0\n\n'
        printf '  %s(No directories match current filter "%s")%s\n' "$CLR_YELLOW" "$_PICKER_FILTER" "$RESET"
    else
        printf 'Page %d/%d (showing items %d-%d of %d)\n\n' \
            "$((page + 1))" "$total_pages" "$((start_idx + 1))" "$end_idx" "$visible_count"

        for ((v = start_idx; v < end_idx; v++)); do
            local idx="${_PICKER_VISIBLE[v]}"
            local mark=' '
            if (( PICKER_SELECTED[idx] == 1 )); then
                mark='x'
            fi
            local line_prefix='  '
            if (( v == cursor )); then
                line_prefix='> '
                printf '%s' "$REVERSE"
            fi
            printf '%s[%s] %3d) %-10s %s%s\n' \
                "$line_prefix" "$mark" "$((idx + 1))" "${PICKER_SIZES[idx]}" \
                "$(printable "${PICKER_LABELS[idx]}")" "$RESET"
        done
    fi

    printf '\nSelected: %s/%s | ↑/↓ or j/k move | PgUp/PgDn page | Space toggle | a all | n none | / filter | s sort | Enter continue | q cancel\n' \
        "$(_picker_selected_count)" "$total_count"
}

_picker_prompt_filter() {
    printf '\nEnter filter query (leave empty to clear filter): '
    IFS= read -r _PICKER_FILTER || _PICKER_FILTER=''
    _picker_update_visible
}

# Sort by the next mode and keep the cursor on the same item.
_picker_cycle_sort() {
    local current=''
    local v

    if (( ${#_PICKER_VISIBLE[@]} > 0 )); then
        current="${PICKER_ORDER[_PICKER_VISIBLE[_PICKER_CURSOR]]}"
    fi
    case "$PICKER_SORT" in
        default) picker_sort size ;;
        size)    picker_sort name ;;
        *)       picker_sort default ;;
    esac
    _picker_update_visible
    for ((v = 0; v < ${#_PICKER_VISIBLE[@]}; v++)); do
        if [[ "${PICKER_ORDER[_PICKER_VISIBLE[v]]}" == "$current" ]]; then
            _PICKER_CURSOR=$v
            break
        fi
    done
}

_picker_loop() {
    local key key2 key3 page_size v
    local visible_count

    while :; do
        visible_count=${#_PICKER_VISIBLE[@]}
        if (( visible_count > 0 && _PICKER_CURSOR >= visible_count )); then
            _PICKER_CURSOR=$(( visible_count - 1 ))
        fi

        _picker_render

        if ! IFS= read -r -s -n 1 key; then
            printf '\n'
            return 2
        fi

        # Handle escape sequences (Arrows, Page Up/Down)
        if [[ "$key" == $'\033' ]]; then
            if IFS= read -r -s -n 1 -t 1 key2 && [[ "$key2" == '[' ]] && \
                IFS= read -r -s -n 1 -t 1 key3; then
                case "$key3" in
                    A|D) (( _PICKER_CURSOR > 0 )) && ((_PICKER_CURSOR--)) ;;
                    B|C) (( _PICKER_CURSOR < visible_count - 1 )) && ((_PICKER_CURSOR++)) ;;
                    5)
                        IFS= read -r -s -n 1 -t 1 _ || true
                        page_size=$(_picker_page_size)
                        if (( _PICKER_CURSOR - page_size >= 0 )); then
                            (( _PICKER_CURSOR -= page_size ))
                        else
                            _PICKER_CURSOR=0
                        fi
                        ;;
                    6)
                        IFS= read -r -s -n 1 -t 1 _ || true
                        page_size=$(_picker_page_size)
                        if (( _PICKER_CURSOR + page_size < visible_count )); then
                            (( _PICKER_CURSOR += page_size ))
                        else
                            (( visible_count > 0 )) && _PICKER_CURSOR=$(( visible_count - 1 ))
                        fi
                        ;;
                esac
            elif [[ -n "$_PICKER_FILTER" ]]; then
                # Standalone Esc clears an active filter first; otherwise it cancels.
                _PICKER_FILTER=''
                _picker_update_visible
                _PICKER_CURSOR=0
            else
                return 2
            fi
            continue
        fi

        case "$key" in
            '')
                return 0
                ;;
            ' ')
                if (( visible_count > 0 )); then
                    v="${_PICKER_VISIBLE[_PICKER_CURSOR]}"
                    PICKER_SELECTED[v]=$(( 1 - PICKER_SELECTED[v] ))
                fi
                ;;
            a|A)
                for v in ${_PICKER_VISIBLE[@]+"${_PICKER_VISIBLE[@]}"}; do
                    PICKER_SELECTED[v]=1
                done
                ;;
            n|N)
                for v in ${_PICKER_VISIBLE[@]+"${_PICKER_VISIBLE[@]}"}; do
                    PICKER_SELECTED[v]=0
                done
                ;;
            s|S)
                _picker_cycle_sort
                ;;
            '/')
                _picker_prompt_filter
                _PICKER_CURSOR=0
                ;;
            j|J)
                (( _PICKER_CURSOR < visible_count - 1 )) && ((_PICKER_CURSOR++))
                ;;
            k|K)
                (( _PICKER_CURSOR > 0 )) && ((_PICKER_CURSOR--))
                ;;
            q|Q)
                return 2
                ;;
        esac
    done
}

# Let the user pick items. Returns 0 to continue and 2 when cancelled.
picker_run() {
    local status=0

    _PICKER_TITLE=$1
    _PICKER_CONTEXT=$2
    _PICKER_FILTER=''
    _PICKER_CURSOR=0
    _picker_update_visible

    trap _picker_render WINCH 2>/dev/null || true
    _picker_loop || status=$?
    trap - WINCH 2>/dev/null || true
    return "$status"
}
