#!/usr/bin/env bash
# render.sh -- fill @@PLACEHOLDER@@ templates from the resolved configuration.
#
# Templating is deliberately dumb (literal string replacement, no eval, no sed
# escaping surprises) so the rendered artefacts are easy to assert on in tests.
#
# Sourced, never executed. bash 3.2 compatible.

if [ "${DK_RENDER_SOURCED:-0}" = "1" ]; then return 0; fi
DK_RENDER_SOURCED=1

# shellcheck source=lib/common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

# dk_replace_all <haystack> <needle> <replacement>
# Literal, non-pattern replacement. `${s//a/b}` is not usable here: bash 5.2
# gives `&` in the replacement the sed meaning (the matched text), so a value
# containing `&` -- `echo x >&2` in an embedded script, say -- would corrupt the
# output on new bash and not on old. This is portable to bash 3.2 either way.
dk_replace_all() {
  local s="${1:-}" needle="${2:?dk_replace_all <haystack> <needle> <replacement>}" repl="${3:-}"
  local out=''
  while :; do
    case "$s" in
      *"$needle"*) : ;;
      *) break ;;
    esac
    out="$out${s%%"$needle"*}$repl"
    s="${s#*"$needle"}"
  done
  printf '%s' "$out$s"
}

# dk_render_template <file> [NAME=value ...] -- rendered content on stdout.
dk_render_template() {
  local file="${1:?dk_render_template <file> [NAME=value ...]}"; shift
  [ -f "$file" ] || { warn "template not found: $file"; return 1; }
  local content kv name value
  content="$(cat "$file")"
  for kv in "$@"; do
    name="${kv%%=*}"
    value="${kv#*=}"
    content="$(dk_replace_all "$content" "@@$name@@" "$value")"
  done
  printf '%s\n' "$content"
}

# dk_unresolved_placeholders -- read rendered content on stdin, list any
# @@PLACEHOLDER@@ tokens still present (one per line, deduplicated).
dk_unresolved_placeholders() {
  grep -o '@@[A-Za-z0-9_]\{1,\}@@' | sort -u || true
}

# dk_assert_rendered <label> -- stdin must contain no leftover placeholders.
dk_assert_rendered() {
  local label="${1:-template}" leftover
  leftover="$(dk_unresolved_placeholders)"
  [ -z "$leftover" ] || die "$label still has unresolved placeholders: $(echo "$leftover" | tr '\n' ' ')"
}

# dk_yaml_list <indent> <items...> -- a YAML sequence of the given words.
dk_yaml_list() {
  local pad="${1:?dk_yaml_list <indent-spaces> <items...>}"; shift
  local item
  for item in "$@"; do
    printf '%*s- %s\n' "$pad" '' "$item"
  done
}

# dk_default_agent -- the first configured agent (the `agents new` default).
dk_default_agent() {
  local a
  for a in ${AGENTS:-}; do printf '%s' "$a"; return 0; done
  printf ''
}

# dk_render_agents_script -- /usr/local/bin/agents, rendered.
dk_render_agents_script() {
  dk_render_template "$DK_ROOT/droplet/agents" \
    "WORKSPACE_DIR=$DK_WORKSPACE_DIR" \
    "AGENTS=$AGENTS" \
    "DEFAULT_AGENT=$(dk_default_agent)" \
    "REPO_PREFIX=$REPO_PREFIX"
}

# dk_render_runners_script -- /usr/local/bin/runners, rendered.
dk_render_runners_script() {
  dk_render_template "$DK_ROOT/droplet/runners" \
    "RUNNER_ROOT=$DK_RUNNER_ROOT" \
    "AGENTS=$AGENTS" \
    "SESSION_PREFIX=$RUNNER_LABEL" \
    "GITHUB_OWNER=$GITHUB_OWNER" \
    "REPO_PREFIX=$REPO_PREFIX"
}

# dk_render_cloud_init -- the cloud-config user-data, rendered.
dk_render_cloud_init() {
  local agents_script packages
  agents_script="$(dk_render_agents_script)" || return 1
  # shellcheck disable=SC2086  # APT_PACKAGES is a deliberate word list
  packages="$(dk_yaml_list 2 $APT_PACKAGES)"

  dk_render_template "$DK_ROOT/droplet/cloud-init.yaml.tmpl" \
    "AGENT_USER=$AGENT_USER" \
    "APT_PACKAGES_YAML=$packages" \
    "AGENTS_SCRIPT=$(printf '%s\n' "$agents_script" | indent 6)" \
    "NODE_MAJOR=$NODE_MAJOR" \
    "AGENT_NPM_PACKAGES=$AGENT_NPM_PACKAGES" \
    "ENV_FILE_NAME=$ENV_FILE_NAME" \
    "WORKSPACE_DIR=$DK_WORKSPACE_DIR"
}

# dk_write_cloud_init <path> -- render, verify and write the user-data file.
dk_write_cloud_init() {
  local out="${1:?dk_write_cloud_init <path>}"
  dk_render_cloud_init > "$out" || die "could not render cloud-init"
  dk_assert_rendered "cloud-init" < "$out"
  # DigitalOcean's config drive mangles non-ASCII user-data, which makes
  # cloud-init silently discard the whole config -- refuse to ship anything else.
  is_ascii_file "$out" || die "rendered cloud-init contains non-ASCII bytes; cloud-init would discard it"
  if have_cmd python3; then
    python3 -c 'import sys,yaml; yaml.safe_load(open(sys.argv[1]))' "$out" \
      || die "rendered cloud-init is not valid YAML: $out"
  fi
  printf '%s' "$out"
}
