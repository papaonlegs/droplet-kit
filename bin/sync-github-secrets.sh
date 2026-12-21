#!/usr/bin/env bash
# Mirror credentials from the configured secret backend into the GitHub Actions
# secrets of every configured repo. The backend is the source of truth; rerun
# after rotating anything.
#
#   bin/sync-github-secrets.sh [options]
#
# Options:
#   --repo <repo>     only this repo (must be listed in REPOS)
#   --config <file>   config file to load
#   --dry-run         print what would be set, set nothing
#   --help
#
# What gets mirrored is GITHUB_SECRET_MAP: space-separated
# `ACTIONS_SECRET_NAME=logical-secret` pairs. A pair whose secret is absent from
# the backend is skipped with a warning rather than clearing the repo secret.
set -euo pipefail

DK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
. "$DK_ROOT/lib/common.sh"
# shellcheck source=lib/config.sh
. "$DK_ROOT/lib/config.sh"
# shellcheck source=lib/secrets.sh
. "$DK_ROOT/lib/secrets.sh"

usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; }

arg_repo=''; arg_config=''
while [ $# -gt 0 ]; do
  case "$1" in
    --repo)   arg_repo="${2:?--repo needs a value}"; shift 2 ;;
    --config) arg_config="${2:?--config needs a value}"; shift 2 ;;
    --dry-run) DK_DRY_RUN=1; shift ;;
    --help|-h) usage; exit 0 ;;
    --*) die "unknown option: $1 (try --help)" ;;
    *) die "unexpected argument: $1 (try --help)" ;;
  esac
done

dk_load_config "$arg_config"
dk_config_derive
validate_config "owner repos"

if [ -n "$arg_repo" ]; then
  validate_repo_name "$arg_repo" || die "invalid repo name: '$arg_repo'"
  list_contains "$arg_repo" "$REPOS" || die "'$arg_repo' is not in REPOS ($REPOS)"
  target_repos="$arg_repo"
else
  target_repos="$REPOS"
fi

require_cmd gh
[ -n "$GITHUB_SECRET_MAP" ] || die "GITHUB_SECRET_MAP is empty -- nothing to sync"

# Validate the map before contacting GitHub, so a typo fails fast.
for pair in $GITHUB_SECRET_MAP; do
  case "$pair" in
    *=*) : ;;
    *) die "GITHUB_SECRET_MAP entry is not NAME=secret-name: '$pair'" ;;
  esac
  name="${pair%%=*}"
  case "$name" in
    ''|*[!A-Za-z0-9_]*) die "GITHUB_SECRET_MAP has an invalid secret name: '$name'" ;;
  esac
done

info "Reading secrets from the ${SECRET_BACKEND} backend..."
set_count=0
for repo in $target_repos; do
  log "$GITHUB_OWNER/$repo"
  # A PAT pushed into a public repository's Actions secrets can be read by
  # anyone who can push a one-line workflow. Same visibility rule as the runners.
  dk_require_private_repo "$GITHUB_OWNER/$repo" "push secrets into"
  for pair in $GITHUB_SECRET_MAP; do
    name="${pair%%=*}"
    logical="${pair#*=}"
    value="$(secret_opt "$logical")"
    if [ -z "$value" ]; then
      warn "skipping $name -- secret '$logical' is not in the backend"
      continue
    fi
    if is_truthy "${DK_DRY_RUN:-0}"; then
      info "DRY-RUN: gh secret set $name --repo $GITHUB_OWNER/$repo"
    else
      printf '%s' "$value" | gh secret set "$name" --repo "$GITHUB_OWNER/$repo"
    fi
    set_count=$((set_count + 1))
  done
done

log "Done"
info "$set_count secret(s) set across: $target_repos"
