# script/renovate/version-only.jq — judges whether a PR is only a version bump.
# pr-gate.sh runs this; the reasoning is in docs/adr/0011.
#
# Input: {files, base, bot, head}. `files` is GitHub's list of changed files. The others
# map a path to its text on main, at Renovate's last commit, and at the PR's head.
#
# Output, one per line:
#   problem<TAB><reason>   the PR is more than a version bump
#   verify<TAB><json>      a lockfile download that neither main nor Renovate's commit has,
#                          as {repo, tag, url, url_api, checksum, where}: the caller must
#                          confirm it against GitHub's own record of that release

def lines: (. // "") | split("\n");

# Formatters realign trailing comments when a version's width changes.
def normal: gsub(" +#"; " #") | sub(" +$"; "");

def version: "(?<![0-9A-Za-z.])v?[0-9]+(\\.[0-9]+)+(?![0-9A-Za-z-])";
def mask:
	gsub("(?<![0-9A-Za-z])[0-9a-f]{40}(?![0-9A-Za-z])"; "SHA")
	| gsub(version; "VER")
	| gsub("\"v?[0-9]+\""; "\"VER\"");

# The first version in a line, as numbers that compare in order.
def number: [match("(?<![0-9A-Za-z.])v?([0-9]+(\\.[0-9]+)*)(?![0-9A-Za-z])").captures[0].string][0] // ""
	| split(".") | map(tonumber);

# The one kind of line that may change in each file, after masking. Other files, and
# zsh plugin revisions, are the owner's to merge.
def form:
	if . == "mise.toml" or . == "dot_config/mise/config.toml" then
		"^(\"[a-z0-9:@/._-]+\"|[a-z0-9_-]+) = \"VER\"( #.*)?$"
	elif . == "hk.pkl" then
		"^(amends|import) \"package://github\\.com/jdx/hk/releases/download/VER/hk@VER#/[A-Za-z]+\\.pkl\"$"
	elif . == "dot_config/tmux/tmux.conf" then "^set -g @plugin '[A-Za-z0-9._/-]+#VER'$"
	elif . == ".chezmoiexternal.toml" then
		"^ *url = \"https://github\\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/archive/refs/tags/VER\\.tar\\.gz\"$"
	elif test("^\\.github/workflows/[a-z-]+\\.yml$") then
		"^ *(- )?uses: [A-Za-z0-9._/-]+@SHA # VER$"
	else null end;

# The config that pins the tools in each lockfile.
def config: {"mise.lock": "mise.toml", "dot_config/mise/mise.lock": "dot_config/mise/config.toml"}[.];

# --- config files -------------------------------------------------------------------

# The masked files must be identical, so nothing moves and nothing else differs.
def config_problems($f; $base; $bot; $head):
	($f | form) as $form
	| ($base | lines | map(normal)) as $old
	| ($head | lines | map(normal)) as $new
	| ($bot | lines | map(normal)) as $proposed
	| if $head == null or $base == null then "\($f): could not be read"
		elif ($old | map(mask)) != ($new | map(mask)) then "\($f): changes more than versions"
		else
			range($new | length) as $i
			| $old[$i] as $o | $new[$i] as $n
			| select($o != $n)
			| if $n | mask | test($form) | not then "\($f): not a version line: \($n)"
				elif any($proposed[]; . == $n) | not then "\($f): not proposed by Renovate: \($n)"
				elif ($n | sub("@[0-9a-f]{40}"; "") | number) < ($o | sub("@[0-9a-f]{40}"; "") | number) then
					"\($f): downgrade: \($n)"
				elif ($n | test("@[0-9a-f]{40} ")) and ($n | sub("@[0-9a-f]{40}"; "")) == ($o | sub("@[0-9a-f]{40}"; "")) then
					"\($f): the tag moved without a new version: \($n)"
				else empty end
		end;

# --- lockfiles ----------------------------------------------------------------------

def value_form: {
	version: "\"v?[0-9][A-Za-z0-9.+_-]*\"",
	backend: "\"[a-z]+:[A-Za-z0-9@/._-]+\"",
	checksum: "\"(sha256:[0-9a-f]{64}|sha512:[0-9a-f]{128}|blake3:[0-9a-f]{64})\"",
	checksum_source: "\"[a-z-]+\"",
	provenance: "\"[a-z-]+\"",
	unsupported_platforms: "\\[\"[a-z0-9-]+\"(, \"[a-z0-9-]+\")*\\]",
	url: "\"https://[a-z0-9.-]+/[A-Za-z0-9@+._~/-]+\"",
	url_api: "\"https://api\\.github\\.com/repos/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/releases/assets/[0-9]+\""
};

# {bad: [lines the parser doesn't know], at: {"<tool>|<platform>": {key: value}}}. The
# tool's own table has an empty platform. A repeated table or key is bad: TOML parsers
# may disagree about it.
def parse:
	reduce (lines[] | select(test("^(#.*)?$") | not)) as $l ({bad: [], at: {}, tool: null, here: null};
		if $l | test("^\\[\\[tools\\.(\"[A-Za-z0-9:@/._-]+\"|[A-Za-z0-9_-]+)\\]\\]$") then
			.tool = $l[8:-2] | .here = "\(.tool)|"
			| if .at[.here] then .bad += [$l] else .at[.here] = {} end
		elif .tool != null and ((.tool) as $t | ($l | startswith("[tools.\($t).\"platforms.")) and ($l | test("\\.\"platforms\\.[a-z0-9-]+\"\\]$")))
		then
			.here = "\(.tool)|\($l | capture("\\.\"platforms\\.(?<p>[a-z0-9-]+)\"\\]$").p)"
			| if .at[.here] then .bad += [$l] else .at[.here] = {} end
		elif .here != null and ($l | test("^[a-z_]+ = ")) then
			($l | capture("^(?<k>[a-z_]+) = (?<v>.*)$")) as $e
			| if value_form[$e.k] == null or ($e.v | test("^\(value_form[$e.k])$") | not) or .at[.here][$e.k] != null
					or (($e.k | startswith("url")) and ($e.v | test("/\\.\\.?/|//.*//"))) then .bad += [$l]
				else .at[.here][$e.k] = $e.v end
		else .bad += [$l] end)
	| {bad, at};

def bare: sub("^\"v?"; "") | sub("\"$"; "");
# The repository and tag of a GitHub release download, or null.
def release: capture("^\"https://github\\.com/(?<repo>[^/]+/[^/]+)/releases/download/(?<tag>[^/]+)/[^/]+\"$") // null;
# Where a url points: the repository on GitHub, otherwise the host.
def source: (capture("^\"https://(?<s>github\\.com/[^/]+/[^/]+)/") // capture("^\"https://(?<s>[^/]+)/")).s;
def download: {url, url_api, checksum};
# A url with its tool's own version taken out.
def template($version): split($version) | join("VER");

def lock_problems($path; $base; $bot; $head; $pins):
	($base | parse) as $b | ($bot | parse) as $r | ($head | parse) as $h
	| def problem: "problem\t\($path): \(.)";
	if $base == null or $head == null then "could not be read" | problem
	elif $h.bad != [] then $h.bad[] | "unexpected line: \(.)" | problem
	else
		(($b.at | keys) - ($h.at | keys) | .[] | "\(.) was removed" | problem),
		($h.at | to_entries[]
			| .key as $key | .value as $new | $b.at[$key] as $old | $r.at[$key] as $renovate
			| ($key | split("|")) as [$tool, $platform]
			| if $old == null then "\($key) is a new entry" | problem
				elif $new == $old and ($platform == "" or $h.at["\($tool)|"].version == $b.at["\($tool)|"].version) then empty
				elif $platform == "" then
					(if $new.backend != $old.backend then "\($tool) changes backend" | problem else empty end),
					(if $new.unsupported_platforms != $old.unsupported_platforms then
						"\($tool) changes its unsupported platforms" | problem else empty end),
					(if $new.version == null then "\($tool) has no version" | problem
						elif $new.version == $old.version then empty
						elif ($new.version | number) < ($old.version | number) then "\($tool) is a downgrade" | problem
						elif $new.version == $renovate.version then empty
						# mise.lock lags when Renovate couldn't regenerate it; the checked pins then decide.
						elif any($pins | lines[] | normal; . as $line | any("", "v"; . as $v
							| $line | startswith("\($tool) = \"\($v)\($new.version | bare)\""))) then empty
						else "\($tool) \($new.version) is not a version Renovate proposed" | problem end)
				else
					($h.at["\($tool)|"].version // "" | bare) as $version
					| ($b.at["\($tool)|"].version // "" | bare) as $was
					| (if $new.checksum == null or $new.url == null then "\($key) has no checksum or url" | problem
						elif ($old.provenance != null) and $new.provenance == null then "\($key) lost its provenance check" | problem
						elif $version == "" or $was == "" or ($new.url | contains($version) | not) then
							"\($key) has a url that doesn't name its version" | problem
						elif ($new.url | source) != ($old.url | source) then
							"\($key) downloads from somewhere new: \($new.url)" | problem
						elif ($new.url_api // "" | sub("[0-9]+\"$"; "")) != ($old.url_api // "" | sub("[0-9]+\"$"; "")) then
							"\($key) changes where its API download comes from" | problem
						elif ($new | download) == ($renovate | download) then empty
						elif any($old, $renovate; . != null and .url == $new.url and .checksum != $new.checksum) then
							"\($key) has a new checksum for the same download" | problem
						# Otherwise the caller checks the file against GitHub's record of the release,
						# and its url may differ from main's or Renovate's only by the version.
						elif ($new.url | release) == null
							or (IN($new.url | template($version); ($old.url | template($was)),
								($renovate.url // "" | template($r.at["\($tool)|"].version // "-" | bare))) | not) then
							"\($key) has a url that isn't main's or Renovate's with a new version" | problem
						else empty end)
				end)
	end;

def downloads($path; $base; $bot; $head):
	($base | parse) as $b | ($bot | parse) as $r | ($head | parse) as $h
	| $h.at | to_entries[] | .key as $key | .value | select(.url != null)
	| download as $new
	| select(any($b.at[$key], $r.at[$key]; . != null and download == $new) | not)
	| (.url | release) // {repo: null, tag: null}
	| . + ($new | map_values(if . == null then null else .[1:-1] end)) + {where: "\($path): \($key)"};

. as $in
| .files[]
| .filename as $f
| if .status != "modified" then "problem\t\($f): \(.status), not modified"
	elif $f | config then
		lock_problems($f; $in.base[$f]; $in.bot[$f]; $in.head[$f]; $in.head[$f | config]),
		(downloads($f; $in.base[$f]; $in.bot[$f]; $in.head[$f]) | "verify\t\(tojson)")
	elif ($f | form) == null then "problem\t\($f): only the owner merges changes to this file"
	else config_problems($f; $in.base[$f]; $in.bot[$f]; $in.head[$f]) | "problem\t\(.)"
	end
