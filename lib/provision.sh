#!/usr/bin/env bash
# provision.sh -- pure helpers for what gets pushed to the droplet.
#
# Everything here builds *text* (an env file, a remote bootstrap script) rather
# than performing side effects, so the test suite can assert on the exact
# content that would be delivered without an SSH connection in sight.
#
# Sourced, never executed. bash 3.2 compatible.

if [ "${DK_PROVISION_SOURCED:-0}" = "1" ]; then return 0; fi
DK_PROVISION_SOURCED=1

# shellcheck source=lib/common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
# shellcheck source=lib/secrets.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/secrets.sh"

# shquote <value> -- single-quote a value safely for inclusion in a shell file.
shquote() {
  printf "'%s'" "$(printf '%s' "${1:-}" | sed "s/'/'\\\\''/g")"
}

# dk_extra_env_exports -- `export NAME=<secret>` lines for EXTRA_ENV_SECRETS
# ("NAME=logical-secret" pairs). Pairs whose secret is absent are skipped.
dk_extra_env_exports() {
  local pair name logical value
  for pair in ${EXTRA_ENV_SECRETS:-}; do
    case "$pair" in
      *=*) : ;;
      *) die "EXTRA_ENV_SECRETS entry is not NAME=secret-name: '$pair'" ;;
    esac
    name="${pair%%=*}"
    logical="${pair#*=}"
    case "$name" in
      ''|*[!A-Za-z0-9_]*) die "EXTRA_ENV_SECRETS has an invalid variable name: '$name'" ;;
    esac
    value="$(secret_opt "$logical")"
    [ -n "$value" ] || continue
    printf 'export %s=%s\n' "$name" "$(shquote "$value")"
  done
}

# dk_build_env_file -- the shell file sourced by every login shell on the box.
# Reads the credentials from the configured secret backend. Prefers the
# subscription credentials (Claude Code OAuth token / Codex auth.json) and falls
# back to the API keys, exactly like the interactive agents expect.
dk_build_env_file() {
  local gh_pat claude_oauth anthropic_key openai_key
  # App installation token when the App is configured, else the PAT. Minted HERE,
  # on the operator's machine, so the App private key never reaches the droplet.
  gh_pat="$(dk_github_token || true)"
  claude_oauth="$(secret_opt claude-code-oauth-token)"
  anthropic_key="$(secret_opt anthropic-api-key)"
  openai_key="$(secret_opt openai-api-key)"

  echo "# Written by droplet-kit bin/spinup-droplet.sh -- do not commit anywhere."
  # GH_TOKEN env rather than `gh auth login`: login validation demands read:org,
  # which a minimal repo+workflow PAT deliberately lacks; gh honours GH_TOKEN.
  if [ -n "$gh_pat" ]; then
    printf 'export GH_TOKEN=%s\n' "$(shquote "$gh_pat")"
  fi
  if [ -n "$claude_oauth" ]; then
    printf 'export CLAUDE_CODE_OAUTH_TOKEN=%s\n' "$(shquote "$claude_oauth")"
  elif [ -n "$anthropic_key" ]; then
    printf 'export ANTHROPIC_API_KEY=%s\n' "$(shquote "$anthropic_key")"
  fi
  if [ -n "$openai_key" ]; then
    printf 'export OPENAI_API_KEY=%s\n' "$(shquote "$openai_key")"
  fi
  dk_extra_env_exports
}

# dk_remote_provision_script -- the bootstrap run on the droplet as root over
# SSH. It expects these variables in its environment:
#   ENV_B64 CODEX_AUTH_B64 AGENT_USER ENV_FILE WORKSPACE
#   GITHUB_OWNER REPOS GIT_USER_NAME GIT_USER_EMAIL
# No secret is written to this repo or to DigitalOcean metadata: the values
# travel over the SSH session only.
dk_remote_provision_script() {
  cat <<'REMOTE'
set -euo pipefail
dec() { printf '%s' "${1:-}" | base64 -d; }

umask 077
dec "$ENV_B64" > "$ENV_FILE"
chown "$AGENT_USER:$AGENT_USER" "$ENV_FILE"
chmod 600 "$ENV_FILE"

# Codex auth: prefer the subscription auth.json, else synthesise API-key auth.
if [ -n "${CODEX_AUTH_B64:-}" ] || [ -n "${CODEX_OPENAI_KEY_B64:-}" ]; then
  install -d -m 700 -o "$AGENT_USER" -g "$AGENT_USER" "/home/$AGENT_USER/.codex"
  if [ -n "${CODEX_AUTH_B64:-}" ]; then
    dec "$CODEX_AUTH_B64" > "/home/$AGENT_USER/.codex/auth.json"
  else
    printf '{"OPENAI_API_KEY":"%s"}' "$(dec "$CODEX_OPENAI_KEY_B64")" > "/home/$AGENT_USER/.codex/auth.json"
  fi
  chown "$AGENT_USER:$AGENT_USER" "/home/$AGENT_USER/.codex/auth.json"
  chmod 600 "/home/$AGENT_USER/.codex/auth.json"
fi

install -d -o "$AGENT_USER" -g "$AGENT_USER" "$WORKSPACE"

# git identity + clones, as the agent user (gh auth comes from GH_TOKEN).
# su - resets the environment; -w carries the vars the inner script needs.
su - "$AGENT_USER" -w ENV_FILE,WORKSPACE,GITHUB_OWNER,REPOS,GIT_USER_NAME,GIT_USER_EMAIL <<'AGENT'
set -euo pipefail
# shellcheck disable=SC1090
[ -f "$ENV_FILE" ] && . "$ENV_FILE"
if [ -n "${GH_TOKEN:-}" ]; then gh auth setup-git; fi
git config --global user.name "$GIT_USER_NAME"
git config --global user.email "$GIT_USER_EMAIL"
git config --global init.defaultBranch main
mkdir -p "$WORKSPACE"
for r in ${REPOS:-}; do
  if [ ! -d "$WORKSPACE/$r" ]; then
    gh repo clone "$GITHUB_OWNER/$r" "$WORKSPACE/$r" 2>/dev/null || echo "skip $r (no such repo yet?)"
  fi
done
AGENT
REMOTE
}

# dk_provision_env_exports -- `export VAR='...'` lines, written into the SAME
# stdin pipe as the remote script rather than onto the remote command line.
#
# These used to be an argv prefix: `ssh host "ENV_B64=... bash -s"`. Base64 is
# encoding, not protection, so the credential blob was then visible in the
# droplet's own process list (`ps auxww`, /proc/<pid>/cmdline) and in the local
# ssh process's argv. That matters because spinup is documented as re-runnable
# against a live droplet --- at which point agent sessions and Actions jobs are
# already running as the agent user and can simply read it. Over stdin they are
# never an argument to anything.
dk_provision_env_exports() {
  local env_b64 codex_auth_b64 openai_b64
  env_b64="$(b64 "$(dk_build_env_file)")"
  codex_auth_b64=''
  openai_b64=''
  if list_contains codex "$AGENTS"; then
    codex_auth_b64="$(b64 "$(secret_opt codex-auth-json)")"
    openai_b64="$(b64 "$(secret_opt openai-api-key)")"
  fi

  printf "export ENV_B64=%s\nexport CODEX_AUTH_B64=%s\nexport CODEX_OPENAI_KEY_B64=%s\nexport AGENT_USER=%s\nexport ENV_FILE=%s\nexport WORKSPACE=%s\nexport GITHUB_OWNER=%s\nexport REPOS=%s\nexport GIT_USER_NAME=%s\nexport GIT_USER_EMAIL=%s\n" \
    "$(shquote "$env_b64")" \
    "$(shquote "$codex_auth_b64")" \
    "$(shquote "$openai_b64")" \
    "$(shquote "$AGENT_USER")" \
    "$(shquote "$DK_ENV_FILE")" \
    "$(shquote "$DK_WORKSPACE_DIR")" \
    "$(shquote "$GITHUB_OWNER")" \
    "$(shquote "$REPOS")" \
    "$(shquote "$GIT_USER_NAME")" \
    "$(shquote "$GIT_USER_EMAIL")"
}

# dk_readiness_probe -- a single shell expression that proves cloud-init did its
# job. Run over SSH; its exit status is the verdict.
dk_readiness_probe() {
  printf 'id %s >/dev/null 2>&1 && command -v node >/dev/null && command -v gh >/dev/null && test -x /usr/local/bin/agents' \
    "$AGENT_USER"
}

# dk_tagged_droplets -- every droplet carrying $DROPLET_TAG, as "<name> <size>
# <created>" lines.
#
# This exists because `destroy` only ever deleted one droplet, matched by name,
# so anything created under a different name kept billing with nothing in the
# kit able to surface it. A forgotten droplet is the most expensive way this
# goes wrong, and it is silent.
dk_tagged_droplets() {
  doctl compute droplet list \
    --tag-name "$DROPLET_TAG" \
    --format Name,Size,Created \
    --no-header 2>/dev/null || true
}

# dk_orphan_droplets -- tagged droplets that are NOT the configured one.
dk_orphan_droplets() {
  dk_tagged_droplets | awk -v keep="$DROPLET_NAME" '$1 != keep'
}

# dk_warn_orphans -- surface orphans wherever the operator already is, rather
# than waiting for them to go looking. Never fails the caller: this is a warning
# about money, not a precondition.
dk_warn_orphans() {
  local orphans count
  orphans="$(dk_orphan_droplets)" || return 0
  [ -n "$orphans" ] || return 0
  count="$(printf '%s\n' "$orphans" | grep -c .)"
  warn "$count other droplet(s) carry the tag '$DROPLET_TAG' and are still billing:"
  printf '%s\n' "$orphans" | while read -r name size created; do
    printf '!!   %-28s %-14s created %s\n' "$name" "$size" "$created" >&2
  done
  warn "Delete them with: bin/destroy-droplet.sh --orphans"
}
