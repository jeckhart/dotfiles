#!/usr/bin/env bash
# script/lint/renovate-pr-gate-test.sh — fixtures for script/renovate/pr-gate.sh and
# version-only.jq, run against a fake `gh`. Offline.
#
# The fake serves only the exact URLs the gate should ask for, and the second page of a
# list only with --paginate. A case counts only if it ran to the end and left a `passed`
# file, so a broken fixture fails the suite.
# shellcheck disable=SC2016,SC2088 # setups are strings that run_case evaluates

set -euo pipefail

gate=$(git rev-parse --show-toplevel)/script/renovate/pr-gate.sh
rules=${gate%/*}/version-only.jq
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

sha() { printf "$1%.0s" {1..40}; }
head=$(sha a) bot=$(sha b) base=$(sha c) old=$(sha d) new=$(sha e)
export HEAD_SHA=$head BOT_SHA=$bot BASE_SHA=$base

mkdir "$tmp/bin"
cat >"$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
set -euo pipefail
if [ "$1" = pr ]; then
	echo "$*" >>"$FIXTURE/gh-pr.log"
	[ "$2" != comment ] || cat >>"$FIXTURE/gh-pr.log"
	exit 0
fi
shift
paginate=
if [ "$1" = -X ]; then
	echo "$*" >>"$FIXTURE/writes.log"
	case $5 in
	-) cat >>"$FIXTURE/writes.log" ;;
	/*) cat "$5" >>"$FIXTURE/writes.log" ;;
	esac
	echo '{"sha": "written"}'
	exit 0
fi
while [ $# -gt 1 ]; do
	[ "$1" != --paginate ] || paginate=1
	shift
done
r=repos/jeckhart/dotfiles
list() {
	cat "$FIXTURE/$1.json"
	[ -z "$paginate" ] || [ ! -e "$FIXTURE/$1.page2.json" ] || cat "$FIXTURE/$1.page2.json"
}
case $1 in
"$r/pulls?state=open&base=main&per_page=100") list list ;;
"$r/pulls/7") cat "$FIXTURE/pr.json" ;;
"$r/issues/7/comments?per_page=100") list comments ;;
"$r/commits/$HEAD_SHA/statuses?per_page=100") list status-head ;;
"$r/commits/$BOT_SHA/statuses?per_page=100") list status-bot ;;
"$r/commits/$HEAD_SHA/check-runs?per_page=100") list runs ;;
"$r/compare/main...$HEAD_SHA")
	jq -s '{total_commits: (.[2] | length), files: .[1], commits: .[2]} + .[0]' \
		"$FIXTURE/compare.json" "$FIXTURE/files.json" "$FIXTURE/commits.json"
	;;
"$r/activity?ref=refs/heads/renovate/x&per_page=100") list activity ;;
"$r/git/trees/oldtree?recursive=1") echo '{"truncated": false, "tree": [{"path": "mise.lock", "mode": "100644"},
	{"path": "mise.toml", "mode": "100755"}, {"path": "link", "mode": "120000"}]}' ;;
repos/jqlang/jq/releases/tags/jq-1.9.0) cat "$FIXTURE/release.json" ;;
"$r/git/commits/$HEAD_SHA") echo '{"tree": {"sha": "oldtree"}}' ;;
"$r/rules/branches/main") cat "$FIXTURE/rules.json" ;;
"$r/contents/"*"?ref="*)
	path=${1#"$r/contents/"}
	cat "$FIXTURE/tree/${path##*=}/${path%%\?ref=*}"
	;;
*)
	echo "fake gh: unexpected request $1" >&2
	exit 1
	;;
esac
GH
chmod +x "$tmp/bin/gh"

# The clean PR: Renovate bumped everything but couldn't relock mise.lock, then a repair
# commit did. Trees hold each side of it.
fx=$tmp/fixture
tree() { mkdir -p "$fx/tree/$1/.github/workflows" "$fx/tree/$1/dot_config/mise" "$fx/tree/$1/dot_config/tmux"; }
tree "$base"
tree "$bot"
tree "$head"
# files_at <ref> <jq version> <action sha> <action version> <tmux version> <codex version>
files_at() {
	local t=$fx/tree/$1
	printf '[tools]\nhk = "2.0.0"\njq = "%s" # JSON\n\n[env]\nHK_MISE = "1"\n' "$2" >"$t/mise.toml"
	printf '[tools]\ncodex = "latest"\npython = "3.14.1"\n' >"$t/dot_config/mise/config.toml"
	printf 'steps:\n  - uses: jdx/mise-action@%s # %s\n  - run: hk check\n' "$3" "$4" >"$t/.github/workflows/hk.yml"
	printf "set -g @plugin 'catppuccin/tmux#%s'\nset -g status-interval 5\n" "$5" >"$t/dot_config/tmux/tmux.conf"
	lock codex openai/codex "$6" rust-v >"$t/dot_config/mise/mise.lock"
}
sum() { printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1; }
# lock <tool> <repo> <version> <tag prefix>
lock() {
	printf '# @generated\n\n[[tools.%s]]\nversion = "%s"\nbackend = "aqua:%s"\n\n' "$1" "$3" "$2"
	printf '[tools.%s."platforms.linux-x64"]\nchecksum = "sha256:%s"\n' "$1" "$(sum "$3")"
	printf 'url = "https://github.com/%s/releases/download/%s%s/x.tar.gz"\n' "$2" "$4" "$3"
	printf 'url_api = "https://api.github.com/repos/%s/releases/assets/1"\nprovenance = "cosign"\n' "$2"
}
files_at "$base" 1.8.2 "$old" v5.3.0 v2.3.0 0.1.0
files_at "$bot" 1.9.0 "$new" v5.6.2 v2.3.2 0.2.0
files_at "$head" 1.9.0 "$new" v5.6.2 v2.3.2 0.2.0
lock jq jqlang/jq 1.8.2 jq- | tee "$fx/tree/$base/mise.lock" >"$fx/tree/$bot/mise.lock"
lock jq jqlang/jq 1.9.0 jq- >"$fx/tree/$head/mise.lock"

# GitHub's record of the release that the repair commit relocked jq to.
jq -n --arg digest "sha256:$(sum 1.9.0)" '{assets: [{id: 1, digest: $digest, updated_at: "2026-01-01T00:00:00Z",
	browser_download_url: "https://github.com/jqlang/jq/releases/download/jq-1.9.0/x.tar.gz"}]}' >"$fx/release.json"

# Builds files.json from the trees, as GitHub would.
list_files() {
	local f patch
	(cd "$1/tree/$head" && find . -type f | sed 's|^\./||' | sort) | while IFS= read -r f; do
		patch=$(diff -U0 "$1/tree/$base/$f" "$1/tree/$head/$f" | tail -n +3) || true
		[ -n "$patch" ] || continue
		jq -n --arg f "$f" --arg p "$patch" '{filename: $f, status: "modified", sha: $f, patch: $p,
			changes: [$p | split("\n")[] | select(test("^[+-]"))] | length}'
	done | jq -s . >"$1/files.json"
}

jq -n --arg sha "$head" '{number: 7, title: "t", state: "open", draft: false, mergeable: true,
	labels: [], base: {ref: "main"}, user: {login: "renovate[bot]"},
	head: {ref: "renovate/x", sha: $sha, repo: {full_name: "jeckhart/dotfiles"}}}' >"$fx/pr.json"
list_files "$fx"
jq -s . "$fx/pr.json" >"$fx/list.json"
jq -n --arg base "$base" '{behind_by: 0, merge_base_commit: {sha: $base}}' >"$fx/compare.json"
echo '[{"type": "required_status_checks", "parameters": {"required_status_checks": [{"context": "linux"}, {"context": "mac"}]}}]' >"$fx/rules.json"
# A cancelled suite on the same commit is superseded by the newer run.
echo '{"check_runs": [{"id": 3, "name": "linux", "conclusion": "success", "app": {"slug": "github-actions"}},
	{"id": 2, "name": "linux", "conclusion": "cancelled", "app": {"slug": "github-actions"}},
	{"id": 4, "name": "mac", "conclusion": "success", "app": {"slug": "github-actions"}}]}' >"$fx/runs.json"
echo '[{"id": 2, "context": "renovate/stability-days", "state": "success", "creator": {"login": "renovate[bot]"}},
	{"id": 1, "context": "renovate/stability-days", "state": "pending", "creator": {"login": "renovate[bot]"}},
	{"id": 3, "context": "renovate/artifacts", "state": "failure", "creator": {"login": "renovate[bot]"}}]' >"$fx/status-bot.json"
echo '[]' | tee "$fx/status-head.json" >"$fx/comments.json"
jq -n --arg bot "$bot" --arg head "$head" '[
	{sha: $bot, author: {login: "renovate[bot]"}, committer: {login: "web-flow"}, commit: {verification: {verified: true}}},
	{sha: $head, author: {login: "jeckhart"}, committer: {login: "jeckhart"}, commit: {verification: {verified: true}}}]' >"$fx/commits.json"

jq -n --arg bot "$bot" --arg head "$head" '[{after: $head, actor: {login: "jeckhart"}},
	{after: $bot, actor: {login: "renovate[bot]"}}]' >"$fx/activity.json"

names=
# t <name> <exit> <output regex> <setup> <gate args...>. <setup> runs in the case's copy
# of the fixture; `e` edits a JSON file there and `h` edits a file on the PR's head.
e() { jq "$2" "$1.json" >e.tmp && mv e.tmp "$1.json"; }
h() { sed -E "$2" "tree/$head/$1" >h.tmp && ! cmp -s h.tmp "tree/$head/$1" && mv h.tmp "tree/$head/$1" && list_files .; }
run_case() {
	local name=$1 want=$2 pattern=$3 setup=$4 out rc=0
	shift 4
	cp -R "$fx" "$tmp/case-$name"
	cd "$tmp/case-$name"
	eval "$setup"
	out=$(FIXTURE=$PWD PATH=$tmp/bin:$PATH "$gate" "$@" 2>&1) || rc=$?
	if [ "$rc" != "$want" ] || ! grep -qE -e "$pattern" <<<"$out"; then
		echo "exit $rc (want $want), output: $out" >failed
	elif [ "$want" != 0 ] && { [ -e gh-pr.log ] || [ -e writes.log ]; }; then
		echo "merged or commented despite refusing" >failed
	else
		touch passed
	fi
}
# Cases run a few at a time: each starts a dozen or so short processes.
running=0
t() {
	names="$names $1"
	(
		set -euo pipefail
		run_case "$@"
	) &
	throttle
}
throttle() {
	running=$((running + 1))
	[ $((running % 10)) -ne 0 ] || wait
}
refuse() { t "$1" 1 "$2" "$3" merge 7 "$head"; }

t clean 0 'may merge' : merge 7 "$head"
t shape 0 'only changes versions' : shape 7 "$head"

# The pull request itself.
refuse closed 'not open' "e pr '.state = \"closed\"'"
refuse draft 'draft' "e pr '.draft = true'"
refuse base 'does not target main' "e pr '.base.ref = \"dev\"'"
refuse human 'not opened by' "e pr '.user.login = \"someone\"'"
refuse fork 'from a fork' "e pr '.head.repo.full_name = \"someone/dotfiles\"'"
refuse moved 'not the reviewed commit' "e pr '.head.sha = \"d\"'"
refuse conflict 'not mergeable' "e pr '.mergeable = null'"
refuse hold 'labelled hold' "e pr '.labels = [{name: \"hold\"}]'"
refuse behind '2 commit' "e compare '.behind_by = 2'"
t other-pr 2 'could not evaluate' "e pr '.number = 8'" merge 7 "$head"
t empty-pr 2 'could not evaluate' ': >pr.json' merge 7 "$head"
t short-sha 2 'not a full commit' : merge 7 abc

# Checks and release age.
refuse red 'mac.*failure' "e runs '.check_runs[2].conclusion = \"failure\"'"
refuse running 'mac.*running' "e runs '.check_runs[2].conclusion = null'"
refuse absent 'mac.*missing' "e runs 'del(.check_runs[2])'"
refuse spoofed 'mac.*missing' "e runs '.check_runs[2].app.slug = \"other\"'"
t runs-page2 0 'may merge' "jq '.check_runs |= .[2:]' runs.json >runs.page2.json; e runs 'del(.check_runs[2])'" merge 7 "$head"
refuse no-required 'no required checks' 'echo "[]" >rules.json'
refuse young 'release age is pending' "e status-bot '.[0].state = \"pending\"'"
refuse no-age 'release age is missing' 'echo "[]" >status-bot.json'
refuse forged-age 'release age is missing' "e status-bot '.[].creator.login = \"someone\"'"
refuse forged-commit 'no commit GitHub made for' "e commits '.[0].commit.verification.verified = false'"
refuse forged-committer 'no commit GitHub made for' "e commits '.[0].committer.login = \"someone\"'"
refuse foreign-commit 'did not push here' "e activity '.[1].actor.login = \"someone\"'"
t activity-page2 0 'may merge' "jq '.[1:]' activity.json >activity.page2.json; e activity '.[:1]'" merge 7 "$head"
t api-activity 2 'could not evaluate' 'rm activity.json' merge 7 "$head"
refuse no-bot-commit 'no commit GitHub made for' "e commits '.[0].author.login = \"someone\"'"
t age-on-head 1 'release age is pending' "cp status-bot.json status-head.json; e status-head '.[:1] | .[0].state = \"pending\"'" merge 7 "$head"
refuse artifacts 'could not update a lockfile' "e status-bot '.[2:]'; cp status-bot.json status-head.json"

# The comparison must be whole.
t cut-files 2 'could not evaluate' "e files '[range(300) as \$i | .[0]]'" merge 7 "$head"
t no-files 2 'could not evaluate' "echo '[]' >files.json" merge 7 "$head"
t cut-commits 2 'could not evaluate' "e compare '.total_commits = 3'" merge 7 "$head"
refuse wrong-file 'only the owner merges' "e files '.[0].filename = \"dot_zshenv\"'"
refuse unaged 'not proposed by Renovate' "h mise.toml 's/1\.9\.0/1.9.1/'"

# A download only the repair commit has must match GitHub's record of the release.
refuse digest 'differs from the one GitHub publishes' "e release '.assets[0].digest = \"sha256:0\"'"
refuse no-digest 'publishes no checksum' "e release '.assets[0].digest = null'"
refuse new-asset 'changed in the last 14 days' "e release '.assets[0].updated_at = (now - 13 * 86400 | todate)'"
t old-asset 0 'may merge' "e release '.assets[0].updated_at = (now - 15 * 86400 | todate)'" merge 7 "$head"
refuse no-asset 'publishes no checksum' "e release '.assets = []'"
refuse other-asset 'url_api for a different download' "e release '.assets[0].id = 21'"
t api-release 2 'could not evaluate' 'rm release.json' merge 7 "$head"

# The rest of the version-only rules call version-only.jq directly, without the gate.
side() {
	local f
	(cd "$fx/tree/$1" && find . -type f) | while IFS= read -r f; do
		jq -Rs --arg f "${f#./}" '{($f): .}' "$fx/tree/$1/$f"
	done | jq -s add
}
jq -n --slurpfile files "$fx/files.json" --argjson base "$(side "$base")" --argjson bot "$(side "$bot")" \
	--argjson head "$(side "$head")" '{files: $files[0], $base, $bot, $head}' >"$tmp/shape.json"
# `swap` and `add` change a file on the PR's head.
defs='def changed($f): .files |= (map(select(.filename != $f)) + [{filename: $f, status: "modified"}]);
	def swap($f; $re; $to): (.head[$f] | gsub($re; $to)) as $t
		| if $t == .head[$f] then error("edit changed nothing") else .head[$f] = $t | changed($f) end;
	def add($f; $text): .head[$f] += $text | changed($f);'
# v <name> <regex for a problem, or empty to expect none> <jq edit>
v() {
	names="$names $1"
	judge "$@" &
	throttle
}
judge() {
	local out
	mkdir "$tmp/case-$1"
	if ! out=$(jq "$defs $3" "$tmp/shape.json" | jq -r -f "$rules" 2>&1); then
		echo "jq failed: $out" >"$tmp/case-$1/failed"
	elif out=$(grep '^problem' <<<"$out" || true) &&
		if [ -n "$2" ]; then grep -qE -e "$2" <<<"$out"; else [ -z "$out" ]; fi; then
		touch "$tmp/case-$1/passed"
	else
		echo "want '$2', output: $out" >"$tmp/case-$1/failed"
	fi
}
v v-clean '' .
n=0
for f in dot_zshenv run_once_evil.sh script/renovate/pr-gate.sh script/lint/x.sh renovate.json \
	.claude/settings.json docs/CLAUDE.md .envrc .mise.toml MISE.toml dot_bin/executable_agent-git-guard.zsh \
	dot_config/sheldon/plugins.toml .github/CODEOWNERS .github/workflows/../../x.yml; do
	n=$((n + 1))
	v "file-$n" "$f: only the owner merges" ".files += [{filename: \"$f\", status: \"modified\"}]"
done
v new-file 'added, not modified' '.files[0].status = "added"'
v renamed 'renamed, not modified' '.files[0].status = "renamed"'

# Lines that aren't version changes, in files that may change.
v mise-hook 'changes more than versions' 'add("mise.toml"; "[hooks]\n")'
v mise-env 'not a version line' 'swap("mise.toml"; "HK_MISE = \"1\""; "HK_MISE = \"2\"")'
v mise-tool-swap 'changes more than versions' 'swap("mise.toml"; "jq ="; "evil =")'
v mise-unaged 'not proposed by Renovate' 'swap("mise.toml"; "1\\.9\\.0"; "1.9.1")'
v tmux-owner 'changes more than versions' 'swap("dot_config/tmux/tmux.conf"; "catppuccin"; "evil")'
v tmux-setting 'changes more than versions' 'swap("dot_config/tmux/tmux.conf"; "interval 5"; "interval 9")'
v action-owner 'changes more than versions' 'swap(".github/workflows/hk.yml"; "jdx"; "evil")'
v action-tag 'changes more than versions' 'swap(".github/workflows/hk.yml"; "@[a-f0-9]+"; "@v1")'
v action-sha 'not proposed by Renovate' 'swap(".github/workflows/hk.yml"; "eeee"; "ffff")'
v action-added 'changes more than versions' "add(\".github/workflows/hk.yml\"; \"  - uses: evil/x@$new # v1.0.0\n\")"
v action-removed 'changes more than versions' 'swap(".github/workflows/hk.yml"; "  - uses[^\n]*\n"; "")'
v workflow-run 'changes more than versions' 'swap(".github/workflows/hk.yml"; "hk check"; "curl evil")'
v realigned '' 'swap("mise.toml"; " # JSON"; "    # JSON")'
v mise-moved 'changes more than versions' 'swap("mise.toml"; "jq = [^\n]*\n"; "") | add("mise.toml"; "jq = \"1.9.0\" # JSON\n")'
v mise-downgrade 'downgrade' '.bot["mise.toml"] |= gsub("1\\.9\\.0"; "1.7.9") | swap("mise.toml"; "1\\.9\\.0"; "1.7.9")'
v mise-prefix 'only the owner merges|not a version line|changes more' 'swap("mise.toml"; "\"1\\.9\\.0\""; "\"1.9.0-rc1\"")'
v crlf 'changes more than versions' 'swap("mise.toml"; "# JSON"; "# JSON\r")'
v action-moved 'tag moved without a new version' '.bot[".github/workflows/hk.yml"] |= gsub("v5\\.6\\.2"; "v5.3.0") | swap(".github/workflows/hk.yml"; "v5\\.6\\.2"; "v5.3.0")'
v held-back '' '.head["dot_config/tmux/tmux.conf"] = .base["dot_config/tmux/tmux.conf"]'

# Lockfile entries.
v lock-owner 'downloads from somewhere new' 'swap("mise.lock"; "m/jqlang"; "m/evil")'
v lock-api-owner 'changes where its API' 'swap("mise.lock"; "repos/jqlang"; "repos/evil")'
v lock-host 'downloads from somewhere new' 'swap("mise.lock"; "//github.com/jqlang"; "//evil.example/jqlang")'
v lock-http 'unexpected line' 'swap("mise.lock"; "https://github"; "http://github")'
v lock-dotdot 'unexpected line' 'swap("mise.lock"; "jqlang/jq/releases/download"; "jqlang/jq/../../evil/x/releases/download")'
v lock-percent 'unexpected line' 'swap("mise.lock"; "jqlang/jq/releases/download"; "jqlang/jq/%2e%2e/%2e%2e/evil/x/releases/download")'
v lock-escape 'unexpected line' 'swap("mise.lock"; "jqlang/jq/releases/download"; "jqlang/jq/\\u002e\\u002e/evil/x/releases/download")'
v lock-query 'unexpected line' 'swap("mise.lock"; "x\\.tar\\.gz"; "x.tar.gz?y=1")'
v lock-api-dotdot 'unexpected line' 'swap("mise.lock"; "releases/assets/1"; "../../evil/x/releases/assets/1")'
v lock-attachment 'with a new version' 'swap("mise.lock"; "releases/download/jq-1\\.9\\.0/x"; "files/123/evil-1.9.0")'
v lock-raw 'with a new version' 'swap("mise.lock"; "releases/download/jq-1\\.9\\.0/x"; "raw/abc/1.9.0")'
v lock-other-tag 'with a new version' 'swap("mise.lock"; "jq-1\\.9\\.0/x"; "jq-9.9.9/x-1.9.0")'
v lock-similar-tag 'with a new version' 'swap("mise.lock"; "jq-1\\.9\\.0/x"; "jq-1.9.0-hotfix/x")'
v lock-longer-tag 'with a new version' 'swap("mise.lock"; "jq-1\\.9\\.0/x"; "jq-11.9.01/x")'
v lock-sibling-asset 'with a new version' 'swap("mise.lock"; "x\\.tar\\.gz"; "debug.exe")'
v lock-variant '' '.bot["mise.lock"] |= gsub("x\\.tar"; "musl.tar") | swap("mise.lock"; "x\\.tar"; "musl.tar")'
v lock-new-checksum 'new checksum for the same download' '.bot["mise.lock"] = .head["mise.lock"] | swap("mise.lock"; "sha256:.{8}"; "sha256:00000000")'
v lock-stale-platform 'name its version' '.head["mise.lock"] = (.base["mise.lock"] | sub("version = \"1\\.8\\.2"; "version = \"1.9.0")) | changed("mise.lock")'
v lock-url-version 'name its version' 'swap("mise.lock"; "jq-1\\.9\\.0"; "jq-9.9.9")'
v lock-no-checksum 'no checksum or url' 'swap("mise.lock"; "checksum[^\n]*\n"; "")'
v lock-bad-checksum 'unexpected line' 'swap("mise.lock"; "sha256:"; "md5:")'
v lock-provenance 'lost its provenance' 'swap("mise.lock"; "provenance[^\n]*\n"; "")'
v lock-hidden-provenance 'unexpected line' 'swap("mise.lock"; "provenance[^\n]*\n"; "checksum_source = \"\"\"\nprovenance = \"cosign\"\n\"\"\"\n")'
v lock-platform 'was removed' 'swap("mise.lock"; "\\[tools\\.jq\\.\"(?s:.*)"; "")'
v lock-unsupported 'unsupported platforms' 'swap("mise.lock"; "backend"; "unsupported_platforms = [\"linux-x64\"]\nbackend")'
v lock-backend 'changes backend' 'swap("mise.lock"; "aqua:"; "ubi:")'
v lock-key 'unexpected line' 'add("mise.lock"; "postinstall = \"x\"\n")'
v lock-repeated-key 'unexpected line' 'add("mise.lock"; "provenance = \"cosign\"\n")'
v lock-repeated-tool 'unexpected line' 'add("mise.lock"; "[[tools.jq]]\nversion = \"1.9.0\"\n")'
v lock-stray 'unexpected line' 'add("mise.lock"; "[settings]\n")'
v lock-new-tool 'is a new entry' 'add("mise.lock"; "[[tools.evil]]\nversion = \"1.0.0\"\n")'
v lock-new-platform 'is a new entry' 'add("mise.lock"; "[tools.jq.\"platforms.macos-x64\"]\n")'
v lock-version 'not a version Renovate proposed' 'swap("mise.lock"; "1\\.9\\.0"; "1.9.1")'
v lock-downgrade 'is a downgrade' 'swap("mise.lock"; "1\\.9\\.0"; "1.7.0")'
v user-lock-version 'not a version Renovate proposed' 'swap("dot_config/mise/mise.lock"; "0\\.2\\.0"; "0.3.0")'

# API failures never merge.
for f in pr files commits status-bot status-head compare rules runs; do
	t "api-$f" 2 'could not evaluate' "rm $f.json" merge 7 "$head"
done
for ref in "$base" "$bot" "$head"; do
	t "api-tree-${ref:0:1}" 2 'could not evaluate' "rm tree/$ref/mise.toml" merge 7 "$head"
done

# What the precheck starts the agent for.
change='id=$(jq -c "sort_by(.filename) | map([.filename, .status, [.patch | split(\"\\n\")[] | select(test(\"^[+-]\"))]])" files.json | git hash-object --stdin)'
comment='jq -n --arg id "$id" --arg who "$who" "[{user: {login: \$who}, body: \"<!-- renovate-agent \(\$id) -->\"}]" >comments.json'
t pending 0 "^#7 $head$" : pending
t pending-page2 0 '^#7' 'cp list.json list.page2.json; echo "[]" >list.json' pending
t pending-none 1 '^$' 'echo "[]" >list.json' pending
t pending-human 1 '^$' "e list '.[0].user.login = \"someone\"'" pending
t pending-fork 1 '^$' "e list '.[0].head.repo.full_name = \"someone/dotfiles\"'" pending
t pending-hold 1 '^$' "e list '.[0].labels = [{name: \"hold\"}]'" pending
t pending-young 1 '^$' "e status-bot '.[0].state = \"pending\"'" pending
t pending-done 1 '^$' "$change; who=jeckhart; $comment" pending
t pending-done-page2 1 '^$' "$change; who=jeckhart; $comment; mv comments.json comments.page2.json; echo '[]' >comments.json" pending
t pending-rebased 1 '^$' "$change; who=jeckhart; $comment; e files 'map(.patch |= gsub(\"@@ [^@]*@@\"; \"@@ -99 +99 @@\"))'" pending
t pending-changed 0 '^#7' "$change; who=jeckhart; $comment; h mise.toml 's/1\.9\.0/1.9.1/'" pending
t pending-stranger 0 '^#7' "$change; who=someone; $comment" pending
for f in list commits status-bot files comments; do
	t "pending-api-$f" 2 'could not' "rm $f.json" pending
done

# Public reports.
t report 0 '^$' "$change; echo Fine. >r.md" report 7 "$head" "$tmp/case-report/r.md"
t report-moved 2 'review that first' "echo Fine. >r.md; e pr '.head.sha = \"$old\"'" report 7 "$head" "$tmp/case-report-moved/r.md"
n=0
for leak in "$HOME/x" /Users/Someone/x '~/projects/acme' /private/var/x op://Private/x "host.tail1.ts"".net" \
	"100.101"".1.1" "192.168"".1.20" "10.1"".2.3" "someone""@example.com" "gh""p_abcdefghijklmnopqrst" "-----BEGIN PRIVATE"" KEY-----"; do
	n=$((n + 1))
	t "leak-$n" 2 'contains a local path' "printf '%s\n' '$leak' >r.md" report 7 "$head" "$tmp/case-leak-$n/r.md"
done

# Repairs, which go only to an open Renovate PR's own branch.
t push 0 '^written$' 'mkdir d; echo hi >d/mise.lock' push 7 "$head" 'fix: relock' "$tmp/case-push/d" mise.lock
t push-empty 0 '^written$' : push 7 "$head" 'chore: run checks'
t push-moved 2 'not an open Renovate PR' "e pr '.head.sha = \"$old\"'" push 7 "$head" 'fix: x'
t push-human 2 'not an open Renovate PR' "e pr '.user.login = \"someone\"'" push 7 "$head" 'fix: x'
t push-main 2 'not an open Renovate PR' "e pr '.head.ref = \"main\"'" push 7 "$head" 'fix: x'
t push-leak 2 'the message contains' : push 7 "$head" "fix: $HOME/x"
t push-file-leak 2 'mise.lock contains' "mkdir d; echo 'see $HOME/x' >d/mise.lock" push 7 "$head" 'fix: x' "$tmp/case-push-file-leak/d" mise.lock
t push-old-leak 0 written "mkdir d; echo 'see $HOME/x' >>tree/$head/mise.lock; cp tree/$head/mise.lock d/; echo ok >>d/mise.lock" push 7 "$head" 'fix: x' "$tmp/case-push-old-leak/d" mise.lock
t push-mode 0 written 'mkdir d; echo hi >d/mise.toml' push 7 "$head" 'fix: x' "$tmp/case-push-mode/d" mise.toml
t push-new 0 written 'mkdir d; echo hi >d/new' push 7 "$head" 'fix: x' "$tmp/case-push-new/d" new
t push-link 2 'not a regular file' 'mkdir d; echo hi >d/link' push 7 "$head" 'fix: x' "$tmp/case-push-link/d" link
t report-hyphen 0 '^$' 'echo A task-management-system-note. >r.md' report 7 "$head" "$tmp/case-report-hyphen/r.md"
t push-missing 2 'does not exist' : push 7 "$head" 'fix: x' "$tmp" nothing
wait

writes=$tmp/case-push/writes.log
{ grep -q '"base_tree": "oldtree"' "$writes" && grep -q '"content": "hi\\n"' "$writes" &&
	grep -qF "\"$head\"" "$writes" && grep -qF -- '-X PATCH repos/jeckhart/dotfiles/git/refs/heads/renovate/x -f sha=written -F force=false' "$writes"; } ||
	rm -f "$tmp/case-push/passed"
grep -q '"mode": "100755"' "$tmp/case-push-mode/writes.log" || rm -f "$tmp/case-push-mode/passed"
! grep -q git/trees "$tmp/case-push-empty/writes.log" || rm -f "$tmp/case-push-empty/passed"
grep -qxF "pr merge 7 --repo jeckhart/dotfiles --squash --admin --match-head-commit $head" "$tmp/case-clean/gh-pr.log" ||
	rm -f "$tmp/case-clean/passed"
# The report's marker must be the one `pending` looks for.
id=$(jq -c 'sort_by(.filename) | map([.filename, .status, [.patch | split("\n")[] | select(test("^[+-]"))]])' "$fx/files.json" | git hash-object --stdin)
grep -qxF "<!-- renovate-agent $id -->" "$tmp/case-report/gh-pr.log" || rm -f "$tmp/case-report/passed"

count=0 bad=0
for name in $names; do
	count=$((count + 1))
	[ ! -e "$tmp/case-$name/passed" ] || continue
	bad=1
	echo "$name: $(cat "$tmp/case-$name/failed" 2>/dev/null || echo 'did not finish, or posted the wrong thing')" >&2
done
[ "$bad" = 0 ] || exit 1
echo "renovate-pr-gate-test: all $count fixtures passed"
