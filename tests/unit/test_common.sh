#!/usr/bin/env bash
# Unit tests for lib/common.sh -- the small pure helpers everything else uses.
# shellcheck shell=bash
# shellcheck disable=SC1091,SC2016,SC2031,SC2034,SC2088,SC2154
#   SC1091: files sourced from a temp dir at run time.
#   SC2016: single-quoted strings are assertions on literal text.
#   SC2034: configuration variables are consumed by the code under test.
#   SC2088: a literal tilde is sometimes the subject of the test.
#   SC2031: $DK_TMP is set per test by the harness subshell.
#   SC2154: `out`/`status` are set by the harness helper `capture`.
# shellcheck source=tests/harness.sh
. "$(cd "$(dirname "$0")/.." && pwd)/harness.sh"

dk_setup() {
  # shellcheck source=lib/common.sh
  . "$DK_ROOT/lib/common.sh"
}

test_is_truthy_accepts_the_usual_spellings() {
  assert_ok is_truthy 1
  assert_ok is_truthy true
  assert_ok is_truthy TRUE
  assert_ok is_truthy yes
  assert_ok is_truthy On
}

test_is_truthy_rejects_everything_else() {
  assert_fail is_truthy 0
  assert_fail is_truthy false
  assert_fail is_truthy no
  assert_fail is_truthy ""
  assert_fail is_truthy maybe
  assert_fail is_truthy 2
}

test_list_contains_positive_and_negative() {
  assert_ok list_contains claude "claude codex"
  assert_ok list_contains codex "claude codex"
  assert_fail list_contains cursor "claude codex"
  assert_fail list_contains claud "claude codex"   # not a prefix match
  assert_fail list_contains claude ""
}

test_upper_and_lower() {
  assert_eq "ABC-DEF" "$(upper abc-def)"
  assert_eq "abc-def" "$(lower ABC-DEF)"
}

test_env_name_maps_logical_secret_names() {
  assert_eq "DO_TOKEN" "$(env_name do-token)"
  assert_eq "CLAUDE_CODE_OAUTH_TOKEN" "$(env_name claude-code-oauth-token)"
}

test_b64_round_trips_awkward_values() {
  local value='line one
line "two" with '"'"'quotes'"'"' and $dollars'
  assert_eq "$value" "$(unb64 "$(b64 "$value")")"
}

test_b64_has_no_line_breaks() {
  local long
  long="$(printf 'x%.0s' $(seq 1 500))"
  # No newline at all: the value is interpolated into an SSH command line.
  assert_eq 0 "$(b64 "$long" | wc -l | tr -d ' ')" "base64 must contain no newline"
  assert_eq 500 "${#long}" "sanity: the input is long enough to wrap"
}

test_indent_pads_content_but_not_blank_lines() {
  local got
  got="$(printf 'a\n\nb\n' | indent 4)"
  assert_eq "    a" "$(printf '%s\n' "$got" | sed -n 1p)"
  assert_eq ""     "$(printf '%s\n' "$got" | sed -n 2p)"
  assert_eq "    b" "$(printf '%s\n' "$got" | sed -n 3p)"
}

test_indent_preserves_a_trailing_line_without_newline() {
  assert_eq "  last" "$(printf 'last' | indent 2)"
}

test_expand_tilde() {
  assert_eq "$HOME" "$(expand_tilde '~')"
  assert_eq "$HOME/.ssh/id_ed25519" "$(expand_tilde '~/.ssh/id_ed25519')"
  assert_eq "/abs/path" "$(expand_tilde '/abs/path')"
  assert_eq "relative/path" "$(expand_tilde 'relative/path')"
  assert_eq "~weird" "$(expand_tilde '~weird')"
}

test_is_ascii_file_accepts_ascii_and_rejects_the_rest() {
  printf 'plain ascii\n' > "$DK_TMP/ascii.txt"
  printf 'caf\xc3\xa9\n' > "$DK_TMP/utf8.txt"
  assert_ok is_ascii_file "$DK_TMP/ascii.txt"
  assert_fail is_ascii_file "$DK_TMP/utf8.txt"
}

test_require_cmd_positive_and_negative() {
  assert_ok require_cmd bash
  capture require_cmd definitely-not-a-real-command-xyz
  assert_eq 1 "$status"
  assert_contains "$out" "definitely-not-a-real-command-xyz is required"
}

test_require_cmd_shows_the_install_hint() {
  capture require_cmd definitely-not-a-real-command-xyz "brew install it"
  assert_contains "$out" "brew install it"
}

test_die_exits_one_and_writes_to_stderr() {
  out="$(die "boom" 2>&1)"; status=$?
  assert_eq 1 "$status"
  assert_contains "$out" "error: boom"
}

test_run_executes_by_default() {
  DK_DRY_RUN=0
  capture_out run printf 'hello'
  assert_eq "hello" "$out"
}

test_run_only_prints_when_dry() {
  DK_DRY_RUN=1
  capture_out run touch "$DK_TMP/should-not-exist"
  assert_contains "$out" "DRY-RUN:"
  assert_contains "$out" "touch"
  [ -e "$DK_TMP/should-not-exist" ] && _fail "dry run must not create the file"
  return 0
}

test_confirm_auto_yes() {
  DK_ASSUME_YES=1
  assert_ok confirm "Proceed?"
}

test_confirm_reads_the_answer() {
  DK_ASSUME_YES=0
  assert_ok eval 'confirm "Proceed?" <<< "y"'
  assert_fail eval 'confirm "Proceed?" <<< "n"'
  assert_fail eval 'confirm "Proceed?" <<< ""'
}

test_the_kit_reports_its_version() {
  # A release tag means nothing if nothing in the kit knows its own version ---
  # "which kit built this box?" is the first thing anyone asks about a
  # provisioned machine.
  local v
  v="$(dk_version)"
  assert_ne "" "$v" "dk_version must report something"
  assert_match "$v" '^[0-9]+\.[0-9]+\.[0-9]+$' "VERSION should be bare semver, got: $v"
}

dk_run_tests
