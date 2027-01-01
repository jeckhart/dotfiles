#!/usr/bin/env bash
# script/lint/hook-wiring.sh — mise run doctor's check that git will run hk on commit and
# push. Accepts both ways `hk install --mise` registers itself: git config on Git 2.54+,
# a shim in the hooks directory on older Git. Hooks from other tools are allowed beside
# hk's. See docs/adr/0010-hk-hooks-via-git-config.md.
# Read-only — reports drift, never repairs it.

set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

# Shared by linked worktrees, and honors core.hooksPath.
hooks_dir=$(git rev-parse --git-path hooks)

runs_hk_from_config() {
	local active command
	# `git hook list` prints a disabled hook as "disabled<TAB>name", so match whole lines.
	active=$(git hook list "$1" 2>/dev/null) || return 1
	grep -qx "hk-$1" <<<"$active" || return 1
	command=$(git config --get "hook.hk-$1.command") || return 1
	[[ $command == *"hk run $1"* ]]
}

runs_hk_from_shim() {
	[ -x "$hooks_dir/$1" ] && grep -q "hk run $1" "$hooks_dir/$1"
}

fail=0
for event in pre-commit pre-push; do
	if ! runs_hk_from_config "$event" && ! runs_hk_from_shim "$event"; then
		echo "hook-wiring: git won't run hk on $event — run 'mise run setup' (hk install --mise)" >&2
		fail=1
	fi
done

exit $fail
