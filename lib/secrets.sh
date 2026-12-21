#!/usr/bin/env bash
# secrets.sh -- read credentials from a pluggable backend.
#
# Secrets are addressed by LOGICAL name (`do-token`, `github-pat`, ...). The
# physical location depends on SECRET_BACKEND:
#
#   env     environment variable  DK_SECRET_<LOGICAL>   (dashes -> underscores)
#   file    file                  $SECRET_DIR/<SECRET_PREFIX><logical>
#   gcloud  GCP Secret Manager    <SECRET_PREFIX><logical> in $GCP_PROJECT_ID
#
# Nothing here ever writes a secret to disk inside the repo, and no secret value
# is ever logged.
#
# Sourced, never executed. bash 3.2 compatible.

if [ "${DK_SECRETS_SOURCED:-0}" = "1" ]; then return 0; fi
DK_SECRETS_SOURCED=1

# shellcheck source=lib/common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

# The logical credentials the kit knows about.
# shellcheck disable=SC2034  # read by bin/doctor.sh and the test suite
DK_SECRET_NAMES="do-token github-pat github-app-id github-app-installation-id github-app-private-key anthropic-api-key openai-api-key claude-code-oauth-token codex-auth-json"

# secret_physical_name <logical> -- the backend-side identifier.
secret_physical_name() {
  local logical="${1:?secret_physical_name <logical>}"
  case "${SECRET_BACKEND:-env}" in
    env) printf 'DK_SECRET_%s' "$(env_name "$logical")" ;;
    file) printf '%s/%s%s' "${SECRET_DIR:-.}" "${SECRET_PREFIX:-}" "$logical" ;;
    gcloud) printf '%s%s' "${SECRET_PREFIX:-}" "$logical" ;;
    *) return 1 ;;
  esac
}

# secret_opt <logical> -- the value, or empty if absent. Never fails.
secret_opt() {
  local logical="${1:?secret_opt <logical>}" physical
  physical="$(secret_physical_name "$logical")" || return 0
  case "${SECRET_BACKEND:-env}" in
    env)
      printf '%s' "${!physical:-}"
      ;;
    file)
      [ -f "$physical" ] || return 0
      # Strip one trailing newline: `printf 'x' > file` and `echo x > file`
      # should yield the same secret.
      printf '%s' "$(cat "$physical")"
      ;;
    gcloud)
      have_cmd gcloud || return 0
      gcloud secrets versions access latest \
        --secret "$physical" --project "$GCP_PROJECT_ID" 2>/dev/null || true
      ;;
  esac
}

# secret <logical> -- the value, or die with a backend-specific hint.
secret() {
  local logical="${1:?secret <logical>}" value physical
  value="$(secret_opt "$logical")"
  if [ -z "$value" ]; then
    physical="$(secret_physical_name "$logical")" || die "unknown SECRET_BACKEND: ${SECRET_BACKEND:-}"
    die "missing required secret '$logical' (${SECRET_BACKEND} backend expects: $physical)"
  fi
  printf '%s' "$value"
}

# secret_exists <logical>
secret_exists() { [ -n "$(secret_opt "$1")" ]; }

# required_credentials_for_agents <agents...> -- which credential pairs must be
# satisfied, as "<label>:<logical-a>,<logical-b>" lines (either one will do).
required_credentials_for_agents() {
  local agent
  for agent in "$@"; do
    case "$agent" in
      claude) echo "claude:claude-code-oauth-token,anthropic-api-key" ;;
      codex)  echo "codex:codex-auth-json,openai-api-key" ;;
      *) : ;;  # unknown agents carry no built-in credential requirement
    esac
  done
}

# check_agent_credentials <agents...> -- die unless each agent has one of its
# credentials available.
check_agent_credentials() {
  local line label pair first second
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    label="${line%%:*}"
    pair="${line#*:}"
    first="${pair%%,*}"
    second="${pair##*,}"
    if ! secret_exists "$first" && ! secret_exists "$second"; then
      die "agent '$label' needs secret '$first' or '$second' (see README: Configuration)"
    fi
  done <<EOF
$(required_credentials_for_agents "$@")
EOF
  return 0
}
