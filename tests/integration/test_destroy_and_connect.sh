#!/usr/bin/env bash
# End-to-end tests for bin/destroy-droplet.sh and bin/connect-droplet.sh
# against stubbed doctl / ssh / tailscale.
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
  dk_use_stubs doctl ssh tailscale

  export DK_FAKE_DROPLETS="$DK_TMP/droplets"
  export DK_FAKE_SSH_KEYS="$DK_TMP/sshkeys"
  : > "$DK_FAKE_DROPLETS"
  : > "$DK_FAKE_SSH_KEYS"
  export DK_SECRET_DO_TOKEN="dop_v1_fake"

  dk_write_config >/dev/null <<EOF
DROPLET_NAME=test-box
SSH_KEY_FILE=$DK_TMP/id_ed25519
SSH_KNOWN_HOSTS=$DK_TMP/known_hosts
SECRET_BACKEND="env"
TAILSCALE_HOST=test-box.example-tailnet
EOF
}

destroy() { capture "$DK_ROOT/bin/destroy-droplet.sh" "$@"; }
connect() { capture "$DK_ROOT/bin/connect-droplet.sh" "$@"; }

# ------------------------------------------------- orphaned droplets (M3)
#
# `destroy` only ever deleted one droplet, matched by name. Anything created
# under a different name --- `spinup-droplet.sh forgd-scratch`, say --- kept
# billing forever, and no command in the kit could list it. A forgotten droplet
# is the most expensive way this goes wrong, and it was entirely silent.

orphan_fixture() {
  # Three tagged droplets: the configured one, and two that are not.
  export DK_FAKE_TAGGED_DROPLETS="$DK_TMP/tagged"
  cat > "$DK_FAKE_TAGGED_DROPLETS" <<EOF
test-box 203.0.113.10 s-2vcpu-4gb 2026-12-01T00:00:00Z
forgd-scratch 203.0.113.11 s-4vcpu-8gb 2026-12-09T00:00:00Z
old-experiment 203.0.113.12 s-1vcpu-2gb 2026-11-02T00:00:00Z
EOF
  cp "$DK_FAKE_TAGGED_DROPLETS" "$DK_FAKE_DROPLETS"
}

test_orphans_lists_them_before_asking() {
  orphan_fixture
  destroy --orphans --yes
  assert_eq 0 "$status" "$out"
  # Named, sized and dated, so the operator can judge --- a sweep that asks
  # "are you sure?" without saying what it would delete is not a confirmation.
  assert_contains "$out" "forgd-scratch"
  assert_contains "$out" "s-4vcpu-8gb"
  assert_contains "$out" "2026-12-09"
}

test_orphans_deletes_only_the_droplets_that_are_not_configured() {
  orphan_fixture
  destroy --orphans --yes
  assert_eq 0 "$status" "$out"
  assert_called doctl "droplet delete forgd-scratch"
  assert_called doctl "droplet delete old-experiment"
  # The configured droplet is explicitly not an orphan.
  assert_not_called doctl "droplet delete test-box"
  assert_eq 2 "$(dk_calls doctl | grep -c 'droplet delete')"
}

test_all_deletes_every_tagged_droplet_including_the_configured_one() {
  orphan_fixture
  destroy --all --yes
  assert_eq 0 "$status" "$out"
  assert_called doctl "droplet delete test-box"
  assert_called doctl "droplet delete forgd-scratch"
  assert_called doctl "droplet delete old-experiment"
  assert_eq 3 "$(dk_calls doctl | grep -c 'droplet delete')"
}

test_a_sweep_with_nothing_tagged_exits_cleanly() {
  export DK_FAKE_TAGGED_DROPLETS="$DK_TMP/tagged"
  : > "$DK_FAKE_TAGGED_DROPLETS"
  destroy --orphans --yes
  assert_eq 0 "$status" "$out"
  assert_contains "$out" "Nothing tagged"
  assert_not_called doctl "droplet delete"
}

test_a_sweep_declines_without_confirmation() {
  orphan_fixture
  # confirm() reads from stdin. The harness's capture() does not redirect it, so
  # this closes it explicitly --- otherwise the read inherits the runner's stdin
  # and the suite hangs rather than failing.
  destroy --orphans </dev/null
  assert_ne 0 "$status"
  assert_not_called doctl "droplet delete"
}

test_destroying_one_droplet_still_raises_the_others() {
  # The operator is already tearing down, so this is the moment to mention that
  # something else is still running --- not a command they must know to run.
  orphan_fixture
  destroy --yes
  assert_eq 0 "$status" "$out"
  assert_called doctl "droplet delete test-box"
  assert_contains "$out" "carry the tag"
  assert_contains "$out" "forgd-scratch"
  assert_contains "$out" "bin/destroy-droplet.sh --orphans"
}

test_a_missing_droplet_still_raises_the_others() {
  orphan_fixture
  : > "$DK_FAKE_DROPLETS"   # the configured one is gone, the orphans are not
  destroy --yes
  assert_eq 0 "$status" "$out"
  assert_contains "$out" "No droplet named 'test-box'"
  assert_contains "$out" "carry the tag"
}

# ----------------------------------------------------------- destroy
test_destroy_is_a_no_op_when_the_droplet_does_not_exist() {
  destroy --yes
  assert_eq 0 "$status" "$out"
  assert_contains "$out" "No droplet named 'test-box'"
  assert_not_called doctl "droplet delete"
}

test_destroy_deletes_with_confirmation() {
  printf 'test-box 203.0.113.7\n' > "$DK_FAKE_DROPLETS"
  destroy --yes
  assert_eq 0 "$status" "$out"
  assert_called doctl "compute droplet delete test-box --force"
  assert_contains "$out" "Destroyed test-box"
}

test_destroy_aborts_when_the_prompt_is_declined() {
  printf 'test-box 203.0.113.7\n' > "$DK_FAKE_DROPLETS"
  out="$(printf 'n\n' | "$DK_ROOT/bin/destroy-droplet.sh" 2>&1)"; status=$?
  assert_ne 0 "$status"
  assert_contains "$out" "Aborted"
  assert_not_called doctl "droplet delete"
}

test_destroy_proceeds_when_the_prompt_is_accepted() {
  printf 'test-box 203.0.113.7\n' > "$DK_FAKE_DROPLETS"
  out="$(printf 'y\n' | "$DK_ROOT/bin/destroy-droplet.sh" 2>&1)"; status=$?
  assert_eq 0 "$status" "$out"
  assert_called doctl "compute droplet delete test-box --force"
}

test_destroy_dry_run_deletes_nothing() {
  printf 'test-box 203.0.113.7\n' > "$DK_FAKE_DROPLETS"
  destroy --yes --dry-run
  assert_eq 0 "$status" "$out"
  assert_contains "$out" "DRY-RUN:"
  assert_not_called doctl "droplet delete"
}

test_destroy_takes_the_droplet_name_as_an_argument() {
  printf 'other-box 203.0.113.9\n' > "$DK_FAKE_DROPLETS"
  destroy other-box --yes
  assert_eq 0 "$status" "$out"
  assert_called doctl "compute droplet delete other-box --force"
}

test_destroy_fails_without_the_digitalocean_token() {
  unset DK_SECRET_DO_TOKEN
  destroy --yes
  assert_ne 0 "$status"
  assert_contains "$out" "missing required secret 'do-token'"
}

# ----------------------------------------------------------- connect
test_connect_prefers_the_tailnet_name_when_tailscale_knows_the_host() {
  export DK_FAKE_TAILSCALE_STATUS="100.64.0.1 test-box.example-tailnet linux active"
  connect --print-host
  assert_eq 0 "$status" "$out"
  assert_eq "test-box.example-tailnet" "$out"
  assert_called tailscale "status"
  assert_not_called doctl "droplet list"
}

test_connect_falls_back_to_the_public_ip() {
  export DK_FAKE_TAILSCALE_STATUS=""
  printf 'test-box 203.0.113.7\n' > "$DK_FAKE_DROPLETS"
  connect --print-host
  assert_eq 0 "$status" "$out"
  assert_eq "203.0.113.7" "$out"
  assert_called doctl "compute droplet list --format Name,PublicIPv4"
}

test_connect_honours_an_explicit_host() {
  connect --host 198.51.100.4 --print-host
  assert_eq 0 "$status"
  assert_eq "198.51.100.4" "$out"
  assert_not_called tailscale
  assert_not_called doctl
}

test_connect_fails_when_nothing_resolves() {
  export DK_FAKE_TAILSCALE_STATUS=""
  connect --print-host
  assert_ne 0 "$status"
  assert_contains "$out" "could not resolve a host"
}

test_connect_execs_ssh_as_the_agent_user() {
  connect --host 198.51.100.4 -- true
  assert_eq 0 "$status" "$out"
  assert_called ssh "agent@198.51.100.4"
  assert_called ssh "-i $DK_TMP/id_ed25519"
  assert_called ssh "UserKnownHostsFile=$DK_TMP/known_hosts"
}

test_connect_root_flag_switches_user() {
  connect --host 198.51.100.4 --root -- true
  assert_eq 0 "$status" "$out"
  assert_called ssh "root@198.51.100.4"
}

test_connect_passes_a_remote_command_through() {
  connect --host 198.51.100.4 -- runners status
  assert_eq 0 "$status" "$out"
  assert_called ssh "runners status"
}

dk_run_tests
