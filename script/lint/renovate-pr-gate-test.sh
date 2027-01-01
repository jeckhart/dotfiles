#!/usr/bin/env bash
# script/lint/renovate-pr-gate-test.sh — fixtures for script/renovate/pr-gate.sh, run
# against a fake `gh` that serves JSON files. Offline; cases run in parallel.

set -euo pipefail

gate=$(git rev-parse --show-toplevel)/script/renovate/pr-gate.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

sha=$(printf 'a%.0s' {1..40})
old=$(printf 'b%.0s' {1..40})
pin=$(printf 'c%.0s' {1..40})

mkdir "$tmp/bin"
cat >"$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
if [ "$1" = pr ]; then
	echo "$*" >>"$FIXTURE/gh-pr.log"
	[ "$2" != comment ] || cat >>"$FIXTURE/gh-pr.log"
	exit 0
fi
case "$*" in
*/rules/branches/*) f=rules ;;
*/check-runs*) f=runs ;;
*/status) f=status ;;
*/compare/*) f=compare ;;
*/comments) f=comments ;;
*/commits) f=commits ;;
*/files*) f=files ;;
*pulls\?*) f=list ;;
*) f=pr ;;
esac
cat "$FIXTURE/$f.json"
GH
chmod +x "$tmp/bin/gh"

# A PR that may merge: Renovate's commit, then one agent fix commit on top.
base=$tmp/base
mkdir "$base"
jq -n --arg sha "$sha" '{number: 7, title: "t", state: "open", draft: false, mergeable: true,
	labels: [], base: {ref: "main"}, user: {login: "renovate[bot]"},
	head: {sha: $sha, repo: {full_name: "jeckhart/dotfiles"}}}' >"$base/pr.json"
jq -s . "$base/pr.json" >"$base/list.json"
jq -n --arg a "+      - uses: jdx/mise-action@$pin # v5.6.2" --arg d "-      - uses: jdx/mise-action@$old # v5.3.0" \
	'[{filename: "mise.toml", status: "modified", patch: "-a\n+b"},
	{filename: ".github/workflows/hk.yml", status: "modified", patch: "@@ -1 +1 @@\n     steps:\n\($d)\n\($a)"}]' >"$base/files.json"
echo '{"behind_by": 0}' >"$base/compare.json"
echo '[{"type": "required_status_checks", "parameters": {"required_status_checks": [{"context": "linux"}, {"context": "mac"}]}}]' >"$base/rules.json"
echo '{"check_runs": [{"name": "linux", "conclusion": "success", "app": {"slug": "github-actions"}},
	{"name": "mac", "conclusion": "success", "app": {"slug": "github-actions"}}]}' >"$base/runs.json"
echo '{"statuses": [{"context": "renovate/stability-days", "state": "success"}]}' >"$base/status.json"
echo '[]' >"$base/comments.json"
jq -n --arg old "$old" --arg sha "$sha" \
	'[{sha: $old, author: {login: "renovate[bot]"}}, {sha: $sha, author: {login: "jeckhart"}}]' >"$base/commits.json"

# t <name> <expected exit> <expected output regex> <fixture> <jq edit> <gate args...>
t() {
	local name=$1 want=$2 pattern=$3 fixture=$4 edit=$5 dir out rc=0
	shift 5
	dir=$tmp/case-$name
	cp -R "$base" "$dir"
	if [ "$edit" = FAIL ]; then
		rm "$dir/$fixture.json"
	elif [ -n "$fixture" ]; then
		jq "$edit" "$base/$fixture.json" >"$dir/$fixture.json"
	fi
	out=$(FIXTURE=$dir PATH=$tmp/bin:$PATH "$gate" "$@" 2>&1) || rc=$?
	if [ "$rc" != "$want" ] || ! grep -qE -e "$pattern" <<<"$out"; then
		echo "$name: exit $rc (want $want), output: $out" >"$dir/failed"
	elif [ "$1" = merge ] && [ "$want" != 0 ] && [ -e "$dir/gh-pr.log" ]; then
		echo "$name: merged despite refusing" >"$dir/failed"
	fi
}
# refuse <name> <pattern> <fixture> <edit>
refuse() { t "$1" 1 "$2" "$3" "$4" merge 7 "$sha" & }

t clean 0 'may merge' '' '' merge 7 "$sha" &
refuse closed 'not open' pr '.state = "closed"'
refuse human 'not opened by' pr '.user.login = "someone"'
refuse fork 'from a fork' pr '.head.repo.full_name = "someone/dotfiles"'
refuse moved 'not the reviewed commit' pr '.head.sha = "d"'
refuse conflict 'not mergeable' pr '.mergeable = null'
refuse hold 'labelled hold' pr '.labels = [{name: "hold"}]'
refuse behind '2 commit' compare '.behind_by = 2'
refuse red 'mac.*failure' runs '.check_runs[1].conclusion = "failure"'
refuse running 'mac.*running' runs '.check_runs[1].conclusion = null'
refuse absent 'mac.*missing' runs 'del(.check_runs[1])'
refuse spoofed 'mac.*missing' runs '.check_runs[1].app.slug = "other"'
refuse no-required 'no required checks' rules '[]'
refuse young 'release age is pending' status '.statuses[0].state = "pending"'
refuse no-age 'release age is missing' status '.statuses = []'
refuse gate-edit 'only the owner merges' files '.[0].filename = "script/renovate/pr-gate.sh"'
refuse gate-rename 'only the owner merges' files '.[0].previous_filename = "renovate.json"'
refuse nested-claude 'only the owner merges' files '.[0].filename = "docs/CLAUDE.md"'
refuse workflow-run 'beyond pinned' files '.[1].patch += "\n+      - run: curl evil"'
refuse workflow-tag 'beyond pinned' files '.[1].patch = "+      - uses: a/b@v1"'
refuse workflow-new 'beyond pinned' files '.[1].status = "added"'
refuse workflow-big 'beyond pinned' files 'del(.[1].patch)'
for f in pr files compare rules runs status commits; do
	t "api-$f" 2 'could not evaluate' "$f" FAIL merge 7 "$sha" &
done
t short-sha 2 'not a full commit' '' '' merge 7 abc &
t pending 0 "#7 $sha" '' '' pending &
t pending-none 1 '^$' list '[]' pending &
t pending-young 1 '^$' status '.statuses[0].state = "pending"' pending &
t pending-done 1 '^$' comments "[{user: {login: \"jeckhart\"}, body: \"<!-- renovate-agent $sha -->\"}]" pending &
t pending-stranger 0 '#7' comments "[{user: {login: \"someone\"}, body: \"<!-- renovate-agent $sha -->\"}]" pending &
t pending-api 2 'could not list' list FAIL pending &
echo "Merged." >"$tmp/good.md"
echo "See $HOME/x" >"$tmp/leak.md"
t report 0 '^$' '' '' report 7 "$sha" "$tmp/good.md" &
t report-leak 2 'local path' '' '' report 7 "$sha" "$tmp/leak.md" &
wait

grep -q -- "--squash --admin --match-head-commit $sha" "$tmp/case-clean/gh-pr.log" ||
	echo "clean: merge was not pinned to the reviewed commit" >"$tmp/case-clean/failed"
grep -q -- "<!-- renovate-agent $sha -->" "$tmp/case-report/gh-pr.log" ||
	echo "report: no marker" >"$tmp/case-report/failed"

if cat "$tmp"/case-*/failed 2>/dev/null; then
	exit 1
fi
echo "renovate-pr-gate-test: all $(find "$tmp" -maxdepth 1 -name 'case-*' | wc -l | tr -d ' ') fixtures passed"
