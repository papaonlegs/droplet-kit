#!/usr/bin/env bash
# config.sh -- configuration defaults, file parsing, resolution and validation.
#
# Precedence, lowest to highest:
#   built-in defaults  <  config file  <  environment  <  command-line flags
#
# The config file is PARSED, not sourced: only `KEY=value` lines for known keys
# are accepted, and command substitution is rejected. That keeps a config file
# from silently executing code and makes the whole thing unit-testable.
#
# Sourced, never executed. bash 3.2 compatible (no associative arrays).

if [ "${DK_CONFIG_SOURCED:-0}" = "1" ]; then return 0; fi
DK_CONFIG_SOURCED=1

# shellcheck source=lib/common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

# Every recognised configuration key. Anything else in a config file is an error
# (a typo'd key that silently does nothing is worse than a failed run).
DK_CONFIG_KEYS="
DROPLET_NAME
DROPLET_TAG
DO_REGION
DO_SIZE
DO_IMAGE
SSH_KEY_FILE
SSH_KNOWN_HOSTS
SSH_WAIT_SECONDS
SSH_CONNECT_TIMEOUT
GITHUB_OWNER
REPOS
REPO_PREFIX
AGENTS
AGENT_USER
WORKSPACE_NAME
ENV_FILE_NAME
NODE_MAJOR
APT_PACKAGES
AGENT_NPM_PACKAGES
RUNNER_LABEL
RUNNER_ROOT
GIT_USER_NAME
GIT_USER_EMAIL
SECRET_BACKEND
SECRET_PREFIX
SECRET_DIR
GCP_PROJECT_ID
EXTRA_UPLOADS
EXTRA_ENV_SECRETS
GITHUB_SECRET_MAP
WORKFLOW_TEMPLATE_DIR
WORKFLOW_LABELS
CHECKOUT_DIR
ACTIONS_CAN_APPROVE_PRS
TAILSCALE_HOST
"

# dk_config_defaults -- set every key to its built-in default.
# shellcheck disable=SC2034  # every key here is read by bin/*.sh
dk_config_defaults() {
  DROPLET_NAME="droplet-kit"
  DROPLET_TAG="droplet-kit"
  DO_REGION="lon1"
  DO_SIZE="s-4vcpu-8gb"
  DO_IMAGE="ubuntu-24-04-x64"
  SSH_KEY_FILE="$HOME/.ssh/id_ed25519"
  SSH_KNOWN_HOSTS="$HOME/.ssh/droplet_kit_known_hosts"
  SSH_WAIT_SECONDS="5"
  SSH_CONNECT_TIMEOUT="6"

  GITHUB_OWNER=""
  REPOS=""
  REPO_PREFIX=""

  AGENTS="claude codex"
  AGENT_USER="agent"
  WORKSPACE_NAME="work"
  ENV_FILE_NAME=".droplet-kit-env"

  NODE_MAJOR="22"
  APT_PACKAGES="git tmux jq ripgrep unzip htop build-essential ca-certificates curl gnupg"
  AGENT_NPM_PACKAGES="@anthropic-ai/claude-code @openai/codex"

  RUNNER_LABEL="droplet-kit"
  RUNNER_ROOT="actions-runners"

  GIT_USER_NAME="droplet-kit-agent"
  GIT_USER_EMAIL="agent@example.invalid"

  SECRET_BACKEND="env"
  SECRET_PREFIX="agents-"
  SECRET_DIR="$HOME/.config/droplet-kit/secrets"
  GCP_PROJECT_ID=""

  EXTRA_UPLOADS=""
  EXTRA_ENV_SECRETS=""
  # AGENTS_GH_PAT is deliberately absent. Mirroring a GitHub credential into every
  # repo's Actions secrets lets anyone with write access to any one of them read
  # it back with a one-line workflow --- which for a classic PAT scoped
  # `repo`+`workflow` is account-wide. Opt in explicitly if workflows must
  # trigger other workflows, preferring a GitHub App token or a fine-grained PAT.
  GITHUB_SECRET_MAP="CLAUDE_CODE_OAUTH_TOKEN=claude-code-oauth-token CODEX_AUTH_JSON=codex-auth-json ANTHROPIC_API_KEY=anthropic-api-key OPENAI_API_KEY=openai-api-key"

  WORKFLOW_TEMPLATE_DIR="$DK_ROOT/templates/workflows"
  WORKFLOW_LABELS=""
  CHECKOUT_DIR=""
  ACTIONS_CAN_APPROVE_PRS="false"

  TAILSCALE_HOST=""
}

# dk_config_file -- first config file that exists, or empty.
#   $DROPLET_KIT_CONFIG  >  ./droplet-kit.conf  >  ~/.config/droplet-kit/config
dk_config_file() {
  if [ -n "${DROPLET_KIT_CONFIG:-}" ]; then
    printf '%s' "$DROPLET_KIT_CONFIG"
    return 0
  fi
  local candidate
  for candidate in "$PWD/droplet-kit.conf" "$DK_ROOT/droplet-kit.conf" "$HOME/.config/droplet-kit/config"; do
    if [ -f "$candidate" ]; then printf '%s' "$candidate"; return 0; fi
  done
  printf ''
}

# dk_parse_config_file <path> -- echo normalised `KEY=value` lines on stdout,
# one per line, or fail with a message on stderr. Pure: touches no variables.
dk_parse_config_file() {
  local file="${1:?dk_parse_config_file <path>}"
  [ -f "$file" ] || { echo "config file not found: $file" >&2; return 1; }

  local lineno=0 line key value
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    # strip leading/trailing whitespace
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [ -z "$line" ] && continue
    case "$line" in \#*) continue ;; esac

    case "$line" in
      *=*) : ;;
      *) echo "$file:$lineno: not a KEY=value line: $line" >&2; return 1 ;;
    esac

    key="${line%%=*}"
    value="${line#*=}"
    key="${key%"${key##*[![:space:]]}"}"

    case "$key" in
      export\ *) key="${key#export }" ;;
    esac

    case "$key" in
      [A-Z]*) : ;;
      *) echo "$file:$lineno: invalid key '$key' (keys are UPPER_SNAKE_CASE)" >&2; return 1 ;;
    esac
    case "$key" in
      *[!A-Z0-9_]*) echo "$file:$lineno: invalid key '$key' (keys are UPPER_SNAKE_CASE)" >&2; return 1 ;;
    esac

    if ! list_contains "$key" "$DK_CONFIG_KEYS"; then
      echo "$file:$lineno: unknown config key '$key'" >&2
      return 1
    fi

    # Reject anything that would be executed if this file were sourced.
    # shellcheck disable=SC2016  # matching the literal characters, not expanding
    case "$value" in
      *'$('*|*'`'*) echo "$file:$lineno: command substitution is not allowed in config values" >&2; return 1 ;;
    esac

    # Strip one layer of matching quotes.
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    case "$value" in
      \"*\") value="${value#\"}"; value="${value%\"}" ;;
      \'*\') value="${value#\'}"; value="${value%\'}" ;;
    esac

    printf '%s=%s\n' "$key" "$(expand_tilde "$value")"
  done < "$file"
}

# dk_load_config [config-file]
# Resolves defaults < file < environment. Variables already present in the
# environment win over the file, which is why the environment is snapshotted
# before the defaults are applied.
dk_load_config() {
  local file="${1:-}"
  local key line flag src

  # Snapshot which keys came from the environment, into shadow variables (a
  # single "KEY=value" string would break on values containing spaces).
  for key in $DK_CONFIG_KEYS; do
    unset "DK_ENVSET_$key" 2>/dev/null || true
    if [ -n "${!key+set}" ]; then
      printf -v "DK_ENV_$key" '%s' "${!key}"
      printf -v "DK_ENVSET_$key" '%s' "1"
    fi
  done

  dk_config_defaults

  if [ -z "$file" ]; then file="$(dk_config_file)"; fi
  if [ -n "$file" ]; then
    [ -f "$file" ] || die "config file not found: $file"
    local parsed
    parsed="$(dk_parse_config_file "$file")" || die "invalid config file: $file"
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      key="${line%%=*}"
      printf -v "$key" '%s' "${line#*=}"
    done <<EOF
$parsed
EOF
    # shellcheck disable=SC2034  # read by bin/doctor.sh
    DK_CONFIG_FILE="$file"
  else
    # shellcheck disable=SC2034  # read by bin/doctor.sh
    DK_CONFIG_FILE=""
  fi

  # Re-apply the environment on top of the file.
  for key in $DK_CONFIG_KEYS; do
    flag="DK_ENVSET_$key"
    if [ "${!flag:-}" = "1" ]; then
      src="DK_ENV_$key"
      printf -v "$key" '%s' "${!src}"
    fi
  done

  dk_config_derive
}

# dk_config_derive -- values computed from other values.
# shellcheck disable=SC2034  # every DK_* here is read by bin/*.sh
dk_config_derive() {
  DK_AGENT_HOME="/home/$AGENT_USER"
  DK_WORKSPACE_DIR="$DK_AGENT_HOME/$WORKSPACE_NAME"
  DK_ENV_FILE="$DK_AGENT_HOME/$ENV_FILE_NAME"
  # RUNNER_ROOT may be absolute, or relative to the agent's home directory.
  case "$RUNNER_ROOT" in
    /*) DK_RUNNER_ROOT="$RUNNER_ROOT" ;;
    *)  DK_RUNNER_ROOT="$DK_AGENT_HOME/$RUNNER_ROOT" ;;
  esac
  if [ -n "${CHECKOUT_DIR:-}" ]; then
    DK_CHECKOUT_DIR="$CHECKOUT_DIR"
  else
    DK_CHECKOUT_DIR="$(cd "$DK_ROOT/.." && pwd)"
  fi
}

# ------------------------------------------------------------- validation
# Each validator is pure: it echoes nothing and returns 0/1, so the test suite
# can hammer it with positive and negative cases.

# DigitalOcean droplet names are hostnames: letters, digits, dots and dashes.
validate_droplet_name() {
  local n="${1:-}"
  [ -n "$n" ] || return 1
  [ "${#n}" -le 63 ] || return 1
  case "$n" in
    -*|*-) return 1 ;;
    *[!a-zA-Z0-9.-]*) return 1 ;;
  esac
  return 0
}

# GitHub usernames/orgs: alphanumeric or single hyphens, max 39.
validate_github_owner() {
  local o="${1:-}"
  [ -n "$o" ] || return 1
  [ "${#o}" -le 39 ] || return 1
  case "$o" in
    -*|*-) return 1 ;;
    *--*) return 1 ;;
    *[!a-zA-Z0-9-]*) return 1 ;;
  esac
  return 0
}

# Repository names: alphanumeric plus . _ -
validate_repo_name() {
  local r="${1:-}"
  [ -n "$r" ] || return 1
  [ "${#r}" -le 100 ] || return 1
  case "$r" in
    .|..) return 1 ;;
    *[!a-zA-Z0-9._-]*) return 1 ;;
  esac
  return 0
}

# DigitalOcean slugs: lowercase alphanumerics and dashes (lon1, s-4vcpu-8gb).
validate_do_slug() {
  local s="${1:-}"
  [ -n "$s" ] || return 1
  case "$s" in
    *[!a-z0-9-]*) return 1 ;;
  esac
  return 0
}

# Agent names double as runner labels and tmux session suffixes.
validate_agent_name() {
  local a="${1:-}"
  [ -n "$a" ] || return 1
  [ "${#a}" -le 32 ] || return 1
  case "$a" in
    *[!a-z0-9-]*) return 1 ;;
  esac
  return 0
}

# Linux user name (what the agents run as on the droplet).
validate_unix_user() {
  local u="${1:-}"
  [ -n "$u" ] || return 1
  [ "${#u}" -le 32 ] || return 1
  case "$u" in
    [!a-z_]*) return 1 ;;
    *[!a-z0-9_-]*) return 1 ;;
  esac
  return 0
}

validate_secret_backend() {
  case "${1:-}" in
    env|file|gcloud) return 0 ;;
    *) return 1 ;;
  esac
}

# validate_config -- check the resolved configuration; dies on the first problem.
# `$1` (optional) is a space-separated list of extra requirements:
#   owner   GITHUB_OWNER must be set
#   repos   REPOS must be non-empty
validate_config() {
  local requires="${1:-}" item

  validate_droplet_name "$DROPLET_NAME" || die "invalid DROPLET_NAME: '$DROPLET_NAME'"
  validate_droplet_name "$DROPLET_TAG"  || die "invalid DROPLET_TAG: '$DROPLET_TAG'"
  validate_do_slug "$DO_REGION"         || die "invalid DO_REGION: '$DO_REGION'"
  validate_do_slug "$DO_SIZE"           || die "invalid DO_SIZE: '$DO_SIZE'"
  validate_do_slug "$DO_IMAGE"          || die "invalid DO_IMAGE: '$DO_IMAGE'"
  validate_unix_user "$AGENT_USER"      || die "invalid AGENT_USER: '$AGENT_USER'"
  validate_secret_backend "$SECRET_BACKEND" || die "invalid SECRET_BACKEND: '$SECRET_BACKEND' (env|file|gcloud)"

  case "$NODE_MAJOR" in
    ''|*[!0-9]*) die "invalid NODE_MAJOR: '$NODE_MAJOR'" ;;
  esac
  case "$SSH_WAIT_SECONDS" in
    ''|*[!0-9]*) die "invalid SSH_WAIT_SECONDS: '$SSH_WAIT_SECONDS'" ;;
  esac
  case "$WORKSPACE_NAME" in
    ''|*/*) die "invalid WORKSPACE_NAME: '$WORKSPACE_NAME' (a single directory name)" ;;
  esac
  case "$ENV_FILE_NAME" in
    ''|*/*) die "invalid ENV_FILE_NAME: '$ENV_FILE_NAME' (a single file name)" ;;
  esac

  [ -n "$AGENTS" ] || die "AGENTS must list at least one agent"
  for item in $AGENTS; do
    validate_agent_name "$item" || die "invalid agent name: '$item'"
  done

  for item in $REPOS; do
    validate_repo_name "$item" || die "invalid repo name: '$item'"
  done

  if [ "$SECRET_BACKEND" = "gcloud" ] && [ -z "$GCP_PROJECT_ID" ]; then
    die "SECRET_BACKEND=gcloud requires GCP_PROJECT_ID"
  fi

  for item in $requires; do
    case "$item" in
      owner)
        validate_github_owner "$GITHUB_OWNER" || die "GITHUB_OWNER is required (set it in droplet-kit.conf or the environment)"
        ;;
      repos)
        [ -n "$REPOS" ] || die "REPOS is required for this command (set it in droplet-kit.conf or the environment)"
        ;;
      *) die "validate_config: unknown requirement '$item'" ;;
    esac
  done

  if [ -n "$GITHUB_OWNER" ]; then
    validate_github_owner "$GITHUB_OWNER" || die "invalid GITHUB_OWNER: '$GITHUB_OWNER'"
  fi
  return 0
}

# dk_config_dump -- the resolved configuration, one KEY=value per line.
dk_config_dump() {
  local key
  for key in $DK_CONFIG_KEYS; do
    printf '%s=%s\n' "$key" "${!key-}"
  done
}
