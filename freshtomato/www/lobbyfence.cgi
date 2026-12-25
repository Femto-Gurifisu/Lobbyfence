#!/bin/sh
# LobbyFence for FreshTomato and DD-WRT - the web page's link to the router
#
# FreshTomato's web server runs this (as /ext/cgi-bin/lobbyfence.cgi) only for
# logged-in users; on DD-WRT LobbyFence's own small web server runs it
# (through cgi-bin/lobbyfence.cgi, which sets LF_TOKEN_FILE). The POST body
# comes on stdin. (FreshTomato 2026.6 and newer want the page's token in the address
# too, "?_http_id=...", before they run it at all.)
#
#   line 1   the page's token (FreshTomato: nvram http_id; DD-WRT: the token
#            in LF_TOKEN_FILE) - stops other web sites and other people on
#            the network from sending commands
#   line 2   command and arguments, separated by spaces
#   rest     data (the configuration for "stage")
#
# Every answer is JSON. Only the commands below are possible.
#
# SPDX-License-Identifier: GPL-3.0-or-later

LF_HOME="${LF_HOME:-/jffs/lobbyfence}"
LF="$LF_HOME/lobbyfence"
export LF_RUN="${LF_RUN:-/tmp/lobbyfence}"
CONF="${LF_CONF_FILE:-$LF_HOME/lobbyfence.conf}"
STAGED="${LF_CONF_STAGED:-$LF_RUN/staged.conf}"
CONF_AWK="${LF_CONF_AWK:-$LF_HOME/share/conf.awk}"
NVRAM="${LF_NVRAM:-nvram}"

# text -> JSON string body (no quotes around it)
jstr() {
	tr -d '\000-\010\013\014\016-\037' | awk 'BEGIN { ORS = "" }
		function rep(s, a, b,   n, p, i, o) { n = split(s, p, a); o = p[1]; for (i = 2; i <= n; i++) o = o b p[i]; return o }
		{ s = rep($0, "\\", "\\\\"); s = rep(s, "\"", "\\\""); s = rep(s, "\t", "\\t"); s = rep(s, "\r", "\\r")
		  print (NR > 1 ? "\\n" : "") s }'
}

fail() { printf '{"error":"%s"}\n' "$(printf '%s' "$1" | jstr)"; exit 0; }

valid_zone() { case "$1" in ''|*[!A-Za-z0-9_]*) return 1;; esac; [ "${#1}" -le 64 ]; }
valid_addr() { case "$1" in ''|*[!0-9A-Fa-f:./]*) return 1;; esac; [ "${#1}" -le 49 ]; }

# the answer to a command, like LuCI's fs.exec: {"code":..,"stdout":"..","stderr":".."}.
# Its texts are streamed, never one argument: where printf is a program of its
# own, one argument over 128 KB stops it ("Argument list too long") - the list
# LobbyFence comes with is 180 KB, a zone's servers and a debug report can be more
answer() { # code stdout-file stderr-file
	printf '{"code":%d,"stdout":"' "$1"; jstr < "$2"; printf '","stderr":"'; jstr < "$3"; printf '"}\n'
}

# run a command, answer like LuCI's fs.exec
run() {
	local out="$LF_RUN/cgi.out.$$" err="$LF_RUN/cgi.err.$$" rc
	"$@" > "$out" 2> "$err" < /dev/null
	rc=$?
	answer "$rc" "$out" "$err"
	rm -f "$out" "$err"
}

mkdir -p "$LF_RUN"
IFS= read -r token
IFS= read -r cmdline
token="$(printf '%s' "$token" | tr -d '\r')"
cmdline="$(printf '%s' "$cmdline" | tr -d '\r')"

# same token as the page FreshTomato gave this browser (DD-WRT: the token
# LobbyFence keeps in a file, which the router's Status > My Page hands out)
if [ -n "${LF_TOKEN_FILE:-}" ]; then
	expect="$(cat "$LF_TOKEN_FILE" 2>/dev/null)"
	why="not signed in - open LobbyFence from the router's Status > My Page"
else
	expect="$($NVRAM get http_id 2>/dev/null)"
	why="session expired - reload the page"
fi
# (UniFi OS: a request UniFi's web server passed on for someone signed in to
# UniFi - its cgi-bin/lobbyfence.cgi checked that and says so in LF_TRUSTED)
if [ -z "${LF_TRUSTED:-}" ] && { [ -z "$expect" ] || [ "$token" != "$expect" ]; }; then
	printf '{"error":"%s","signin":true}\n' "$why"; exit 0
fi

set -f
set -- $cmdline
set +f
cmd="$1"; [ $# -gt 0 ] && shift

case "$cmd" in
	read)
		case "$1" in
			status) cat "$LF_RUN/status.json" 2>/dev/null || fail "no status yet";;
			servers)
				valid_zone "$2" || fail "bad zone"
				if [ -f "$LF_RUN/$2.servers" ]; then
					printf '{"text":"'; jstr < "$LF_RUN/$2.servers"; printf '"}\n'
				else
					fail "no servers"
				fi;;
			*) fail "unknown file";;
		esac;;
	exec)
		sub="$1"; [ $# -gt 0 ] && shift
		case "$sub" in
			live|devices|cycle|export|builtin-servers) run "$LF" "$sub";;
			apitest) run "$LF" apitest;;
			restart) run "$LF" restart;;
			restore) run "$LF" restore;;
			share-servers)
				# the Servers file window: whether the found servers go to LobbyFence once a day
				case "$1 $2" in 'status '|'auto on'|'auto off') [ $# -le 2 ] || fail "bad argument"; run "$LF" share-servers "$@";;
				*) fail "not allowed";; esac;;
			update)
				case "$#:$1" in
					1:check|1:status) ;;
					2:install)
						[ "${#2}" = 32 ] || fail "not allowed"
						case "$2" in *[!0-9a-f]*) fail "not allowed";; esac;;
					*) fail "not allowed";;
				esac
				run "$LF" update "$@";;
			reports)
				# the Debug window: the automatic reports - whether they go, what they hold, one now
				case "$#:$1 $2" in '1:status '|'1:preview '|'1:now '|'2:auto on'|'2:auto off') run "$LF" reports "$@";;
				*) fail "not allowed";; esac;;
			debug)
				# the debug report, or "debug clear" (forget the crash records)
				case "$1" in ''|clear) run "$LF" debug $1;; *) fail "not allowed";; esac;;
			ports)
				# ports <zone> [<device type>] [clear]
				valid_zone "$1" || fail "bad zone"
				case "$#:$2:$3" in 1::|2:clear:|2:pc:|2:ps:|2:xbox:|2:switch:|3:pc:clear|3:ps:clear|3:xbox:clear|3:switch:clear) ;;
					*) fail "bad argument";; esac
				run "$LF" ports "$@";;
			remove-servers)
				case "$1" in ''|*[!a-z0-9_]*) fail "bad game";; esac
				[ ${#1} -le 32 ] || fail "bad game"
				g="$1"; shift
				for a in "$@"; do valid_addr "$a" || fail "bad address"; done
				run "$LF" remove-servers "$g" "$@";;
			forget|allow|block|unlist)
				valid_zone "$1" || fail "bad zone"
				z="$1"; shift
				for a in "$@"; do valid_addr "$a" || fail "bad address"; done
				[ "$sub" = forget ] || [ $# -gt 0 ] || fail "no address"
				run "$LF" "$sub" "$z" "$@";;
			*) fail "not allowed";;
		esac;;
	import-servers)
		# the rest of the body: another router's servers file (lobbyfence export)
		out="$LF_RUN/cgi.out.$$"; err="$LF_RUN/cgi.err.$$"
		"$LF" import-servers - > "$out" 2> "$err"
		rc=$?
		answer "$rc" "$out" "$err"
		rm -f "$out" "$err";;
	config)
		# what the page shows: changes waiting to be applied, else the live settings
		if [ -f "$STAGED" ]; then f="$STAGED"; st=true; else f="$CONF"; st=false; fi
		printf '{"staged":%s,"text":"' "$st"; [ -f "$f" ] && jstr < "$f"; printf '"}\n';;
	stage)
		# the rest of the body is the whole configuration ("stage <its bytes>"):
		# cleaned, then kept aside until "apply" (like LuCI's Save). By way of the
		# shell's memory: with the RAM disk full, awk writes a part or nothing
		# and still says that it worked
		new="$(cat; echo "#lf-all")"; new="${new%"#lf-all"}"
		case "$1" in
			''|*[!0-9]*) ;;
			*) [ "$(printf '%s' "$new" | wc -c)" -ge "$1" ] || fail "the changes did not arrive complete - try again";;
		esac
		new="$(printf '%s' "$new" | awk -v mode=normalize -f "$CONF_AWK" && echo "#lf-all")"
		case "$new" in *"#lf-all") ;; *) fail "could not read the configuration";; esac
		if [ -f "$CONF" ] && [ "$new" = "$(awk -v mode=normalize -f "$CONF_AWK" "$CONF" && echo "#lf-all")" ]; then
			rm -f "$STAGED"
			st=false
		else
			new="${new%"#lf-all"}"
			printf '%s' "$new" 2>/dev/null > "$STAGED.new" && printf '%s' "$new" | cmp -s - "$STAGED.new" && mv "$STAGED.new" "$STAGED" || {
				rm -f "$STAGED.new"
				fail "could not keep the changes - is the router's memory (/tmp) full?"
			}
			st=true
		fi
		printf '{"ok":true,"staged":%s}\n' "$st";;
	revert)
		rm -f "$STAGED"
		printf '{"ok":true}\n';;
	apply)
		if [ -f "$STAGED" ]; then
			# (onto the flash for good before it takes the old one's place: a power cut must not leave an empty file)
			cp "$STAGED" "$CONF.new" 2>/dev/null && cmp -s "$STAGED" "$CONF.new" && \
				{ if type fsync >/dev/null 2>&1; then fsync "$CONF.new"; elif sync --help 2>&1 | grep -q FILE; then sync "$CONF.new"; fi 2>/dev/null; true; } && \
				mv "$CONF.new" "$CONF" && rm -f "$STAGED" || {
				rm -f "$CONF.new"
				fail "could not save the settings - is the router's flash full? Nothing was changed"
			}
		fi
		run "$LF" reload;;
	running)
		# (its command line, not just the number: the loop may have died and
		# the number gone to another program)
		p="$(cat "$LF_RUN/daemon.pid" 2>/dev/null | tr -cd '0-9')"
		r=false
		[ -n "$p" ] && case "$(tr '\000' ' ' 2>/dev/null < "/proc/$p/cmdline")" in *lobbyfence*" daemon "*) r=true;; esac
		printf '{"running":%s}\n' "$r";;
	*) fail "unknown command";;
esac
