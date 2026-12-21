#!/usr/bin/env bash
# Install the workflow templates (plus trigger labels and repo settings) into
# the configured repos. Idempotent -- rerun after editing a template to roll the
# change out everywhere.
#
#   bin/install-workflows.sh [options]
#
# Options:
#   --repo <repo>        only this repo (must be listed in REPOS)
#   --templates <dir>    template directory (WORKFLOW_TEMPLATE_DIR)
#   --checkouts <dir>    directory holding the repo checkouts (CHECKOUT_DIR)
#   --config <file>      config file to load
#   --dry-run            show what would change; commit and push nothing
#   --help
#
# Templates are the source of truth for the installed copies: edit them here and
# rerun, never edit `.github/workflows/*` in the target repos by hand. Each repo
# must be a clean checkout on `main`; anything else is skipped and reported.
set -euo pipefail

DK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
. "$DK_ROOT/lib/common.sh"
# shellcheck source=lib/config.sh
. "$DK_ROOT/lib/config.sh"

usage() { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; }

arg_repo=''; arg_config=''; arg_templates=''; arg_checkouts=''
while [ $# -gt 0 ]; do
  case "$1" in
    --repo)      arg_repo="${2:?--repo needs a value}"; shift 2 ;;
    --templates) arg_templates="${2:?--templates needs a value}"; shift 2 ;;
    --checkouts) arg_checkouts="${2:?--checkouts needs a value}"; shift 2 ;;
    --config)    arg_config="${2:?--config needs a value}"; shift 2 ;;
    --dry-run)   DK_DRY_RUN=1; shift ;;
    --help|-h)   usage; exit 0 ;;
    --*) die "unknown option: $1 (try --help)" ;;
    *) die "unexpected argument: $1 (try --help)" ;;
  esac
done

dk_load_config "$arg_config"
[ -z "$arg_templates" ] || WORKFLOW_TEMPLATE_DIR="$(expand_tilde "$arg_templates")"
[ -z "$arg_checkouts" ] || CHECKOUT_DIR="$(expand_tilde "$arg_checkouts")"
dk_config_derive
validate_config "owner repos"

if [ -n "$arg_repo" ]; then
  validate_repo_name "$arg_repo" || die "invalid repo name: '$arg_repo'"
  list_contains "$arg_repo" "$REPOS" || die "'$arg_repo' is not in REPOS ($REPOS)"
  target_repos="$arg_repo"
else
  target_repos="$REPOS"
fi

require_cmd git
require_cmd gh
[ -d "$WORKFLOW_TEMPLATE_DIR" ] || die "no template directory: $WORKFLOW_TEMPLATE_DIR"

# Workflow templates to install: every *.yml / *.yaml in the template directory.
templates="$(find "$WORKFLOW_TEMPLATE_DIR" -maxdepth 1 \( -name '*.yml' -o -name '*.yaml' \) | sort)"
[ -n "$templates" ] || die "no *.yml templates in $WORKFLOW_TEMPLATE_DIR"

dry_run=false
is_truthy "${DK_DRY_RUN:-0}" && dry_run=true

for repo in $target_repos; do
  # These workflows run on the self-hosted runners, so the same visibility
  # rule applies to installing them.
  dk_require_private_repo "$GITHUB_OWNER/$repo" "install agent workflows into"
  dir="$DK_CHECKOUT_DIR/$repo"
  if [ ! -d "$dir/.git" ]; then
    warn "skipping $repo -- $dir is not a git checkout"
    continue
  fi
  log "$repo"

  if [ -n "$(git -C "$dir" status --porcelain)" ]; then
    warn "$repo has uncommitted changes -- commit or stash them first. Skipping."
    continue
  fi
  branch="$(git -C "$dir" branch --show-current)"
  if [ "$branch" != "main" ]; then
    warn "$repo is on '$branch', not main. Skipping."
    continue
  fi
  git -C "$dir" pull --ff-only --quiet

  mkdir -p "$dir/.github/workflows"
  while IFS= read -r tpl; do
    [ -n "$tpl" ] || continue
    cp "$tpl" "$dir/.github/workflows/$(basename "$tpl")"
  done <<EOF
$templates
EOF

  if [ -z "$(git -C "$dir" status --porcelain)" ]; then
    info "workflows already up to date"
  elif $dry_run; then
    git -C "$dir" status --short
    git -C "$dir" checkout -- .github/workflows 2>/dev/null || true
    git -C "$dir" clean -fdq .github/workflows
  else
    git -C "$dir" add .github/workflows
    git -C "$dir" commit -q -m "chore: install/update agent workflows [skip ci]" \
      -m "Synced from droplet-kit/templates by bin/install-workflows.sh"
    git -C "$dir" push -q
    info "pushed workflow changes"
  fi

  $dry_run && continue

  # Trigger labels: "name:color:description" entries, separated by ';'.
  if [ -n "$WORKFLOW_LABELS" ]; then
    old_ifs="$IFS"; IFS=';'
    for entry in $WORKFLOW_LABELS; do
      IFS="$old_ifs"
      [ -n "$entry" ] || continue
      label_name="${entry%%:*}"
      rest="${entry#*:}"
      label_color="${rest%%:*}"
      label_desc="${rest#*:}"
      gh label create "$label_name" --repo "$GITHUB_OWNER/$repo" \
        --color "$label_color" --description "$label_desc" --force >/dev/null
      info "label ensured ($label_name)"
      IFS=';'
    done
    IFS="$old_ifs"
  fi

  # Let github-actions[bot] approve PRs (needed for agent cross-review verdicts).
  if is_truthy "$ACTIONS_CAN_APPROVE_PRS"; then
    gh api -X PUT "repos/$GITHUB_OWNER/$repo/actions/permissions/workflow" \
      -f default_workflow_permissions=read \
      -F can_approve_pull_request_reviews=true >/dev/null
    info "actions may approve PRs"
  fi
done

log "Done"
info "Now run bin/sync-github-secrets.sh so the workflows have their secrets."
