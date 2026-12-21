#!/usr/bin/env bash
# End-to-end tests for bin/spinup-droplet.sh against stubbed doctl/ssh/scp.
# No DigitalOcean API is contacted and no droplet is created; the assertions are
# on the exact commands the script would have run.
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
  dk_use_stubs doctl ssh scp

  # Fake infrastructure state.
  export DK_FAKE_DROPLETS="$DK_TMP/droplets"
  export DK_FAKE_SSH_KEYS="$DK_TMP/sshkeys"
  export DK_FAKE_USERDATA_COPY="$DK_TMP/user-data-copy.yaml"
  export DK_STUB_SSH_STDIN="$DK_TMP/ssh-stdin"
  : > "$DK_FAKE_DROPLETS"
  : > "$DK_FAKE_SSH_KEYS"
  : > "$DK_STUB_SSH_STDIN"

  # Credentials, via the env backend.
  export DK_SECRET_DO_TOKEN="dop_v1_fake"
  export DK_SECRET_GITHUB_PAT="ghp_fake"
  export DK_SECRET_CLAUDE_CODE_OAUTH_TOKEN="claude-oauth-fake"
  export DK_SECRET_CODEX_AUTH_JSON='{"fake":"codex-auth"}'

  dk_write_config >/dev/null <<EOF
DROPLET_NAME=test-box
DO_REGION=fra1
DO_SIZE=s-1vcpu-1gb
GITHUB_OWNER=acme
REPOS="acme-api acme-web"
SSH_KEY_FILE=$DK_TMP/id_ed25519
SSH_KNOWN_HOSTS=$DK_TMP/known_hosts
SSH_WAIT_SECONDS=0
SECRET_BACKEND="env"
EOF
}

spinup() { capture "$DK_ROOT/bin/spinup-droplet.sh" "$@"; }

# --------------------------------------------------------- happy path
test_creates_the_droplet_with_the_configured_shape() {
  spinup
  assert_eq 0 "$status" "$out"
  assert_called doctl "compute droplet create test-box"
  assert_called doctl "--region fra1"
  assert_called doctl "--size s-1vcpu-1gb"
  assert_called doctl "--image ubuntu-24-04-x64"
  assert_called doctl "--tag-name droplet-kit"
  assert_called doctl "--user-data-file"
  assert_called doctl "--wait"
}

test_uploads_the_ssh_key_when_digitalocean_does_not_have_it() {
  spinup
  assert_called doctl "compute ssh-key import test-box-"
  assert_called doctl "--public-key-file $DK_TMP/id_ed25519.pub"
}

test_generates_a_key_pair_when_none_exists() {
  assert_fail test -f "$DK_TMP/id_ed25519"
  spinup
  assert_file_exists "$DK_TMP/id_ed25519"
  assert_file_exists "$DK_TMP/id_ed25519.pub"
}

test_reuses_an_already_registered_ssh_key() {
  # Pre-generate the key and register its fingerprint with the fake API.
  ssh-keygen -t ed25519 -N "" -f "$DK_TMP/id_ed25519" -C test >/dev/null
  ssh-keygen -lf "$DK_TMP/id_ed25519.pub" -E md5 | awk '{print $2}' | sed 's/^MD5://' > "$DK_FAKE_SSH_KEYS"
  spinup
  assert_contains "$out" "SSH key already registered"
  assert_not_called doctl "ssh-key import"
}

test_waits_for_cloud_init_and_probes_the_result() {
  spinup
  assert_called ssh "cloud-init status --wait"
  assert_called ssh "command -v node"
  assert_called ssh "test -x /usr/local/bin/agents"
}

test_pushes_the_provisioning_script_over_stdin() {
  spinup
  local payload
  payload="$(cat "$DK_STUB_SSH_STDIN")"
  assert_contains "$payload" "set -euo pipefail"
  assert_contains "$payload" "gh repo clone"
  assert_contains "$payload" 'su - "$AGENT_USER"'
}

test_credentials_are_never_an_argument_in_any_encoding() {
  # This used to assert only that the PLAINTEXT token was absent from argv,
  # which was true and misleading: the base64 of that exact token was an
  # argument, and base64 is encoding, not protection. It was therefore readable
  # in the droplet's own process list -- including during a re-provision of a
  # live box, while agent sessions and Actions jobs are running as that user.
  spinup
  local argv
  argv="$(dk_calls ssh)"

  # Nothing credential-shaped on the command line, encoded or otherwise.
  assert_not_contains "$argv" "ghp_fake"
  assert_not_contains "$argv" "claude-oauth-fake"
  assert_not_contains "$argv" "ENV_B64"
  assert_not_contains "$argv" "CODEX_AUTH_B64"
  assert_not_contains "$argv" "$(printf 'ghp_fake' | base64 | tr -d '\n')"

  # The remote command is now just a shell reading its script from stdin.
  assert_called ssh "bash -s"
}

test_the_user_data_never_carries_a_secret() {
  spinup
  assert_file_exists "$DK_FAKE_USERDATA_COPY"
  local user_data
  user_data="$(cat "$DK_FAKE_USERDATA_COPY")"
  assert_contains "$user_data" "#cloud-config"
  assert_not_contains "$user_data" "dop_v1_fake"
  assert_not_contains "$user_data" "ghp_fake"
  assert_not_contains "$user_data" "claude-oauth-fake"
  assert_not_contains "$user_data" "codex-auth"
}

test_prints_the_connection_hint_on_success() {
  spinup
  assert_contains "$out" "Droplet:   test-box"
  assert_contains "$out" "agents new"
  assert_contains "$out" "bin/destroy-droplet.sh test-box"
}

# -------------------------------------------------------- idempotency
test_reuses_an_existing_droplet_instead_of_creating_another() {
  printf 'test-box 203.0.113.7\n' > "$DK_FAKE_DROPLETS"
  spinup
  assert_eq 0 "$status" "$out"
  assert_contains "$out" "already exists"
  assert_not_called doctl "droplet create"
  # Provisioning still runs, so a failed first run can simply be retried.
  assert_called ssh "cloud-init status --wait"
  assert_contains "$out" "203.0.113.7"
}

test_a_second_run_is_a_no_op_for_the_api() {
  spinup
  assert_eq 0 "$status"
  : > "$DK_STUB_LOG"
  spinup
  assert_eq 0 "$status"
  assert_not_called doctl "droplet create"
  assert_not_called doctl "ssh-key import"
}

# ------------------------------------------------------------ dry run
test_dry_run_creates_nothing_and_stops_before_ssh() {
  spinup --dry-run
  assert_eq 0 "$status" "$out"
  assert_contains "$out" "DRY-RUN:"
  assert_contains "$out" "Dry run"
  assert_not_called ssh
  assert_not_called scp
  # The list queries still happen; the mutating create does not.
  assert_not_called doctl "droplet create test-box --region"
}

# ------------------------------------------------------- extra uploads
test_extra_uploads_are_copied_and_chowned() {
  printf 'contract\n' > "$DK_TMP/CONTRACTS.md"
  mkdir -p "$DK_TMP/specs"
  dk_write_config >/dev/null <<EOF
DROPLET_NAME=test-box
SSH_KEY_FILE=$DK_TMP/id_ed25519
SSH_KNOWN_HOSTS=$DK_TMP/known_hosts
SSH_WAIT_SECONDS=0
SECRET_BACKEND="env"
EXTRA_UPLOADS="$DK_TMP/CONTRACTS.md $DK_TMP/specs"
EOF
  spinup
  assert_eq 0 "$status" "$out"
  assert_called scp "$DK_TMP/CONTRACTS.md"
  assert_called scp "$DK_TMP/specs"
  assert_called ssh "chown -R agent:agent /home/agent/work"
}

test_a_missing_extra_upload_is_warned_about_not_fatal() {
  dk_write_config >/dev/null <<EOF
DROPLET_NAME=test-box
SSH_KEY_FILE=$DK_TMP/id_ed25519
SSH_KNOWN_HOSTS=$DK_TMP/known_hosts
SSH_WAIT_SECONDS=0
SECRET_BACKEND="env"
EXTRA_UPLOADS="$DK_TMP/not-there"
EOF
  spinup
  assert_eq 0 "$status"
  assert_contains "$out" "skipping EXTRA_UPLOADS entry"
  assert_not_called scp
}

# ----------------------------------------------------------- failures
test_fails_without_the_digitalocean_token() {
  unset DK_SECRET_DO_TOKEN
  spinup
  assert_ne 0 "$status"
  assert_contains "$out" "missing required secret 'do-token'"
  assert_not_called doctl "droplet create"
}

test_fails_when_an_agent_has_no_credential() {
  unset DK_SECRET_CLAUDE_CODE_OAUTH_TOKEN
  spinup
  assert_ne 0 "$status"
  assert_contains "$out" "agent 'claude' needs secret"
  assert_not_called doctl "droplet create"
}

test_fails_when_repos_are_configured_without_any_github_credential() {
  unset DK_SECRET_GITHUB_PAT
  spinup
  assert_ne 0 "$status"
  assert_contains "$out" "needs a GitHub credential"
}

test_fails_when_the_readiness_probe_does_not_pass() {
  export DK_FAKE_PROBE_FAIL=1
  spinup
  assert_ne 0 "$status"
  assert_contains "$out" "Provisioning failed"
  assert_contains "$out" "cloud-init-output.log"
}

test_fails_when_the_droplet_has_no_ip() {
  # droplet create succeeds but the listing reports no address.
  export DK_FAKE_NEW_IP=""
  spinup
  assert_ne 0 "$status"
  assert_contains "$out" "could not determine the IP"
}

dk_run_tests
