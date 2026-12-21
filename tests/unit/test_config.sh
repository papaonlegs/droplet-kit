#!/usr/bin/env bash
# Unit tests for lib/config.sh -- parsing, precedence and derived values.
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
  dk_reset_config_env
}

# ------------------------------------------------------------- defaults
test_defaults_are_applied_when_nothing_is_configured() {
  dk_load_config "$DROPLET_KIT_CONFIG"
  assert_eq "droplet-kit" "$DROPLET_NAME"
  assert_eq "lon1" "$DO_REGION"
  assert_eq "s-4vcpu-8gb" "$DO_SIZE"
  assert_eq "ubuntu-24-04-x64" "$DO_IMAGE"
  assert_eq "agent" "$AGENT_USER"
  assert_eq "claude codex" "$AGENTS"
  assert_eq "env" "$SECRET_BACKEND"
}

test_defaults_carry_no_project_specific_values() {
  dk_load_config "$DROPLET_KIT_CONFIG"
  local dump
  dump="$(dk_config_dump)"
  assert_eq "" "$GITHUB_OWNER" "the owner must be configured, never defaulted"
  assert_eq "" "$REPOS" "the repo list must be configured, never defaulted"
  assert_eq "" "$GCP_PROJECT_ID"
  assert_eq "" "$TAILSCALE_HOST"
  assert_not_contains "$dump" ".ts.net"
}

test_derived_paths_follow_the_agent_user() {
  export AGENT_USER=builder WORKSPACE_NAME=src
  dk_load_config "$DROPLET_KIT_CONFIG"
  assert_eq "/home/builder" "$DK_AGENT_HOME"
  assert_eq "/home/builder/src" "$DK_WORKSPACE_DIR"
  assert_eq "/home/builder/.droplet-kit-env" "$DK_ENV_FILE"
  assert_eq "/home/builder/actions-runners" "$DK_RUNNER_ROOT"
}

test_an_absolute_runner_root_is_used_as_is() {
  export RUNNER_ROOT=/srv/runners
  dk_load_config "$DROPLET_KIT_CONFIG"
  assert_eq "/srv/runners" "$DK_RUNNER_ROOT"
}

# -------------------------------------------------------------- parsing
test_config_file_values_override_defaults() {
  dk_write_config >/dev/null <<'EOF'
# a comment
DROPLET_NAME=my-box
DO_REGION=fra1

GITHUB_OWNER=acme
REPOS="acme-api acme-web"
EOF
  dk_load_config "$DROPLET_KIT_CONFIG"
  assert_eq "my-box" "$DROPLET_NAME"
  assert_eq "fra1" "$DO_REGION"
  assert_eq "acme" "$GITHUB_OWNER"
  assert_eq "acme-api acme-web" "$REPOS"
  assert_eq "s-4vcpu-8gb" "$DO_SIZE" "untouched keys keep their default"
}

test_config_file_strips_quotes_and_whitespace() {
  dk_write_config >/dev/null <<'EOF'
   DROPLET_NAME = spaced-box
AGENTS='claude'
EOF
  dk_load_config "$DROPLET_KIT_CONFIG"
  assert_eq "spaced-box" "$DROPLET_NAME"
  assert_eq "claude" "$AGENTS"
}

test_config_file_expands_a_leading_tilde() {
  dk_write_config >/dev/null <<'EOF'
SSH_KEY_FILE=~/.ssh/droplet_kit
EOF
  dk_load_config "$DROPLET_KIT_CONFIG"
  assert_eq "$HOME/.ssh/droplet_kit" "$SSH_KEY_FILE"
}

test_config_file_accepts_an_export_prefix() {
  dk_write_config >/dev/null <<'EOF'
export DROPLET_NAME=exported-box
EOF
  dk_load_config "$DROPLET_KIT_CONFIG"
  assert_eq "exported-box" "$DROPLET_NAME"
}

test_unknown_config_key_is_rejected() {
  dk_write_config >/dev/null <<'EOF'
DROPLET_NAME=ok
DROPLET_NAMEE=typo
EOF
  capture dk_parse_config_file "$DROPLET_KIT_CONFIG"
  assert_ne 0 "$status"
  assert_contains "$out" "unknown config key 'DROPLET_NAMEE'"
}

test_command_substitution_in_a_config_value_is_rejected() {
  dk_write_config >/dev/null <<'EOF'
DROPLET_NAME=$(whoami)-box
EOF
  capture dk_parse_config_file "$DROPLET_KIT_CONFIG"
  assert_ne 0 "$status"
  assert_contains "$out" "command substitution is not allowed"
}

test_backtick_substitution_in_a_config_value_is_rejected() {
  dk_write_config >/dev/null <<'EOF'
DROPLET_NAME=`whoami`
EOF
  capture dk_parse_config_file "$DROPLET_KIT_CONFIG"
  assert_ne 0 "$status"
  assert_contains "$out" "command substitution is not allowed"
}

test_a_line_that_is_not_an_assignment_is_rejected() {
  dk_write_config >/dev/null <<'EOF'
rm -rf /tmp/something
EOF
  capture dk_parse_config_file "$DROPLET_KIT_CONFIG"
  assert_ne 0 "$status"
  assert_contains "$out" "not a KEY=value line"
}

test_lowercase_keys_are_rejected() {
  dk_write_config >/dev/null <<'EOF'
droplet_name=nope
EOF
  capture dk_parse_config_file "$DROPLET_KIT_CONFIG"
  assert_ne 0 "$status"
  assert_contains "$out" "invalid key"
}

test_missing_config_file_is_an_error() {
  capture dk_parse_config_file "$DK_TMP/nope.conf"
  assert_ne 0 "$status"
  assert_contains "$out" "config file not found"
}

test_comments_and_blank_lines_are_ignored() {
  dk_write_config >/dev/null <<'EOF'

# just a comment

DO_SIZE=s-2vcpu-4gb
EOF
  assert_eq "DO_SIZE=s-2vcpu-4gb" "$(dk_parse_config_file "$DROPLET_KIT_CONFIG")"
}

# ----------------------------------------------------------- precedence
test_environment_beats_the_config_file() {
  dk_write_config >/dev/null <<'EOF'
DROPLET_NAME=from-file
DO_REGION=from-file-region
EOF
  export DROPLET_NAME=from-env
  dk_load_config "$DROPLET_KIT_CONFIG"
  assert_eq "from-env" "$DROPLET_NAME"
  assert_eq "from-file-region" "$DO_REGION" "keys absent from the env still come from the file"
}

test_environment_values_with_spaces_survive() {
  dk_write_config >/dev/null <<'EOF'
REPOS="file-a file-b"
EOF
  export REPOS="env-a env-b env-c"
  dk_load_config "$DROPLET_KIT_CONFIG"
  assert_eq "env-a env-b env-c" "$REPOS"
}

test_config_file_discovery_prefers_the_explicit_env_var() {
  : > "$DK_TMP/explicit.conf"
  DROPLET_KIT_CONFIG="$DK_TMP/explicit.conf"
  assert_eq "$DK_TMP/explicit.conf" "$(dk_config_file)"
}

test_config_file_discovery_falls_back_to_the_working_directory() {
  unset DROPLET_KIT_CONFIG
  mkdir -p "$DK_TMP/wd"
  : > "$DK_TMP/wd/droplet-kit.conf"
  assert_eq "$DK_TMP/wd/droplet-kit.conf" "$(cd "$DK_TMP/wd" && dk_config_file)"
}

test_loading_a_nonexistent_explicit_config_file_dies() {
  capture dk_load_config "$DK_TMP/absent.conf"
  assert_ne 0 "$status"
  assert_contains "$out" "config file not found"
}

test_dump_lists_every_known_key() {
  dk_load_config "$DROPLET_KIT_CONFIG"
  local dump key
  dump="$(dk_config_dump)"
  for key in $DK_CONFIG_KEYS; do
    assert_contains "$dump" "$key="
  done
}

dk_run_tests
