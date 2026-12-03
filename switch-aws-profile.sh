#!/usr/bin/env bash

# Interactive AWS SSO profile switcher with arrow key navigation
# Reads AWS SSO profiles from ~/.aws/config (or $AWS_CONFIG_FILE) and presents an interactive menu
# Triggers aws sso login and, once it succeeds, sets AWS_PROFILE in the current shell
#
# Designed to be sourced (see README) so AWS_PROFILE persists; it also works when executed.

# The helpers below read menu state that sap_main declares `local` (bash dynamic scope).
# shellcheck disable=SC2154

# --- Helpers (sourceable on their own with SAP_TESTING=1; see tests/) ---

sap_config_path() {
    printf '%s\n' "${AWS_CONFIG_FILE:-$HOME/.aws/config}"
}

# Reads config lines on stdin; prints the name of every "[profile NAME]" section.
sap_parse_profiles() {
    local line
    while IFS= read -r line || [[ -n $line ]]; do
        line="${line%$'\r'}"  # Strip carriage return
        if [[ $line =~ ^\[profile[[:space:]]+(.+)\][[:space:]]*$ ]]; then
            printf '%s\n' "${BASH_REMATCH[1]}"
        fi
    done
}

# Use GNU sort -V (natural/version sort) when available; fall back to -f (case-insensitive).
if sort -V /dev/null 2>/dev/null; then
    _sort_asc()  { sort -V;  }
    _sort_desc() { sort -Vr; }
else
    _sort_asc()  { sort -f;  }
    _sort_desc() { sort -fr; }
fi

# sap_visible_profiles SORT_MODE FILTER NAME...
# Applies a case-insensitive substring filter, then the sort mode (0=file order 1=A-Z 2=Z-A).
sap_visible_profiles() {
    local mode=$1 filter=$2 p
    shift 2
    local -a items=()
    for p in "$@"; do
        if [[ -z $filter || ${p,,} == *"${filter,,}"* ]]; then
            items+=("$p")
        fi
    done
    (( ${#items[@]} )) || return 0
    case $mode in
        1) printf '%s\n' "${items[@]}" | _sort_asc ;;
        2) printf '%s\n' "${items[@]}" | _sort_desc ;;
        *) printf '%s\n' "${items[@]}" ;;
    esac
}

# sap_wide_count STRING -> REPLY
# Extra terminal columns STRING occupies beyond its character count: emoji render 2 columns wide
# but count as 1 char. Needs a UTF-8 locale (same rule as the PowerShell version).
sap_wide_count() {
    local s=$1 i ch cp
    REPLY=0
    for ((i=0; i<${#s}; i++)); do
        ch=${s:i:1}
        printf -v cp '%d' "'$ch"
        if (( cp < 128 )); then continue; fi
        case $cp in
            # U+231A U+231B U+2705 U+274C U+274E U+2728 U+2B50 U+2B55
            8986|8987|9989|10060|10062|10024|11088|11093) REPLY=$(( REPLY + 1 )) ;;
            *) if (( cp >= 0x1F300 )); then REPLY=$(( REPLY + 1 )); fi ;;
        esac
    done
    return 0
}

# ANSI codes
C='\033[96m'      # bright cyan  (key names in hints)
R='\033[0m'       # reset
HL='\033[37;46m'  # white on dark-cyan (selected row)

# border_row LEFT RIGHT COUNT GLYPH
# Draws a horizontal border row. When COUNT > 0, a right-aligned "GLYPH COUNT more"
# marker replaces the end of the bar to signal items hidden beyond the viewport.
# Needs: inner_width, h_bar.
border_row() {
    local left=$1 right=$2 count=$3 glyph=$4
    local label=" $glyph $count more "
    if (( count > 0 && ${#label} + 2 <= inner_width )); then
        printf '%s%s' "$left" "${h_bar:0:$(( inner_width - ${#label} - 1 ))}"
        printf "${C}%s${R}" "$label"
        printf '─%s\033[K\n' "$right"
    else
        printf '%s%s%s\033[K\n' "$left" "$h_bar" "$right"
    fi
}

# sap_hint_line FILTER_MODE WIDTH
# Prints the (coloured) key-hint bar; a terser set is used when the terminal is narrow.
sap_hint_line() {
    local filter_mode=$1 width=$2
    local -a full short
    if (( filter_mode )); then
        full=('↑↓| Navigate' '[Enter]| Select' '[Esc]| Clear filter')
        short=('↑↓|' '[Enter]|' '[Esc]| Clear')
    else
        full=('↑↓| Navigate' '[Enter]| Select' '[/]| Filter' '[S]| Sort' '[Esc]| Cancel')
        short=('↑↓|' '[Enter]|' '[/]| Find' '[S]| Sort' '[Esc]| Quit')
    fi

    local -a chosen=("${short[@]}")
    local len=$(( 2 + 3 * (${#full[@]} - 1) )) item
    for item in "${full[@]}"; do len=$(( len + ${#item} - 1 )); done  # -1: the '|' separator
    (( len <= width )) && chosen=("${full[@]}")

    local out="  " first=1
    for item in "${chosen[@]}"; do
        (( first )) || out+="   "
        first=0
        out+="${C}${item%%|*}${R}${item#*|}"
    done
    printf '%b' "$out"
}

[[ -n ${SAP_TESTING:-} ]] && { return 0 2>/dev/null || exit 0; }

# --- Layout ---
# Needs: longest, full_count (set by sap_main). The viewport is sized from the *unfiltered* list so it
# stays constant while filtering.
init_layout() {
    term_width=$(tput cols)
    term_height=$(tput lines)

    inner_width=$(( longest + 4 ))
    (( inner_width < 40 ))              && inner_width=40
    (( inner_width > term_width - 4 )) && inner_width=$(( term_width - 4 ))

    viewport_size=$(( term_height - 6 ))
    (( viewport_size > full_count )) && viewport_size=$full_count

    layout_ready=1
    if (( viewport_size < 1 || inner_width < 12 )); then
        layout_ready=0
        return 1
    fi

    total_lines=$(( viewport_size + 5 ))  # top border + title + separator + items + bottom border + hints

    h_bar=""; for ((i=0; i<inner_width; i++)); do h_bar+="─"; done
    top_border="┌${h_bar}┐"
}

draw_menu() {
    tput rc  # jump back to saved draw position

    local count=${#menu_items[@]}
    local sort_label="${sort_labels[$sort_mode]}"
    local filter_info="" scroll_info=""
    (( filter_mode )) && filter_info=" · /${filter}▏"
    (( count > viewport_size )) && scroll_info=" ($(( selected + 1 ))/${count})"
    local title=" AWS SSO Profiles${sort_label}${filter_info}${scroll_info}"
    if (( ${#title} > inner_width - 1 )); then
        title="${title:0:$(( inner_width - 2 ))}…"
    fi

    printf '%s\033[K\n' "$top_border"
    printf "│ %-$(( inner_width - 1 ))s│\033[K\n" "$title"
    border_row '├' '┤' "$scroll_offset" '▲'

    local i name wide no_matches=0
    [[ -n $filter ]] && (( count == 1 )) && no_matches=1
    for ((i=scroll_offset; i<scroll_offset+viewport_size; i++)); do
        if (( i < count )); then
            name="${menu_items[$i]}"
        elif (( no_matches && i == 1 )); then
            name='(no matches)'
        else
            name=''
        fi
        if (( ${#name} > inner_width - 4 )); then
            name="${name:0:$(( inner_width - 5 ))}…"
        fi
        # Wide glyphs (e.g. the ❌ emoji) render in 2 columns but count as 1 char; trim padding to keep the border aligned.
        sap_wide_count "$name"; wide=$REPLY
        if (( i == selected && i < count )); then
            printf "│${HL}  %-$(( inner_width - 2 - wide ))s${R}│\033[K\n" "$name"
        else
            printf "│  %-$(( inner_width - 2 - wide ))s│\033[K\n" "$name"
        fi
    done

    border_row '└' '┘' "$(( count - scroll_offset - viewport_size ))" '▼'
    sap_hint_line "$filter_mode" "$(( term_width - 1 ))"
    printf '\033[K\n'
}

# Keeps scroll_offset valid for the current selection, list length and viewport.
clamp_scroll() {
    local max_offset=$(( ${#menu_items[@]} - viewport_size ))
    (( max_offset < 0 )) && max_offset=0
    (( scroll_offset > max_offset )) && scroll_offset=$max_offset
    (( selected < scroll_offset )) && scroll_offset=$selected
    (( selected >= scroll_offset + viewport_size )) && scroll_offset=$(( selected - viewport_size + 1 ))
}

rebuild_menu() {
    display_profiles=()
    local line
    while IFS= read -r line; do
        display_profiles+=("$line")
    done < <(sap_visible_profiles "$sort_mode" "$filter" "${profiles[@]}")
    menu_items=("$disconnect_label" "${display_profiles[@]}")
}

# Terminal resized: lay out again and redraw from the top of a cleared screen
# (reflow makes the saved cursor row unreliable, so a clean redraw beats patching it).
relayout() {
    init_layout
    tput clear
    if (( layout_ready )); then
        tput cup 0 0
        tput sc
        clamp_scroll
        draw_menu
    fi
}

cleanup_menu() {
    tput rc
    for ((i=0; i<total_lines; i++)); do
        printf '\033[2K\n'
    done
    tput rc
}

restore_terminal() {
    printf '\033[?1000l\033[?1006l'  # mouse reporting off
    tput cnorm
}

sap_main() {
    if ! command -v aws &>/dev/null; then
        echo "aws CLI not found. Install it from https://aws.amazon.com/cli/" >&2
        return 1
    fi

    local config_path
    config_path=$(sap_config_path)

    if [[ ! -f "$config_path" ]]; then
        echo "AWS config not found at $config_path" >&2
        return 1
    fi

    local -a profiles=() display_profiles=() menu_items=()
    mapfile -t profiles < <(sap_parse_profiles < "$config_path")

    if [[ ${#profiles[@]} -eq 0 ]]; then
        echo "No profiles found in $config_path"
        return 1
    fi

    local sort_mode=0 filter="" filter_mode=0
    local -a sort_labels=("" " [A-Z]" " [Z-A]")
    display_profiles=("${profiles[@]}")

    # --- Disconnect entry ---
    # Pinned at the top of the menu; shows the currently-active session and clears it when selected.
    local active_region="${AWS_REGION:-${AWS_DEFAULT_REGION:-}}" target
    if [[ -n "${AWS_PROFILE:-}" ]]; then
        target="$AWS_PROFILE"
        [[ -n "$active_region" ]] && target="$AWS_PROFILE@$active_region"
    else
        target="none"
    fi
    local disconnect_label="❌ Disconnect [$target]"

    menu_items=("$disconnect_label" "${display_profiles[@]}")

    # --- Layout ---
    local term_width term_height inner_width viewport_size total_lines h_bar top_border layout_ready=0
    local full_count=${#menu_items[@]} longest=${#disconnect_label} p i
    for p in "${profiles[@]}"; do
        (( ${#p} > longest )) && longest=${#p}
    done

    if ! init_layout; then
        echo "Terminal too small to display menu."
        printf '  %s\n' "${profiles[@]}"
        return 0
    fi

    # Pre-allocate rows so any terminal scroll happens now, then save the position.
    for ((i=0; i<total_lines; i++)); do printf '\n'; done
    tput cuu "$total_lines"
    tput sc  # draw_top

    # Open on the currently-active profile when there is one; otherwise on Disconnect.
    local selected=0 scroll_offset=0
    if [[ -n "${AWS_PROFILE:-}" ]]; then
        for ((i=1; i<${#menu_items[@]}; i++)); do
            [[ "${menu_items[$i]}" == "$AWS_PROFILE" ]] && { selected=$i; break; }
        done
    fi
    scroll_offset=$(( selected - viewport_size / 2 ))
    (( scroll_offset < 0 )) && scroll_offset=0
    clamp_scroll

    # Ctrl+C / SIGTERM set a flag (so we can restore the terminal); SIGWINCH triggers a redraw.
    # Any traps the caller had are put back afterwards, since this script is normally sourced.
    local aborted=0 resized=0 old_int old_term old_winch
    old_int=$(trap -p INT); old_term=$(trap -p TERM); old_winch=$(trap -p WINCH)
    trap 'aborted=1' INT TERM
    trap 'resized=1' WINCH

    printf '\033[?1000h\033[?1006h'  # mouse reporting (SGR) so the wheel scrolls
    tput civis
    draw_menu

    local outcome="abort" key rc action seq ch rebuild cur count page_jump sig old
    while true; do
        IFS= read -rsn1 key; rc=$?

        if (( aborted )); then outcome=abort; break; fi
        if (( resized )); then resized=0; relayout; fi
        if (( rc > 128 )); then continue; fi        # interrupted by a signal
        if (( rc != 0 )); then outcome=abort; break; fi  # EOF
        if (( ! layout_ready )); then continue; fi

        action=""
        if [[ $key == $'\x1b' ]]; then
            IFS= read -rsn1 -t 0.1 ch
            if [[ -z $ch ]]; then
                action=esc
            elif [[ $ch == '[' ]]; then
                # CSI: read parameters up to the final letter/~ (e.g. A, 5~, <64;10;5M)
                seq=""
                while IFS= read -rsn1 -t 0.1 ch; do
                    seq+="$ch"
                    [[ $ch == [[:alpha:]~] ]] && break
                done
                case "$seq" in
                    A) action=up ;;
                    B) action=down ;;
                    H|1~|7~) action=home ;;
                    F|4~|8~) action=end ;;
                    5~) action=pageup ;;
                    6~) action=pagedown ;;
                    '<64;'*M) action=up ;;    # mouse wheel up
                    '<65;'*M) action=down ;;  # mouse wheel down
                esac
            elif [[ $ch == 'O' ]]; then
                IFS= read -rsn1 -t 0.1 ch
                case "$ch" in
                    A) action=up ;;
                    B) action=down ;;
                    H) action=home ;;
                    F) action=end ;;
                esac
            fi
        elif [[ $key == '' ]]; then
            action=enter
        elif (( filter_mode )); then
            if [[ $key == $'\x7f' || $key == $'\b' ]]; then
                action=backspace
            elif [[ $key != [[:cntrl:]] ]]; then
                action=char
            fi
        elif [[ $key == 's' || $key == 'S' ]]; then
            action="sort"
        elif [[ $key == '/' ]]; then
            action=filter
        fi

        page_jump=$(( viewport_size / 2 ))
        (( page_jump < 1 )) && page_jump=1
        count=${#menu_items[@]}
        rebuild=""

        case "$action" in
            up)       selected=$(( (selected - 1 + count) % count )) ;;
            down)     selected=$(( (selected + 1) % count )) ;;
            pageup)   (( selected -= page_jump )); (( selected < 0 )) && selected=0 ;;
            pagedown) (( selected += page_jump )); (( selected >= count )) && selected=$(( count - 1 )) ;;
            home)     selected=0 ;;
            end)      selected=$(( count - 1 )) ;;
            sort)     rebuild="sort" ;;
            filter)   filter_mode=1 ;;
            char)     filter+="$key"; rebuild=filter ;;
            backspace)
                if [[ -n $filter ]]; then
                    filter="${filter%?}"; rebuild=filter
                else
                    filter_mode=0
                fi
                ;;
            enter)
                # With a filter that matches nothing, Enter must not fall through to "Disconnect".
                if [[ -n $filter ]] && (( count == 1 )); then continue; fi
                outcome=select
                break
                ;;
            esc)
                if (( filter_mode )); then
                    filter=""; filter_mode=0; rebuild=filter
                else
                    outcome=cancel
                    break
                fi
                ;;
        esac

        if [[ -n $rebuild ]]; then
            cur="${menu_items[$selected]}"
            [[ $rebuild == sort ]] && sort_mode=$(( (sort_mode + 1) % 3 ))
            rebuild_menu
            if [[ $rebuild == filter ]]; then
                selected=0
                [[ -n $filter ]] && (( ${#menu_items[@]} > 1 )) && selected=1  # first match
            else
                selected=0
                for ((i=0; i<${#menu_items[@]}; i++)); do
                    [[ "${menu_items[$i]}" == "$cur" ]] && { selected=$i; break; }
                done
            fi
        fi

        clamp_scroll
        draw_menu
    done

    cleanup_menu
    restore_terminal
    for sig in INT TERM WINCH; do
        case $sig in INT) old=$old_int ;; TERM) old=$old_term ;; *) old=$old_winch ;; esac
        if [[ -n $old ]]; then eval "$old"; else trap - "$sig"; fi
    done

    case $outcome in
        cancel) return 0 ;;
        abort)  return 130 ;;
    esac

    if (( selected == 0 )); then
        unset AWS_PROFILE AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_REGION AWS_DEFAULT_REGION
        echo "Disconnected — cleared AWS session variables."
        aws sso logout
        return 0
    fi

    local selected_profile="${menu_items[$selected]}"

    # Log in first: AWS_PROFILE only changes if the login succeeds.
    if ! aws sso login --profile "$selected_profile"; then
        echo "aws sso login failed; AWS_PROFILE left unchanged." >&2
        return 1
    fi

    export AWS_PROFILE="$selected_profile"
    echo "Set AWS_PROFILE to: $selected_profile"
}

sap_main "$@"
sap_rc=$?
# `return` when sourced (so the caller's shell survives); `exit` when executed.
return "$sap_rc" 2>/dev/null || exit "$sap_rc"
