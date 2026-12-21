#!/usr/bin/env bash
# Unit tests for the validation helpers in lib/config.sh.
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
}

# -------------------------------------------------------- droplet names
test_valid_droplet_names() {
  assert_ok validate_droplet_name "droplet-kit"
  assert_ok validate_droplet_name "agents"
  assert_ok validate_droplet_name "box1.example"
  assert_ok validate_droplet_name "A1"
}

test_invalid_droplet_names() {
  assert_fail validate_droplet_name ""
  assert_fail validate_droplet_name "-leading"
  assert_fail validate_droplet_name "trailing-"
  assert_fail validate_droplet_name "has space"
  assert_fail validate_droplet_name "has_underscore"
  assert_fail validate_droplet_name "semi;colon"
  assert_fail validate_droplet_name "sub\$shell"
  assert_fail validate_droplet_name "$(printf 'a%.0s' $(seq 1 64))"
}

# --------------------------------------------------------- github names
test_valid_github_owners() {
  assert_ok validate_github_owner "acme"
  assert_ok validate_github_owner "acme-corp"
  assert_ok validate_github_owner "a"
  assert_ok validate_github_owner "User123"
}

test_invalid_github_owners() {
  assert_fail validate_github_owner ""
  assert_fail validate_github_owner "-acme"
  assert_fail validate_github_owner "acme-"
  assert_fail validate_github_owner "acme--corp"
  assert_fail validate_github_owner "acme/repo"
  assert_fail validate_github_owner "acme corp"
  assert_fail validate_github_owner "acme_corp"
  assert_fail validate_github_owner "$(printf 'a%.0s' $(seq 1 40))"
}

test_valid_repo_names() {
  assert_ok validate_repo_name "api"
  assert_ok validate_repo_name "acme-web"
  assert_ok validate_repo_name "dot.net_thing-1"
}

test_invalid_repo_names() {
  assert_fail validate_repo_name ""
  assert_fail validate_repo_name "."
  assert_fail validate_repo_name ".."
  assert_fail validate_repo_name "owner/repo"
  assert_fail validate_repo_name "has space"
  assert_fail validate_repo_name 'rm -rf /'
}

# ----------------------------------------------------------- do + agent
test_valid_do_slugs() {
  assert_ok validate_do_slug "lon1"
  assert_ok validate_do_slug "s-4vcpu-8gb"
  assert_ok validate_do_slug "ubuntu-24-04-x64"
}

test_invalid_do_slugs() {
  assert_fail validate_do_slug ""
  assert_fail validate_do_slug "LON1"
  assert_fail validate_do_slug "lon 1"
  assert_fail validate_do_slug "lon1;rm"
}

test_valid_agent_names() {
  assert_ok validate_agent_name "claude"
  assert_ok validate_agent_name "codex"
  assert_ok validate_agent_name "my-agent-2"
}

test_invalid_agent_names() {
  assert_fail validate_agent_name ""
  assert_fail validate_agent_name "Claude"
  assert_fail validate_agent_name "two words"
  assert_fail validate_agent_name "sub\$shell"
}

test_valid_unix_users() {
  assert_ok validate_unix_user "agent"
  assert_ok validate_unix_user "_svc"
  assert_ok validate_unix_user "build-bot1"
}

test_invalid_unix_users() {
  assert_fail validate_unix_user ""
  assert_fail validate_unix_user "1agent"
  assert_fail validate_unix_user "Agent"
  assert_fail validate_unix_user "agent user"
  assert_fail validate_unix_user "root:x"
}

test_secret_backends() {
  assert_ok validate_secret_backend env
  assert_ok validate_secret_backend file
  assert_ok validate_secret_backend gcloud
  assert_fail validate_secret_backend ""
  assert_fail validate_secret_backend vault
  assert_fail validate_secret_backend ENV
}

# ------------------------------------------------------- validate_config
test_default_config_validates() {
  assert_ok validate_config ""
}

test_validate_config_rejects_a_bad_droplet_name() {
  DROPLET_NAME="bad name"
  capture validate_config ""
  assert_ne 0 "$status"
  assert_contains "$out" "invalid DROPLET_NAME"
}

test_validate_config_rejects_a_bad_region() {
  DO_REGION="LON1"
  capture validate_config ""
  assert_ne 0 "$status"
  assert_contains "$out" "invalid DO_REGION"
}

test_validate_config_rejects_a_non_numeric_node_major() {
  NODE_MAJOR="twenty"
  capture validate_config ""
  assert_ne 0 "$status"
  assert_contains "$out" "invalid NODE_MAJOR"
}

test_validate_config_rejects_a_workspace_with_a_slash() {
  WORKSPACE_NAME="a/b"
  capture validate_config ""
  assert_ne 0 "$status"
  assert_contains "$out" "invalid WORKSPACE_NAME"
}

test_validate_config_rejects_an_empty_agent_list() {
  AGENTS=""
  capture validate_config ""
  assert_ne 0 "$status"
  assert_contains "$out" "at least one agent"
}

test_validate_config_rejects_a_bad_agent_in_the_list() {
  AGENTS="claude Codex"
  capture validate_config ""
  assert_ne 0 "$status"
  assert_contains "$out" "invalid agent name: 'Codex'"
}

test_validate_config_rejects_a_bad_repo_in_the_list() {
  REPOS="good-repo bad/repo"
  capture validate_config ""
  assert_ne 0 "$status"
  assert_contains "$out" "invalid repo name: 'bad/repo'"
}

test_gcloud_backend_requires_a_project() {
  SECRET_BACKEND="gcloud"
  GCP_PROJECT_ID=""
  capture validate_config ""
  assert_ne 0 "$status"
  assert_contains "$out" "requires GCP_PROJECT_ID"

  GCP_PROJECT_ID="some-project"
  assert_ok validate_config ""
}

test_owner_requirement_is_enforced_only_when_asked() {
  GITHUB_OWNER=""
  assert_ok validate_config ""
  capture validate_config "owner"
  assert_ne 0 "$status"
  assert_contains "$out" "GITHUB_OWNER is required"
}

test_repos_requirement_is_enforced_only_when_asked() {
  GITHUB_OWNER="acme"
  REPOS=""
  assert_ok validate_config "owner"
  capture validate_config "owner repos"
  assert_ne 0 "$status"
  assert_contains "$out" "REPOS is required"
}

test_a_configured_owner_is_still_validated_without_the_requirement() {
  GITHUB_OWNER="not a name"
  capture validate_config ""
  assert_ne 0 "$status"
  assert_contains "$out" "invalid GITHUB_OWNER"
}

test_unknown_requirement_is_a_programming_error() {
  capture validate_config "nonsense"
  assert_ne 0 "$status"
  assert_contains "$out" "unknown requirement"
}

dk_run_tests
