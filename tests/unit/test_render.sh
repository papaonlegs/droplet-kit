#!/usr/bin/env bash
# Unit tests for lib/render.sh -- template substitution and the rendered
# cloud-init / agents / runners artefacts.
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
  dk_load_config "$DROPLET_KIT_CONFIG"
  # shellcheck source=lib/render.sh
  . "$DK_ROOT/lib/render.sh"
}

# ------------------------------------------------------ the substituter
test_replace_all_is_literal() {
  assert_eq "xbx" "$(dk_replace_all "xax" "a" "b")"
  assert_eq "bb" "$(dk_replace_all "aa" "a" "b")"
  assert_eq "no match" "$(dk_replace_all "no match" "zzz" "b")"
  assert_eq "" "$(dk_replace_all "" "a" "b")"
}

test_replace_all_does_not_treat_the_replacement_as_a_pattern() {
  # Regression: bash 5.2 gives `&` the sed meaning in ${var//a/b}.
  assert_eq 'echo >&2' "$(dk_replace_all 'echo @@R@@' '@@R@@' '>&2')"
  assert_eq 'a\1b' "$(dk_replace_all 'a@@R@@b' '@@R@@' '\1')"
}

test_replace_all_does_not_treat_the_needle_as_a_glob() {
  assert_eq "a*b" "$(dk_replace_all "a*b" "a?b" "X")"
  assert_eq "X" "$(dk_replace_all "a*b" "a*b" "X")"
}

test_render_replaces_every_occurrence() {
  printf 'a=@@X@@ b=@@X@@ c=@@Y@@\n' > "$DK_TMP/t"
  assert_eq "a=1 b=1 c=2" "$(dk_render_template "$DK_TMP/t" X=1 Y=2)"
}

test_render_leaves_unknown_placeholders_alone() {
  printf '@@KNOWN@@ @@UNKNOWN@@\n' > "$DK_TMP/t"
  assert_eq "yes @@UNKNOWN@@" "$(dk_render_template "$DK_TMP/t" KNOWN=yes)"
}

test_render_handles_values_with_slashes_and_ampersands() {
  printf 'path=@@P@@\n' > "$DK_TMP/t"
  assert_eq 'path=/home/agent/a&b' "$(dk_render_template "$DK_TMP/t" 'P=/home/agent/a&b')"
}

test_render_handles_multiline_values() {
  printf 'before\n@@BLOCK@@\nafter\n' > "$DK_TMP/t"
  assert_contains "$(dk_render_template "$DK_TMP/t" "$(printf 'BLOCK=one\ntwo')")" "one
two"
}

test_render_fails_for_a_missing_template() {
  assert_fail dk_render_template "$DK_TMP/absent"
}

test_unresolved_placeholders_are_detected() {
  assert_eq "@@A@@
@@B@@" "$(printf '@@A@@ x @@B@@ y @@A@@\n' | dk_unresolved_placeholders)"
  assert_eq "" "$(printf 'nothing here\n' | dk_unresolved_placeholders)"
}

test_assert_rendered_fails_on_leftovers() {
  capture eval 'printf "@@LEFT@@\n" | dk_assert_rendered "thing"'
  assert_ne 0 "$status"
  assert_contains "$out" "unresolved placeholders"
  assert_ok eval 'printf "clean\n" | dk_assert_rendered "thing"'
}

test_yaml_list_formats_a_sequence() {
  assert_eq "  - git
  - tmux" "$(dk_yaml_list 2 git tmux)"
}

test_default_agent_is_the_first_configured() {
  AGENTS="codex claude"
  assert_eq "codex" "$(dk_default_agent)"
  AGENTS="claude"
  assert_eq "claude" "$(dk_default_agent)"
  AGENTS=""
  assert_eq "" "$(dk_default_agent)"
}

# -------------------------------------------------------- agents script
test_agents_script_is_fully_rendered() {
  local got
  got="$(dk_render_agents_script)"
  assert_ok eval 'printf "%s\n" "$got" | dk_assert_rendered agents'
  assert_contains "$got" 'WORKSPACE="/home/agent/work"'
  assert_contains "$got" 'TOOLS="claude codex"'
  assert_contains "$got" 'DEFAULT_TOOL="claude"'
}

test_agents_script_follows_the_configuration() {
  AGENT_USER=builder WORKSPACE_NAME=src AGENTS="codex" REPO_PREFIX="acme-"
  dk_config_derive
  local got
  got="$(dk_render_agents_script)"
  assert_contains "$got" 'WORKSPACE="/home/builder/src"'
  assert_contains "$got" 'TOOLS="codex"'
  assert_contains "$got" 'DEFAULT_TOOL="codex"'
  assert_contains "$got" 'REPO_PREFIX="acme-"'
}

test_rendered_agents_script_is_valid_bash() {
  dk_render_agents_script > "$DK_TMP/agents"
  assert_ok bash -n "$DK_TMP/agents"
}

# ------------------------------------------------------- runners script
test_runners_script_is_fully_rendered() {
  GITHUB_OWNER=acme REPOS="acme-api" RUNNER_LABEL=myfleet
  dk_config_derive
  local got
  got="$(dk_render_runners_script)"
  assert_ok eval 'printf "%s\n" "$got" | dk_assert_rendered runners'
  assert_contains "$got" 'ROOT="/home/agent/actions-runners"'
  assert_contains "$got" 'SESSION_PREFIX="myfleet"'
  assert_contains "$got" 'GITHUB_OWNER="acme"'
}

test_rendered_runners_script_is_valid_bash() {
  dk_render_runners_script > "$DK_TMP/runners"
  assert_ok bash -n "$DK_TMP/runners"
}

# ---------------------------------------------------------- cloud-init
test_cloud_init_is_fully_rendered() {
  local got
  got="$(dk_render_cloud_init)"
  assert_ok eval 'printf "%s\n" "$got" | dk_assert_rendered cloud-init'
  assert_contains "$got" "#cloud-config"
  assert_contains "$got" "- name: agent"
  assert_contains "$got" "setup_22.x"
  assert_contains "$got" "npm install -g @anthropic-ai/claude-code @openai/codex"
  assert_contains "$got" "/home/agent/work"
  assert_contains "$got" ".droplet-kit-env"
}

test_cloud_init_embeds_the_agents_script_indented() {
  local got
  got="$(dk_render_cloud_init)"
  assert_contains "$got" "      #!/usr/bin/env bash"
  assert_contains "$got" '      WORKSPACE="/home/agent/work"'
}

test_cloud_init_contains_no_credentials() {
  SECRET_BACKEND="env"
  export DK_SECRET_DO_TOKEN="dop_v1_supersecret"
  export DK_SECRET_GITHUB_PAT="ghp_supersecret"
  local got
  got="$(dk_render_cloud_init)"
  assert_not_contains "$got" "dop_v1_supersecret"
  assert_not_contains "$got" "ghp_supersecret"
  assert_not_contains "$got" "GH_TOKEN="
}

test_cloud_init_honours_a_custom_package_list() {
  APT_PACKAGES="git tmux"
  local got
  got="$(dk_render_cloud_init)"
  assert_contains "$got" "  - git
  - tmux"
  assert_not_contains "$got" "- build-essential"
}

test_cloud_init_honours_a_custom_node_version() {
  NODE_MAJOR=20
  assert_contains "$(dk_render_cloud_init)" "setup_20.x"
}

test_write_cloud_init_validates_and_writes() {
  local path
  path="$(dk_write_cloud_init "$DK_TMP/user-data.yaml")"
  assert_eq "$DK_TMP/user-data.yaml" "$path"
  assert_file_contains "$DK_TMP/user-data.yaml" "#cloud-config"
  assert_ok is_ascii_file "$DK_TMP/user-data.yaml"
}

test_write_cloud_init_rejects_non_ascii_content() {
  # A non-ASCII agent name makes the rendered user-data non-ASCII, which
  # DigitalOcean's config drive would silently mangle.
  WORKSPACE_NAME="caf$(printf '\xc3\xa9')"
  dk_config_derive
  capture dk_write_cloud_init "$DK_TMP/user-data.yaml"
  assert_ne 0 "$status"
  assert_contains "$out" "non-ASCII"
}

dk_run_tests
