#!/usr/bin/env bash
# End-to-end tests for bin/setup-runners.sh against stubbed gh/curl/tar/sudo.
# No runner is registered with GitHub and nothing is installed system-wide.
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
  dk_use_stubs gh curl tar sudo ldconfig hostname
  export HOME="$DK_TMP/home"
  mkdir -p "$HOME"

  dk_write_config >/dev/null <<EOF
GITHUB_OWNER=acme
REPOS="acme-api acme-web"
AGENTS="claude codex"
RUNNER_LABEL=fleet
AGENT_USER=$(id -un)
RUNNER_ROOT=$DK_TMP/actions-runners
EOF
}

setup_runners() { capture "$DK_ROOT/bin/setup-runners.sh" "$@"; }

runner_root() { printf '%s/actions-runners' "$DK_TMP"; }

test_registers_one_runner_per_repo_and_agent() {
  setup_runners --version 2.300.0
  assert_eq 0 "$status" "$out"
  assert_called gh "/repos/acme/acme-api/actions/runners/registration-token"
  assert_called gh "/repos/acme/acme-web/actions/runners/registration-token"
  # Four runners: 2 repos x 2 agents.
  assert_eq 4 "$(dk_calls gh | grep -c registration-token)"
}

test_configures_each_runner_with_the_right_url_labels_and_name() {
  setup_runners --version 2.300.0
  assert_eq 0 "$status" "$out"
  local calls
  calls="$(dk_calls config.sh)"
  assert_contains "$calls" "--url https://github.com/acme/acme-api"
  assert_contains "$calls" "--labels fleet,claude"
  assert_contains "$calls" "--labels fleet,codex"
  assert_contains "$calls" "--name testbox-acme-api-claude"
  assert_contains "$calls" "--unattended"
  assert_contains "$calls" "--replace"
  assert_contains "$calls" "--work _work"
}

test_downloads_the_runner_tarball_once_and_caches_it() {
  setup_runners --version 2.300.0
  assert_eq 0 "$status" "$out"
  assert_called curl "actions-runner-linux-x64-2.300.0.tar.gz"
  assert_file_exists "$HOME/.cache/droplet-kit/actions-runner/actions-runner-linux-x64-2.300.0.tar.gz"

  : > "$DK_STUB_LOG"
  setup_runners --version 2.300.0
  assert_not_called curl "releases/download"
}

test_resolves_the_latest_version_when_none_is_given() {
  export DK_FAKE_RUNNER_VERSION="v2.321.0"
  setup_runners
  assert_eq 0 "$status" "$out"
  assert_called curl "api.github.com/repos/actions/runner/releases/latest"
  assert_called curl "actions-runner-linux-x64-2.321.0.tar.gz"
}

test_is_idempotent_for_already_configured_runners() {
  setup_runners --version 2.300.0
  assert_eq 0 "$status" "$out"
  : > "$DK_STUB_LOG"
  setup_runners --version 2.300.0
  assert_eq 0 "$status" "$out"
  assert_contains "$out" "already configured"
  assert_not_called gh "registration-token"
  assert_not_called config.sh "--unattended"
}

test_limits_work_to_one_repo_when_asked() {
  setup_runners acme-web --version 2.300.0
  assert_eq 0 "$status" "$out"
  assert_called gh "/repos/acme/acme-web/actions/runners/registration-token"
  assert_not_called gh "/repos/acme/acme-api/"
}

test_installs_the_rendered_runners_manager() {
  setup_runners --version 2.300.0
  assert_eq 0 "$status" "$out"
  assert_called sudo "install -m 0755"
  assert_called sudo "/usr/local/bin/runners"
  assert_contains "$out" "installed /usr/local/bin/runners"
}

test_installs_libicu_only_when_it_is_missing() {
  setup_runners --version 2.300.0
  assert_not_called sudo "libicu74"

  : > "$DK_STUB_LOG"
  rm -rf "$(runner_root)"
  export DK_FAKE_LIBICU_MISSING=1
  setup_runners --version 2.300.0
  assert_called sudo "apt-get install -y -qq libicu74"
}

test_dry_run_registers_nothing() {
  setup_runners --version 2.300.0 --dry-run
  assert_eq 0 "$status" "$out"
  assert_contains "$out" "DRY-RUN:"
  assert_not_called config.sh
  assert_not_called sudo "install -m 0755"
}

test_remove_deregisters_and_deletes_the_directories() {
  setup_runners --version 2.300.0
  assert_eq 0 "$status" "$out"
  assert_file_exists "$(runner_root)/acme-api-claude/.runner"

  : > "$DK_STUB_LOG"
  setup_runners --remove
  assert_eq 0 "$status" "$out"
  assert_called gh "/repos/acme/acme-api/actions/runners/remove-token"
  assert_called config.sh "remove --token"
  assert_fail test -d "$(runner_root)/acme-api-claude"
  assert_contains "$out" "runner directories removed"
}

test_remove_is_quiet_when_nothing_is_configured() {
  setup_runners --remove
  assert_eq 0 "$status" "$out"
  assert_not_called gh "remove-token"
}

test_fails_when_gh_is_not_authenticated() {
  export DK_FAKE_GH_UNAUTH=1
  setup_runners --version 2.300.0
  assert_ne 0 "$status"
  assert_contains "$out" "gh is not authenticated"
  assert_not_called curl
}

# ---------------------------------------------- repository visibility (H1)
#
# A self-hosted runner executes workflow code from any fork's pull request, as
# the user it runs as --- which on this box holds the GitHub PAT, both agent
# logins, root's SSH key and passwordless sudo. Attaching one to a public
# repository hands all of that to whoever opens a PR. Until this guard existed
# the rule was a sentence in the README's "what it deliberately does not do".

test_refuses_to_attach_a_runner_to_a_public_repo() {
  DK_FAKE_REPO_VISIBILITY=public setup_runners --version 2.300.0
  assert_ne 0 "$status" "a public repo must be refused"
  assert_contains "$out" "refusing to attach a self-hosted runner to acme/acme-api"
  assert_contains "$out" "public"
  # The decisive assertion: no registration token was ever minted.
  assert_not_called gh "registration-token"
  assert_fail test -d "$(runner_root)/acme-api-claude"
}

test_refuses_when_the_visibility_cannot_be_read() {
  # Fail closed. A control that proceeds when it cannot check is not a control.
  DK_FAKE_REPO_VISIBILITY='' setup_runners --version 2.300.0
  assert_ne 0 "$status" "an unreadable visibility must be refused"
  assert_contains "$out" "could not read the visibility"
  assert_not_called gh "registration-token"
}

test_an_internal_repo_is_allowed() {
  # GitHub Enterprise "internal" is not world-readable, so it is acceptable.
  DK_FAKE_REPO_VISIBILITY=internal setup_runners --version 2.300.0
  assert_eq 0 "$status" "$out"
  assert_called gh "registration-token"
}

test_the_check_runs_per_repo_not_once_up_front() {
  # So a repository flipped public between runs is still caught. With the probe
  # answering "public" every call, nothing registers at all.
  DK_FAKE_REPO_VISIBILITY=public setup_runners acme-web --version 2.300.0
  assert_ne 0 "$status"
  assert_not_called gh "registration-token"
}

# ------------------------------------------------------ --remove scope (M2)

test_remove_honours_the_repo_argument() {
  # `for repo in $REPOS` ignored the validated positional argument, so removing
  # one repo's runner deregistered every repo on the box and rm -rf'd their
  # directories --- taking down CI for repos the operator never named.
  setup_runners --version 2.300.0
  assert_eq 0 "$status" "$out"
  assert_ok test -d "$(runner_root)/acme-api-claude"
  assert_ok test -d "$(runner_root)/acme-web-claude"

  setup_runners acme-api --remove
  assert_eq 0 "$status" "$out"
  assert_fail test -d "$(runner_root)/acme-api-claude"
  assert_fail test -d "$(runner_root)/acme-api-codex"
  # The repo that was not named must be untouched.
  assert_ok test -d "$(runner_root)/acme-web-claude"
  assert_ok test -d "$(runner_root)/acme-web-codex"
}

dk_run_tests
