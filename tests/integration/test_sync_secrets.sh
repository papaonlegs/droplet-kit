#!/usr/bin/env bash
# End-to-end tests for bin/sync-github-secrets.sh against a stubbed gh.
# The stub records the secret NAME and the byte count only -- never the value.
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
  dk_use_stubs gh

  export SECRET_DIR_PATH="$DK_TMP/secrets"
  mkdir -p "$SECRET_DIR_PATH"
  printf 'claude-oauth-value' > "$SECRET_DIR_PATH/agents-claude-code-oauth-token"
  printf '{"codex":"auth"}'   > "$SECRET_DIR_PATH/agents-codex-auth-json"
  printf 'ghp_value'          > "$SECRET_DIR_PATH/agents-github-pat"

  dk_write_config >/dev/null <<EOF
GITHUB_OWNER=acme
REPOS="acme-api acme-web"
SECRET_BACKEND=file
SECRET_DIR=$DK_TMP/secrets
SECRET_PREFIX=agents-
EOF
}

sync() { capture "$DK_ROOT/bin/sync-github-secrets.sh" "$@"; }

test_sets_every_mapped_secret_on_every_repo() {
  sync
  assert_eq 0 "$status" "$out"
  assert_called gh "secret set CLAUDE_CODE_OAUTH_TOKEN --repo acme/acme-api"
  assert_called gh "secret set CODEX_AUTH_JSON --repo acme/acme-api"
  assert_called gh "secret set CLAUDE_CODE_OAUTH_TOKEN --repo acme/acme-web"
  assert_eq 4 "$(dk_calls gh | grep -c 'secret set')" "2 present secrets x 2 repos"
}

test_the_github_pat_is_not_mirrored_by_default() {
  # A GitHub credential in a repo's Actions secrets can be read back by anyone
  # with write access to that repo, using a one-line workflow. For a classic PAT
  # scoped repo+workflow that is account-wide, so it is opt-in, not a default.
  sync
  assert_eq 0 "$status" "$out"
  assert_not_called gh "secret set AGENTS_GH_PAT"
}

test_the_github_pat_is_mirrored_when_asked_for_explicitly() {
  dk_write_config >/dev/null <<EOF
GITHUB_OWNER=acme
REPOS="acme-api acme-web"
SECRET_BACKEND=file
SECRET_DIR=$DK_TMP/secrets
SECRET_PREFIX=agents-
GITHUB_SECRET_MAP="AGENTS_GH_PAT=github-pat"
EOF
  sync
  assert_eq 0 "$status" "$out"
  assert_called gh "secret set AGENTS_GH_PAT --repo acme/acme-api"
}

test_passes_the_value_on_stdin_not_on_the_command_line() {
  sync
  assert_not_called gh "claude-oauth-value"
  assert_not_called gh "ghp_value"
  # The stub records the byte count it received on stdin.
  assert_contains "$(dk_calls gh-secret-bytes)" "gh-secret-bytes CLAUDE_CODE_OAUTH_TOKEN 18"
}

test_skips_secrets_missing_from_the_backend() {
  sync
  assert_contains "$out" "skipping ANTHROPIC_API_KEY"
  assert_contains "$out" "skipping OPENAI_API_KEY"
  assert_not_called gh "secret set ANTHROPIC_API_KEY"
}

test_limits_to_one_repo_when_asked() {
  sync --repo acme-web
  assert_eq 0 "$status" "$out"
  assert_called gh "--repo acme/acme-web"
  assert_not_called gh "--repo acme/acme-api"
}

test_dry_run_sets_nothing() {
  sync --dry-run
  assert_eq 0 "$status" "$out"
  assert_contains "$out" "DRY-RUN: gh secret set CLAUDE_CODE_OAUTH_TOKEN --repo acme/acme-api"
  assert_not_called gh "secret set"
}

test_honours_a_custom_secret_map() {
  dk_write_config >/dev/null <<EOF
GITHUB_OWNER=acme
REPOS="acme-api"
SECRET_BACKEND=file
SECRET_DIR=$DK_TMP/secrets
SECRET_PREFIX=agents-
GITHUB_SECRET_MAP="MY_PAT=github-pat"
EOF
  sync
  assert_eq 0 "$status" "$out"
  assert_called gh "secret set MY_PAT --repo acme/acme-api"
  assert_eq 1 "$(dk_calls gh | grep -c 'secret set')"
}

test_rejects_a_malformed_secret_map() {
  dk_write_config >/dev/null <<EOF
GITHUB_OWNER=acme
REPOS="acme-api"
GITHUB_SECRET_MAP="JUST_A_NAME"
EOF
  sync
  assert_ne 0 "$status"
  assert_contains "$out" "not NAME=secret-name"
  assert_not_called gh "secret set"
}

test_rejects_an_invalid_secret_name_in_the_map() {
  dk_write_config >/dev/null <<EOF
GITHUB_OWNER=acme
REPOS="acme-api"
GITHUB_SECRET_MAP="not-a-name=github-pat"
EOF
  sync
  assert_ne 0 "$status"
  assert_contains "$out" "invalid secret name"
}

test_rejects_an_empty_secret_map() {
  dk_write_config >/dev/null <<EOF
GITHUB_OWNER=acme
REPOS="acme-api"
GITHUB_SECRET_MAP=
EOF
  sync
  assert_ne 0 "$status"
  assert_contains "$out" "GITHUB_SECRET_MAP is empty"
}

dk_run_tests
