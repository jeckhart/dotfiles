# ADR 0009: Renovate runs monthly and proposes every update at once

Status: Accepted (decision 5 and lockfile maintenance replaced by
[ADR-0012](0012-release-age.md), decision 6 by [ADR-0011](0011-renovate-agent-merges.md))

## Context

ADR-0002 chose Renovate, run by Mend's hosted app. It stopped producing PRs after
2026-08-02, with the dashboard reporting `Error updating mise lock file`. The dev tools in
`mise.toml` were all `"latest"`, which Renovate doesn't bump, so those tools moved only
when someone regenerated `mise.lock`, and no PR showed which version changed.

## Decision

1. **Mend's hosted app stays the runner.** Running Renovate from our own workflow (as a
   private sibling repo does) buys real mise and `postUpgradeTasks`, but it costs a GitHub
   App private key to hold and rotate, public run logs, and a workflow to maintain.
   This repo needs neither post-upgrade commands nor coupled toolchain locking:
   `renovate-autofix.yml` already repairs `mise.lock` and applies hk fixes on bot PRs.
   Revisit if the hosted lockfile error persists with exact pins.
2. **It runs on the 1st of each month** (`schedule`, America/New_York), lockfile
   maintenance included.
3. **Each run proposes everything it can at once:**
   - one **all non-major** PR: dev tools in `mise.toml` with `mise.lock`, sheldon revs,
     tmux plugin tags, `.chezmoiexternal` tarballs, Action SHAs, global Python;
   - one **hk** PR: `mise.toml`'s `hk` and both `hk.pkl` package URLs together, which the
     `hk-pin-drift` gate requires;
   - one PR per **major** update, with no dashboard approval;
   - no PR or concurrency limits.
4. **`mise.toml` pins exact versions**, so Renovate can bump them and each PR names the
   version change.
5. **A release must be 14 days old** (`minimumReleaseAge`). Sheldon revs come from
   `git-refs`, which has no release timestamp, so they are exempt; read their diffs in
   the monthly PR.
6. **Nothing automerges.**

## Consequences

- The Renovate app has contents and pull-request write here, so `main` requires one
  approving review, which a bot cannot give its own PR; the owner merges through the
  admin bypass. Tags reject updates, so the `v1.0.0` tag the README bootstrap fetches
  can't be moved.
- A new linter version in the all-non-major PR can fail a gate on files the bump never
  touched. The fix goes in the same branch; split that linter into its own group only
  if it keeps happening.
- `dot_config/mise/config.toml` stays on `"latest"`/`"lts"` (except Python). Its lock,
  `dot_config/mise/mise.lock`, is in this repo, and Renovate's mise manager bumps the
  locked versions of those entries, so they land in the monthly PR too.
- Mend's app still can't regenerate `mise.lock` itself (`not in the lockfile` in CI), so
  `renovate-autofix.yml` re-locks each bot PR.
- `dot_config/nvim/lazy-lock.json` has no Renovate manager; update it with `:Lazy update`.
