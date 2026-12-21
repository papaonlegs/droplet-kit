#!/usr/bin/env bash
# Unit tests for lib/secrets.sh -- the pluggable credential backends.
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
  # shellcheck source=lib/secrets.sh
  . "$DK_ROOT/lib/secrets.sh"
  unset DK_SECRET_DO_TOKEN DK_SECRET_GITHUB_PAT DK_SECRET_ANTHROPIC_API_KEY \
        DK_SECRET_OPENAI_API_KEY DK_SECRET_CLAUDE_CODE_OAUTH_TOKEN \
        DK_SECRET_CODEX_AUTH_JSON 2>/dev/null || true
}

# ------------------------------------------------------- physical names
test_physical_names_per_backend() {
  SECRET_BACKEND="env"
  assert_eq "DK_SECRET_DO_TOKEN" "$(secret_physical_name do-token)"
  assert_eq "DK_SECRET_CLAUDE_CODE_OAUTH_TOKEN" "$(secret_physical_name claude-code-oauth-token)"

  SECRET_BACKEND=file SECRET_DIR=/secrets SECRET_PREFIX=agents-
  assert_eq "/secrets/agents-do-token" "$(secret_physical_name do-token)"

  SECRET_BACKEND=gcloud SECRET_PREFIX=myapp-
  assert_eq "myapp-github-pat" "$(secret_physical_name github-pat)"
}

test_physical_name_fails_for_an_unknown_backend() {
  SECRET_BACKEND=vault
  assert_fail secret_physical_name do-token
}

# --------------------------------------------------------- env backend
test_env_backend_reads_the_variable() {
  SECRET_BACKEND="env"
  export DK_SECRET_DO_TOKEN="dop_v1_test"
  assert_eq "dop_v1_test" "$(secret_opt do-token)"
  assert_eq "dop_v1_test" "$(secret do-token)"
  assert_ok secret_exists do-token
}

test_env_backend_is_empty_when_unset() {
  SECRET_BACKEND="env"
  assert_eq "" "$(secret_opt do-token)"
  assert_fail secret_exists do-token
}

test_required_secret_dies_with_the_expected_location() {
  SECRET_BACKEND="env"
  capture secret do-token
  assert_ne 0 "$status"
  assert_contains "$out" "missing required secret 'do-token'"
  assert_contains "$out" "DK_SECRET_DO_TOKEN"
}

# -------------------------------------------------------- file backend
test_file_backend_reads_the_file() {
  SECRET_BACKEND=file SECRET_DIR="$DK_TMP/secrets" SECRET_PREFIX=agents-
  mkdir -p "$SECRET_DIR"
  printf 'from-a-file' > "$SECRET_DIR/agents-github-pat"
  assert_eq "from-a-file" "$(secret_opt github-pat)"
}

test_file_backend_strips_one_trailing_newline() {
  SECRET_BACKEND=file SECRET_DIR="$DK_TMP/secrets" SECRET_PREFIX=agents-
  mkdir -p "$SECRET_DIR"
  printf 'value\n' > "$SECRET_DIR/agents-github-pat"
  assert_eq "value" "$(secret_opt github-pat)"
}

test_file_backend_keeps_internal_newlines() {
  SECRET_BACKEND=file SECRET_DIR="$DK_TMP/secrets" SECRET_PREFIX=agents-
  mkdir -p "$SECRET_DIR"
  printf '{\n  "a": 1\n}\n' > "$SECRET_DIR/agents-codex-auth-json"
  assert_contains "$(secret_opt codex-auth-json)" '"a": 1'
  assert_eq 2 "$(secret_opt codex-auth-json | wc -l | tr -d ' ')"
}

test_file_backend_is_empty_when_the_file_is_absent() {
  SECRET_BACKEND=file SECRET_DIR="$DK_TMP/none" SECRET_PREFIX=agents-
  assert_eq "" "$(secret_opt github-pat)"
  assert_fail secret_exists github-pat
}

# ------------------------------------------------------ gcloud backend
test_gcloud_backend_shells_out_to_gcloud() {
  dk_use_stubs gcloud
  SECRET_BACKEND=gcloud SECRET_PREFIX=agents- GCP_PROJECT_ID=proj-123
  export DK_FAKE_GCLOUD_DIR="$DK_TMP/gcloud"
  mkdir -p "$DK_FAKE_GCLOUD_DIR"
  printf 'from-secret-manager' > "$DK_FAKE_GCLOUD_DIR/agents-do-token"

  assert_eq "from-secret-manager" "$(secret_opt do-token)"
  assert_called gcloud "--secret agents-do-token"
  assert_called gcloud "--project proj-123"
}

test_gcloud_backend_is_empty_for_a_missing_secret() {
  dk_use_stubs gcloud
  SECRET_BACKEND=gcloud SECRET_PREFIX=agents- GCP_PROJECT_ID=proj-123
  export DK_FAKE_GCLOUD_DIR="$DK_TMP/gcloud"
  mkdir -p "$DK_FAKE_GCLOUD_DIR"
  assert_eq "" "$(secret_opt do-token)"
}

# ---------------------------------------------- per-agent requirements
test_required_credentials_for_known_agents() {
  local got
  got="$(required_credentials_for_agents claude codex)"
  assert_contains "$got" "claude:claude-code-oauth-token,anthropic-api-key"
  assert_contains "$got" "codex:codex-auth-json,openai-api-key"
}

test_unknown_agents_carry_no_credential_requirement() {
  assert_eq "" "$(required_credentials_for_agents my-own-agent)"
}

test_check_agent_credentials_accepts_the_subscription_credential() {
  SECRET_BACKEND="env"
  export DK_SECRET_CLAUDE_CODE_OAUTH_TOKEN="oauth"
  assert_ok check_agent_credentials claude
}

test_check_agent_credentials_accepts_the_api_key_fallback() {
  SECRET_BACKEND="env"
  export DK_SECRET_ANTHROPIC_API_KEY="sk-ant-test"
  assert_ok check_agent_credentials claude
}

test_check_agent_credentials_rejects_a_missing_pair() {
  SECRET_BACKEND="env"
  capture check_agent_credentials claude
  assert_ne 0 "$status"
  assert_contains "$out" "agent 'claude' needs secret"
}

test_check_agent_credentials_checks_every_agent() {
  SECRET_BACKEND="env"
  export DK_SECRET_CLAUDE_CODE_OAUTH_TOKEN="oauth"
  capture check_agent_credentials claude codex
  assert_ne 0 "$status"
  assert_contains "$out" "agent 'codex' needs secret"

  export DK_SECRET_OPENAI_API_KEY="sk-test"
  assert_ok check_agent_credentials claude codex
}

test_check_agent_credentials_passes_for_an_unknown_agent() {
  SECRET_BACKEND="env"
  assert_ok check_agent_credentials some-other-agent
}

dk_run_tests
