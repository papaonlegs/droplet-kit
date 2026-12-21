#!/usr/bin/env bash
# Destroy an agents droplet.
#
#   bin/destroy-droplet.sh [droplet-name] [--yes] [--dry-run] [--config <file>]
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

usage() { sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; }

arg_name=''; arg_config=''
while [ $# -gt 0 ]; do
  case "$1" in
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

if ! doctl compute droplet list --format Name --no-header | grep -qx "$DROPLET_NAME"; then
  info "No droplet named '$DROPLET_NAME'."
  exit 0
fi

confirm "Destroy droplet '$DROPLET_NAME'? Any unpushed work on it is lost." \
  || die "Aborted."

run doctl compute droplet delete "$DROPLET_NAME" --force
info "Destroyed $DROPLET_NAME."
