#!/usr/bin/env bash
# common.sh -- logging, assertions and small pure helpers shared by bin/*.sh.
# Sourced, never executed. bash 3.2 compatible (no associative arrays).

# Guard against double-sourcing.
if [ "${DK_COMMON_SOURCED:-0}" = "1" ]; then return 0; fi
DK_COMMON_SOURCED=1

DK_ROOT="${DK_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

# ----------------------------------------------------------------- output
# Colour only on a terminal, so logs captured to a file stay clean.
if [ -t 1 ]; then
  DK_BOLD=$'\033[1m'; DK_RESET=$'\033[0m'
else
  DK_BOLD=''; DK_RESET=''
fi

log()  { printf '\n%s== %s%s\n' "$DK_BOLD" "$*" "$DK_RESET"; }
info() { printf '%s\n' "$*"; }
warn() { printf '!! %s\n' "$*" >&2; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

# ------------------------------------------------------------ environment
# require_cmd <command> [install-hint]
require_cmd() {
  command -v "$1" >/dev/null 2>&1 && return 0
  if [ -n "${2:-}" ]; then
    die "$1 is required: $2"
  fi
  die "$1 is required but was not found on PATH"
}

have_cmd() { command -v "$1" >/dev/null 2>&1; }

# ------------------------------------------------------------ pure helpers
# Base64 with no line wrapping (credentials travel through SSH argv safely).
b64()   { printf '%s' "${1:-}" | base64 | tr -d '\n'; }
unb64() { printf '%s' "${1:-}" | base64 -d; }

# upper <string> -- bash 3.2 has no ${var^^}
upper() { printf '%s' "${1:-}" | tr '[:lower:]' '[:upper:]'; }
lower() { printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]'; }

# env_name <logical-name> -- "do-token" => "DO_TOKEN"
env_name() { printf '%s' "${1:-}" | tr '[:lower:]-' '[:upper:]_'; }

# indent <spaces> -- indent stdin by N spaces, leaving blank lines empty so
# the result is still valid YAML block content.
indent() {
  local n="${1:?indent <spaces>}" pad=''
  local i=0
  while [ "$i" -lt "$n" ]; do pad="$pad "; i=$((i + 1)); done
  while IFS= read -r line || [ -n "$line" ]; do
    if [ -z "$line" ]; then printf '\n'; else printf '%s%s\n' "$pad" "$line"; fi
  done
}

# is_truthy <value> -- 1/true/yes/on (any case) are true, everything else false.
is_truthy() {
  case "$(lower "${1:-}")" in
    1|true|yes|on) return 0 ;;
    *) return 1 ;;
  esac
}

# list_contains <needle> <space-separated-haystack>
list_contains() {
  local needle="${1:-}" item
  for item in ${2:-}; do
    [ "$item" = "$needle" ] && return 0
  done
  return 1
}

# expand_tilde <path> -- "~/x" and "~" resolve against $HOME; anything else is
# returned unchanged (config files are parsed, not sourced, so ~ is literal).
# shellcheck disable=SC2088  # the literal tilde is the thing being matched
expand_tilde() {
  local p="${1:-}"
  case "$p" in
    "~") printf '%s' "$HOME" ;;
    "~/"*) printf '%s/%s' "$HOME" "${p#\~/}" ;;
    *) printf '%s' "$p" ;;
  esac
}

# is_ascii_file <path> -- DigitalOcean's config drive mangles non-ASCII
# user-data, which makes cloud-init silently discard the whole config.
is_ascii_file() {
  local f="${1:?is_ascii_file <path>}"
  [ -f "$f" ] || return 2
  python3 -c '
import sys
data = open(sys.argv[1], "rb").read()
sys.exit(1 if any(b > 127 for b in data) else 0)
' "$f"
}

# confirm <prompt> -- y/N prompt; auto-yes when DK_ASSUME_YES is truthy.
confirm() {
  local prompt="${1:-Continue?}" ans
  if is_truthy "${DK_ASSUME_YES:-0}"; then return 0; fi
  read -r -p "$prompt [y/N] " ans
  case "$ans" in [yY]*) return 0 ;; *) return 1 ;; esac
}

# run <cmd...> -- execute, or print the command when DK_DRY_RUN is truthy.
# Refuse to touch a repository that is not private.
#
# This is the kit's central security assumption, and until now it existed only as
# a sentence in the README. A self-hosted runner executes workflow code from any
# fork's pull request, as the user it runs as --- which on this box holds the
# GitHub PAT, both agent logins, root's SSH key (cloud-init copies it) and
# passwordless sudo. One fork pull request against a public repository hands a
# stranger all of it.
#
# Fail closed: if the visibility cannot be read, refuse. A security control that
# proceeds when it cannot check is not a control.
# dk_version -- the kit's version, so an operator can say which kit built a box.
#
# Read from the VERSION file rather than baked into a script, so a release bumps
# one line. Falls back to the git description for a working copy between tags.
dk_version() {
  if [ -f "$DK_ROOT/VERSION" ]; then
    tr -d '[:space:]' < "$DK_ROOT/VERSION"
  elif command -v git >/dev/null 2>&1 && git -C "$DK_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    git -C "$DK_ROOT" describe --tags --always --dirty 2>/dev/null || printf 'unknown'
  else
    printf 'unknown'
  fi
}

dk_require_private_repo() {
  _drp_repo="$1"
  _drp_why="${2:-attach a self-hosted runner to}"
  _drp_vis="$(gh api "repos/$_drp_repo" -q .visibility 2>/dev/null || true)"
  case "$_drp_vis" in
    private|internal) return 0 ;;
    "")
      die "could not read the visibility of $_drp_repo (is gh authenticated, and does the token see this repo?) -- refusing to $_drp_why it without knowing" ;;
    *)
      die "refusing to $_drp_why $_drp_repo: it is $_drp_vis.

A self-hosted runner executes workflow code from any fork's pull request, as the
user it runs as. On this box that user holds the GitHub PAT, the agent logins,
root's SSH key and passwordless sudo -- so one fork PR would hand all of it to a
stranger.

Make the repository private, or remove it from REPOS." ;;
  esac
}

run() {
  if is_truthy "${DK_DRY_RUN:-0}"; then
    printf 'DRY-RUN:'
    printf ' %q' "$@"
    printf '\n'
    return 0
  fi
  "$@"
}
