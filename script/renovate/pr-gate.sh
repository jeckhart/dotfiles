#!/usr/bin/env bash
# script/renovate/pr-gate.sh — what the scheduled Renovate agent may act on and merge.
# The runbook is docs/renovate-agent.md; the decision is docs/adr/0011.
#
#   pending                   list PRs that need the agent; exit 1 if there are none
#                             (the Orca automation's precheck)
#   shape  <pr> <sha>         print every way the PR is more than a version bump; exit 1
#                             if any. Only a PR that passes may be relocked locally.
#   check  <pr> <sha>         print every reason the PR may not merge; exit 1 if any
#   merge  <pr> <sha>         check, then squash-merge exactly that commit
#   report <pr> <sha> <file>  post the file as the agent's verdict on that change
#   push   <pr> <sha> <message> [<dir> <path>...]
#                             commit <dir>/<path>... on top of <sha> on the PR's branch,
#                             or an empty commit. It goes through the API because a local
#                             commit would run the branch's own hooks.
#
# <sha> is the full head commit the agent reviewed. Everything is read from the GitHub
# API, never from a checkout. Any API failure refuses the merge: fetches end in
# `|| return 2`, because errexit is off inside `$(...) || die`.

set -euo pipefail

repo=jeckhart/dotfiles
owner=${repo%%/*}
bot='renovate[bot]'

here=$(cd "$(dirname "$0")" && pwd -P)

# mise shims run the config of the directory they are called from, which may be a PR's.
start=$PWD
path=
IFS=: read -ra dirs <<<"$PATH"
for dir in "${dirs[@]}"; do
	case $dir in
	*/mise/shims | '' | [!/]*) ;;
	*) path=${path:+$path:}$dir ;;
	esac
done
PATH=$path
cd /

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

die() {
	echo "pr-gate: $*" >&2
	exit 2
}

api() { gh api "$@"; }
pages() { api --paginate "$@" | jq -s 'add // []'; }

pull() { api "repos/$repo/pulls/$1" | jq -e --argjson pr "$1" 'select(.number == $pr)'; }

# What a commit adds to main, refusing an answer GitHub cut short. Asking about the commit
# rather than the PR keeps every later check on the commit that was reviewed.
compare() {
	api "repos/$repo/compare/main...$1" |
		jq -e 'select((.files | length) < 300 and .files != [] and .total_commits == (.commits | length))'
}

# The commits from <sha> back to Renovate's last one. GitHub must have made that commit
# itself: an author can be forged, and `verified` only vouches for the committer. Empty if
# there is none. Renovate also makes such commits in other repositories, so a caller that
# trusts what the commit proposes must check `pushed_by_bot` too.
commits() {
	jq -r --arg bot "$bot" '.commits | reverse
		| map({sha, bot: (.author.login == $bot and .committer.login == "web-flow" and .commit.verification.verified)})
		| (map(.bot) | index(true)) as $i | if $i == null then empty else .[:$i + 1][].sha end' <<<"$1"
}

# Prints whether Renovate itself pushed a commit to the PR's branch.
pushed_by_bot() {
	local ref
	ref=$(pull "$1" | jq -er '.head.ref') || return 2
	pages "repos/$repo/activity?ref=refs/heads/$ref&per_page=100" |
		jq --arg bot "$bot" --arg sha "$2" 'any(.[]; .after == $sha and .actor.login == $bot)'
}

# The newest state Renovate itself gave a commit, or "missing".
status() {
	pages "repos/$repo/commits/$1/statuses?per_page=100" | jq -r --arg bot "$bot" --arg context "$2" \
		'[.[] | select(.creator.login == $bot and .context == $context)] | max_by(.id).state // "missing"'
}

# Renovate's release-age verdict, given `compare` output. Repair commits after its own
# don't carry one.
release_age() {
	local list sha state
	list=$(commits "$1") || return 2
	for sha in $list; do
		state=$(status "$sha" renovate/stability-days) || return 2
		[ "$state" = missing ] || break
	done
	echo "${state:-missing}"
}

# Identifies what a PR changes, and stays the same when Renovate rebases it.
change_id() {
	jq -c '.files | sort_by(.filename) | map([.filename, .status,
		(if .patch then [.patch | split("\n")[] | select(test("^[+-]"))] else .sha end)])' <<<"$1" |
		git hash-object --stdin
}

marker() { printf '<!-- renovate-agent %s -->' "$1"; }

# Prints whether the agent already reported on this change. Anyone can comment on a
# public repo, so only the owner's comments count.
reported() {
	pages "repos/$repo/issues/$1/comments?per_page=100" |
		jq --arg owner "$owner" --arg marker "$(marker "$2")" \
			'any(.[]; .user.login == $owner and (.body | startswith($marker)))'
}

pending() {
	local prs pr sha diff age id seen found=1
	prs=$(pages "repos/$repo/pulls?state=open&base=main&per_page=100" |
		jq -r --arg repo "$repo" --arg bot "$bot" '.[]
			| select(.user.login == $bot and .head.repo.full_name == $repo)
			| select(any(.labels[]; .name == "hold") | not)
			| "\(.number) \(.head.sha)"') || die "could not list pull requests"
	while read -r pr sha; do
		[ -n "$pr" ] || continue
		diff=$(compare "$sha") || die "could not read the changes in #$pr"
		age=$(release_age "$diff") || die "could not read the release age of #$pr"
		[ "$age" != pending ] || continue
		id=$(change_id "$diff") || die "could not read the changes in #$pr"
		seen=$(reported "$pr" "$id") || die "could not read the comments on #$pr"
		[ "$seen" = false ] || continue
		echo "#$pr $sha"
		found=0
	done <<<"$prs"
	return $found
}

# fetch <name> <ref> <path>... — writes {path: text} to $tmp/<name>.json.
fetch() {
	local name=$1 ref=$2 path n=0 pids='' pid
	shift 2
	mkdir "$tmp/$name"
	for path in "$@"; do
		n=$((n + 1))
		(
			set -euo pipefail
			api -H 'Accept: application/vnd.github.raw+json' "repos/$repo/contents/$path?ref=$ref" |
				jq -Rs --arg path "$path" '{($path): .}' >"$tmp/$name/$n"
		) &
		pids="$pids $!"
	done
	for pid in $pids; do wait "$pid" || return 2; done
	cat "$tmp/$name"/* | jq -s 'add' >"$tmp/$name.json"
}

# verify <verify lines> — confirms downloads against the releases they claim to be from.
verify() {
	local wanted=$1 releases release n=0 pids='' pid
	releases=$(jq -rn --argjson w "$wanted" '[$w[] | select(.repo) | "\(.repo)/releases/tags/\(.tag)"] | unique[]') || return 2
	mkdir "$tmp/releases"
	echo '{}' >"$tmp/releases/0"
	while IFS= read -r release; do
		[ -n "$release" ] || continue
		n=$((n + 1))
		(
			set -euo pipefail
			api "repos/$release" | jq '[.assets[] | {(.browser_download_url): {id, digest, updated_at}}] | add // {}' >"$tmp/releases/$n"
		) &
		pids="$pids $!"
	done <<<"$releases"
	for pid in $pids; do wait "$pid" || return 2; done
	cat "$tmp/releases"/* | jq -rs --argjson w "$wanted" 'add as $assets | $w[]
		| $assets[.url] as $asset
		| if .repo == null or $asset.digest == null then "\(.where) has a download GitHub publishes no checksum for"
			elif $asset.digest != .checksum then "\(.where) has a checksum that differs from the one GitHub publishes"
			elif ($asset.updated_at | fromdateiso8601) > now - 14 * 86400 then
				"\(.where) has a download that changed in the last 14 days"
			elif .url_api != null and (.url_api | endswith("/assets/\($asset.id)") | not) then
				"\(.where) has a url_api for a different download"
			else empty end'
}

shape_reasons() {
	local sha=$2 diff list base renovate pushed paths path out wanted
	diff=$(compare "$sha") || return 2
	list=$(commits "$diff") || return 2
	renovate=${list##*$'\n'}
	[ -n "$renovate" ] || {
		echo "has no commit GitHub made for $bot"
		return
	}
	pushed=$(pushed_by_bot "$1" "$renovate") || return 2
	[ "$pushed" = true ] || {
		echo "has a commit by $bot that $bot did not push here"
		return
	}
	base=$(jq -er '.merge_base_commit.sha' <<<"$diff") || return 2

	# Only files that exist on every side; the rest are refused by name alone.
	paths=$(jq -r '[.files[] | select(.status == "modified").filename
		| select(test("^(mise\\.(toml|lock)|hk\\.pkl|\\.chezmoiexternal\\.toml|dot_config/(mise/(config\\.toml|mise\\.lock)|tmux/tmux\\.conf)|\\.github/workflows/[a-z-]+\\.yml)$"))]
		| . + ["mise.toml", "dot_config/mise/config.toml"] | unique[]' <<<"$diff") || return 2
	set --
	while IFS= read -r path; do set -- "$@" "$path"; done <<<"$paths"
	fetch base "$base" "$@" || return 2
	fetch bot "$renovate" "$@" || return 2
	fetch head "$sha" "$@" || return 2
	out=$(jq -n --argjson diff "$(jq '{files: [.files[] | {filename, status}]}' <<<"$diff")" --slurpfile base "$tmp/base.json" \
		--slurpfile bot "$tmp/bot.json" --slurpfile head "$tmp/head.json" \
		'$diff + {base: $base[0], bot: $bot[0], head: $head[0]}' |
		jq -r -f "$here/version-only.jq") || return 2
	sed -n $'s/^problem\t//p' <<<"$out"
	wanted=$(sed -n $'s/^verify\t//p' <<<"$out" | jq -s .) || return 2
	[ "$wanted" = '[]' ] || verify "$wanted"
}

reasons() {
	local pr=$1 sha=$2 json diff behind required runs name conclusion state

	json=$(pull "$pr") || return 2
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

	shape_reasons "$pr" "$sha" || return 2

	diff=$(compare "$sha") || return 2
	behind=$(jq -r '.behind_by' <<<"$diff") || return 2
	[ "$behind" = 0 ] || echo "is $behind commit(s) behind main"

	required=$(api "repos/$repo/rules/branches/main" |
		jq -r '.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context') || return 2
	[ -n "$required" ] || echo "main has no required checks to rely on"
	runs=$(api --paginate "repos/$repo/commits/$sha/check-runs?per_page=100" | jq -s 'map(.check_runs) | add') || return 2
	while IFS= read -r name; do
		[ -n "$name" ] || continue
		conclusion=$(jq -r --arg name "$name" '
			[.[] | select(.name == $name and .app.slug == "github-actions")]
			| if length == 0 then "missing" else max_by(.id).conclusion // "running" end
		' <<<"$runs") || return 2
		[ "$conclusion" = success ] || echo "required check '$name' is $conclusion"
	done <<<"$required"

	state=$(release_age "$diff") || return 2
	[ "$state" = success ] || echo "minimum release age is $state"
	state=$(status "$sha" renovate/artifacts) || return 2
	[ "$state" != failure ] || echo "Renovate could not update a lockfile"
}

# verdict <pr> <sha> <function> <message when nothing is wrong>
verdict() {
	local out line
	out=$("$3" "$1" "$2") || die "could not evaluate #$1; refusing"
	[ -z "$out" ] || {
		while IFS= read -r line; do printf '#%s %s\n' "$1" "$line"; done <<<"$out" | LC_ALL=C tr -d '\000-\010\013-\037\177'
		return 1
	}
	echo "#$1 $4 at $2"
}

# The repo is public. Catches the private details an agent is likeliest to paste.
public() {
	local file=$1
	if grep -aqiF -e "$HOME" -e "$(hostname -s)" "$file" ||
		grep -aqiE '/(users|home)/[a-z]|/private/|/var/folders/|~/(projects|orca)|op://|\.ts\.net|fd7a:115c|[a-z0-9._%+-]+@[a-z][a-z0-9-]*(\.[a-z0-9-]+)*\.[a-z]{2,}' "$file" ||
		grep -aqE '(^|[^0-9.])(10\.[0-9]+|192\.168|172\.(1[6-9]|2[0-9]|3[01])|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7]))\.[0-9]+\.[0-9]+' "$file" ||
		grep -aqE 'gh[opsur]_[A-Za-z0-9]{16}|github_pat_|(^|[^A-Za-z])sk-[A-Za-z0-9_-]{16}|AKIA[0-9A-Z]{16}|eyJ[A-Za-z0-9_-]{16}|PRIVATE KEY' "$file"; then
		die "$2 contains a local path, hostname, address, email, vault reference or token"
	fi
}

report() {
	local pr=$1 sha=$2 file=$3 head diff id
	[ -s "$file" ] || die "$file is empty"
	public "$file" 'the report'
	head=$(pull "$pr" | jq -r '.head.sha') || die "could not read #$pr"
	[ "$head" = "$sha" ] || die "the head of #$pr is now $head; review that first"
	diff=$(compare "$sha") || die "could not read the changes in #$pr"
	id=$(change_id "$diff") || die "could not read the changes in #$pr"
	{
		marker "$id"
		printf '\nReviewed at %s.\n\n' "$sha"
		cat "$file"
	} | gh pr comment "$pr" --repo "$repo" --body-file -
}

push() {
	local pr=$1 sha=$2 message=$3 dir=${4:-} ref tree path commit modes mode
	shift 3
	[ $# -eq 0 ] || shift
	printf '%s\n' "$message" >"$tmp/message"
	public "$tmp/message" 'the message'
	ref=$(pull "$pr" | jq -er --arg repo "$repo" --arg bot "$bot" --arg sha "$sha" '
		select(.state == "open" and .user.login == $bot and .head.repo.full_name == $repo
			and .head.sha == $sha) | .head.ref | select(test("^renovate/[A-Za-z0-9._/-]+$"))') ||
		die "#$pr is not an open Renovate PR at $sha"
	tree=$(api "repos/$repo/git/commits/$sha" | jq -er '.tree.sha') || die "could not read $sha"
	if [ $# -gt 0 ]; then
		modes=$(api "repos/$repo/git/trees/$tree?recursive=1" | jq -e 'select(.truncated | not).tree') || die "could not list the files"
		for path in "$@"; do
			[ -f "$dir/$path" ] || die "$dir/$path does not exist"
			mode=$(jq -r --arg path "$path" '[.[] | select(.path == $path).mode][0] // "new"' <<<"$modes")
			case $mode in
			new) : >"$tmp/old" ;;
			100644 | 100755)
				api -H 'Accept: application/vnd.github.raw+json' "repos/$repo/contents/$path?ref=$sha" >"$tmp/old" ||
					die "could not read $path"
				;;
			*) die "$path is not a regular file" ;;
			esac
			# Only the lines this adds: the rest is public already.
			grep -avxF -f "$tmp/old" "$dir/$path" >"$tmp/added" || true
			public "$tmp/added" "$path"
			jq -Rs --arg path "$path" --arg mode "${mode/new/100644}" \
				'{path: $path, mode: $mode, type: "blob", content: .}' "$dir/$path"
		done >"$tmp/blobs"
		jq -s --arg base "$tree" '{base_tree: $base, tree: .}' "$tmp/blobs" >"$tmp/tree"
		tree=$(api -X POST "repos/$repo/git/trees" --input "$tmp/tree" | jq -er '.sha') || die "could not write the files"
	fi
	commit=$(jq -n --arg message "$message" --arg tree "$tree" --arg parent "$sha" '{$message, $tree, parents: [$parent]}' |
		api -X POST "repos/$repo/git/commits" --input - | jq -er '.sha') || die "could not write the commit"
	# Not forced, so this fails if the branch has moved.
	api -X PATCH "repos/$repo/git/refs/heads/$ref" -f "sha=$commit" -F force=false >/dev/null ||
		die "$ref moved; look at it again"
	echo "$commit"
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
shape)
	need $# 2
	valid "$1" "$2"
	verdict "$1" "$2" shape_reasons 'only changes versions'
	;;
check)
	need $# 2
	valid "$1" "$2"
	verdict "$1" "$2" reasons 'may merge'
	;;
merge)
	need $# 2
	valid "$1" "$2"
	verdict "$1" "$2" reasons 'may merge' || exit 1
	# --admin stands in for the approving review that main's ruleset requires.
	gh pr merge "$1" --repo "$repo" --squash --admin --match-head-commit "$2"
	;;
report)
	need $# 3
	valid "$1" "$2"
	case $3 in /*) file=$3 ;; *) file=$start/$3 ;; esac
	report "$1" "$2" "$file"
	;;
push)
	{ [ $# -ge 3 ] && [ $# -ne 4 ]; } || need 0 1
	valid "$1" "$2"
	if [ $# -gt 3 ]; then
		pr=$1 sha=$2 message=$3 dir=$4
		shift 4
		case $dir in /*) ;; *) dir=$start/$dir ;; esac
		push "$pr" "$sha" "$message" "$dir" "$@"
	else
		push "$1" "$2" "$3"
	fi
	;;
*) die "unknown command '$cmd'; see the header of $0" ;;
esac
