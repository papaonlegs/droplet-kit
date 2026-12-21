#!/usr/bin/env bash
# Create (or re-provision) a DigitalOcean droplet that runs coding agents in
# tmux: Node, tmux, gh, the agent CLIs installed and logged in, the configured
# repos cloned, and the `agents` session manager on PATH.
#
#   bin/spinup-droplet.sh [droplet-name] [options]
#
# Options:
#   --name <name>         droplet name (also the first positional argument)
#   --region <slug>       DigitalOcean region       (DO_REGION)
#   --size <slug>         DigitalOcean size         (DO_SIZE)
#   --image <slug>        DigitalOcean image        (DO_IMAGE)
#   --ssh-key <file>      private key to use/create (SSH_KEY_FILE)
#   --config <file>       config file to load       (DROPLET_KIT_CONFIG)
#   --print-cloud-init    render the user-data and exit (no API calls)
#   --dry-run             print the commands instead of running them
#   --yes                 never prompt
#   --help
#
# Provisioning is idempotent: an existing droplet is reused and re-provisioned,
# so a failed run can simply be retried. Use bin/destroy-droplet.sh for a clean
# rebuild. Nothing secret is written to cloud-init / DigitalOcean metadata --
# credentials are pushed over the SSH session afterwards.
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
# shellcheck source=lib/provision.sh
. "$DK_ROOT/lib/provision.sh"

usage() { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; }

# ------------------------------------------------------------ arguments
arg_name=''; arg_region=''; arg_size=''; arg_image=''; arg_key=''; arg_config=''
print_cloud_init=false

while [ $# -gt 0 ]; do
  case "$1" in
    --name)   arg_name="${2:?--name needs a value}"; shift 2 ;;
    --region) arg_region="${2:?--region needs a value}"; shift 2 ;;
    --size)   arg_size="${2:?--size needs a value}"; shift 2 ;;
    --image)  arg_image="${2:?--image needs a value}"; shift 2 ;;
    --ssh-key) arg_key="${2:?--ssh-key needs a value}"; shift 2 ;;
    --config) arg_config="${2:?--config needs a value}"; shift 2 ;;
    --print-cloud-init) print_cloud_init=true; shift ;;
    --dry-run) DK_DRY_RUN=1; shift ;;
    --yes|-y)  DK_ASSUME_YES=1; shift ;;
    --help|-h) usage; exit 0 ;;
    --*) die "unknown option: $1 (try --help)" ;;
    *)
      [ -z "$arg_name" ] || die "unexpected argument: $1"
      arg_name="$1"; shift ;;
  esac
done

dk_load_config "$arg_config"
[ -z "$arg_name" ]   || DROPLET_NAME="$arg_name"
[ -z "$arg_region" ] || DO_REGION="$arg_region"
[ -z "$arg_size" ]   || DO_SIZE="$arg_size"
[ -z "$arg_image" ]  || DO_IMAGE="$arg_image"
[ -z "$arg_key" ]    || SSH_KEY_FILE="$(expand_tilde "$arg_key")"
dk_config_derive

if [ -n "$REPOS" ]; then validate_config "owner"; else validate_config ""; fi

# ------------------------------------------------------------ cloud-init
CLOUD_INIT="${TMPDIR:-/tmp}/droplet-kit-cloud-init.$$.yaml"
cleanup() { rm -f "$CLOUD_INIT"; }
trap cleanup EXIT

if $print_cloud_init; then
  dk_render_cloud_init
  exit 0
fi

# ---------------------------------------------------------- prerequisites
require_cmd python3 "needed to validate the cloud-init user-data"
require_cmd ssh
require_cmd doctl "https://docs.digitalocean.com/reference/doctl/how-to/install/"
if [ "$SECRET_BACKEND" = "gcloud" ]; then
  require_cmd gcloud "needed for SECRET_BACKEND=gcloud"
fi

log "Resolving credentials (${SECRET_BACKEND} backend)"
DIGITALOCEAN_ACCESS_TOKEN="$(secret do-token)"
export DIGITALOCEAN_ACCESS_TOKEN
if [ -n "$REPOS" ] && [ "$(dk_github_token_kind)" = none ]; then
  die "cloning $REPOS needs a GitHub credential: either the three App secrets
  (github-app-id, github-app-installation-id, github-app-private-key) --- preferred,
  because an installation token is repo-scoped and expires in an hour --- or
  'github-pat'. See README: Configuration."
fi
# shellcheck disable=SC2086  # AGENTS is a deliberate word list
check_agent_credentials $AGENTS

log "Rendering cloud-init user-data"
dk_write_cloud_init "$CLOUD_INIT" >/dev/null
info "wrote $CLOUD_INIT"

# --------------------------------------------------------------- ssh key
if [ ! -f "$SSH_KEY_FILE" ]; then
  log "Generating SSH key $SSH_KEY_FILE"
  run mkdir -p "$(dirname "$SSH_KEY_FILE")"
  run ssh-keygen -t ed25519 -N "" -f "$SSH_KEY_FILE" -C "droplet-kit"
fi
if [ -f "${SSH_KEY_FILE}.pub" ]; then
  FINGERPRINT="$(ssh-keygen -lf "${SSH_KEY_FILE}.pub" -E md5 | awk '{print $2}' | sed 's/^MD5://')"
elif is_truthy "${DK_DRY_RUN:-0}"; then
  # The key would have been generated a moment ago; keep the dry run going.
  FINGERPRINT="<dry-run-fingerprint>"
else
  die "no public key at ${SSH_KEY_FILE}.pub"
fi
[ -n "$FINGERPRINT" ] || die "could not read the fingerprint of ${SSH_KEY_FILE}.pub"

if doctl compute ssh-key list --format FingerPrint --no-header | grep -q "$FINGERPRINT"; then
  info "SSH key already registered with DigitalOcean"
else
  log "Uploading SSH public key to DigitalOcean"
  run doctl compute ssh-key import "${DROPLET_NAME}-$(whoami)" --public-key-file "${SSH_KEY_FILE}.pub"
fi

# --------------------------------------------------------- create droplet
if doctl compute droplet list --format Name --no-header | grep -qx "$DROPLET_NAME"; then
  log "Droplet '$DROPLET_NAME' already exists -- reusing it and re-running provisioning"
else
  log "Creating droplet $DROPLET_NAME ($DO_SIZE in $DO_REGION) -- takes ~1 min"
  run doctl compute droplet create "$DROPLET_NAME" \
    --region "$DO_REGION" \
    --size "$DO_SIZE" \
    --image "$DO_IMAGE" \
    --ssh-keys "$FINGERPRINT" \
    --tag-name "$DROPLET_TAG" \
    --user-data-file "$CLOUD_INIT" \
    --wait
fi

if is_truthy "${DK_DRY_RUN:-0}"; then
  log "Dry run -- stopping before the droplet is contacted"
  exit 0
fi

IP="$(doctl compute droplet list --format Name,PublicIPv4 --no-header | awk -v n="$DROPLET_NAME" '$1==n{print $2}')"
[ -n "$IP" ] || die "could not determine the IP of droplet '$DROPLET_NAME'"
info "Droplet IP: $IP"

# Dedicated known-hosts file: recreated droplets reuse IPs with fresh host keys,
# which would otherwise hard-fail accept-new against ~/.ssh/known_hosts.
ssh-keygen -R "$IP" -f "$SSH_KNOWN_HOSTS" >/dev/null 2>&1 || true
SSH_OPTS=(-i "$SSH_KEY_FILE" -o UserKnownHostsFile="$SSH_KNOWN_HOSTS" \
          -o StrictHostKeyChecking=accept-new -o ConnectTimeout="$SSH_CONNECT_TIMEOUT")
SSH=(ssh "${SSH_OPTS[@]}" "root@$IP")

log "Waiting for SSH"
attempt=0
until "${SSH[@]}" true 2>/dev/null; do
  attempt=$((attempt + 1))
  [ "$attempt" -lt 120 ] || die "droplet '$DROPLET_NAME' ($IP) never became reachable over SSH"
  if [ "$SSH_WAIT_SECONDS" -gt 0 ]; then sleep "$SSH_WAIT_SECONDS"; fi
  printf '.'
done
echo

log "Waiting for cloud-init to finish installing everything (~3-5 min)"
# Don't trust the exit code alone: cloud-init exits 2 for recoverable warnings
# ("degraded done") even when provisioning succeeded. Verify the artefacts.
"${SSH[@]}" "cloud-init status --wait" >/dev/null || true
if ! "${SSH[@]}" "$(dk_readiness_probe)"; then
  warn "Provisioning failed (agent user / node / gh / agents script missing)."
  warn "Inspect with: ssh root@$IP 'cloud-init status --long; tail -80 /var/log/cloud-init-output.log'"
  exit 1
fi

# ---------------------------------------------- push credentials (via SSH)
log "Configuring credentials and cloning repos on the droplet"
# `bash -s` alone: the credentials are the first lines of the piped script, not
# an argv prefix, so they never reach the remote or local process list.
"${SSH[@]}" "bash -s" <<REMOTE
$(dk_provision_env_exports)
$(dk_remote_provision_script)
REMOTE

# ------------------------------------------------------------ extra files
if [ -n "$EXTRA_UPLOADS" ]; then
  log "Copying extra files into the workspace"
  for path in $EXTRA_UPLOADS; do
    path="$(expand_tilde "$path")"
    if [ ! -e "$path" ]; then
      warn "skipping EXTRA_UPLOADS entry (not found): $path"
      continue
    fi
    scp -q "${SSH_OPTS[@]}" -r "$path" "root@$IP:$DK_WORKSPACE_DIR/"
  done
  "${SSH[@]}" "chown -R $AGENT_USER:$AGENT_USER $DK_WORKSPACE_DIR"
fi

log "Done"
cat <<EOF

  Droplet:   $DROPLET_NAME  ($IP)
  Connect:   ssh -i $SSH_KEY_FILE -o UserKnownHostsFile=$SSH_KNOWN_HOSTS $AGENT_USER@$IP
             (or: bin/connect-droplet.sh)

  On the box:
    agents new <repo> $(dk_default_agent)   # start an agent session in a repo
    agents ls / agents attach <name>        # manage sessions (detach: Ctrl-b d)

  Sessions keep running after you disconnect. Destroy the box with:
    bin/destroy-droplet.sh $DROPLET_NAME
EOF

# Anything else carrying this tag is still billing. Said here because the
# operator is already looking at droplet output, not in a command they would
# have to know to run.
dk_warn_orphans
