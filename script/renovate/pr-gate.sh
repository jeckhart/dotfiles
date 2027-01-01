#!/usr/bin/env bash
# script/renovate/pr-gate.sh — what the scheduled Renovate agent may act on and merge.
# The runbook is docs/renovate-agent.md; the decision is docs/adr/0011.
#
#   pending                   list PRs that need the agent; exit 1 if there are none
#                             (the Orca automation's precheck)
#   check  <pr> <sha>         print every reason the PR may not merge; exit 1 if any
#   merge  <pr> <sha>         check, then squash-merge exactly that commit
#   report <pr> <sha> <file>  post the file as the agent's verdict on that commit
#
# <sha> is the full head commit the agent reviewed. Everything is read from the GitHub
# API, never from the local checkout. Any API failure refuses the merge: every fetch below
# ends in `|| return 2`, because errexit is off inside `$(...) || die`.

set -euo pipefail

repo=jeckhart/dotfiles
owner=${repo%%/*}
bot='renovate[bot]'

# The agent's own rules and every agent's instructions: only the owner merges these.
protected='^(script/renovate/|docs/renovate-agent\.md$|renovate\.json$|hk\.local\.pkl$|\.claude/|\.agents/|\.codex/|\.cursor/|dot_claude/|dot_codex/|dot_cursor/|(.*/)?(CLAUDE|AGENTS)\.md$|\.github/CODEOWNERS$)'

die() {
	echo "pr-gate: $*" >&2
	exit 2
}

api() { gh api "$@"; }

marker() { printf '<!-- renovate-agent %s -->' "$1"; }

# Renovate sets this on its own commit only, so a later fix commit doesn't carry it.
# Prints the state, or "missing".
release_age() {
	local sha
	sha=$(api --paginate "repos/$repo/pulls/$1/commits" |
		jq -rs --arg bot "$bot" '[add[] | select(.author.login == $bot)] | last.sha // empty') || return 2
	[ -n "$sha" ] || {
		echo missing
		return
	}
	api "repos/$repo/commits/$sha/status" |
		jq -r '[.statuses[] | select(.context == "renovate/stability-days")][0].state // "missing"' || return 2
}

# True when the agent already reported on this commit. Anyone can comment on a public
# repo, so only the owner's comments count.
reported() {
	api --paginate "repos/$repo/issues/$1/comments" |
		jq -es --arg owner "$owner" --arg marker "$(marker "$2")" \
			'any(add[]?; .user.login == $owner and (.body | startswith($marker)))' >/dev/null
}

pending() {
	local prs pr sha title age found=1
	prs=$(api --paginate "repos/$repo/pulls?state=open&base=main&per_page=100" |
		jq -rs --arg repo "$repo" --arg bot "$bot" 'add[]
			| select(.user.login == $bot and .head.repo.full_name == $repo)
			| select(any(.labels[]; .name == "hold") | not)
			| [.number, .head.sha, .title] | @tsv') || die "could not list pull requests"
	while IFS=$'\t' read -r pr sha title; do
		[ -n "$pr" ] || continue
		age=$(release_age "$pr") || die "could not read the release age of #$pr"
		[ "$age" != pending ] || continue
		! reported "$pr" "$sha" || continue
		printf '#%s %s %s\n' "$pr" "$sha" "$title"
		found=0
	done <<<"$prs"
	return $found
}

reasons() {
	local pr=$1 sha=$2 json files behind required runs name conclusion age

	json=$(api "repos/$repo/pulls/$pr") || return 2
	jq -r --arg repo "$repo" --arg bot "$bot" --arg sha "$sha" '
		(if .state != "open" then "not open" else empty end),
		(if .draft then "draft" else empty end),
		(if .base.ref != "main" then "does not target main" else empty end),
		(if .user.login != $bot then "not opened by \($bot)" else empty end),
		(if .head.repo.full_name != $repo then "comes from a fork" else empty end),
		(if .head.sha != $sha then "head is \(.head.sha), not the reviewed commit" else empty end),
		(if .mergeable != true then "GitHub reports it as not mergeable (or not computed yet)" else empty end),
		(if any(.labels[]; .name == "hold") then "labelled hold" else empty end)
	' <<<"$json" || return 2

	files=$(api --paginate "repos/$repo/pulls/$pr/files?per_page=100" | jq -s 'add') || return 2
	jq -r --arg protected "$protected" '
		(if length == 0 then "has no changed files" else empty end),
		(.[] | .filename, (.previous_filename // empty)
			| select(test($protected)) | "changes \(.), which only the owner merges"),
		# A workflow may change only in the action versions it uses.
		(.[] | select(.filename | startswith(".github/"))
			| select(.status != "modified" or .patch == null or
				(.patch | split("\n") | any(.[];
					test("^[+-]") and (test("^[+-]\\s*(- )?uses: [^ ]+@[0-9a-f]{40}( # \\S+)?\\s*$") | not))))
			| "changes \(.filename) beyond pinned action versions")
	' <<<"$files" || return 2

	behind=$(api "repos/$repo/compare/main...$sha" | jq -r '.behind_by') || return 2
	[ "$behind" = 0 ] || echo "is $behind commit(s) behind main"

	required=$(api "repos/$repo/rules/branches/main" |
		jq -r '.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context') || return 2
	[ -n "$required" ] || echo "main has no required checks to rely on"
	runs=$(api "repos/$repo/commits/$sha/check-runs?per_page=100") || return 2
	while IFS= read -r name; do
		[ -n "$name" ] || continue
		conclusion=$(jq -r --arg name "$name" '
			[.check_runs[] | select(.name == $name and .app.slug == "github-actions")]
			| if length == 0 then "missing" else map(.conclusion // "running") | unique | join("+") end
		' <<<"$runs") || return 2
		[ "$conclusion" = success ] || echo "required check '$name' is $conclusion"
	done <<<"$required"

	age=$(release_age "$pr") || return 2
	[ "$age" = success ] || echo "minimum release age is $age"
}

check() {
	local out line
	out=$(reasons "$1" "$2") || die "could not evaluate #$1; refusing"
	[ -z "$out" ] || {
		while IFS= read -r line; do echo "#$1 $line"; done <<<"$out"
		return 1
	}
	echo "#$1 may merge at $2"
}

report() {
	local pr=$1 sha=$2 file=$3
	[ -s "$file" ] || die "$file is empty"
	# The repo is public. Catches the local details an agent is likeliest to paste.
	if grep -qF -e "$HOME" -e "$(hostname -s)" "$file" ||
		grep -qE '/(Users|home)/[a-z]|op://|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]+\.[0-9]+' "$file"; then
		die "$file contains a local path, hostname, vault reference or tailnet address"
	fi
	{
		marker "$sha"
		printf '\n'
		cat "$file"
	} | gh pr comment "$pr" --repo "$repo" --body-file -
}

need() { [ "$1" -eq "$2" ] || die "wrong arguments; see the header of $0"; }
valid() {
	[[ $1 =~ ^[0-9]+$ ]] || die "'$1' is not a PR number"
	[[ $2 =~ ^[0-9a-f]{40}$ ]] || die "'$2' is not a full commit sha"
}

cmd=${1:-}
[ $# -eq 0 ] || shift
case $cmd in
pending)
	need $# 0
	pending
	;;
check)
	need $# 2
	valid "$1" "$2"
	check "$1" "$2"
	;;
merge)
	need $# 2
	valid "$1" "$2"
	check "$1" "$2" || exit 1
	# --admin stands in for the approving review that main's ruleset requires.
	gh pr merge "$1" --repo "$repo" --squash --admin --match-head-commit "$2"
	;;
report)
	need $# 3
	valid "$1" "$2"
	report "$1" "$2" "$3"
	;;
*) die "usage: $0 pending | check <pr> <sha> | merge <pr> <sha> | report <pr> <sha> <file>" ;;
esac
