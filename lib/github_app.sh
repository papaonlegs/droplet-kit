#!/usr/bin/env bash
# GitHub App installation tokens.
#
# A classic PAT scoped `repo`+`workflow` reaches every repository the account can
# see, lives until revoked, and -- when mirrored into a repo's Actions secrets --
# can be read back by anyone with write access to that repo. A GitHub App is
# better on every one of those axes: an installation token is scoped to the
# repositories the App is installed on, expires in an hour, and belongs to a
# separate identity that can be revoked without touching the account.
#
# ## Where the private key lives, and why it matters
#
# The App's private key can mint installation tokens indefinitely, so it is a
# *more* valuable secret than a PAT, not a less valuable one. The design here
# keeps it on the operator's machine:
#
#   * `spinup` mints a token locally and pushes that token to the droplet. It is
#     dead within the hour, which is ample for the clone step it exists for.
#   * The key itself is pushed only if DK_PUSH_APP_KEY=1 is set deliberately,
#     for the case where the box genuinely needs to keep pushing later. That
#     trade is the operator's to make, with the consequence written down, rather
#     than a default nobody chose.
#
# Needs `openssl` for the RS256 signature and `curl` for the exchange.

# dk_app_configured -- are all three App secrets present?
dk_app_configured() {
  secret_exists github-app-id \
    && secret_exists github-app-installation-id \
    && secret_exists github-app-private-key
}

# b64url <file> -- base64url, unpadded, as JWT requires.
dk_b64url() {
  openssl base64 -A < "$1" | tr '+/' '-_' | tr -d '='
}

# dk_app_jwt <key-file> <app-id> -- a short-lived RS256 JWT asserting the App.
#
# Ten minutes is GitHub's maximum; the 60 seconds of backdating absorbs clock
# skew between here and api.github.com, which is the usual cause of an otherwise
# baffling 401.
dk_app_jwt() {
  local key_file app_id now dir header payload signing_input sig
  key_file="$1"; app_id="$2"
  now="$(date +%s)"
  dir="$(mktemp -d)"
  # The JWT's parts and the signature are written under a private umask: on a
  # shared machine another user must not be able to read a bearer token out of
  # /tmp while it exists.
  ( umask 077
    printf '{"alg":"RS256","typ":"JWT"}' > "$dir/header"
    printf '{"iat":%s,"exp":%s,"iss":"%s"}' "$((now - 60))" "$((now + 540))" "$app_id" > "$dir/payload"
  )
  header="$(dk_b64url "$dir/header")"
  payload="$(dk_b64url "$dir/payload")"
  signing_input="$header.$payload"
  printf '%s' "$signing_input" > "$dir/input"
  if ! openssl dgst -sha256 -sign "$key_file" -out "$dir/sig" "$dir/input" 2>/dev/null; then
    rm -rf "$dir"
    die "could not sign the App JWT -- is 'github-app-private-key' a PEM private key?"
  fi
  sig="$(dk_b64url "$dir/sig")"
  rm -rf "$dir"
  printf '%s.%s' "$signing_input" "$sig"
}

# dk_app_installation_token -- an installation token, valid about an hour.
#
# Printed on stdout and nowhere else. Never logged, never an argument: callers
# capture it into a variable and hand it on over stdin.
dk_app_installation_token() {
  local app_id installation_id key_file jwt response token dir
  app_id="$(secret github-app-id)"
  installation_id="$(secret github-app-installation-id)"

  dir="$(mktemp -d)"
  ( umask 077; secret github-app-private-key > "$dir/key.pem" )
  key_file="$dir/key.pem"

  jwt="$(dk_app_jwt "$key_file" "$app_id")" || { rm -rf "$dir"; return 1; }

  # The JWT goes in a header file rather than on the command line, so it is not
  # in this machine's process list while the request is in flight.
  ( umask 077; printf 'Authorization: Bearer %s\n' "$jwt" > "$dir/auth" )
  response="$(curl -fsS -X POST \
    -H @"$dir/auth" \
    -H 'Accept: application/vnd.github+json' \
    -H 'X-GitHub-Api-Version: 2022-11-28' \
    "https://api.github.com/app/installations/$installation_id/access_tokens" 2>/dev/null)" || {
      rm -rf "$dir"
      die "could not mint an installation token for installation $installation_id -- check the App id, the installation id, and that the key matches the App"
    }
  rm -rf "$dir"

  token="$(printf '%s' "$response" | sed -n 's/.*"token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
  [ -n "$token" ] || die "GitHub returned no token for installation $installation_id"
  printf '%s' "$token"
}

# dk_github_token -- the credential to give the droplet, App first.
#
# An App installation token when the App is configured, otherwise the PAT. Both
# are supported because an App is a per-organisation setup step and a PAT is
# not, so the kit should not refuse to work for someone who has not done it yet
# -- it should prefer the better option when it is available and say which it
# used.
dk_github_token() {
  if dk_app_configured; then
    info "GitHub credential: App installation token (expires in about an hour)" >&2
    dk_app_installation_token
  elif secret_exists github-pat; then
    warn "GitHub credential: a personal access token. A classic PAT scoped repo+workflow"
    warn "is account-wide and lives until revoked. Prefer a GitHub App --- see README."
    secret github-pat
  else
    return 1
  fi
}

# dk_github_token_kind -- "app", "pat" or "none", for messages and preconditions.
dk_github_token_kind() {
  if dk_app_configured; then printf 'app'
  elif secret_exists github-pat; then printf 'pat'
  else printf 'none'
  fi
}
