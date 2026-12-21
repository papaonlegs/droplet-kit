#!/usr/bin/env bash
# Run the whole test suite: syntax check, shellcheck, unit tests, integration
# tests. No network access and no cloud credentials are needed or used.
#
#   bin/test.sh                 # everything
#   bin/test.sh --unit          # unit tests only
#   bin/test.sh --integration   # integration tests only
#   bin/test.sh --lint          # bash -n + shellcheck only
#   bin/test.sh tests/unit/test_config.sh [...]   # specific files
set -uo pipefail

DK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$DK_ROOT" || exit 1

usage() { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; }

want_lint=true; want_unit=true; want_integration=true
files=()
while [ $# -gt 0 ]; do
  case "$1" in
    --lint)        want_unit=false; want_integration=false; shift ;;
    --unit)        want_lint=false; want_integration=false; shift ;;
    --integration) want_lint=false; want_unit=false; shift ;;
    --help|-h)     usage; exit 0 ;;
    --*) echo "unknown option: $1 (try --help)" >&2; exit 2 ;;
    *) files+=("$1"); want_lint=false; want_unit=false; want_integration=false; shift ;;
  esac
done

# Every shell file in the repo, for the syntax and lint passes.
SHELL_FILES="$(printf '%s\n' bin/*.sh lib/*.sh tests/harness.sh tests/unit/*.sh \
                               tests/integration/*.sh tests/stubs/* droplet/agents droplet/runners)"

bold() { if [ -t 1 ]; then printf '\033[1m%s\033[0m\n' "$*"; else printf '%s\n' "$*"; fi; }

lint_failures=0

run_lint() {
  bold "== bash -n (syntax)"
  local f count=0
  for f in $SHELL_FILES; do
    if bash -n "$f"; then
      count=$((count + 1))
    else
      echo "syntax error: $f" >&2
      lint_failures=$((lint_failures + 1))
    fi
  done
  echo "$count file(s) parsed"

  bold "== shellcheck"
  if ! command -v shellcheck >/dev/null 2>&1; then
    echo "shellcheck not installed -- skipping (CI installs it)"
    return 0
  fi
  # shellcheck disable=SC2086  # SHELL_FILES is a deliberate word list
  if shellcheck -x -s bash $SHELL_FILES; then
    echo "clean"
  else
    lint_failures=$((lint_failures + 1))
  fi
}

# ---------------------------------------------------------------- tests
DK_TEST_COUNTS="$(mktemp "${TMPDIR:-/tmp}/droplet-kit-counts.XXXXXX")"
export DK_TEST_COUNTS
trap 'rm -f "$DK_TEST_COUNTS"' EXIT

file_failures=0
run_test_file() {
  local f="$1"
  # Tests must not inherit an operator's configuration or credentials, and must
  # never block on an inherited stdin.
  if ! env -u DROPLET_KIT_CONFIG bash "$f" < /dev/null; then
    file_failures=$((file_failures + 1))
  fi
}

run_group() {
  local label="$1" pattern="$2" f
  bold "== $label"
  for f in $pattern; do
    [ -f "$f" ] || continue
    run_test_file "$f"
  done
}

$want_lint && run_lint
[ "${#files[@]}" -eq 0 ] || { bold "== selected files"; for f in "${files[@]}"; do run_test_file "$f"; done; }
$want_unit && run_group "unit tests" "tests/unit/test_*.sh"
$want_integration && run_group "integration tests" "tests/integration/test_*.sh"

# --------------------------------------------------------------- summary
passed=0; failed=0
if [ -s "$DK_TEST_COUNTS" ]; then
  while read -r p f _; do
    passed=$((passed + p))
    failed=$((failed + f))
  done < "$DK_TEST_COUNTS"
fi

echo
bold "== summary"
printf 'files: %d   assertions passed: %d   failed: %d   lint failures: %d\n' \
  "$(wc -l < "$DK_TEST_COUNTS" | tr -d ' ')" "$passed" "$failed" "$lint_failures"

if [ "$failed" -gt 0 ] || [ "$lint_failures" -gt 0 ] || [ "$file_failures" -gt 0 ]; then
  printf 'FAIL\n'
  exit 1
fi
printf 'PASS -- %d tests, 0 failures\n' "$passed"
