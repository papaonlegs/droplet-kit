#!/usr/bin/env bash
# Argument-parsing tests for every operator script: --help works without any
# configuration or tooling, and bad input is rejected before anything happens.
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

DK_SCRIPTS="spinup-droplet.sh destroy-droplet.sh setup-runners.sh
            sync-github-secrets.sh install-workflows.sh connect-droplet.sh doctor.sh"

dk_setup() {
  dk_reset_config_env
  # An empty PATH-ish environment is not needed: --help must not reach any tool.
}

run_script() { capture "$DK_ROOT/bin/$1" "${@:2}"; }

test_every_script_has_a_help_flag() {
  local script
  for script in $DK_SCRIPTS; do
    run_script "$script" --help
    assert_eq 0 "$status" "$script --help should exit 0, got: $out"
    assert_contains "$out" "bin/$script" "$script --help should show its usage"
  done
}

test_every_script_has_a_short_help_flag() {
  local script
  for script in $DK_SCRIPTS; do
    run_script "$script" -h
    assert_eq 0 "$status" "$script -h should exit 0"
  done
}

test_every_script_rejects_an_unknown_option() {
  local script
  for script in $DK_SCRIPTS; do
    run_script "$script" --definitely-not-an-option
    assert_ne 0 "$status" "$script should reject an unknown option"
    assert_contains "$out" "unknown option" "$script should say which option is unknown"
  done
}

test_scripts_without_positionals_reject_one() {
  local script
  for script in sync-github-secrets.sh install-workflows.sh doctor.sh; do
    run_script "$script" stray-argument
    assert_ne 0 "$status" "$script should reject a positional argument"
    assert_contains "$out" "unexpected argument"
  done
}

test_scripts_with_one_positional_reject_a_second() {
  local script
  for script in spinup-droplet.sh destroy-droplet.sh connect-droplet.sh; do
    run_script "$script" one two
    assert_ne 0 "$status" "$script should reject a second positional argument"
    assert_contains "$out" "unexpected argument: two"
  done
}

test_option_values_are_required() {
  run_script spinup-droplet.sh --region
  assert_ne 0 "$status"
  assert_contains "$out" "--region needs a value"

  run_script setup-runners.sh --version
  assert_ne 0 "$status"
  assert_contains "$out" "--version needs a value"

  run_script sync-github-secrets.sh --repo
  assert_ne 0 "$status"
  assert_contains "$out" "--repo needs a value"
}

test_spinup_help_documents_the_important_options() {
  run_script spinup-droplet.sh --help
  assert_contains "$out" "--print-cloud-init"
  assert_contains "$out" "--dry-run"
  assert_contains "$out" "--config"
}

test_setup_runners_help_documents_remove() {
  run_script setup-runners.sh --help
  assert_contains "$out" "--remove"
}

# --------------------------------------------------- config-driven checks
test_spinup_rejects_an_invalid_droplet_name_argument() {
  run_script spinup-droplet.sh "bad name"
  assert_ne 0 "$status"
  assert_contains "$out" "invalid DROPLET_NAME"
}

test_spinup_rejects_a_missing_config_file() {
  run_script spinup-droplet.sh --config "$DK_TMP/nope.conf"
  assert_ne 0 "$status"
  assert_contains "$out" "config file not found"
}

test_spinup_print_cloud_init_needs_no_tooling_or_secrets() {
  run_script spinup-droplet.sh --print-cloud-init
  assert_eq 0 "$status"
  assert_contains "$out" "#cloud-config"
}

test_spinup_requires_an_owner_when_repos_are_configured() {
  dk_write_config >/dev/null <<'EOF'
REPOS="a-repo"
EOF
  run_script spinup-droplet.sh
  assert_ne 0 "$status"
  assert_contains "$out" "GITHUB_OWNER is required"
}

test_runner_and_secret_scripts_require_owner_and_repos() {
  local script
  for script in setup-runners.sh sync-github-secrets.sh install-workflows.sh; do
    run_script "$script"
    assert_ne 0 "$status" "$script should refuse to run unconfigured"
    assert_contains "$out" "is required" "$script should say what is missing"
  done
}

test_setup_runners_rejects_a_repo_outside_the_configured_list() {
  dk_write_config >/dev/null <<'EOF'
GITHUB_OWNER=acme
REPOS="acme-api acme-web"
EOF
  run_script setup-runners.sh acme-other
  assert_ne 0 "$status"
  assert_contains "$out" "is not in REPOS"
}

test_sync_secrets_rejects_a_repo_outside_the_configured_list() {
  dk_write_config >/dev/null <<'EOF'
GITHUB_OWNER=acme
REPOS="acme-api"
EOF
  run_script sync-github-secrets.sh --repo acme-other
  assert_ne 0 "$status"
  assert_contains "$out" "is not in REPOS"
}

test_sync_secrets_rejects_an_invalid_repo_name() {
  dk_write_config >/dev/null <<'EOF'
GITHUB_OWNER=acme
REPOS="acme-api"
EOF
  run_script sync-github-secrets.sh --repo "acme/api"
  assert_ne 0 "$status"
  assert_contains "$out" "invalid repo name"
}

test_doctor_reports_configuration_and_tool_status() {
  run_script doctor.sh
  # The exit status depends on what is installed; the report must be there.
  assert_contains "$out" "Configuration"
  assert_contains "$out" "Tools"
  assert_contains "$out" "Secrets"
}

dk_run_tests
