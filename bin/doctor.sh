#!/usr/bin/env bash
# Check the local prerequisites and the resolved configuration, without
# contacting any API.
#
#   bin/doctor.sh [--config <file>] [--quiet] [--help]
#
# Exit status: 0 when everything required is present, 1 otherwise. Optional
# items are reported but never fail the check.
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
# shellcheck source=lib/render.sh
. "$DK_ROOT/lib/render.sh"

usage() { sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; }

arg_config=''; quiet=false
while [ $# -gt 0 ]; do
  case "$1" in
    --config) arg_config="${2:?--config needs a value}"; shift 2 ;;
    --quiet|-q) quiet=true; shift ;;
    --help|-h) usage; exit 0 ;;
    --*) die "unknown option: $1 (try --help)" ;;
    *) die "unexpected argument: $1 (try --help)" ;;
  esac
done

failures=0
say() { $quiet || printf '%s\n' "$*"; }
ok()   { say "  ok       $*"; }
miss() { say "  MISSING  $*"; failures=$((failures + 1)); }
opt()  { say "  optional $*"; }

# check_cmd <command> <required|optional> <hint>
check_cmd() {
  if have_cmd "$1"; then
    ok "$1"
  elif [ "${2:-required}" = "optional" ]; then
    opt "$1 -- ${3:-}"
  else
    miss "$1 -- ${3:-}"
  fi
}

dk_load_config "$arg_config"
dk_config_derive

info "droplet-kit $(dk_version)"
log "Configuration"
say "  config file: ${DK_CONFIG_FILE:-<none, using defaults>}"
say "  droplet:     $DROPLET_NAME ($DO_SIZE in $DO_REGION, $DO_IMAGE)"
say "  agents:      $AGENTS   (user: $AGENT_USER, workspace: $DK_WORKSPACE_DIR)"
say "  owner/repos: ${GITHUB_OWNER:-<unset>} / ${REPOS:-<none>}"
say "  secrets:     $SECRET_BACKEND backend"

log "Tools"
check_cmd doctl required "https://docs.digitalocean.com/reference/doctl/how-to/install/"
check_cmd ssh  required "openssh-client"
check_cmd ssh-keygen required "openssh-client"
check_cmd python3 required "needed to validate the cloud-init user-data"
check_cmd gh optional "needed for runners / secrets / workflows"
check_cmd git optional "needed for bin/install-workflows.sh"
check_cmd tailscale optional "only used to resolve the droplet by tailnet name"
if [ "$SECRET_BACKEND" = "gcloud" ]; then
  check_cmd gcloud required "needed for SECRET_BACKEND=gcloud"
fi

log "Secrets ($SECRET_BACKEND backend)"
for logical in $DK_SECRET_NAMES; do
  if secret_exists "$logical"; then
    say "  present  $logical"
  else
    say "  absent   $logical  ($(secret_physical_name "$logical"))"
  fi
done

log "Validation"
if ( validate_config "" ) >/dev/null 2>&1; then
  ok "configuration validates"
else
  miss "configuration is invalid -- run a command to see the specific error"
fi
if dk_render_cloud_init >/dev/null 2>&1; then
  ok "cloud-init renders"
else
  miss "cloud-init does not render"
fi

if [ "$failures" -gt 0 ]; then
  printf '\n%d required item(s) missing.\n' "$failures"
  exit 1
fi
printf '\nAll required prerequisites are present.\n'
