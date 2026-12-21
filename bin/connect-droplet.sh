#!/usr/bin/env bash
# SSH to the droplet as the agent user.
#
#   bin/connect-droplet.sh [droplet-name] [options] [-- <remote command>]
#
# Options:
#   --root            connect as root instead of the agent user
#   --host <host>     connect to this host, skipping discovery
#   --print-host      print the resolved host and exit
#   --config <file>   config file to load
#   --help
#
# Host discovery, in order: --host, then TAILSCALE_HOST (if `tailscale` reports
# the machine as present), then the droplet's public IPv4 from doctl.
set -euo pipefail

DK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
. "$DK_ROOT/lib/common.sh"
# shellcheck source=lib/config.sh
. "$DK_ROOT/lib/config.sh"
# shellcheck source=lib/secrets.sh
. "$DK_ROOT/lib/secrets.sh"

usage() { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; }

arg_name=''; arg_config=''; arg_host=''; print_host=false; as_root=false
remote_cmd=()
while [ $# -gt 0 ]; do
  case "$1" in
    --host)   arg_host="${2:?--host needs a value}"; shift 2 ;;
    --config) arg_config="${2:?--config needs a value}"; shift 2 ;;
    --root)   as_root=true; shift ;;
    --print-host) print_host=true; shift ;;
    --help|-h) usage; exit 0 ;;
    --) shift; remote_cmd=("$@"); break ;;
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

# resolve_host -- the best address for the droplet, or empty.
resolve_host() {
  if [ -n "$arg_host" ]; then printf '%s' "$arg_host"; return 0; fi
  if [ -n "$TAILSCALE_HOST" ] && have_cmd tailscale; then
    if tailscale status 2>/dev/null | grep -q "$TAILSCALE_HOST"; then
      printf '%s' "$TAILSCALE_HOST"
      return 0
    fi
  fi
  have_cmd doctl || return 0
  if [ -z "${DIGITALOCEAN_ACCESS_TOKEN:-}" ]; then
    DIGITALOCEAN_ACCESS_TOKEN="$(secret_opt do-token)"
    export DIGITALOCEAN_ACCESS_TOKEN
  fi
  doctl compute droplet list --format Name,PublicIPv4 --no-header 2>/dev/null \
    | awk -v n="$DROPLET_NAME" '$1==n{print $2}'
}

HOST="$(resolve_host)"
[ -n "$HOST" ] || die "could not resolve a host for droplet '$DROPLET_NAME' (try --host)"

if $print_host; then
  printf '%s\n' "$HOST"
  exit 0
fi

if $as_root; then user="root"; else user="$AGENT_USER"; fi
ssh_args=(-i "$SSH_KEY_FILE" -o UserKnownHostsFile="$SSH_KNOWN_HOSTS" \
          -o StrictHostKeyChecking=accept-new "$user@$HOST")
if [ "${#remote_cmd[@]}" -gt 0 ]; then
  ssh_args+=("${remote_cmd[@]}")
fi
exec ssh "${ssh_args[@]}"
