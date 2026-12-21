#!/usr/bin/env bash
# End-to-end tests for bin/install-workflows.sh. git is real (against local bare
# remotes in a sandbox); only gh is stubbed, so no GitHub API is touched.
# shellcheck shell=bash
# shellcheck disable=SC1091,SC2016,SC2031,SC2034,SC2088,SC2154
#   SC1091: files sourced from a temp dir at run time.
#   SC2016: single-quoted strings are assertions on literal text.
#   SC2034: configuration variables are consumed by the code under test.
#   SC2088: a literal tilde is sometimes the subject of the test.
#   SC2031: $DK_TMP is set per test by the harness subshell.
#   SC2154: `out`/`status` are set by the harness helper `capture`.
# shellcheck source=tests/harness.sh
. "$(cd "$(dirname "$0")/.." && pwd)/harness.sh"

dk_setup() {
  dk_reset_config_env
  dk_use_stubs gh
  export GIT_CONFIG_GLOBAL="$DK_TMP/gitconfig"
  export GIT_AUTHOR_NAME="Test" GIT_AUTHOR_EMAIL="test@example.invalid"
  export GIT_COMMITTER_NAME="Test" GIT_COMMITTER_EMAIL="test@example.invalid"

  mkdir -p "$DK_TMP/templates"
  cat > "$DK_TMP/templates/agent-build.yml" <<'EOF'
name: Agent build
on: { workflow_dispatch: {} }
jobs:
  build:
    runs-on: [self-hosted, droplet-kit]
    steps:
      - run: echo build
EOF

  mkdir -p "$DK_TMP/checkouts"
  make_repo acme-api
  make_repo acme-web

  dk_write_config >/dev/null <<EOF
GITHUB_OWNER=acme
REPOS="acme-api acme-web"
CHECKOUT_DIR=$DK_TMP/checkouts
WORKFLOW_TEMPLATE_DIR=$DK_TMP/templates
EOF
}

# make_repo <name> -- a bare "remote" plus a clean checkout on main.
make_repo() {
  local name="$1"
  git init -q --bare -b main "$DK_TMP/remotes/$name.git"
  git init -q -b main "$DK_TMP/checkouts/$name"
  (
    cd "$DK_TMP/checkouts/$name" || exit 1
    printf '# %s\n' "$name" > README.md
    git add README.md
    git commit -q -m "init"
    git remote add origin "$DK_TMP/remotes/$name.git"
    git push -q -u origin main
  )
}

install_workflows() { capture "$DK_ROOT/bin/install-workflows.sh" "$@"; }

test_installs_commits_and_pushes_the_templates() {
  install_workflows
  assert_eq 0 "$status" "$out"
  assert_file_exists "$DK_TMP/checkouts/acme-api/.github/workflows/agent-build.yml"
  assert_file_exists "$DK_TMP/checkouts/acme-web/.github/workflows/agent-build.yml"
  assert_contains "$(git -C "$DK_TMP/checkouts/acme-api" log -1 --pretty=%s)" "install/update agent workflows"
  # The commit reached the remote.
  assert_contains "$(git -C "$DK_TMP/remotes/acme-api.git" log -1 --pretty=%s main)" "install/update agent workflows"
  assert_contains "$out" "pushed workflow changes"
}

test_is_idempotent_on_a_second_run() {
  install_workflows
  assert_eq 0 "$status" "$out"
  install_workflows
  assert_eq 0 "$status" "$out"
  assert_contains "$out" "already up to date"
  assert_eq 2 "$(git -C "$DK_TMP/checkouts/acme-api" rev-list --count main)" "no empty second commit"
}

test_dry_run_changes_nothing_in_the_checkout() {
  install_workflows --dry-run
  assert_eq 0 "$status" "$out"
  assert_contains "$out" "?? .github/"
  assert_fail test -f "$DK_TMP/checkouts/acme-api/.github/workflows/agent-build.yml"
  assert_eq 1 "$(git -C "$DK_TMP/checkouts/acme-api" rev-list --count main)"
  assert_eq "" "$(git -C "$DK_TMP/checkouts/acme-api" status --porcelain)"
  # A dry run makes no MUTATING gh call. It does read each repository's
  # visibility, because "I would refuse this one, it is public" is exactly the
  # kind of thing a dry run exists to tell you, and a read changes nothing.
  assert_no_mutating_gh
}

test_skips_a_repo_with_uncommitted_changes() {
  printf 'dirty\n' > "$DK_TMP/checkouts/acme-api/dirty.txt"
  git -C "$DK_TMP/checkouts/acme-api" add dirty.txt
  install_workflows
  assert_eq 0 "$status" "$out"
  assert_contains "$out" "acme-api has uncommitted changes"
  assert_fail test -f "$DK_TMP/checkouts/acme-api/.github/workflows/agent-build.yml"
  # The clean repo is still processed.
  assert_file_exists "$DK_TMP/checkouts/acme-web/.github/workflows/agent-build.yml"
}

test_skips_a_repo_that_is_not_on_main() {
  git -C "$DK_TMP/checkouts/acme-api" checkout -q -b feature
  install_workflows
  assert_eq 0 "$status" "$out"
  assert_contains "$out" "acme-api is on 'feature', not main"
  assert_fail test -f "$DK_TMP/checkouts/acme-api/.github/workflows/agent-build.yml"
}

test_skips_a_missing_checkout() {
  rm -rf "$DK_TMP/checkouts/acme-web"
  install_workflows
  assert_eq 0 "$status" "$out"
  assert_contains "$out" "skipping acme-web"
  assert_contains "$out" "is not a git checkout"
}

test_limits_to_one_repo_when_asked() {
  install_workflows --repo acme-web
  assert_eq 0 "$status" "$out"
  assert_file_exists "$DK_TMP/checkouts/acme-web/.github/workflows/agent-build.yml"
  assert_fail test -f "$DK_TMP/checkouts/acme-api/.github/workflows/agent-build.yml"
}

test_creates_the_configured_labels() {
  dk_write_config >/dev/null <<EOF
GITHUB_OWNER=acme
REPOS="acme-api"
CHECKOUT_DIR=$DK_TMP/checkouts
WORKFLOW_TEMPLATE_DIR=$DK_TMP/templates
WORKFLOW_LABELS="agent-build:10a37f:Agent implements this issue;needs-review:D97757:Waiting on a reviewer"
EOF
  install_workflows
  assert_eq 0 "$status" "$out"
  assert_called gh "label create agent-build --repo acme/acme-api --color 10a37f --description Agent implements this issue --force"
  assert_called gh "label create needs-review --repo acme/acme-api --color D97757"
  assert_contains "$out" "label ensured (agent-build)"
}

test_creates_no_labels_by_default() {
  install_workflows
  assert_eq 0 "$status" "$out"
  assert_not_called gh "label create"
}

test_actions_approval_setting_is_opt_in() {
  install_workflows
  assert_not_called gh "actions/permissions/workflow"

  dk_write_config >/dev/null <<EOF
GITHUB_OWNER=acme
REPOS="acme-api"
CHECKOUT_DIR=$DK_TMP/checkouts
WORKFLOW_TEMPLATE_DIR=$DK_TMP/templates
ACTIONS_CAN_APPROVE_PRS=true
EOF
  : > "$DK_STUB_LOG"
  install_workflows
  assert_eq 0 "$status" "$out"
  assert_called gh "repos/acme/acme-api/actions/permissions/workflow"
  assert_called gh "can_approve_pull_request_reviews=true"
}

test_fails_when_the_template_directory_is_missing() {
  install_workflows --templates "$DK_TMP/nope"
  assert_ne 0 "$status"
  assert_contains "$out" "no template directory"
}

test_fails_when_the_template_directory_is_empty() {
  mkdir -p "$DK_TMP/empty-templates"
  install_workflows --templates "$DK_TMP/empty-templates"
  assert_ne 0 "$status"
  assert_contains "$out" "no *.yml templates"
}

dk_run_tests
