#!/usr/bin/env bash
# script/lint/hook-wiring-test.sh — hk's hook-wiring step (hk.pkl). Fixture suite for
# hook-wiring.sh, run against throwaway repos so the result never depends on how the
# current checkout's own hooks are installed.

set -euo pipefail

guard=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/hook-wiring.sh

# Git exports GIT_DIR and friends to hooks; left set, they point the fixtures at this repo.
while IFS= read -r var; do unset "$var"; done < <(git rev-parse --local-env-vars)
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
fail=0

new_repo() {
	repo="$scratch/$1"
	git init -q "$repo"
	git -C "$repo" -c user.name=t -c user.email=t \
		commit -q --allow-empty -m init
	mkdir -p "$repo/.git/hooks"
}

write_hook() { # $1: file, $2: command
	printf '#!/bin/sh\n%s\n' "$2" >"$1"
	chmod +x "$1"
}

config_hk() {
	local event
	for event in pre-commit pre-push; do
		git -C "$repo" config "hook.hk-$event.command" "mise x -- hk run $event --from-hook"
		git -C "$repo" config "hook.hk-$event.event" "$event"
	done
}

shim_hk() { # $1: hooks directory
	local event
	for event in pre-commit pre-push; do
		write_hook "$1/$event" "exec mise x -- hk run $event --from-hook"
	done
}

expect() { # $1: pass|fail, $2: description, $3: directory
	local got=pass
	(cd "$3" && "$guard") >/dev/null 2>&1 || got=fail
	if [ "$got" != "$1" ]; then
		echo "hook-wiring-test: FAIL $2: got $got, want $1" >&2
		fail=1
	fi
}

new_repo unwired
expect fail "no hooks" "$repo"
write_hook "$repo/.git/hooks/pre-commit" "bd hooks run pre-commit"
write_hook "$repo/.git/hooks/pre-push" "bd hooks run pre-push"
expect fail "only another tool's hooks" "$repo"

new_repo shim
shim_hk "$repo/.git/hooks"
git -C "$repo" worktree add -q "$scratch/shim-linked"
expect pass "shim" "$repo"
expect pass "shim, linked worktree" "$scratch/shim-linked"
chmod -x "$repo/.git/hooks/pre-push"
expect fail "shim not executable" "$repo"

new_repo redirected
shim_hk "$repo/.git/hooks"
mkdir "$repo/other"
git -C "$repo" config core.hooksPath other
expect fail "core.hooksPath bypasses the shim" "$repo"
shim_hk "$repo/other"
expect pass "shim in core.hooksPath" "$repo"

# Config-based hooks need Git 2.54; older Git ignores them, so the guard must too.
new_repo config
config_hk
if [ -n "$(git -C "$repo" hook list pre-commit 2>/dev/null || true)" ]; then
	git -C "$repo" worktree add -q "$scratch/config-linked"
	expect pass "config" "$repo"
	expect pass "config, linked worktree" "$scratch/config-linked"
	write_hook "$repo/.git/hooks/pre-commit" "bd hooks run pre-commit"
	expect pass "config beside another tool's hook" "$repo"
	git -C "$repo" config hook.hk-pre-push.enabled false
	expect fail "config hook disabled" "$repo"
else
	expect fail "config hooks on Git without support" "$repo"
	echo "hook-wiring-test: $(git --version) lacks config-based hooks; skipped those fixtures" >&2
fi

[ "$fail" -eq 0 ] && echo "hook-wiring-test: all fixtures passed" >&2
exit "$fail"
