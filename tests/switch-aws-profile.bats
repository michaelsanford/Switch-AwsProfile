#!/usr/bin/env bats
# Tests for the pure helpers in switch-aws-profile.sh. SAP_TESTING=1 makes the script
# return right after defining them, so no terminal or aws CLI is needed.

setup() {
    export SAP_TESTING=1
    export LC_ALL=C.UTF-8
    # shellcheck disable=SC1091
    source "$BATS_TEST_DIRNAME/../switch-aws-profile.sh"
}

strip_ansi() { sed 's/\x1b\[[0-9;]*[A-Za-z]//g'; }

@test "config path honours AWS_CONFIG_FILE" {
    AWS_CONFIG_FILE=/tmp/custom-config run sap_config_path
    [ "$output" = "/tmp/custom-config" ]
}

@test "config path defaults to ~/.aws/config" {
    unset AWS_CONFIG_FILE
    run sap_config_path
    [ "$output" = "$HOME/.aws/config" ]
}

@test "parser returns only [profile ...] sections and strips CR" {
    run bash -c 'source "$1"; printf "[default]\r\n[profile dev]\r\n[sso-session corp]\n[profile prod-2]  \n" | sap_parse_profiles' _ "$BATS_TEST_DIRNAME/../switch-aws-profile.sh"
    [ "${#lines[@]}" -eq 2 ]
    [ "${lines[0]}" = "dev" ]
    [ "${lines[1]}" = "prod-2" ]
}

@test "visible profiles: file order is preserved when unsorted" {
    run sap_visible_profiles 0 "" prod-10 dev-2 prod-2
    [ "${lines[0]}" = "prod-10" ]
    [ "${lines[2]}" = "prod-2" ]
}

@test "visible profiles: A-Z sort is natural" {
    run sap_visible_profiles 1 "" app-10 app-2 app-1
    [ "${lines[0]}" = "app-1" ]
    [ "${lines[1]}" = "app-2" ]
    [ "${lines[2]}" = "app-10" ]
}

@test "visible profiles: Z-A sort is the reverse" {
    run sap_visible_profiles 2 "" app-10 app-2 app-1
    [ "${lines[0]}" = "app-10" ]
    [ "${lines[2]}" = "app-1" ]
}

@test "visible profiles: filter is a case-insensitive substring" {
    run sap_visible_profiles 1 "PROD" dev-1 Prod-2 prod-10
    [ "${#lines[@]}" -eq 2 ]
    [ "${lines[0]}" = "Prod-2" ]
    [ "${lines[1]}" = "prod-10" ]
}

@test "visible profiles: no match prints nothing" {
    run sap_visible_profiles 0 "zzz" dev prod
    [ -z "$output" ]
}

@test "wide count: BMP emoji counts as one extra column" {
    sap_wide_count "❌ Disconnect [none]"
    [ "$REPLY" -eq 1 ]
}

@test "wide count: ordinary and triangle glyphs do not" {
    sap_wide_count "plain ▲▼ ↑↓"
    [ "$REPLY" -eq 0 ]
}

@test "border row: plain bar is exactly inner_width + 2 characters" {
    inner_width=40
    h_bar=$(printf '─%.0s' $(seq 40))
    run border_row '└' '┘' 0 '▼'
    plain=$(printf '%s' "$output" | strip_ansi)
    [ "${#plain}" -eq 42 ]
    [[ $plain != *more* ]]
}

@test "border row: marker is embedded and width is unchanged" {
    inner_width=40
    h_bar=$(printf '─%.0s' $(seq 40))
    run border_row '├' '┤' 3 '▲'
    plain=$(printf '%s' "$output" | strip_ansi)
    [ "${#plain}" -eq 42 ]
    [[ $plain == *" ▲ 3 more ─┤" ]]
}

@test "border row: falls back to a plain bar when the label does not fit" {
    inner_width=8
    h_bar=$(printf '─%.0s' $(seq 8))
    run border_row '└' '┘' 120 '▼'
    plain=$(printf '%s' "$output" | strip_ansi)
    [ "${#plain}" -eq 10 ]
    [[ $plain != *more* ]]
}

@test "hint line: full labels on a wide terminal" {
    run sap_hint_line 0 80
    plain=$(printf '%s' "$output" | strip_ansi)
    [[ $plain == *"[Enter] Select"* ]]
}

@test "hint line: terse set on a narrow terminal" {
    run sap_hint_line 0 40
    plain=$(printf '%s' "$output" | strip_ansi)
    [[ $plain != *"Select"* ]]
    [[ $plain == *"[/] Find"* ]]
}

@test "hint line: clear-filter hint while filtering" {
    run sap_hint_line 1 80
    plain=$(printf '%s' "$output" | strip_ansi)
    [[ $plain == *"[Esc] Clear filter"* ]]
}
