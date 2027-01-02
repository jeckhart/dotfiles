# CLAUDE.md

## Overview

Personal dotfiles for macOS + WSL2, managed by [chezmoi](https://www.chezmoi.io/) with an
XDG-first layout (`~/.config`, `~/.local/state`, `~/.cache`). The chezmoi source state
lives in this repo; machine and identity differences are handled with templates + 1Password
rather than per-file overrides. (Historically these dotfiles layered the
[thoughtbot/dotfiles](https://github.com/thoughtbot/dotfiles) submodule managed by
[rcm](https://github.com/thoughtbot/rcm) — both have been retired.)

## Setup & Installation

Day-to-day, chezmoi owns the dotfiles:

```bash
chezmoi diff           # Preview pending changes
chezmoi apply          # Apply source changes to $HOME
chezmoi edit <file>    # Edit a managed file's source
chezmoi cd             # Open the source repo
```

In a git worktree, plain `chezmoi` commands still read the default source directory (the
main checkout), not the worktree. Preview a worktree's changes with
`chezmoi --source "$PWD" diff` from its root. `apply` writes to the real `$HOME` whichever
source it reads, so don't run it from a worktree unless the user asks.

New-machine bootstrap is `script/setup` (fetched standalone via `curl | bash`, see
README) — it installs Homebrew + chezmoi, then hands off to `chezmoi init --apply`. On a
fresh machine, answer the 1Password vault prompt at `chezmoi init` so `op:///...`
templates render.

## Architecture

### Dotfile Management (chezmoi)

Source-state files map to `$HOME` by chezmoi naming: `dot_` → `.`, `executable_` → adds
+x, `*.tmpl` → templated, `private_` → 0600. Scripts use `run_once_` (run once, tracked by
content hash), `run_onchange_` (re-run whenever the script's contents change), and plain
`run_` (every apply). Examples:

```text
dot_zshenv                          -> ~/.zshenv
dot_config/git/config               -> ~/.config/git/config
dot_bin/executable_clear-port       -> ~/.bin/clear-port   (executable)
run_onchange_install-packages.sh.tmpl  -> brew bundle on Brewfile change
```

`.chezmoiignore` lists repo meta-files (README, Brewfile, `script/`, `.beads`) that are
not deployed. Identity/machine differences use templates + 1Password (`onepasswordRead`),
not `*.local` shadow files.

### Zsh Configuration (XDG, ZDOTDIR)

`~/.zshenv` sets the XDG base dirs and `ZDOTDIR=~/.config/zsh`, redirecting all zsh
startup there. The zsh binary itself is system zsh on macOS and apt zsh on WSL2
(`run_once_install-zsh-apt.sh.tmpl` installs it, sets the login shell, and generates the
`en_US.UTF-8` locale — not Homebrew).

On WSL2, `.zshenv` → `zsh/wsl-path.zsh` strips the interop-appended `/mnt/<drive>/`
PATH entries (each costs a 9P stat per command-not-found lookup — seconds of startup)
and appends `~/.local/share/wsl/winbin`: symlinks to an allowlist of Windows commands
(`op.exe`, `explorer.exe`, Rancher's docker/nerdctl, `code`, …) built at apply time by
`~/.bin/winbin-refresh`. Add a Windows command to that script's list; for a one-off, use
`winpath foo.exe` (full Windows PATH, kept in `$WSL_WINDOWS_PATH`).

1. `~/.config/zsh/.zprofile` — Homebrew init (Intel/Apple Silicon/Linuxbrew, see
   Homebrew Dependencies below); 1Password SSH agent socket
2. `~/.config/zsh/.zshrc` — loader; sources `configs/pre/*.zsh`, then `configs/*.zsh`, then `configs/post/*.zsh`
3. `configs/post/plugins.zsh` — zsh plugins via [sheldon](https://sheldon.cli.rs)
   (`~/.config/sheldon/plugins.toml`): zsh-defer, zsh-completions, zsh-vi-mode, fzf-tab,
   zsh-autosuggestions, catppuccin-syntax, zsh-syntax-highlighting — in that order,
   load-bearing (see the manifest's own header). Framework-free (no oh-my-zsh). Modern
   CLI tools mostly have their own `configs/*.zsh` (fzf, zoxide, direnv, gnu, eza/git
   aliases) — atuin is the exception, wired into `keybindings.zsh` alongside fzf's
   native integration since both compete for Ctrl-R; theming is Catppuccin Macchiato.

There is no `.zshrc.local` seam: we own the primary templates, so machine-generic config
lives in `configs/` and secrets come from 1Password (see Secrets). Add a `.local` shadow
file back only if a genuine machine-specific, non-secret override ever needs one.

### Git Identity

`~/.config/git/config` pulls in `config.local` plus conditional identity includes by
project directory:

- `~/projects/work/**`, plus any client/employer directory listed in the `git-work-dirs`
  1Password item's `roster` field → work identity
- `~/projects/personal/**` → personal
- `~/projects/vela/**` → vela

All commits are SSH-signed via the 1Password SSH agent. Each identity has
its own ed25519 signing key in 1Password (`Private` vault: `git-signing-personal`,
`git-signing-work`, `git-signing-vela`). Public keys are read at `chezmoi apply` via
`onepasswordRead`. `SSH_AUTH_SOCK` reaches the 1Password agent per platform:

- **macOS**: points at the 1P agent socket directly (set in `.zprofile`); signing uses
  `op-ssh-sign`.
- **WSL2**: Windows named pipes aren't reachable from Linux, so the `ssh-agent-bridge`
  systemd user unit (socat + npiperelay.exe, resolved at apply time) relays the pipe to
  `$XDG_RUNTIME_DIR/ssh-agent.sock`. Shells (via `.zshenv` → `zsh/agent-link.zsh`)
  and systemd services (`environment.d`) all use the `~/.ssh/agent.sock` link, which
  follows the last place you connected from: an inbound SSH/herdr connection repoints
  it at that connection's forwarded agent, a local Windows terminal at the bridge, and
  herdr panes leave it alone. Signing uses git's default `ssh-keygen` over that link
  (no `op-ssh-sign`). Inbound :22 is Tailscale SSH, which never runs `~/.ssh/rc`.

### Secrets

Secrets come from 1Password via chezmoi templates — never committed, never in a
`.donotcommit`/`.local` file (that thoughtbot-era escape hatch is retired). To add a secret
env var, create a template under `dot_config/zsh/configs/` (it's machine-generic — the value
is the same on every machine because it's pulled from the vault):

```text
# dot_config/zsh/configs/<name>.zsh.tmpl
export SOME_TOKEN={{ onepasswordRead (printf "op://%s/<item>/<field>" .opVault) }}
```

`chezmoi apply` bakes the value into the rendered file at `~/.config/zsh/configs/<name>.zsh`
(gitignored target, not in the repo). Auth is biometric (Touch ID via the 1Password desktop
app); `chezmoi.toml` sets `[onepassword] command = "op"`, `prompt = false`.

### Key Tool Configurations

| Tool     | Source                         | Notes                                          |
| -------- | ------------------------------ | ---------------------------------------------- |
| Tmux     | `dot_config/tmux/tmux.conf`    | Prefix `Ctrl-Space`, vi keys, Catppuccin Macchiato |
| Starship | `dot_config/starship.toml`     | Catppuccin Macchiato palette                   |
| Neovim   | `dot_config/nvim/`             | LazyVim (lang extras: rust/python/ts/go)       |
| Shell completions | `dot_bin/executable_regen-zsh-completions` | Generated at `chezmoi apply` time, never at shell startup — ADR-0004 |
| Claude Code | `dot_claude/`               | `statusLine` owned, theme/model/tui seeded — ADR-0003 |
| Agent git guard | `dot_bin/executable_agent-git-guard.zsh` | `PreToolUse`/`beforeShellExecution` deny for blind staging (Claude/Cursor/Codex) — ADR-0005 |
| Codex    | `dot_codex/`                   | CLI via mise; `.env` + one owned `config.toml` key from 1Password; rest is runtime state |

### Agent Git Guardrails

`dot_bin/executable_agent-git-guard.zsh` is a shared `PreToolUse` (Claude Code, Codex) /
`beforeShellExecution` (Cursor) hook that denies (exit 2) git commands agents reach for
carelessly — `git add -A`/`commit -am` (blind staging that sweeps in other agents' or
GitButler's changes), `reset --hard`, `clean -f`, `push --force`, `commit --no-verify`, and
a few more, grouped into tiers (`stage-all`, `worktree`, `rewrite`, `bypass`, `sweep`) in
the script's own header. It parses with zsh's own lexer (`${(z)}`), not a regex, so it
tokenizes `git -C /x add -A` and `bash -c 'git add -A'` correctly and doesn't false-positive
on `git commit -m "fix -a bug"`.

Every tier except `stage-all` (which has no override — there's always a correct
alternative: stage by path) accepts an honor-system authorization marker:
`git push --force # guard-ok: user asked me to force-push after the rebase`. This is
deterrence and an audit trail, not enforcement — every attempt, granted or refused, is
logged to `~/.local/state/agent-git-guard/log.jsonl` (`agent-git-guard.zsh log` renders
it). `AGENT_GIT_GUARD=off` in your own shell's environment (never read from the inspected
command) disables the guard entirely. Full rationale, the zsh-vs-python-vs-rust
measurement, and the rule table: `docs/adr/0005-agent-git-guardrails.md`.

### Nix Coexistence (work machines)

This repo owns all shared machine config; on work machines a slim **private**
nix-darwin/home-manager layer manages the work-specific remainder. The two never own the
same file or package (the nix side's homebrew never runs `cleanup`). Seams, all no-ops
without nix: `configs/nix.zsh` sources the nix daemon env, and the nix layer drops its
own snippets into chezmoi-loaded dirs (`zsh/configs/*.zsh`, `direnv/lib/*.sh`).
Per-project toolchains stay on nix flakes + direnv.

**This repo is public — including the beads DB.** Anything non-public (work environment
details of any kind) belongs in the private repo, never here.

### Radicle (P2P code collaboration)

Private Radicle mesh over Tailscale, with **1Password as the single source of truth**
for node identities/addresses (`radicle-node-<hostname>` items) and repo RIDs
(`radicle-mesh` item). `.chezmoiignore` gates all radicle targets on the host's item
existing (probe: `.chezmoitemplates/radicle/enabled`; fails the run if 1P is locked).
`~/.radicle/config.json` is fully templated from the vault roster; the node runs
always-on via LaunchAgent (macOS) / systemd user unit (WSL2). New machines enroll with
`chezmoi apply` → `rad-bootstrap` → `chezmoi apply`. Full runbook: `docs/radicle.md`.
Currently **disabled** repo-wide: `radicle = false` in `.chezmoidata.toml` skips every
radicle target and stops the node supervisor; flip it back to `true` to re-enable.

### Renovate Agent

Renovate opens PRs monthly (`renovate.json`, ADR-0009). An Orca automation runs an agent
that reviews, repairs and merges them by following `docs/renovate-agent.md`. It merges only
through `script/renovate/pr-gate.sh`, which checks everything the admin bypass would skip
and refuses anything but version changes (ADR-0011). When Renovate starts managing a new
kind of file or line, add it to `script/renovate/version-only.jq`. Zsh plugin revisions are
always the owner's to merge. Label a PR `hold` to keep the agent away from it.

Releases wait 14 days, in Renovate and in mise (ADR-0012). To take an urgent tool fix
sooner, run `mise upgrade --minimum-release-age 0s <tool>`.

### Embedded Rust / ESP32 Development

`dot_bin/executable_monitor-serial.sh` connects to USB serial devices (auto-reconnects)
for ESP32 debugging, and `espflash` (Brewfile) flashes boards. The ESP Rust toolchain
itself (espup, `esp` rustup channel) is not managed here — install it per project.

### Homebrew Dependencies

Tracked in `Brewfile`. Notable: chezmoi, 1password-cli, sheldon, starship, fzf, fd, bat, eza,
yazi, zoxide, atuin, git-delta, neovim, awscli, opentofu, radicle. (Runtimes: mise manages
node + python, uv for Python venvs/packaging; Rust via rustup.)

The Homebrew prefix (`/opt/homebrew`, `/usr/local`, or Linuxbrew's
`/home/linuxbrew/.linuxbrew`) is never guessed from OS/arch — always probed via
`.chezmoitemplates/brew/prefix` (templates) or `.chezmoitemplates/brew/shellenv` (shell
scripts). Full rationale: `docs/adr/0001-homebrew-prefix-discovery.md`.

## Comment Style

Comments state current behavior or contract, not narrative history (bead ids, prior
bugs, "why we changed X"). A needed "why" is one clause, not a paragraph — history
belongs in commit messages, PR descriptions, and (for durable decisions) an ADR
(`docs/adr/`).

## Adding New Configurations

- Add a `.zsh` file under `dot_config/zsh/configs/` for a new tool (loads automatically);
  use `pre/` or `post/` for ordering relative to plugin init and PATH finalization.
- Add new dotfiles to the chezmoi source with the right prefix (`chezmoi add ~/.foo`),
  then `chezmoi apply`.
- Update `Brewfile` when adding Homebrew dependencies.

<!-- BEGIN BEADS INTEGRATION v:1 profile:minimal hash:6cd5cc61 -->

## Beads Issue Tracker

This project uses **bd (beads)** for issue tracking. Run `bd prime` to see full workflow context and commands.

### Quick Reference

```bash
bd ready              # Find available work
bd show <id>          # View issue details
bd update <id> --claim  # Claim work
bd close <id>         # Complete work
```

### Rules

- Use `bd` for ALL task tracking — do NOT use TodoWrite, TaskCreate, or markdown TODO lists
- Run `bd prime` for detailed command reference and session close protocol
- Use `bd remember` for persistent knowledge — do NOT use MEMORY.md files

**Architecture in one line:** issues live in a local Dolt DB; sync uses `refs/dolt/data` on your git remote; `.beads/issues.jsonl` is a passive export. See <https://github.com/gastownhall/beads/blob/main/docs/SYNC_CONCEPTS.md> for details and anti-patterns.

## Agent Context Profiles

The managed Beads block is task-tracking guidance, not permission to override repository, user, or orchestrator instructions.

- **Conservative (default)**: Use `bd` for task tracking. Do not run git commits, git pushes, or Dolt remote sync unless explicitly asked. At handoff, report changed files, validation, and suggested next commands.
- **Minimal**: Keep tool instruction files as pointers to `bd prime`; use the same conservative git policy unless active instructions say otherwise.
- **Team-maintainer**: Only when the repository explicitly opts in, agents may close beads, run quality gates, commit, and push as part of session close. A current "do not commit" or "do not push" instruction still wins.

## Session Completion

This protocol applies when ending a Beads implementation workflow. It is subordinate to explicit user, repository, and orchestrator instructions.

1. **File issues for remaining work** - Create beads for anything that needs follow-up

2. **Run quality gates** (if code changed) - Tests, linters, builds

3. **Update issue status** - Close finished work, update in-progress items

4. **Handle git/sync by active profile**:

   ```bash
   # Conservative/minimal/default: report status and proposed commands; wait for approval.
   git status

   # Team-maintainer opt-in only, unless current instructions forbid it:
   git pull --rebase
   git push
   git status
   ```

5. **Hand off** - Summarize changes, validation, issue status, and any blocked sync/commit/push step

**Critical rules:**

- Explicit user or orchestrator instructions override this Beads block.
- Do not commit or push without clear authority from the active profile or the current user request.
- If a required sync or push is blocked, stop and report the exact command and error.

<!-- END BEADS INTEGRATION -->
