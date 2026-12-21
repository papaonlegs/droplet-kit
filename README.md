# droplet-kit

One command puts a DigitalOcean droplet online that runs **coding agents in
tmux** — Claude Code, Codex, or whatever CLI you configure — alongside
**self-hosted GitHub Actions runners** for the same repos. Sessions survive
disconnects; the box is disposable; nothing secret ever reaches the droplet's
metadata.

```bash
cp droplet-kit.conf.example droplet-kit.conf   # name your owner, repos, agents
bin/doctor.sh                                  # prerequisites + config check
bin/spinup-droplet.sh                          # ~5 min: box up, agents logged in, repos cloned
bin/connect-droplet.sh                         # ssh in

# on the box
agents new my-api claude      # long-running Claude Code session in ~/work/my-api
agents new my-web codex       # long-running Codex session in ~/work/my-web
agents ls                     # list; attach with `agents attach <name>`, detach Ctrl-b d

bin/destroy-droplet.sh        # tear it down
```

## What it actually does

| Step | What happens |
|---|---|
| **Provision** | `bin/spinup-droplet.sh` renders `droplet/cloud-init.yaml.tmpl` and hands it to `doctl` as user-data: an unprivileged agent user with passwordless sudo, Node, tmux, `jq`/`ripgrep`/build tools, the GitHub CLI, your agent CLIs from npm, and the `agents` session manager at `/usr/local/bin/agents`. |
| **Authenticate** | Credentials are read from your secret backend and pushed **over the SSH session afterwards** — base64, written into the same stdin pipe as the provisioning script rather than onto its command line, then decoded into `~/.droplet-kit-env` (mode 600) and `~/.codex/auth.json`. They are never an argument to anything, so they never appear in the droplet's process list. DigitalOcean user-data is readable through the droplet's metadata API, so nothing secret is ever put there. |
| **Clone** | Each configured repo is cloned into the agent's workspace with `gh`, using a `GH_TOKEN` exported from the env file (not `gh auth login`, whose validation demands scopes a minimal PAT deliberately lacks). |
| **Run CI on the box** | `bin/setup-runners.sh` registers one self-hosted runner per (repo × agent), labelled `<RUNNER_LABEL>,<agent>`, and installs the `runners` supervisor. Long agent builds then run on your droplet instead of burning GitHub-hosted minutes. |
| **Supervise** | `runners start` launches every runner in a tmux window inside session `<RUNNER_LABEL>-<agent>`, each wrapped in a restart loop. `runners status` shows local tmux state next to GitHub's online/busy view. |
| **Roll out** | `bin/install-workflows.sh` copies your workflow templates into every repo, commits, pushes, and ensures the trigger labels. `bin/sync-github-secrets.sh` mirrors credentials into each repo's Actions secrets. |

Re-running anything is safe: an existing droplet is reused and re-provisioned, a
registered runner is skipped, an up-to-date workflow produces no commit.

## Getting a pinned copy

The kit is a repository you work *in* — you copy the example config, edit it, and
run the scripts — so the normal route is a clone. For a client engagement, pin a
release rather than tracking `main`, so the box you build next month is built the
same way:

```bash
curl -fsSL https://github.com/papaonlegs/droplet-kit/archive/refs/tags/v0.1.1.tar.gz | tar xz
cd droplet-kit-0.1.1
```

A shallow clone at the tag works too, and is the route to use while the
repository is private — the `archive/refs/tags/…` URL returns 404 without
credentials:

```bash
git clone --branch v0.1.1 --depth 1 https://github.com/papaonlegs/droplet-kit.git
```

`bin/doctor.sh` prints the version it is running, which is the answer to
"which kit built this box?".

## Prerequisites

| Tool | Needed for | Notes |
|---|---|---|
| [`doctl`](https://docs.digitalocean.com/reference/doctl/how-to/install/) | everything droplet-related | authenticated via `DIGITALOCEAN_ACCESS_TOKEN`, which the kit exports from your `do-token` secret |
| `ssh`, `ssh-keygen`, `scp` | provisioning | a key is generated and uploaded if you don't have one |
| `python3` | validating the rendered user-data | PyYAML only for the test suite |
| [`gh`](https://cli.github.com) | runners, secrets, workflows | a token with `repo` (+ `workflow`) scope; admin on the repos for runner registration |
| `git` | `bin/install-workflows.sh` | operates on your local checkouts |
| `tailscale` | optional | only used by `bin/connect-droplet.sh` to prefer a tailnet name over the public IP. Runners poll GitHub **outbound over HTTPS** and never listen on a port, so no inbound rule, certificate or funnel is required either way |
| `shellcheck` | the test suite | CI installs it |

On the droplet itself, `bin/setup-runners.sh` additionally needs `curl`, `jq`,
`tar` and libicu (for the runner's .NET host — it installs it with sudo if
missing).

## Configuration

Three layers, lowest to highest: **built-in defaults → config file → environment
variables → command-line flags**. Every key is listed with its default in
[`droplet-kit.conf.example`](droplet-kit.conf.example).

The config file is **parsed, not sourced**: `KEY=value` lines only, unknown keys
are an error, command substitution is rejected, and a leading `~/` is expanded.
It is found at `$DROPLET_KIT_CONFIG`, then `./droplet-kit.conf`, then
`~/.config/droplet-kit/config`.

The keys you will actually set:

```ini
GITHUB_OWNER=acme
REPOS="acme-api acme-web"
REPO_PREFIX=acme-            # dropped from session names: acme-web -> web
AGENTS="claude codex"        # the CLI to launch, and the runner label
DO_REGION=lon1
DO_SIZE=s-4vcpu-8gb
RUNNER_LABEL=acme            # shared runner label + tmux session prefix
```

### Secrets

Credentials are addressed by **logical name** and resolved through
`SECRET_BACKEND`:

| Backend | Where a secret lives |
|---|---|
| `env` (default) | environment variable `DK_SECRET_<LOGICAL_NAME>`, e.g. `DK_SECRET_DO_TOKEN` |
| `file` | `<SECRET_DIR>/<SECRET_PREFIX><logical-name>`, e.g. `~/.config/droplet-kit/secrets/agents-do-token` |
| `gcloud` | GCP Secret Manager secret `<SECRET_PREFIX><logical-name>` in `GCP_PROJECT_ID` |

| Logical name | What it is | Required |
|---|---|---|
| `do-token` | DigitalOcean PAT with **write** scope | yes |
| `github-app-id` + `github-app-installation-id` + `github-app-private-key` | **Preferred.** A GitHub App; the kit mints a short-lived installation token from these. | one of these two, when `REPOS` is set |
| `github-pat` | A personal access token. Still works, but see below. | ↑ fallback |
| `claude-code-oauth-token` | long-lived Claude Code token (`claude setup-token`) | one of these two, if `claude` is in `AGENTS` |
| `anthropic-api-key` | `sk-ant-…` API key | ↑ fallback |
| `codex-auth-json` | contents of `~/.codex/auth.json` after `codex login` | one of these two, if `codex` is in `AGENTS` |
| `openai-api-key` | `sk-…` API key | ↑ fallback |

The subscription credentials are preferred over the API keys, so agent runs bill
your Claude/ChatGPT plans; the API keys are the automatic fallback. Secret
*values* are never logged, never written into the repo, and never placed in
cloud-init.


### About the GitHub credential

The kit prefers a **GitHub App** and falls back to a PAT. The difference is not
cosmetic:

| | Classic PAT (`repo`, `workflow`) | App installation token |
|---|---|---|
| Reach | **every repository the account can see** | only where the App is installed |
| Lifetime | until revoked | about an hour |
| Identity | you | the App, revocable on its own |
| In a repo's Actions secrets | readable by anyone with write access, and account-wide | short-lived, and you can mint per-run instead |

**Where the private key lives is the part worth thinking about.** The App's key
can mint installation tokens indefinitely, so it is a *more* valuable secret
than a PAT, not a less valuable one. This kit therefore mints the token on
**your** machine during provisioning and pushes only the token — which is dead
within the hour, long after the clone step it exists for. The key never reaches
the droplet, and there is a test asserting exactly that.

The consequence, stated plainly: the droplet's `GH_TOKEN` **expires**. Cloning
at provision time works; a push from the box a day later will not. If the box
genuinely needs ongoing write access, either re-run `spinup-droplet.sh` (which
mints a fresh token), or let the agents use their own GitHub auth. Putting the
App key on the box to auto-refresh is possible but means a stranger with box
access can mint tokens forever — which is worse than the PAT you were trying to
get away from, so the kit does not do it for you.

For workflows that need to trigger other workflows — `GITHUB_TOKEN` deliberately
cannot — use [`actions/create-github-app-token`](https://github.com/actions/create-github-app-token)
inside the workflow rather than storing a long-lived credential in repo secrets.

## Commands

```bash
bin/doctor.sh                        # prerequisites, resolved config, which secrets exist
bin/spinup-droplet.sh [name]         # create or re-provision; --dry-run, --print-cloud-init
bin/connect-droplet.sh [name]        # ssh as the agent user; --root, --host, --print-host
bin/destroy-droplet.sh [name]        # delete it (asks first; --yes to skip)

bin/setup-runners.sh                 # register runners (run this ON the droplet)
bin/setup-runners.sh --remove        # deregister and delete the directories
bin/install-workflows.sh --dry-run   # roll workflow templates out to the repos
bin/sync-github-secrets.sh           # mirror credentials into Actions secrets

bin/test.sh                          # the test suite (also: make test)
```

Every script takes `--help`, `--config <file>` and — where it changes anything —
`--dry-run`.

On the droplet:

```bash
agents new <repo> [<agent>|shell] [session]   # start/attach a session
agents ls | attach <session> | kill <session> | killall

runners start|stop|restart [repo]             # supervise the runners in tmux
runners status                                # tmux state + GitHub online/busy
runners attach <agent> | logs <repo> <agent> | ls
```

Runners are tmux sessions, **not** systemd services: after a reboot run
`runners start` again, or install the crontab line
`@reboot /usr/local/bin/runners start`.

## What it deliberately does not do

- **No systemd, no configuration management.** The droplet is cattle: rebuild it
  rather than repair it. Push your branches before destroying the box.
- **No secret storage.** It reads from a backend you already have; it never
  creates, rotates or stores credentials.
- **No workflow content.** `templates/workflows/` ships empty. The kit copies
  *your* workflows; `examples/workflows/` shows what one looks like.
- **No deploy tooling.** No gcloud, Docker or Terraform on the box, and no
  deploy/promote/release commands — agent work, not shipping.
- **No multi-droplet orchestration, no load balancing, no DNS, no firewall
  rules.** One box, reachable over SSH (optionally via Tailscale).
- **No sandboxing of the agents.** Jobs run as the same user as the interactive
  sessions so they reuse those logins — which means **an agent job can read
  anything that user can**, including `~/.ssh` and the `gh` token. That is
  acceptable for private repos with no untrusted fork PRs, and it is the reason
  these runners must never be pointed at a public repo.
- **No Windows/macOS droplets**, and no non-Ubuntu images: the cloud-init
  assumes `apt`.

## Tests

```bash
make test          # lint + unit + integration
make lint          # bash -n + shellcheck
bin/test.sh tests/unit/test_config.sh    # one file
```

- **Lint** — `bash -n` and `shellcheck -x` over every script, stub and test.
- **Unit** — argument parsing, config resolution and precedence, the validators
  (positive *and* negative), the secret backends, template rendering, the env
  file and remote bootstrap, and the `agents`/`runners` helpers.
- **cloud-init** — the rendered user-data is parsed with PyYAML, checked
  structurally (users, packages, `write_files`, `runcmd`), asserted ASCII-only,
  round-tripped to prove the embedded `agents` script is still valid bash, and
  run through `cloud-init schema` where the binary exists.
- **Integration** — `doctl`, `gh`, `ssh`, `scp`, `tailscale`, `curl`, `tar`,
  `sudo` and `tmux` are replaced by recording stubs on `PATH`, so the full
  provisioning, runner-setup, secret-sync and workflow-install flows execute end
  to end and the tests assert the exact commands that *would* have run. `git` is
  real, against local bare repositories in a sandbox.
- **Hygiene** — no credential-shaped strings, private hostnames or
  project-specific names are committed; the example config and the code agree.

  One hygiene check reads a list of names that must never appear here —
  former project and client names — from
  `~/.config/droplet-kit/banned-names.sha256` (override with
  `DK_BANNED_NAMES_FILE`), one SHA-256 per line. The list is deliberately **not**
  in this repository: a ban list written in cleartext publishes the names it
  bans, and a digest of a short known word is brute-forceable, so even hashes
  would be a mild disclosure. Without the file the check passes silently, so it
  never blocks a contributor. Add an entry with
  `printf '%s' 'thename' | sha256sum`.

Nothing in the suite touches the network, a cloud account or your real
configuration (`DROPLET_KIT_CONFIG` is unset per file, and `$HOME`-relative
state is redirected into a temp directory).

CI runs the same `bin/test.sh` on `ubuntu-latest`
([`.github/workflows/ci.yml`](.github/workflows/ci.yml)).

## Layout

```
bin/        operator commands (spinup, connect, destroy, runners, secrets, workflows, doctor, test)
lib/        common helpers, config resolution, secret backends, template rendering, provisioning
droplet/    cloud-init template + the `agents` and `runners` scripts installed on the box
templates/  your workflow templates (ships empty)
examples/   example workflow showing the runner labels
tests/      harness, stubs, unit and integration suites
```
