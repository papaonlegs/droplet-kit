#!/usr/bin/env bash
# Unit tests for the two scripts installed on the droplet: the `agents` session
# manager and the `runners` supervisor. Their pure helpers are exercised through
# the DK_LIB_ONLY source hook; their dispatch is exercised with a stubbed tmux.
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

# render_agents <config-assignments...> -- rendered agents script at $DK_TMP/agents
render_agents() {
  dk_config_derive
  dk_render_agents_script > "$DK_TMP/agents"
  chmod +x "$DK_TMP/agents"
}

render_runners() {
  dk_config_derive
  dk_render_runners_script > "$DK_TMP/runners"
  chmod +x "$DK_TMP/runners"
}

# A tmux stub that records its calls and can pretend sessions/windows exist.
install_tmux_stub() {
  mkdir -p "$DK_TMP/bin"
  cat > "$DK_TMP/bin/tmux" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
printf 'tmux %s\n' "$*" >> "${DK_STUB_LOG:-/dev/null}"
case "${1:-}" in
  has-session)
    for s in ${DK_FAKE_SESSIONS:-}; do [ "$s" = "${3:-}" ] && exit 0; done
    exit 1 ;;
  list-windows) printf '%s\n' ${DK_FAKE_WINDOWS:-} ;;
  ls) printf '%s\n' ${DK_FAKE_SESSIONS:-} ;;
  *) : ;;
esac
exit 0
STUB
  chmod +x "$DK_TMP/bin/tmux"
  export DK_STUB_LOG="$DK_TMP/stub.log"
  : > "$DK_STUB_LOG"
  export PATH="$DK_TMP/bin:$PATH"
}

# ------------------------------------------------------ agents helpers
test_agents_tool_known_matches_the_configured_agents() {
  AGENTS="claude codex"
  render_agents
  DK_LIB_ONLY=1 . "$DK_TMP/agents"
  assert_ok tool_known claude
  assert_ok tool_known codex
  assert_fail tool_known cursor
  assert_fail tool_known ""
}

test_agents_short_name_strips_the_configured_prefix() {
  REPO_PREFIX="acme-"
  render_agents
  DK_LIB_ONLY=1 . "$DK_TMP/agents"
  assert_eq "web" "$(short_name acme-web)"
  assert_eq "other-web" "$(short_name other-web)"
}

test_agents_short_name_is_identity_without_a_prefix() {
  REPO_PREFIX=""
  render_agents
  DK_LIB_ONLY=1 . "$DK_TMP/agents"
  assert_eq "acme-web" "$(short_name acme-web)"
}

# ----------------------------------------------------- agents dispatch
test_agents_new_requires_a_repo() {
  render_agents
  install_tmux_stub
  capture "$DK_TMP/agents" new
  assert_ne 0 "$status"
  assert_contains "$out" "usage: agents new"
}

test_agents_new_rejects_a_missing_directory() {
  render_agents
  install_tmux_stub
  capture "$DK_TMP/agents" new nope
  assert_ne 0 "$status"
  assert_contains "$out" "no such repo dir"
}

test_agents_new_rejects_an_unknown_tool() {
  AGENT_USER="$(id -un)" WORKSPACE_NAME="ws"
  dk_config_derive
  render_agents
  install_tmux_stub
  # Point the rendered script at a directory that really exists.
  sed -i.bak "s#^WORKSPACE=.*#WORKSPACE=\"$DK_TMP/ws\"#" "$DK_TMP/agents"
  mkdir -p "$DK_TMP/ws/repo"
  capture "$DK_TMP/agents" new repo cursor
  assert_ne 0 "$status"
  assert_contains "$out" "unknown tool: cursor"
}

test_agents_new_starts_a_session_and_launches_the_tool() {
  render_agents
  install_tmux_stub
  sed -i.bak "s#^WORKSPACE=.*#WORKSPACE=\"$DK_TMP/ws\"#" "$DK_TMP/agents"
  mkdir -p "$DK_TMP/ws/repo"
  capture "$DK_TMP/agents" new repo claude
  assert_eq 0 "$status"
  assert_called tmux "new-session -d -s claude-repo -c $DK_TMP/ws/repo"
  assert_called tmux "send-keys -t claude-repo claude"
}

test_agents_new_shell_starts_a_session_without_a_tool() {
  render_agents
  install_tmux_stub
  sed -i.bak "s#^WORKSPACE=.*#WORKSPACE=\"$DK_TMP/ws\"#" "$DK_TMP/agents"
  mkdir -p "$DK_TMP/ws/repo"
  capture "$DK_TMP/agents" new repo shell
  assert_eq 0 "$status"
  assert_called tmux "new-session -d -s shell-repo"
  assert_not_called tmux "send-keys"
}

test_agents_new_is_idempotent_for_an_existing_session() {
  render_agents
  install_tmux_stub
  sed -i.bak "s#^WORKSPACE=.*#WORKSPACE=\"$DK_TMP/ws\"#" "$DK_TMP/agents"
  mkdir -p "$DK_TMP/ws/repo"
  export DK_FAKE_SESSIONS="claude-repo"
  capture "$DK_TMP/agents" new repo claude
  assert_contains "$out" "already exists"
  assert_called tmux "attach -t claude-repo"
  assert_not_called tmux "new-session"
}

test_agents_dot_repo_uses_the_workspace_root() {
  render_agents
  install_tmux_stub
  sed -i.bak "s#^WORKSPACE=.*#WORKSPACE=\"$DK_TMP/ws\"#" "$DK_TMP/agents"
  mkdir -p "$DK_TMP/ws"
  capture "$DK_TMP/agents" new . claude
  assert_called tmux "new-session -d -s claude-general -c $DK_TMP/ws"
}

test_agents_help_lists_the_commands() {
  render_agents
  install_tmux_stub
  capture "$DK_TMP/agents" --help
  assert_eq 0 "$status"
  assert_contains "$out" "agents new"
  assert_contains "$out" "agents attach"
}

test_agents_unknown_command_fails_with_usage() {
  render_agents
  install_tmux_stub
  capture "$DK_TMP/agents" frobnicate
  assert_ne 0 "$status"
  assert_contains "$out" "agents new"
}

# ----------------------------------------------------- runners helpers
test_runners_naming_helpers() {
  RUNNER_LABEL="myfleet" REPO_PREFIX="acme-"
  render_runners
  DK_LIB_ONLY=1 . "$DK_TMP/runners"
  assert_eq "myfleet-codex" "$(session_for codex)"
  assert_eq "web" "$(window_for acme-web)"
  assert_eq "/home/agent/actions-runners/acme-web-codex" "$(runner_dir acme-web codex)"
}

test_runners_each_runner_lists_only_configured_directories() {
  AGENTS="claude codex"
  render_runners
  sed -i.bak "s#^ROOT=.*#ROOT=\"$DK_TMP/runners-root\"#" "$DK_TMP/runners"
  mkdir -p "$DK_TMP/runners-root/acme-api-claude" \
           "$DK_TMP/runners-root/acme-api-codex" \
           "$DK_TMP/runners-root/acme-web-codex"
  : > "$DK_TMP/runners-root/acme-api-claude/.runner"
  : > "$DK_TMP/runners-root/acme-api-codex/.runner"
  # acme-web-codex was unpacked but never registered: no .runner file.
  DK_LIB_ONLY=1 . "$DK_TMP/runners"
  local listed
  listed="$(each_runner)"
  assert_contains "$listed" "acme-api claude"
  assert_contains "$listed" "acme-api codex"
  assert_not_contains "$listed" "acme-web"
}

test_runners_each_runner_is_empty_without_a_root() {
  render_runners
  sed -i.bak "s#^ROOT=.*#ROOT=\"$DK_TMP/absent\"#" "$DK_TMP/runners"
  DK_LIB_ONLY=1 . "$DK_TMP/runners"
  assert_eq "" "$(each_runner)"
}

# ---------------------------------------------------- runners dispatch
prepare_runner_root() {
  render_runners
  sed -i.bak "s#^ROOT=.*#ROOT=\"$DK_TMP/runners-root\"#" "$DK_TMP/runners"
  mkdir -p "$DK_TMP/runners-root/acme-api-claude" "$DK_TMP/runners-root/acme-api-codex"
  : > "$DK_TMP/runners-root/acme-api-claude/.runner"
  : > "$DK_TMP/runners-root/acme-api-codex/.runner"
  install_tmux_stub
}

test_runners_start_creates_a_window_per_runner() {
  AGENTS="claude codex" RUNNER_LABEL="fleet"
  prepare_runner_root
  capture "$DK_TMP/runners" start
  assert_eq 0 "$status"
  assert_called tmux "new-session -d -s fleet-claude"
  assert_called tmux "new-session -d -s fleet-codex"
  assert_called tmux "new-window -d -t fleet-claude -n acme-api"
  assert_called tmux "new-window -d -t fleet-codex -n acme-api"
  assert_contains "$(dk_calls tmux)" "run.sh"
}

test_runners_start_skips_a_window_that_already_exists() {
  AGENTS="claude" RUNNER_LABEL="fleet"
  prepare_runner_root
  export DK_FAKE_SESSIONS="fleet-claude" DK_FAKE_WINDOWS="acme-api"
  capture "$DK_TMP/runners" start
  assert_contains "$out" "already running"
  assert_not_called tmux "new-window"
}

test_runners_stop_kills_the_window_when_present() {
  AGENTS="claude" RUNNER_LABEL="fleet"
  prepare_runner_root
  export DK_FAKE_SESSIONS="fleet-claude" DK_FAKE_WINDOWS="acme-api"
  capture "$DK_TMP/runners" stop
  assert_called tmux "kill-window -t fleet-claude:acme-api"
}

test_runners_stop_is_quiet_when_nothing_is_running() {
  AGENTS="claude" RUNNER_LABEL="fleet"
  prepare_runner_root
  capture "$DK_TMP/runners" stop
  assert_contains "$out" "not running"
  assert_not_called tmux "kill-window"
}

test_runners_filters_by_repo() {
  AGENTS="claude" RUNNER_LABEL="fleet"
  prepare_runner_root
  mkdir -p "$DK_TMP/runners-root/acme-web-claude"
  : > "$DK_TMP/runners-root/acme-web-claude/.runner"
  capture "$DK_TMP/runners" start acme-web
  assert_called tmux "new-window -d -t fleet-claude -n acme-web"
  assert_not_called tmux "-n acme-api"
}

test_runners_fails_when_nothing_is_configured() {
  render_runners
  sed -i.bak "s#^ROOT=.*#ROOT=\"$DK_TMP/empty-root\"#" "$DK_TMP/runners"
  install_tmux_stub
  capture "$DK_TMP/runners" start
  assert_ne 0 "$status"
  assert_contains "$out" "no runners configured"
}

test_runners_fails_for_an_unknown_repo_filter() {
  AGENTS="claude"
  prepare_runner_root
  capture "$DK_TMP/runners" start not-a-repo
  assert_ne 0 "$status"
  assert_contains "$out" "no runners configured for not-a-repo"
}

test_runners_ls_lists_the_directories() {
  AGENTS="claude codex"
  prepare_runner_root
  capture "$DK_TMP/runners" ls
  assert_contains "$out" "acme-api-claude  ->  $DK_TMP/runners-root/acme-api-claude"
}

test_runners_logs_requires_both_arguments() {
  prepare_runner_root
  capture "$DK_TMP/runners" logs acme-api
  assert_ne 0 "$status"
  assert_contains "$out" "usage: runners logs"
}

test_runners_logs_reports_when_there_are_none() {
  prepare_runner_root
  capture "$DK_TMP/runners" logs acme-api claude
  assert_ne 0 "$status"
  assert_contains "$out" "no diagnostic logs yet"
}

test_runners_help_lists_the_commands() {
  render_runners
  install_tmux_stub
  capture "$DK_TMP/runners" help
  assert_eq 0 "$status"
  assert_contains "$out" "runners start"
  assert_contains "$out" "runners status"
}

dk_run_tests
