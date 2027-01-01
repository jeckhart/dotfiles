# ADR 0011: A scheduled agent reviews, repairs and merges Renovate PRs

Status: Accepted (replaces decision 6 of [ADR-0009](0009-monthly-renovate.md))

## Context

ADR-0009 ended with "nothing automerges": the owner merges each Renovate PR through the
admin bypass. Renovate PRs then sit unmerged until someone repairs a lockfile, reads the
notes and clicks merge, and most of that work is routine.

Renovate's own automerge can't do it. `main` requires an approving review, a bot can't
approve its own PR, and a broken branch still needs repair.

## Decision

1. **An agent started by an Orca automation handles Renovate PRs** by following
   [docs/renovate-agent.md](../renovate-agent.md). Renovate itself still automerges
   nothing.
2. **It merges with the owner's `gh` login and the admin bypass.** `--admin` skips every
   rule on `main`, not only the review, so `script/renovate/pr-gate.sh` checks the rest
   itself: the PR is Renovate's own and not from a fork, the required checks passed on the
   exact commit reviewed, the branch is up to date, and the 14-day release age is met.
3. **It merges only version changes.** `version-only.jq` allows a short list of files and,
   in each, one kind of line, where nothing but the version or digest may differ.
   Every version must be one Renovate itself proposed, so a later commit can't bring in
   one that skipped the release age. Lockfile entries must keep their tool, platforms,
   backend, upstream repository and provenance check, and each download must be either
   exactly what Renovate recorded or the same file for the new version, unchanged for 14
   days and with the checksum GitHub publishes. A list of forbidden files was tried first
   and let through anything nobody had thought to forbid.
4. **Everything else is the owner's to merge**: zsh plugin revisions, which have no release
   age and run in every shell, and any update that needs other changes to the repo. Majors
   merge if they need none. Sheldon revisions get their own Renovate PR so they don't hold
   up the rest.
5. **Nothing from a PR branch runs on the owner's machine.** Mise runs commands from a
   config it was never asked to trust, and commit hooks run the branch's linters, so the
   agent edits copies of files and commits through the GitHub API. CI runs the branch.
   `mise lock` is allowed on a config already shown to differ from `main` only in versions.
6. **It runs daily behind a precheck** rather than once on the 1st. A laptop that was
   asleep catches up, and so does a PR whose checks or rebase finished late. With nothing
   to do, no agent starts.

Rejected: a GitHub Actions job running the agent. It would need a model API key and a
token able to bypass `main`'s ruleset stored in a public repo's secrets.

## Consequences

- The gate is not a sandbox. The agent runs with the owner's credentials and could call
  `gh` directly or run a branch's code; only the runbook forbids it. GitHub logs every
  bypass.
- The repo is public, so release notes and comments are untrusted input to that agent. The
  most a misled agent can merge through the gate is a version Renovate proposed.
- A compromised release that stays unnoticed for 14 days can be merged without the owner
  seeing it, and it then runs in CI, in the repo's git hooks and wherever mise installs it.
- `renovate-autofix.yml` runs the proposed tools in a job that can push to any branch but
  `main`. The release age applies first ([ADR-0012](0012-release-age.md)) and the gate
  doesn't trust its commits, but splitting the job so that the part running tools can't
  push would be safer.
- The automation is Orca state on one machine. The runbook says how to find, pause and
  rerun it.
