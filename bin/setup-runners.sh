#!/usr/bin/env bash
# Register self-hosted GitHub Actions runners on this droplet: one per
# (repo x agent), so long agent builds stop burning GitHub-hosted minutes.
#
#   bin/setup-runners.sh                  # every configured repo
#   bin/setup-runners.sh <repo>           # one repo
#   bin/setup-runners.sh --remove         # deregister everything, delete the dirs
#
# Options:
#   --remove            deregister and remove instead of registering
#   --version <v>       runner version to install (default: latest release)
#   --config <file>     config file to load
#   --dry-run           print the commands instead of running them
#   --help
#
# Run this ON THE DROPLET, as the agent user -- the same user the interactive
# tmux agents run as -- so jobs reuse that user's local agent logins and this
# script never writes agent credentials.
#
# Requires: gh authenticated with a token carrying `repo` scope (admin on the
# repos), curl, jq, tar, and libicu for the runner's .NET host.
set -euo pipefail

DK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
. "$DK_ROOT/lib/common.sh"
# shellcheck source=lib/config.sh
. "$DK_ROOT/lib/config.sh"
# shellcheck source=lib/render.sh
. "$DK_ROOT/lib/render.sh"

usage() { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; }

remove=false; arg_repo=''; arg_config=''; arg_version="${RUNNER_VERSION:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    --remove)  remove=true; shift ;;
    --version) arg_version="${2:?--version needs a value}"; shift 2 ;;
    --config)  arg_config="${2:?--config needs a value}"; shift 2 ;;
    --dry-run) DK_DRY_RUN=1; shift ;;
    --yes|-y)  DK_ASSUME_YES=1; shift ;;
    --help|-h) usage; exit 0 ;;
    --*) die "unknown option: $1 (try --help)" ;;
    *)
      [ -z "$arg_repo" ] || die "unexpected argument: $1"
      arg_repo="$1"; shift ;;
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
gh auth status >/dev/null 2>&1 || die "gh is not authenticated -- set GH_TOKEN or run: gh auth login"

RUNNER_HOME="$DK_RUNNER_ROOT"
CACHE_DIR="$HOME/.cache/droplet-kit/actions-runner"
HOSTNAME_SHORT="$(hostname -s)"

runner_dir()  { printf '%s/%s-%s' "$RUNNER_HOME" "$1" "$2"; }
runner_name() { printf '%s-%s-%s' "$HOSTNAME_SHORT" "$1" "$2"; }

# ---------------------------------------------------------------- teardown
if $remove; then
  # $target_repos, not $REPOS: the positional argument was accepted and validated
  # above and then ignored here, so `setup-runners.sh one-repo --remove`
  # deregistered every repo's runner on the box and rm -rf'd their directories.
  for repo in $target_repos; do
    for agent in $AGENTS; do
      dir="$(runner_dir "$repo" "$agent")"
      [ -f "$dir/.runner" ] || continue
      log "removing $repo-$agent"
      token="$(gh api -X POST "/repos/$GITHUB_OWNER/$repo/actions/runners/remove-token" -q .token)"
      ( cd "$dir" && run ./config.sh remove --token "$token" ) \
        || warn "deregister failed -- remove it in the repo's Actions settings"
      run rm -rf "$dir"
    done
  done
  info "done -- runner directories removed"
  exit 0
fi

# ---------------------------------------------------------- runner package
log "runner package"
require_cmd curl
require_cmd tar
if [ -z "$arg_version" ]; then
  require_cmd jq
  arg_version="$(curl -fsSL https://api.github.com/repos/actions/runner/releases/latest | jq -r .tag_name)"
fi
VERSION="${arg_version#v}"
[ -n "$VERSION" ] || die "could not determine the actions/runner version (pass --version)"
TARBALL="actions-runner-linux-x64-${VERSION}.tar.gz"

mkdir -p "$CACHE_DIR"
if [ -f "$CACHE_DIR/$TARBALL" ]; then
  info "using cached $TARBALL"
else
  info "downloading runner $VERSION"
  run curl -fsSL -o "$CACHE_DIR/$TARBALL" \
    "https://github.com/actions/runner/releases/download/v${VERSION}/${TARBALL}"
fi

# .NET needs libicu; the runner ships a dependency installer for the rest.
if have_cmd ldconfig && ! ldconfig -p | grep -q libicuuc; then
  info "installing runner OS dependencies (needs sudo)"
  run sudo apt-get update -qq
  run sudo apt-get install -y -qq libicu74
fi

# ---------------------------------------------------------------- register
mkdir -p "$RUNNER_HOME"
for repo in $target_repos; do
  # Never touch a repository that is not private. At the top of the loop, before
  # anything is downloaded or any directory is created --- a guard placed lower
  # down still left an unpacked runner directory behind for a repo it refused.
  # Per repo rather than once up front, so one flipped public between runs is
  # still caught.
  dk_require_private_repo "$GITHUB_OWNER/$repo"

  for agent in $AGENTS; do
    name="$(runner_name "$repo" "$agent")"
    dir="$(runner_dir "$repo" "$agent")"
    log "$repo / $agent"

    # Idempotency guard: a configured runner is left alone, so the script can be
    # re-run after adding a repo without disturbing the existing registrations.
    if [ -f "$dir/.runner" ]; then
      info "already configured at $dir -- skipping (use --remove to start over)"
      continue
    fi

    mkdir -p "$dir"
    run tar xzf "$CACHE_DIR/$TARBALL" -C "$dir"

    # Registration tokens are single-use and expire in an hour: mint one each.
    token="$(gh api -X POST "/repos/$GITHUB_OWNER/$repo/actions/runners/registration-token" -q .token)"

    # --replace lets a re-run reclaim a stale registration of the same name.
    # Default labels (self-hosted, Linux, X64) come for free; RUNNER_LABEL is the
    # any-agent label for workflows that can run on either agent's runner.
    ( cd "$dir" && run ./config.sh \
        --unattended \
        --replace \
        --url "https://github.com/$GITHUB_OWNER/$repo" \
        --token "$token" \
        --name "$name" \
        --labels "$RUNNER_LABEL,$agent" \
        --work _work )

    info "registered $name"
  done
done

# ----------------------------------------------------------------- manager
log "runners manager"
# mktemp, not a $$-predictable name: this file is handed to `sudo install` a few
# lines down, so a local user who wins the race gets arbitrary content written
# into /usr/local/bin as root --- and /usr/local/bin/runners is then run by the
# agent user on every `runners start`.
RUNNERS_RENDERED="$(mktemp "${TMPDIR:-/tmp}/droplet-kit-runners.XXXXXX")"
trap 'rm -f "$RUNNERS_RENDERED"' EXIT INT TERM
dk_render_runners_script > "$RUNNERS_RENDERED"
dk_assert_rendered "runners" < "$RUNNERS_RENDERED"
bash -n "$RUNNERS_RENDERED" || die "rendered runners script is not valid bash"
run sudo install -m 0755 "$RUNNERS_RENDERED" /usr/local/bin/runners
rm -f "$RUNNERS_RENDERED"
info "installed /usr/local/bin/runners"

cat <<EOF

Next:
  runners start     # launch every runner in the ${RUNNER_LABEL}-<agent> tmux sessions
  runners status    # local tmux state + GitHub-side online/idle
  runners attach $(dk_default_agent)

These are tmux sessions, not systemd services -- after a reboot, run
\`runners start\` again.
EOF
