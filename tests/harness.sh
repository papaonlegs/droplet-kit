#!/usr/bin/env bash
# harness.sh -- a dependency-free test harness (bats is not assumed to exist).
#
# A test file sources this, defines `test_*` functions and calls dk_run_tests:
#
#   . "$(dirname "$0")/../harness.sh"
#   test_two_plus_two() { assert_eq 4 "$((2 + 2))"; }
#   dk_run_tests
#
# Each test runs in its own subshell with a fresh $DK_TMP, so a failing or
# exiting test cannot take the file down with it or leak state into the next.
# Output is TAP-ish: `ok N - name` / `not ok N - name`, then a summary line.
#
# shellcheck disable=SC2034  # several exported helpers are used by test files only
set -uo pipefail

DK_TEST_FILE="${BASH_SOURCE[1]:-$0}"
DK_TEST_NAME="$(basename "$DK_TEST_FILE")"
DK_TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DK_ROOT="$(cd "$DK_TESTS_DIR/.." && pwd)"
export DK_ROOT

DK_PASS=0
DK_FAIL=0
DK_FAILED_NAMES=''

# ------------------------------------------------------------- assertions
# Every assertion prints the mismatch to stderr and exits the test subshell.
_fail() {
  local line
  for line in "$@"; do
    # Keep failure output readable when the subject is a whole file.
    if [ "${#line}" -gt 400 ]; then
      printf '    %s... [%d chars truncated]\n' "$(printf '%s' "$line" | cut -c1-400)" "$((${#line} - 400))" >&2
    else
      printf '    %s\n' "$line" >&2
    fi
  done
  exit 1
}

assert_eq() {
  [ "${1:-}" = "${2:-}" ] && return 0
  _fail "${3:-assert_eq failed}" "expected: [${1:-}]" "actual:   [${2:-}]"
}

assert_ne() {
  [ "${1:-}" != "${2:-}" ] && return 0
  _fail "${3:-assert_ne failed}" "both were: [${1:-}]"
}

assert_contains() {
  case "${1:-}" in
    *"${2:-}"*) return 0 ;;
  esac
  _fail "${3:-assert_contains failed}" "needle not found: [${2:-}]" "haystack: [${1:-}]"
}

assert_not_contains() {
  case "${1:-}" in
    *"${2:-}"*) _fail "${3:-assert_not_contains failed}" "unexpected needle: [${2:-}]" "haystack: [${1:-}]" ;;
  esac
  return 0
}

assert_match() {
  printf '%s' "${1:-}" | grep -Eq "${2:-}" && return 0
  _fail "${3:-assert_match failed}" "pattern: [${2:-}]" "subject: [${1:-}]"
}

assert_file_exists() {
  [ -f "${1:-}" ] && return 0
  _fail "${2:-expected a file}" "missing: [${1:-}]"
}

assert_file_contains() {
  assert_file_exists "${1:-}" "${3:-}"
  assert_contains "$(cat "$1")" "${2:-}" "${3:-file does not contain the needle}"
}

# assert_ok <command...>   -- the command must exit 0
assert_ok() {
  if "$@" >/dev/null 2>&1; then return 0; fi
  _fail "expected success from: $*" "exit status: $?"
}

# assert_fail <command...> -- the command must exit non-zero
assert_fail() {
  if "$@" >/dev/null 2>&1; then
    _fail "expected failure from: $*"
  fi
  return 0
}

# capture <command...> -- stdout+stderr into $out, exit status into $status.
capture() {
  out="$("$@" 2>&1)"
  status=$?
  return 0
}

# capture_out <command...> -- stdout into $out (stderr passes through).
capture_out() {
  out="$("$@" 2>/dev/null)"
  status=$?
  return 0
}

# ------------------------------------------------------------- environment
# dk_reset_config_env -- clear every configuration variable from the
# environment and point the loader at an empty config file, so a test sees the
# built-in defaults and never an operator's real droplet-kit.conf.
dk_reset_config_env() {
  # shellcheck source=lib/config.sh
  . "$DK_ROOT/lib/config.sh"
  local key
  for key in $DK_CONFIG_KEYS; do
    unset "$key" 2>/dev/null || true
  done
  : > "$DK_TMP/empty.conf"
  export DROPLET_KIT_CONFIG="$DK_TMP/empty.conf"
}

# dk_write_config <<EOF ... EOF -- write a config file and select it.
dk_write_config() {
  cat > "$DK_TMP/droplet-kit.conf"
  export DROPLET_KIT_CONFIG="$DK_TMP/droplet-kit.conf"
  printf '%s' "$DK_TMP/droplet-kit.conf"
}

# dk_use_stubs <name...> -- put the named stubs first on PATH.
dk_use_stubs() {
  mkdir -p "$DK_TMP/bin"
  local name
  for name in "$@"; do
    [ -f "$DK_TESTS_DIR/stubs/$name" ] || _fail "no such stub: $name"
    cp "$DK_TESTS_DIR/stubs/$name" "$DK_TMP/bin/$name"
    chmod +x "$DK_TMP/bin/$name"
  done
  export DK_STUB_LOG="$DK_TMP/stub.log"
  : > "$DK_STUB_LOG"
  export PATH="$DK_TMP/bin:$PATH"
}

# dk_calls [name] -- the recorded stub invocations, optionally for one command.
dk_calls() {
  [ -f "${DK_STUB_LOG:-}" ] || return 0
  if [ -n "${1:-}" ]; then
    grep "^$1 " "$DK_STUB_LOG" || true
  else
    cat "$DK_STUB_LOG"
  fi
}

# assert_called <name> <substring> -- some invocation of <name> contains it.
assert_called() {
  local calls
  calls="$(dk_calls "$1")"
  case "$calls" in
    *"$2"*) return 0 ;;
  esac
  _fail "expected a '$1' call containing: [$2]" "calls were:" "$calls"
}

# assert_not_called <name> [substring]
# Every recorded `gh` invocation must be a read-only visibility probe. Used by
# dry-run tests, which must not mutate anything but may legitimately check
# whether a repository is private before saying what they would do.
assert_no_mutating_gh() {
  local bad
  bad="$(dk_calls gh | grep -v 'api repos/[^ ]* -q .visibility' || true)"
  [ -z "$bad" ] && return 0
  _fail "a dry run made a mutating gh call" "calls were:" "$bad"
}

assert_not_called() {
  local calls
  calls="$(dk_calls "$1")"
  if [ -z "${2:-}" ]; then
    [ -z "$calls" ] && return 0
    _fail "expected no '$1' calls" "calls were:" "$calls"
  fi
  case "$calls" in
    *"$2"*) _fail "unexpected '$1' call containing: [$2]" "calls were:" "$calls" ;;
  esac
  return 0
}

# --------------------------------------------------------------- the runner
# Hook a test file can define to run before every test.
dk_setup() { :; }

dk_run_tests() {
  local tests name status output
  # Declaration order, read from the file itself (declare -F sorts).
  tests="$(grep -oE '^test_[A-Za-z0-9_]+' "$DK_TEST_FILE" | awk '!seen[$0]++')"
  [ -n "$tests" ] || { printf '1..0 # no tests in %s\n' "$DK_TEST_NAME"; return 0; }

  printf '# %s\n' "$DK_TEST_NAME"
  for name in $tests; do
    output="$(
      (
        set -uo pipefail
        DK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/dk-test.XXXXXX")"
        export DK_TMP
        trap 'rm -rf "$DK_TMP"' EXIT
        dk_setup
        "$name"
      ) 2>&1
    )"
    status=$?
    if [ "$status" -eq 0 ]; then
      DK_PASS=$((DK_PASS + 1))
      printf 'ok %d - %s\n' "$((DK_PASS + DK_FAIL))" "$name"
    else
      DK_FAIL=$((DK_FAIL + 1))
      DK_FAILED_NAMES="$DK_FAILED_NAMES $name"
      printf 'not ok %d - %s\n' "$((DK_PASS + DK_FAIL))" "$name"
      printf '%s\n' "$output" | sed 's/^/#   /'
    fi
  done

  printf '# %s: %d passed, %d failed\n' "$DK_TEST_NAME" "$DK_PASS" "$DK_FAIL"
  if [ -n "${DK_TEST_COUNTS:-}" ]; then
    printf '%d %d %s\n' "$DK_PASS" "$DK_FAIL" "$DK_TEST_NAME" >> "$DK_TEST_COUNTS"
  fi
  [ "$DK_FAIL" -eq 0 ]
}
