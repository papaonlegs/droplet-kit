#!/usr/bin/env bash
# Destroy an agents droplet.
#
#   bin/destroy-droplet.sh [droplet-name] [--yes] [--dry-run] [--config <file>]
#   bin/destroy-droplet.sh --orphans   every tagged droplet except the configured one
#   bin/destroy-droplet.sh --all       every droplet carrying the tag
#
# Exits 0 when there is nothing to destroy, so it is safe in scripts.
set -euo pipefail

DK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
. "$DK_ROOT/lib/common.sh"
# shellcheck source=lib/config.sh
. "$DK_ROOT/lib/config.sh"
# shellcheck source=lib/secrets.sh
. "$DK_ROOT/lib/secrets.sh"
# shellcheck source=lib/github_app.sh
. "$DK_ROOT/lib/github_app.sh"
# shellcheck source=lib/provision.sh
. "$DK_ROOT/lib/provision.sh"

usage() { sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; }

arg_name=''; arg_config=''; sweep=''
while [ $# -gt 0 ]; do
  case "$1" in
    --orphans) sweep=orphans; shift ;;
    --all)     sweep=all; shift ;;
    --name)   arg_name="${2:?--name needs a value}"; shift 2 ;;
    --config) arg_config="${2:?--config needs a value}"; shift 2 ;;
    --yes|-y) DK_ASSUME_YES=1; shift ;;
    --dry-run) DK_DRY_RUN=1; shift ;;
    --help|-h) usage; exit 0 ;;
    --*) die "unknown option: $1 (try --help)" ;;
    *)
      [ -z "$arg_name" ] || die "unexpected argument: $1"
      arg_name="$1"; shift ;;
  esac
done

dk_load_config "$arg_config"
[ -z "$arg_name" ] || DROPLET_NAME="$arg_name"
dk_config_derive
validate_config ""

require_cmd doctl "https://docs.digitalocean.com/reference/doctl/how-to/install/"

DIGITALOCEAN_ACCESS_TOKEN="$(secret do-token)"
export DIGITALOCEAN_ACCESS_TOKEN

# ------------------------------------------------------------ sweeps
#
# A droplet created under a name other than the configured one was invisible to
# this script and kept billing indefinitely, with no command anywhere in the kit
# able to list it. These two sweeps work from the tag, which spinup sets on
# everything it creates, so nothing it made can hide from them.
if [ -n "$sweep" ]; then
  if [ "$sweep" = orphans ]; then
    targets="$(dk_orphan_droplets)"
    what="every tagged droplet except '$DROPLET_NAME'"
  else
    targets="$(dk_tagged_droplets)"
    what="EVERY droplet tagged '$DROPLET_TAG', including '$DROPLET_NAME'"
  fi

  if [ -z "$targets" ]; then
    info "Nothing tagged '$DROPLET_TAG' to destroy."
    exit 0
  fi

  # Show them before asking. A sweep that asks "are you sure?" without naming
  # what it would delete is not a confirmation.
  info "Tagged '$DROPLET_TAG':"
  printf '%s\n' "$targets" | while read -r name size created; do
    printf '  %-28s %-14s created %s\n' "$name" "$size" "$created"
  done
  info ""

  confirm "Destroy $what? Any unpushed work on them is lost." || die "Aborted."

  printf '%s\n' "$targets" | while read -r name _size _created; do
    [ -n "$name" ] || continue
    run doctl compute droplet delete "$name" --force
    info "Destroyed $name."
  done
  exit 0
fi

# ------------------------------------------------------- a single droplet
if ! doctl compute droplet list --format Name --no-header | grep -Fqx "$DROPLET_NAME"; then
  info "No droplet named '$DROPLET_NAME'."
  # Even with nothing to do here, say if something else is still billing.
  dk_warn_orphans
  exit 0
fi

confirm "Destroy droplet '$DROPLET_NAME'? Any unpushed work on it is lost." \
  || die "Aborted."

run doctl compute droplet delete "$DROPLET_NAME" --force
info "Destroyed $DROPLET_NAME."

# The operator is here to tear things down, so this is exactly the moment to
# mention anything else that is still running.
dk_warn_orphans
