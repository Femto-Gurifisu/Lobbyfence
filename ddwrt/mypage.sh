#!/bin/sh
# LobbyFence for DD-WRT - its entry in the router's Status > My Page.
# DD-WRT's web server runs this (only for a signed-in user) and shows what it
# prints. It hands the browser the sign-in token for LobbyFence's own page
# (after the "#", so it never goes over the network) and opens that page.
# SPDX-License-Identifier: GPL-3.0-or-later

# what LobbyFence writes is not writable by every program on the router:
# some firmware (Asus) runs scripts with umask 0
umask 022

LF_HOME="${LF_HOME:-@LFHOME@}"
PORT="$(cat "$LF_HOME/.webport" 2>/dev/null)"
# (a port number, 1-65535 - anything else is not used, as by LobbyFence's web server)
case "$PORT" in [1-9]|[1-9][0-9]|[1-9][0-9][0-9]|[1-9][0-9][0-9][0-9]|[1-9][0-9][0-9][0-9][0-9]) ;; *) PORT=8055;; esac
[ "$PORT" -le 65535 ] || PORT=8055
TOKEN="$(cat "$LF_HOME/.webtoken" 2>/dev/null | tr -cd '0-9a-f')"
# (letters, _ and - only: it goes into the page's script)
LANG_NV="$(nvram get language 2>/dev/null | tr -cd 'A-Za-z_-' | cut -c1-24)"

# this box's text in the router's language: LobbyFence's catalog for it (the
# one its page uses - see lf-i18n.js for the language names), else English.
# t <English> -> the translation, HTML-escaped; %s are filled in afterwards
case "$LANG_NV" in
	chinese_simplified) CATALOG="$LF_HOME/www/lobbyfence/i18n-zh-cn.json";;
	chinese_traditional) CATALOG="$LF_HOME/www/lobbyfence/i18n-zh-tw.json";;
	german) CATALOG="$LF_HOME/www/lobbyfence/i18n-de.json";;
	spanish) CATALOG="$LF_HOME/www/lobbyfence/i18n-es.json";;
	french) CATALOG="$LF_HOME/www/lobbyfence/i18n-fr.json";;
	italian) CATALOG="$LF_HOME/www/lobbyfence/i18n-it.json";;
	japanese) CATALOG="$LF_HOME/www/lobbyfence/i18n-ja.json";;
	korean) CATALOG="$LF_HOME/www/lobbyfence/i18n-ko.json";;
	portuguese_braz|brazilian|portuguese) CATALOG="$LF_HOME/www/lobbyfence/i18n-pt-br.json";;
	russian) CATALOG="$LF_HOME/www/lobbyfence/i18n-ru.json";;
	turkish) CATALOG="$LF_HOME/www/lobbyfence/i18n-tr.json";;
	*) CATALOG="";;
esac
t() {
	local out=""
	[ -n "$CATALOG" ] && [ -f "$CATALOG" ] && out="$(awk -v want="$1" '
		# the JSON string from position i on (just after its opening quote); END_I: its closing quote
		function str(s, i,   o, c) {
			o = ""
			for (; i <= length(s); i++) {
				c = substr(s, i, 1)
				if (c == "\\") { i++; c = substr(s, i, 1); if (c == "n" || c == "t") c = " "; o = o c; continue }
				if (c == "\"") { END_I = i; return o }
				o = o c
			}
			END_I = 0
			return o
		}
		# a line of the catalog: "<English>": "<translation>",
		{
			i = index($0, "\"")
			if (!i) next
			k = str($0, i + 1)
			if (!END_I || k != want) next
			rest = substr($0, END_I + 1)
			j = index(rest, "\"")
			if (!j) next
			print str(rest, j + 1)
			exit
		}' "$CATALOG" 2>/dev/null)"
	[ -n "$out" ] || out="$1"
	printf '%s' "$out" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g'
}
fill() { # text value: the text with its %s filled in (the value as it is: HTML)
	printf '%s' "$1" | awk -v v="$2" '{ i = index($0, "%s"); if (i) $0 = substr($0, 1, i - 1) v substr($0, i + 2); print }'
}
RUNNING=0
RUN="${LF_RUN:-/tmp/lobbyfence}"
# LobbyFence's web server: exactly "lighttpd -f <its configuration>" (the pid
# file can name another program by now, if the server died)
ours() {
	case "$(tr '\000' ' ' 2>/dev/null < "/proc/$1/cmdline")" in
		"lighttpd -f $RUN/lighttpd.conf "|*"/lighttpd -f $RUN/lighttpd.conf ") return 0;;
	esac
	return 1
}
p="$(cat "$RUN/lighttpd.pid" 2>/dev/null | tr -cd '0-9')"
[ -n "$p" ] && ours "$p" && RUNNING=1
if [ "$RUNNING" != 1 ]; then
	# (no pid file: look for it in the process list)
	for d in /proc/[0-9]*; do
		ours "${d#/proc/}" && { RUNNING=1; break; }
	done
fi

cat <<EOF
<div id="lf-mypage" style="font:15px/1.5 -apple-system,Segoe UI,Roboto,Arial,sans-serif;max-width:640px;margin:24px auto;padding:18px 20px;border:1px solid #c9d1dc;border-radius:10px;background:#fff;color:#1f2933">
<h2 style="margin:0 0 8px;font-size:20px">LobbyFence</h2>
EOF
if [ -z "$TOKEN" ] || [ "$RUNNING" != 1 ]; then
	cat <<EOF
<p>$(fill "$(t "LobbyFence's page is not running. Over SSH: %s (the reason is in Status > Syslog, lines with \"lobbyfence\").")" "<code>$LF_HOME/lobbyfence restart</code>")</p>
</div>
EOF
	exit 0
fi
cat <<EOF
<p id="lf-msg">$(t "Opening LobbyFence…")</p>
<p><a id="lf-go" href="#" style="display:inline-block;padding:10px 18px;border-radius:8px;background:#1f6fd1;color:#fff;font-weight:600;text-decoration:none">$(t "Open LobbyFence ↗")</a></p>
<p style="color:#6b7785;font-size:13px">$(fill "$(t "LobbyFence runs on port %s of this router. On a phone you can add it to the home screen from there.")" "$PORT")</p>
<p id="lf-newtab" style="display:none">$(t "LobbyFence opens in a new tab:")</p>
</div>
<script>
(function() {
	var url = 'http://' + location.hostname.replace(/^\[?(.*?)\]?$/, function(m, h) { return h.indexOf(':') >= 0 ? '[' + h + ']' : h; }) +
		':$PORT/#t=$TOKEN';
	/* and where the router's own pages are (http or https, their port): LobbyFence's "Router" link leads back here */
	url += '&r=' + encodeURIComponent(location.protocol + '//' + location.host);
	/* and the router's language (Administration > Management > Language), for LobbyFence's text */
	url += '&l=$LANG_NV';
	var a = document.getElementById('lf-go');
	a.href = url;
	/* straight on, unless this page is shown inside another one */
	if (window.top === window.self) location.replace(url);
	else { a.target = '_blank'; document.getElementById('lf-msg').textContent = document.getElementById('lf-newtab').textContent; }
})();
</script>
EOF
