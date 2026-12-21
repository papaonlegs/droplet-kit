#!/usr/bin/env bash
# Unit tests for lib/provision.sh -- the env file and remote bootstrap that get
# pushed over SSH. Nothing here opens a connection.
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
  # curl is stubbed for the GitHub App token exchange; openssl is real, so the
  # JWT below is genuinely signed.
  dk_use_stubs curl
  dk_load_config "$DROPLET_KIT_CONFIG"
  # shellcheck source=lib/github_app.sh
  . "$DK_ROOT/lib/github_app.sh"
  # shellcheck source=lib/provision.sh
  . "$DK_ROOT/lib/provision.sh"
  SECRET_BACKEND="env"
  unset DK_SECRET_DO_TOKEN DK_SECRET_GITHUB_PAT DK_SECRET_ANTHROPIC_API_KEY \
        DK_SECRET_OPENAI_API_KEY DK_SECRET_CLAUDE_CODE_OAUTH_TOKEN \
        DK_SECRET_CODEX_AUTH_JSON DK_SECRET_GITHUB_APP_ID \
        DK_SECRET_GITHUB_APP_INSTALLATION_ID DK_SECRET_GITHUB_APP_PRIVATE_KEY \
        2>/dev/null || true
}

# ------------------------------------------------------------- shquote
test_shquote_wraps_plain_values() {
  assert_eq "'plain'" "$(shquote plain)"
  assert_eq "''" "$(shquote "")"
}

test_shquote_survives_embedded_single_quotes() {
  local value="it's a 'value'"
  # The quoted form must evaluate back to the original.
  assert_eq "$value" "$(eval "printf '%s' $(shquote "$value")")"
}

test_shquote_survives_shell_metacharacters() {
  local value='$(rm -rf /) `whoami` && echo pwned'
  assert_eq "$value" "$(eval "printf '%s' $(shquote "$value")")"
}

# -------------------------------------------------------- the env file
test_env_file_prefers_the_oauth_token_over_the_api_key() {
  export DK_SECRET_GITHUB_PAT="ghp_x"
  export DK_SECRET_CLAUDE_CODE_OAUTH_TOKEN="oauth-token"
  export DK_SECRET_ANTHROPIC_API_KEY="sk-ant-x"
  local got
  got="$(dk_build_env_file)"
  assert_contains "$got" "export CLAUDE_CODE_OAUTH_TOKEN='oauth-token'"
  assert_not_contains "$got" "ANTHROPIC_API_KEY"
}

test_env_file_falls_back_to_the_anthropic_api_key() {
  export DK_SECRET_ANTHROPIC_API_KEY="sk-ant-x"
  local got
  got="$(dk_build_env_file)"
  assert_contains "$got" "export ANTHROPIC_API_KEY='sk-ant-x'"
  assert_not_contains "$got" "CLAUDE_CODE_OAUTH_TOKEN"
}

test_env_file_exports_the_gh_token_when_a_pat_exists() {
  export DK_SECRET_GITHUB_PAT="ghp_x"
  assert_contains "$(dk_build_env_file)" "export GH_TOKEN='ghp_x'"
}

test_env_file_omits_the_gh_token_when_there_is_no_pat() {
  assert_not_contains "$(dk_build_env_file)" "GH_TOKEN"
}

test_env_file_exports_the_openai_key_when_present() {
  export DK_SECRET_OPENAI_API_KEY="sk-openai"
  assert_contains "$(dk_build_env_file)" "export OPENAI_API_KEY='sk-openai'"
}

test_env_file_is_valid_shell() {
  export DK_SECRET_GITHUB_PAT="ghp_x"
  export DK_SECRET_CLAUDE_CODE_OAUTH_TOKEN="it's complicated"
  dk_build_env_file > "$DK_TMP/env"
  assert_ok bash -n "$DK_TMP/env"
  # And sourcing it yields the original value back.
  assert_eq "it's complicated" "$(. "$DK_TMP/env"; printf '%s' "$CLAUDE_CODE_OAUTH_TOKEN")"
}

test_env_file_carries_a_do_not_commit_banner() {
  assert_contains "$(dk_build_env_file)" "do not commit"
}

# ----------------------------------------------------- extra env secrets
test_extra_env_secrets_are_exported_when_present() {
  EXTRA_ENV_SECRETS="MY_TOKEN=github-pat"
  export DK_SECRET_GITHUB_PAT="ghp_x"
  assert_contains "$(dk_extra_env_exports)" "export MY_TOKEN='ghp_x'"
}

test_extra_env_secrets_are_skipped_when_absent() {
  EXTRA_ENV_SECRETS="MY_TOKEN=github-pat"
  assert_eq "" "$(dk_extra_env_exports)"
}

test_extra_env_secrets_reject_a_malformed_pair() {
  EXTRA_ENV_SECRETS="JUST_A_NAME"
  capture dk_extra_env_exports
  assert_ne 0 "$status"
  assert_contains "$out" "not NAME=secret-name"
}

test_extra_env_secrets_reject_an_invalid_variable_name() {
  EXTRA_ENV_SECRETS="not-a-var=github-pat"
  capture dk_extra_env_exports
  assert_ne 0 "$status"
  assert_contains "$out" "invalid variable name"
}

# -------------------------------------------------- remote bootstrap
test_remote_script_is_valid_bash() {
  dk_remote_provision_script > "$DK_TMP/remote.sh"
  assert_ok bash -n "$DK_TMP/remote.sh"
}

test_remote_script_sets_strict_mode_and_locks_down_the_env_file() {
  local got
  got="$(dk_remote_provision_script)"
  assert_contains "$got" "set -euo pipefail"
  assert_contains "$got" "umask 077"
  assert_contains "$got" 'chmod 600 "$ENV_FILE"'
}

test_remote_script_contains_no_literal_secret() {
  export DK_SECRET_GITHUB_PAT="ghp_supersecret"
  export DK_SECRET_CLAUDE_CODE_OAUTH_TOKEN="oauth-supersecret"
  local got
  got="$(dk_remote_provision_script)"
  assert_not_contains "$got" "ghp_supersecret"
  assert_not_contains "$got" "oauth-supersecret"
}

test_remote_script_clones_each_repo_once() {
  local got
  got="$(dk_remote_provision_script)"
  assert_contains "$got" 'for r in ${REPOS:-}'
  assert_contains "$got" 'if [ ! -d "$WORKSPACE/$r" ]'
  assert_contains "$got" "gh repo clone"
}

# -------------------------------------------------- env assignments
test_provision_env_exports_carry_base64_values() {
  export DK_SECRET_GITHUB_PAT="ghp_x"
  export DK_SECRET_CLAUDE_CODE_OAUTH_TOKEN="oauth"
  local got env_b64 decoded
  got="$(dk_provision_env_exports)"
  assert_contains "$got" "export ENV_B64="
  assert_contains "$got" "export AGENT_USER='agent'"
  assert_contains "$got" "export ENV_FILE='/home/agent/.droplet-kit-env'"
  assert_contains "$got" "export WORKSPACE='/home/agent/work'"
  # The raw secret never appears in the clear.
  assert_not_contains "$got" "ghp_x"
  # ...but decodes back to the env file.
  env_b64="$(printf '%s' "$got" | sed -n "s/^export ENV_B64='\([^']*\)'$/\1/p")"
  decoded="$(unb64 "$env_b64")"
  assert_contains "$decoded" "export GH_TOKEN='ghp_x'"
}

test_provision_env_exports_skip_codex_when_it_is_not_an_agent() {
  AGENTS="claude"
  export DK_SECRET_CODEX_AUTH_JSON='{"tokens":"secret"}'
  local got
  got="$(dk_provision_env_exports)"
  assert_contains "$got" "export CODEX_AUTH_B64=''"
}

test_provision_env_exports_include_codex_auth_when_configured() {
  AGENTS="claude codex"
  export DK_SECRET_CODEX_AUTH_JSON='{"tokens":"secret"}'
  local got codex_b64
  got="$(dk_provision_env_exports)"
  assert_not_contains "$got" '{"tokens":"secret"}'
  codex_b64="$(printf '%s' "$got" | sed -n "s/^export CODEX_AUTH_B64='\([^']*\)'$/\1/p")"
  assert_eq '{"tokens":"secret"}' "$(unb64 "$codex_b64")"
}

test_provision_env_exports_survive_being_sourced_by_the_remote_shell() {
  export DK_SECRET_GITHUB_PAT="it's tricky"
  # They are now the opening lines of the piped script rather than an argv
  # prefix, so what matters is that a shell can evaluate them as statements.
  assert_ok eval "$(dk_provision_env_exports)
true"
}

# ------------------------------------------------ GitHub App credential
#
# A classic PAT scoped repo+workflow is account-wide and lives until revoked. An
# App installation token is scoped to the App's repositories and expires in about
# an hour. The App's private key is the more valuable secret of the two, so it is
# minted HERE, on the operator's machine, and only the token goes to the droplet.

app_fixture() {
  # A real throwaway key: the JWT is genuinely signed, so a malformed PEM or a
  # broken base64url would fail here rather than in production.
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 \
    -out "$DK_TMP/app.pem" 2>/dev/null
  export DK_SECRET_GITHUB_APP_ID="123456"
  export DK_SECRET_GITHUB_APP_INSTALLATION_ID="7891011"
  DK_SECRET_GITHUB_APP_PRIVATE_KEY="$(cat "$DK_TMP/app.pem")"
  export DK_SECRET_GITHUB_APP_PRIVATE_KEY
}

test_the_app_is_preferred_over_a_pat() {
  app_fixture
  export DK_SECRET_GITHUB_PAT="ghp_should_not_be_used"
  local got env_b64 decoded
  got="$(dk_provision_env_exports)"
  env_b64="$(printf '%s' "$got" | sed -n "s/^export ENV_B64='\([^']*\)'$/\1/p")"
  decoded="$(unb64 "$env_b64")"
  assert_contains "$decoded" "ghs_FAKE_INSTALLATION_TOKEN"
  assert_not_contains "$decoded" "ghp_should_not_be_used"
}

test_the_app_private_key_never_reaches_the_droplet() {
  # The decisive property. The key can mint tokens for the installation
  # indefinitely, so it must not travel with the short-lived token it produced.
  app_fixture
  local got env_b64 decoded
  got="$(dk_provision_env_exports)"
  assert_not_contains "$got" "BEGIN PRIVATE KEY"
  assert_not_contains "$got" "BEGIN RSA PRIVATE KEY"
  env_b64="$(printf '%s' "$got" | sed -n "s/^export ENV_B64='\([^']*\)'$/\1/p")"
  decoded="$(unb64 "$env_b64")"
  assert_not_contains "$decoded" "PRIVATE KEY"
  assert_not_contains "$decoded" "123456"
}

test_an_app_token_is_actually_exchanged_for() {
  app_fixture
  dk_provision_env_exports >/dev/null
  assert_called curl "app/installations/7891011/access_tokens"
}

test_the_jwt_is_not_in_the_process_list() {
  # It goes to curl in a header FILE (-H @file), not on the command line, so it
  # is not readable from another process while the request is in flight.
  app_fixture
  dk_provision_env_exports >/dev/null
  local calls
  calls="$(dk_calls curl)"
  assert_contains "$calls" "-H @"
  assert_not_contains "$calls" "Authorization: Bearer ey"
}

test_it_falls_back_to_a_pat_when_no_app_is_configured() {
  export DK_SECRET_GITHUB_PAT="ghp_fallback"
  local got env_b64 decoded
  got="$(dk_provision_env_exports)"
  env_b64="$(printf '%s' "$got" | sed -n "s/^export ENV_B64='\([^']*\)'$/\1/p")"
  decoded="$(unb64 "$env_b64")"
  assert_contains "$decoded" "ghp_fallback"
  assert_not_called curl "access_tokens"
}

test_the_credential_kind_is_reported() {
  assert_eq none "$(dk_github_token_kind)"
  export DK_SECRET_GITHUB_PAT="ghp_x"
  assert_eq pat "$(dk_github_token_kind)"
  app_fixture
  assert_eq app "$(dk_github_token_kind)"
}

# ------------------------------------------------------ readiness probe
test_readiness_probe_checks_the_provisioned_artefacts() {
  local got
  got="$(dk_readiness_probe)"
  assert_contains "$got" "id agent"
  assert_contains "$got" "command -v node"
  assert_contains "$got" "command -v gh"
  assert_contains "$got" "test -x /usr/local/bin/agents"
}

test_readiness_probe_follows_a_custom_agent_user() {
  AGENT_USER=builder
  assert_contains "$(dk_readiness_probe)" "id builder"
}

dk_run_tests
