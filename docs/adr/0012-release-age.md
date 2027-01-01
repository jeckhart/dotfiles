# ADR 0012: Releases wait 14 days, in Renovate and in mise

Status: Accepted (replaces decision 5 of [ADR-0009](0009-monthly-renovate.md), and its
lockfile maintenance)

## Context

Waiting 14 days gives others time to notice a bad release. ADR-0009 set that in Renovate
alone, which left gaps:

- Lockfile maintenance has no release date for Renovate to check. Its PR followed mise's
  own 24-hour default, offered releases about a week old, and stayed pending forever.
- `"latest"` and `"lts"` tools upgraded locally, and the npm and PyPI dependencies of any
  tool, never go through Renovate.
- An action's tag can be moved to new code. Renovate judges that by the age of the
  version, which hasn't changed.

## Decision

1. **Renovate is where the age is enforced.** `internalChecksFilter: "strict"` means it
   opens no branch until a version is 14 days old, and `timestamp-required` means a version
   with no date counts as too new. Both are defaults, written out because the hosted app
   updates itself.
2. **Lockfile maintenance is off.** Renovate already moves the locked versions of
   `"latest"` tools with the age applied. The one tool it missed, codex, has a rule for its
   tag format.
3. **mise waits 14 days too** (`minimum_release_age`), in this repo and globally, for what
   Renovate doesn't decide. CI installs the newest mise that is at least 14 days old.
4. **An update exempt from the age never shares a PR with one that isn't.** Renovate
   ignores exempt updates when it reports on a PR's age, so the PR would look fully aged.
   Sheldon revisions, which have no date, get their own PR and only the owner merges them.
5. **A moved action tag waits for approval** on Renovate's dashboard, and `pr-gate.sh`
   refuses it.
6. **Security fixes don't wait.** Renovate opens them at once without an age status, so the
   gate leaves them to the owner.

## Consequences

- Renovate opens branches only on the 1st, so a release is 14 to about 45 days old when it
  is proposed.
- codex and other fast-moving tools run at least two weeks behind. For one urgent upgrade,
  use `mise upgrade --minimum-release-age 0s <tool>`.
- The global mise setting applies to every project on the machine. Versions already in a
  lockfile, and exact pins, are not checked against it.
- Not covered: Homebrew, direct `npx`, `npm` and `uvx` runs, Neovim plugins, and a bad
  release nobody notices in 14 days. Tag dates, which Renovate uses for most GitHub tools
  and actions, are set by the publisher and can be backdated. tmux plugins and the
  tarballs in `.chezmoiexternal.toml` are pinned by tag without a hash, so a moved tag
  arrives without a PR.
