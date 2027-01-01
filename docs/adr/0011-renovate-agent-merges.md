# ADR 0011: A scheduled agent reviews, repairs and merges Renovate PRs

Status: Accepted (replaces decision 6 of [ADR-0009](0009-monthly-renovate.md))

## Context

ADR-0009 ended with "nothing automerges": the owner merges each Renovate PR through the
admin bypass. Renovate PRs then sit unmerged until someone repairs a lockfile, reads the
notes and clicks merge, and most of that work is routine.

Renovate's own automerge can't do it. `main` requires an approving review, a bot can't
approve its own PR, and a broken branch still needs repair.

## Decision

1. **An agent started by an Orca automation handles Renovate PRs**, majors included, by
   following [docs/renovate-agent.md](../renovate-agent.md). Renovate itself still
   automerges nothing.
2. **It merges with the owner's `gh` login and the admin bypass.** `--admin` skips every
   rule on `main`, not only the review, so `script/renovate/pr-gate.sh` checks the rest
   itself: the PR is Renovate's own and not from a fork, the required checks passed on the
   exact commit reviewed, the branch is up to date, and the 14-day release age is met.
3. **Some changes are never the agent's to merge:** the gate, the runbook,
   `renovate.json`, agent instructions and settings, and any workflow change other than a
   pinned action version.
4. **It runs daily behind a precheck** rather than once on the 1st. A laptop that was
   asleep catches up, and a PR that is still too new is picked up when it is old enough.
   With nothing to do, no agent starts.

Rejected: a GitHub Actions job running the agent. It would need a model API key and a
token able to bypass `main`'s ruleset stored in a public repo's secrets.

## Consequences

- The repo is public, so release notes and comments are untrusted input to an agent that
  can merge. The gate limits what a misled agent can do through the intended route, but
  it is not a sandbox: the agent runs with the owner's credentials and could call `gh`
  directly. The runbook forbids that, and GitHub logs every bypass.
- A compromised release that stays unnoticed for 14 days can be merged without the owner
  seeing it. It reaches a machine only when the owner runs `chezmoi apply` or
  `mise install`, and sheldon revs have no age gate at all, so the agent reads those diffs.
- The automation is Orca state on one machine. The runbook says how to find, pause and
  rerun it.
