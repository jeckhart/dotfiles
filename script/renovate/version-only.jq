# script/renovate/version-only.jq — prints every way a PR is more than a version bump.
# No output means it only changes versions, to ones Renovate proposed.
#
# Input: {files, base, bot, head}. `files` is GitHub's list of changed files. The others
# map a path to its text on main, at Renovate's last commit, and at the PR's head.
# pr-gate.sh runs this; the reasoning is in docs/adr/0011.

def lines: (. // "") | split("\n");

# Formatters realign trailing comments when a version's width changes.
def normal: gsub("\\s+#"; " #") | sub("\\s+$"; "");

def mask:
	gsub("(?<![0-9A-Za-z])[0-9a-f]{40}(?![0-9A-Za-z])"; "SHA")
	| gsub("(?<![0-9A-Za-z.])v?[0-9]+(\\.[0-9]+)+(?![0-9A-Za-z-])"; "VER")
	| gsub("\"v?[0-9]+\""; "\"VER\"");

# The one kind of line that may change in each file, after masking. Other files, and
# zsh plugin revisions, are the owner's to merge.
def form:
	if . == "mise.toml" or . == "dot_config/mise/config.toml" then
		"^(\"[a-z0-9:@/._-]+\"|[a-z0-9_-]+) = \"VER\"( #.*)?$"
	elif . == "hk.pkl" then
		"^(amends|import) \"package://github\\.com/jdx/hk/releases/download/VER/hk@VER#/[A-Za-z]+\\.pkl\"$"
	elif . == "dot_config/tmux/tmux.conf" then "^set -g @plugin '[A-Za-z0-9._/-]+#VER'$"
	elif . == ".chezmoiexternal.toml" then
		"^\\s*url = \"https://github\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/archive/refs/tags/VER\\.tar\\.gz\"$"
	elif test("^\\.github/workflows/[a-z-]+\\.yml$") then
		"^\\s*(- )?uses: [A-Za-z0-9._/-]+@SHA # VER$"
	else null end;

# The config that pins the tools in each lockfile.
def config: {"mise.lock": "mise.toml", "dot_config/mise/mise.lock": "dot_config/mise/config.toml"}[.];

# A lockfile as a list of {tool, platform, key, value}.
def entries:
	reduce (lines[] | select(test("^\\s*(#.*)?$") | not)) as $l ({tool: "", platform: "", out: []};
		if $l | test("^\\[\\[tools\\.[^\\]]+\\]\\]$") then
			.tool = ($l | capture("^\\[\\[tools\\.(?<t>[^\\]]+)\\]\\]$").t) | .platform = ""
			| .out += [{tool, platform, key: "tool", value: ""}]
		elif $l | test("^\\[tools\\.[^\\]]+\\.\"platforms\\.[a-z0-9-]+\"\\]$") then
			($l | capture("^\\[tools\\.(?<t>.+)\\.\"platforms\\.(?<p>[a-z0-9-]+)\"\\]$")) as $h
			| .platform = $h.p
			| if $h.t == .tool then . else .out += [{tool, platform, key: "stray", value: $l}] end
		elif $l | test("^[a-z_]+ = ") then
			($l | capture("^(?<k>[a-z_]+) = (?<v>.*)$")) as $e
			| .out += [{tool, platform, key: $e.k, value: $e.v}]
		else .out += [{tool, platform, key: "stray", value: $l}] end)
	| .out;

# Where a download comes from: the repository on GitHub, otherwise the host.
def source:
	if test("^\"https://github\\.com/[^/\"]+/[^/\"]+/[^\"]*\"$") then
		capture("^\"https://(?<s>github\\.com/[^/]+/[^/]+)/").s
	elif test("^\"https://api\\.github\\.com/repos/[^/\"]+/[^/\"]+/[^\"]*\"$") then
		capture("^\"https://api\\.(?<h>github\\.com)/repos/(?<s>[^/]+/[^/]+)/") | "\(.h)/\(.s)"
	elif test("^\"https://[a-z0-9.-]+/[^\"]*\"$") then capture("^\"https://(?<s>[^/]+)/").s
	else "unreadable \(.)" end;

def versions: [.[] | select(.key == "version") | "\(.tool) \(.value)"];

# Everything a bump must not add to a tool's entry.
def facts:
	. as $all
	| (reduce (.[] | select(.key == "version")) as $v ({}; .[$v.tool] += [$v.value | gsub("^\"v?|\"$"; "")])) as $ver
	| [.[] | . as $e
		| if .key == "tool" then "\(.tool) is a new entry"
			elif .key == "backend" then "\(.tool) uses backend \(.value)"
			elif .key == "url" or .key == "url_api" then
				"\(.tool) downloads from \(.value | source)",
				(if .key == "url" and (any($ver[$e.tool][]?; . as $v | $e.value | contains($v)) | not)
				then "\(.tool) has a url that doesn't name its version" else empty end)
			elif .key | IN("version", "checksum", "checksum_source", "provenance", "unsupported_platforms") then empty
			else "\(.tool) has an unexpected line: \(.key) \(.value)" end]
	| unique;

def provenance: [.[] | select(.key == "provenance") | "\(.tool) \(.platform)"];

def lock_problems($path; $base; $bot; $head; $pins):
	($base | entries) as $b | ($bot | entries) as $r | ($head | entries) as $h
	| (($h | facts) - ($b | facts) | .[] | "\($path): \(.)"),
	([$h[] | select(.platform != "") | "\(.tool) \(.platform)"] as $present
		| ($b | provenance) - ($h | provenance) | .[] | select(IN($present[]))
		| "\($path): \(.) lost its provenance check"),
	(($h | versions) - ($b | versions) - ($r | versions) | .[]
		| . as $v | capture("^(?<tool>.+) \"(?<version>[^\" ]+)\"$") // {tool: $v, version: ""}
		| . as $t
		# mise.lock lags when Renovate couldn't regenerate it; the checked pins then decide.
		| select(any($pins | lines[] | normal;
			startswith("\($t.tool) = \"\($t.version)\"") or startswith("\($t.tool) = \"v\($t.version)\"")) | not)
		| "\($path): \($v) is not a version Renovate proposed");

. as $in
| .files[]
| .filename as $f
| if .status != "modified" then "\($f): \(.status), not modified"
	elif $f | config then
		lock_problems($f; $in.base[$f]; $in.bot[$f]; $in.head[$f]; $in.head[$f | config])
	elif ($f | form) == null then "\($f): only the owner merges changes to this file"
	else
		($f | form) as $form
		| ((.patch // "") | split("\n")) as $patch
		| [$patch[] | select(startswith("-")) | .[1:] | normal] as $old
		| [$patch[] | select(startswith("+")) | .[1:] | normal] as $new
		| (($in.bot[$f] | lines | map(normal)) + ($in.base[$f] | lines | map(normal))) as $proposed
		| if ($old | length) + ($new | length) != .changes or .changes == 0 then
				"\($f): the diff is missing or cut short"
			elif ($old | map(mask)) != ($new | map(mask)) then "\($f): changes more than versions"
			else
				($new[] | select(mask | test($form) | not) | "\($f): not a version line: \(.)"),
				($new - $proposed | .[] | "\($f): not proposed by Renovate: \(.)")
			end
	end
