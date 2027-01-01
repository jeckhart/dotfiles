# ADR 0010: hk registers through git config; other tools' hooks may coexist

Status: Accepted (supersedes [ADR-0006](0006-hk-owns-git-hooks.md))

## Context

ADR-0006 made hk the sole owner of `.git/hooks` because hk and beads both wrote the same
file there, and whichever installed second silently disabled the other.

On Git 2.54+, `hk install --mise` no longer writes that file. It registers
`hook.hk-pre-commit` and `hook.hk-pre-push` in git config, and Git runs those as well as
any script in the hooks directory. Installing beads' hooks can't overwrite hk's.

`script/lint/hook-wiring.sh` still looked for hk inside `.git/hooks/pre-commit`. It failed
on a correctly wired checkout, and always failed in a linked worktree, where `.git` is a
file.

## Decision

**What matters is that Git runs hk on commit and push, not who owns `.git/hooks`.**

- `mise run setup`, or `mise install` through its `postinstall`, stays the only way to
  install hk's hooks.
- Hooks from other tools, including `bd hooks install`, are allowed but not required.
- `hook-wiring.sh` checks that hk is active for both `pre-commit` and `pre-push`, through
  either git config or a shim in the effective hooks directory. It ignores other hooks.
- `hook-wiring-test.sh` covers both forms and linked worktrees, and runs as an hk step.

## Consequences

**What this makes easy:** `mise run doctor` gives the same answer in the main checkout and
in any worktree, and a beads upgrade that reinstalls its hooks needs no cleanup.

**What this makes harder:** `.git/hooks` no longer shows everything that runs. Use
`git hook list pre-commit`. A failing hook from another tool can also block a commit.

**Exception:** on Git older than 2.54, hk falls back to a shim in `.git/hooks`, so the
overwrite problem from ADR-0006 still applies. Don't run `bd hooks install` there. The
guard fails if it has replaced hk's shim.
