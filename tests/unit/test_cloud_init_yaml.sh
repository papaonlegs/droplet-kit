#!/usr/bin/env bash
# Validates the rendered cloud-init with a real YAML parser, checks the
# structure cloud-init requires, and runs `cloud-init schema` when available.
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
  have_cmd python3 || _fail "python3 is required for the YAML tests"
  python3 -c 'import yaml' 2>/dev/null || _fail "PyYAML is required for the YAML tests (pip install pyyaml)"
  dk_render_cloud_init > "$DK_TMP/user-data.yaml"
}

# yaml_query <python-expression-on-doc> -- `doc` is the parsed document.
yaml_query() {
  python3 - "$DK_TMP/user-data.yaml" "$1" <<'PY'
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
print(eval(sys.argv[2]))
PY
}

test_rendered_user_data_parses_as_yaml() {
  assert_ok python3 -c 'import sys,yaml; yaml.safe_load(open(sys.argv[1]))' "$DK_TMP/user-data.yaml"
}

test_user_data_starts_with_the_cloud_config_marker() {
  # cloud-init ignores user-data whose first line is not #cloud-config.
  assert_eq "#cloud-config" "$(head -1 "$DK_TMP/user-data.yaml")"
}

test_user_data_is_pure_ascii() {
  assert_ok is_ascii_file "$DK_TMP/user-data.yaml"
}

test_user_data_declares_the_agent_user_with_sudo() {
  assert_eq "agent" "$(yaml_query "doc['users'][0]['name']")"
  assert_eq "sudo" "$(yaml_query "doc['users'][0]['groups']")"
  assert_contains "$(yaml_query "doc['users'][0]['sudo']")" "NOPASSWD"
}

test_user_data_installs_the_expected_packages() {
  local packages
  packages="$(yaml_query "' '.join(doc['packages'])")"
  assert_contains "$packages" "git"
  assert_contains "$packages" "tmux"
  assert_contains "$packages" "jq"
}

test_user_data_writes_the_agents_manager_executable() {
  assert_eq "/usr/local/bin/agents" "$(yaml_query "doc['write_files'][0]['path']")"
  assert_eq "0755" "$(yaml_query "doc['write_files'][0]['permissions']")"
}

test_embedded_agents_script_survives_the_yaml_round_trip() {
  yaml_query "doc['write_files'][0]['content']" > "$DK_TMP/agents-from-yaml"
  assert_file_contains "$DK_TMP/agents-from-yaml" "#!/usr/bin/env bash"
  assert_file_contains "$DK_TMP/agents-from-yaml" 'agents -- manage long-running'
  # The round trip must leave runnable bash, indentation and all.
  assert_ok bash -n "$DK_TMP/agents-from-yaml"
}

test_embedded_agents_script_keeps_its_redirections() {
  # Regression for the template substituter: `>&2` must not be mangled.
  yaml_query "doc['write_files'][0]['content']" > "$DK_TMP/agents-from-yaml"
  assert_file_contains "$DK_TMP/agents-from-yaml" '>&2'
}

test_user_data_writes_the_tmux_config() {
  assert_eq "/etc/tmux.conf" "$(yaml_query "doc['write_files'][1]['path']")"
}

test_runcmd_installs_node_gh_and_the_agent_clis() {
  local runcmd
  runcmd="$(yaml_query "' ; '.join(str(c) for c in doc['runcmd'])")"
  assert_contains "$runcmd" "deb.nodesource.com/setup_22.x"
  assert_contains "$runcmd" "apt-get install -y nodejs"
  assert_contains "$runcmd" "install -y gh"
  assert_contains "$runcmd" "npm install -g @anthropic-ai/claude-code @openai/codex"
}

test_runcmd_copies_the_root_authorized_keys_to_the_agent() {
  local runcmd
  runcmd="$(yaml_query "' ; '.join(str(c) for c in doc['runcmd'])")"
  assert_contains "$runcmd" "/root/.ssh/authorized_keys"
  assert_contains "$runcmd" "/home/agent/.ssh/authorized_keys"
  assert_contains "$runcmd" "chmod 600 /home/agent/.ssh/authorized_keys"
}

test_runcmd_sources_the_env_file_from_both_shell_profiles() {
  local runcmd
  runcmd="$(yaml_query "' ; '.join(str(c) for c in doc['runcmd'])")"
  assert_contains "$runcmd" ".bashrc"
  assert_contains "$runcmd" ".profile"
  assert_contains "$runcmd" ".droplet-kit-env"
}

test_user_data_holds_no_credential_material() {
  local text
  text="$(cat "$DK_TMP/user-data.yaml")"
  # DigitalOcean user-data is readable from the droplet's metadata API.
  assert_not_contains "$text" "GH_TOKEN"
  assert_not_contains "$text" "API_KEY"
  assert_not_contains "$text" "OAUTH"
  assert_not_contains "$text" "auth.json"
  assert_not_contains "$text" "ssh-ed25519"
  assert_not_contains "$text" "BEGIN OPENSSH PRIVATE KEY"
}

test_user_data_names_no_private_host_or_tailnet() {
  local text
  text="$(cat "$DK_TMP/user-data.yaml")"
  assert_not_contains "$text" ".ts.net"
  assert_not_contains "$text" "tailnet"
}

test_a_custom_configuration_still_renders_valid_yaml() {
  export AGENT_USER=builder WORKSPACE_NAME=src AGENTS="codex" NODE_MAJOR=20
  export APT_PACKAGES="git tmux" AGENT_NPM_PACKAGES="@openai/codex"
  dk_load_config "$DROPLET_KIT_CONFIG"
  dk_render_cloud_init > "$DK_TMP/user-data.yaml"
  assert_ok python3 -c 'import sys,yaml; yaml.safe_load(open(sys.argv[1]))' "$DK_TMP/user-data.yaml"
  assert_eq "builder" "$(yaml_query "doc['users'][0]['name']")"
  assert_eq "git tmux" "$(yaml_query "' '.join(doc['packages'])")"
  yaml_query "doc['write_files'][0]['content']" > "$DK_TMP/agents-from-yaml"
  assert_ok bash -n "$DK_TMP/agents-from-yaml"
  assert_file_contains "$DK_TMP/agents-from-yaml" 'WORKSPACE="/home/builder/src"'
}

test_cloud_init_schema_validation_when_available() {
  if ! have_cmd cloud-init; then
    # Not an environment with cloud-init installed; the YAML checks above stand.
    return 0
  fi
  capture cloud-init schema --config-file "$DK_TMP/user-data.yaml"
  assert_eq 0 "$status" "cloud-init schema rejected the rendered user-data: $out"
}

dk_run_tests
