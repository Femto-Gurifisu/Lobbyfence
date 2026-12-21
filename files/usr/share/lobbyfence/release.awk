# Read GitHub's latest release, including ONE complete uploaded asset. Keep
# each asset's fields together. Never interpret text in release notes as keys.
# Input is bounded by update.sh. Only the literal ASCII fields we need are
# accepted (no JSON escape decoding in tag, file name, digest or URL).
# SPDX-License-Identifier: GPL-3.0-or-later

function invalid() { bad = 1; exit 1 }
function version(v, a,    i) {
	if (split(v, a, "[.]") != 3) return 0
	for (i = 1; i <= 3; i++)
		if (length(a[i]) > 6 || a[i] !~ /^(0|[1-9][0-9]*)$/) return 0
	return 1
}
function read_asset() {
	if (field["name"] != "\"" file "\"") return
	count++
	url = field["browser_download_url"]
	hash = field["digest"]
	size = field["size"]
	state = field["state"]
}
function value(s,    k) {
	k = key[d]
	if (d == 1 || path[d] == "asset") {
		if ((d, k) in seen) invalid()
		seen[d,k] = 1
		if (d == 1) root[k] = s
		else field[k] = s
	}
	expect[d] = "comma"
}
BEGIN { d = 0; expect[0] = "value" }
{
	while (length($0)) {
		sub(/^[ \t\r]+/, "")
		if (!length($0)) break
		if (!match($0, /^("(\\(["\\\/bfnrt]|u[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F])|[^"\\[:cntrl:]])*"|[][{}:,]|true|false|null|-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?)/)) invalid()
		s = substr($0, 1, RLENGTH)
		$0 = substr($0, RLENGTH + 1)
		e = expect[d]
		if (s == "}" || s == "]") {
			if (!d || closechar[d] != s || (e != "first" && e != "comma")) invalid()
			if (path[d] == "asset") read_asset()
			d--
		} else if (e == "comma") {
			if (!d || s != ",") invalid()
			expect[d] = closechar[d] == "}" ? "key" : "value"
		} else if (e == "key" || (e == "first" && closechar[d] == "}")) {
			if (substr(s, 1, 1) != "\"") invalid()
			key[d] = substr(s, 2, length(s) - 2)
			expect[d] = "colon"
		} else if (e == "colon") {
			if (s != ":") invalid()
			expect[d] = "value"
		} else {
			if ((!d && s != "{") || s == ":" || s == ",") invalid()
			value(s)
			if (s == "{" || s == "[") {
				if (d >= 24) invalid()
				path[d+1] = ""
				if (d == 1 && key[d] == "assets" && s == "[") path[d+1] = "assets"
				if (path[d] == "assets" && s == "{") {
					path[d+1] = "asset"
					for (k in field) { delete field[k]; delete seen[d+1,k] }
				}
				d++
				closechar[d] = s == "{" ? "}" : "]"
				expect[d] = "first"
			}
		}
	}
}
END {
	if (bad || d || expect[0] != "comma" || root["prerelease"] != "false" || root["draft"] != "false") exit 1
	tag = root["tag_name"]
	v = substr(tag, 3, length(tag)-3)
	if (tag != "\"v" v "\"" || !version(v, latest) || !version(installed, localver)) exit 1
	for (i = 1; i <= 3 && latest[i]+0 == localver[i]+0; i++) {}
	if (i > 3 || latest[i]+0 < localver[i]+0) { print "current"; exit }
	if (count != 1 || state != "\"uploaded\"" || url != "\"" base "/v" v "/" file "\"") exit 1
	if (length(hash) != 73 || hash !~ /^"sha256:[0-9a-f]+"$/) exit 1
	if (size !~ /^[1-9][0-9]*$/ || size+0 > 4194304) exit 1
	print v, file, substr(hash, 9, 64), size
}
