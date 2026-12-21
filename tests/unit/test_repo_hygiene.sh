#!/usr/bin/env bash
# Repository hygiene: nothing secret or project-specific is committed, the
# example config matches the code, and the scripts are shipped executable.
# shellcheck shell=bash
# shellcheck disable=SC1091,SC2016,SC2031,SC2034,SC2088,SC2154
#   SC1091: files sourced from a temp dir at run time.
#   SC2016: single-quoted strings are assertions on literal text.
#   SC2031: $DK_TMP is set per test by the harness subshell.
#   SC2034: configuration variables are consumed by the code under test.
#   SC2088: a literal tilde is sometimes the subject of the test.
#   SC2154: `out`/`status` are set by the harness helper `capture`.
# shellcheck source=tests/harness.sh
. "$(cd "$(dirname "$0")/.." && pwd)/harness.sh"

dk_setup() {
  dk_reset_config_env
  dk_load_config "$DROPLET_KIT_CONFIG"
}

# tracked_files -- every file in the repo, except this one: the needles below
# are themselves strings, so scanning this file would always match.
tracked_files() {
  local self="tests/unit/test_repo_hygiene.sh" listing
  if git -C "$DK_ROOT" rev-parse --git-dir >/dev/null 2>&1 \
     && [ -n "$(git -C "$DK_ROOT" ls-files)" ]; then
    listing="$(git -C "$DK_ROOT" ls-files)"
  else
    listing="$( cd "$DK_ROOT" && find . -type f -not -path './.git/*' | sed 's|^\./||' )"
  fi
  printf '%s\n' "$listing" | grep -v -x "$self" || true
}

test_the_scan_actually_sees_the_repository() {
  # Guard against the checks below passing vacuously on an empty listing.
  local files
  files="$(tracked_files)"
  assert_contains "$files" "bin/spinup-droplet.sh"
  assert_contains "$files" "droplet/cloud-init.yaml.tmpl"
  assert_not_contains "$files" "test_repo_hygiene.sh"
  assert_contains "$(repo_text)" "#cloud-config"
  assert_contains "$(repo_code)" "#cloud-config"
}

# repo_text -- the contents of every tracked file, concatenated.
repo_text() {
  local f
  while IFS= read -r f; do
    [ -f "$DK_ROOT/$f" ] || continue
    cat "$DK_ROOT/$f"
  done <<EOF
$(tracked_files)
EOF
}

# repo_code -- the repository text minus the negative assertions, whose whole
# job is to name forbidden strings.
repo_code() { repo_text | grep -v 'assert_not_contains' || true; }

test_no_credential_shaped_strings_are_committed() {
  local text
  text="$(repo_code)"
  # Prefixes used by the credentials this kit handles.
  assert_not_contains "$text" "dop_v1_1"
  assert_not_contains "$text" "sk-ant-api"
  assert_not_contains "$text" "ghp_1"
  assert_not_contains "$text" "github_pat_1"
  assert_not_contains "$text" "BEGIN OPENSSH PRIVATE KEY"
  assert_not_contains "$text" "BEGIN RSA PRIVATE KEY"
}

test_no_tailnet_or_private_hostname_is_committed() {
  local text
  text="$(repo_code)"
  assert_not_contains "$text" ".ts.net"
  assert_not_contains "$text" "tailffa"
}

test_no_banned_name_is_committed() {
  # Former project and client names must not appear anywhere in this repository.
  #
  # Compared by hash, from tests/banned-names.sha256, because a ban list written
  # in cleartext publishes the very names it forbids --- which is exactly how the
  # previous version of this test failed: a history scan for a client name found
  # it in the rule that banned it.
  # The list is NOT in this repository, by design. Hashes of short known words
  # are brute-forceable, so even a digest list is a mild disclosure --- and a
  # roster of names a consultancy must not leak has no place in a public
  # artifact. It lives in the operator's own config, and this check is a local
  # safety net rather than a repository artifact.
  local list hits
  list="${DK_BANNED_NAMES_FILE:-$HOME/.config/droplet-kit/banned-names.sha256}"
  if [ ! -f "$list" ]; then
    # Absent is the normal case for anyone but the maintainer, and must not fail
    # their build. The README's Tests section says how to keep one.
    return 0
  fi
  command -v python3 >/dev/null 2>&1 || { warn "python3 absent; banned-name check skipped"; return 0; }
  hits="$(repo_text | python3 -c '
import hashlib, re, sys, pathlib
banned = {
    line.strip()
    for line in pathlib.Path(sys.argv[1]).read_text().splitlines()
    if line.strip() and not line.startswith("#")
}
text = sys.stdin.read().lower()
# Tokens, plus hyphen-joined pairs, so a two-part name is caught either way.
words = re.findall(r"[a-z][a-z0-9]*", text)
cands = set(words)
cands |= {f"{a}-{b}" for a, b in zip(words, words[1:])}
found = sorted(c for c in cands if hashlib.sha256(c.encode()).hexdigest() in banned)
print("\n".join(found))
' "$list")"
  assert_eq "" "$hits" "a banned name is committed (matched by hash from $list)"
}

test_the_owner_name_appears_only_in_this_repository_own_url() {
  # `papaonlegs` was banned outright, which also forbade the kit linking to its
  # own home --- so the README could not tell anyone where to get it. The thing
  # worth preventing is a reference to the owner's OTHER repositories, paths or
  # addresses, not the canonical URL of this one.
  local stray
  stray="$(repo_text \
    | grep -oiE '[^[:space:]"'"'"'`]*papaonlegs[^[:space:]"'"'"'`]*' \
    | grep -viE '^https://github\.com/papaonlegs/droplet-kit' \
    | grep -viE '^git@github\.com:papaonlegs/droplet-kit' \
    | grep -viE '^papaonlegs/droplet-kit$' \
    | sort -u || true)"
  assert_eq "" "$stray" "the owner name appears somewhere other than this repo's own URL"
}

test_no_real_looking_email_is_committed_outside_examples() {
  local text
  text="$(repo_text)"
  assert_not_contains "$text" "@gmail.com"
  assert_not_contains "$text" "@googlemail.com"
}

test_the_example_config_parses_cleanly() {
  assert_ok dk_parse_config_file "$DK_ROOT/droplet-kit.conf.example"
}

test_every_key_in_the_example_config_is_known() {
  # dk_parse_config_file already rejects unknown keys; assert the inverse too:
  # every documented key resolves to a real configuration variable.
  local line key parsed
  parsed="$(dk_parse_config_file "$DK_ROOT/droplet-kit.conf.example")"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    key="${line%%=*}"
    assert_ok list_contains "$key" "$DK_CONFIG_KEYS"
  done <<EOF
$parsed
EOF
}

test_every_config_key_is_documented_in_the_example() {
  local example key
  example="$(cat "$DK_ROOT/droplet-kit.conf.example")"
  for key in $DK_CONFIG_KEYS; do
    assert_contains "$example" "$key=" "$key is missing from droplet-kit.conf.example"
  done
}

test_the_example_config_sets_no_secret_value() {
  # The DK_SECRET_* convention is documented in a comment; no uncommented line
  # may assign one (that would put a credential in a committed file).
  local assignments
  assignments="$(grep -c '^[[:space:]]*DK_SECRET_' "$DK_ROOT/droplet-kit.conf.example" || true)"
  assert_eq 0 "$assignments"
  assert_contains "$(cat "$DK_ROOT/droplet-kit.conf.example")" "never in this file"
}

test_operator_scripts_are_executable() {
  local f
  for f in "$DK_ROOT"/bin/*.sh "$DK_ROOT/droplet/agents" "$DK_ROOT/droplet/runners"; do
    [ -x "$f" ] || _fail "not executable: $f"
  done
  return 0
}

test_every_shell_file_is_strict_mode() {
  # bin/test.sh is the deliberate exception: it must keep going after a failing
  # test file in order to report the whole run.
  local f
  for f in "$DK_ROOT"/bin/*.sh "$DK_ROOT/droplet/agents" "$DK_ROOT/droplet/runners"; do
    case "$f" in */test.sh) continue ;; esac
    assert_file_contains "$f" "set -euo pipefail" "$f should use strict mode"
  done
  assert_file_contains "$DK_ROOT/bin/test.sh" "set -uo pipefail"
}

test_no_bash4_only_construct_in_shipped_scripts() {
  # The source project supports macOS's bash 3.2; keep it that way.
  # Code only: a comment may well explain why the construct is avoided.
  local f text
  for f in "$DK_ROOT"/bin/*.sh "$DK_ROOT"/lib/*.sh "$DK_ROOT/droplet/agents" "$DK_ROOT/droplet/runners"; do
    text="$(grep -v '^[[:space:]]*#' "$f")"
    assert_not_contains "$text" "declare -A" "$f uses an associative array"
    assert_not_contains "$text" "mapfile" "$f uses mapfile"
    assert_not_contains "$text" "readarray" "$f uses readarray"
    assert_not_contains "$text" '${var^^}' "$f uses bash 4 case conversion"
  done
}

test_the_gitignore_excludes_the_real_config_and_secrets() {
  local text
  text="$(cat "$DK_ROOT/.gitignore")"
  assert_contains "$text" "droplet-kit.conf"
  assert_contains "$text" "secrets"
}

test_the_readme_documents_the_commands() {
  local text
  text="$(cat "$DK_ROOT/README.md")"
  assert_contains "$text" "bin/spinup-droplet.sh"
  assert_contains "$text" "bin/destroy-droplet.sh"
  assert_contains "$text" "bin/setup-runners.sh"
  assert_contains "$text" "bin/sync-github-secrets.sh"
  assert_contains "$text" "bin/install-workflows.sh"
  assert_contains "$text" "bin/test.sh"
  assert_contains "$text" "does not do"
}

test_the_example_workflows_are_valid_yaml() {
  local f
  for f in "$DK_ROOT"/examples/workflows/*.yml; do
    [ -f "$f" ] || continue
    assert_ok python3 -c 'import sys,yaml; yaml.safe_load(open(sys.argv[1]))' "$f"
  done
  return 0
}

test_the_ci_workflow_is_valid_yaml_and_runs_the_suite() {
  local f="$DK_ROOT/.github/workflows/ci.yml"
  assert_file_exists "$f"
  assert_ok python3 -c 'import sys,yaml; yaml.safe_load(open(sys.argv[1]))' "$f"
  assert_file_contains "$f" "shellcheck"
  assert_file_contains "$f" "bin/test.sh"
}

# An inverted rule was tried here --- "a fixture droplet name must come from a
# fixed vocabulary" --- on the theory that the next client name cannot be banned
# in advance. It was dropped: every formulation of it also flagged legitimate
# strings (actions-runner, and ordinary test output), and a check that cries wolf
# gets deleted by whoever hits it next, at which point it protects nothing.
#
# The control that remains is the ban list above, plus review. That is a weaker
# guarantee and it is stated honestly rather than dressed up: a client name
# reached this repository once, through a test fixture named after the
# engagement it was written during.


dk_run_tests
