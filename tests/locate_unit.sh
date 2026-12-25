#!/bin/sh
# Locating new servers from known locations (no lookup): the router's kept
# locations first, then the list LobbyFence comes with - checked line by line
# like an import, but only the lines of the addresses being located (checking
# all 10000 lines of the list on every pass that learned a server took 5-6 s on
# an Asus router, while those servers waited, blocked in strict mode). Also the
# pass's own timing, step by step. And the export (the Servers file window's
# list), which leaves out what comes with LobbyFence, reading just as little of it.
# The real locate step, pass and export of the router script, run by the given
# shell with its awk.
#   usage: locate_unit.sh <workdir> [busybox]
W="$1"; BB="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"; REPO="$HERE/.."
FAILS=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAILS=$((FAILS + 1)); }
[ -n "$W" ] || { echo "usage: $0 <workdir> [busybox]"; exit 2; }
rm -rf "$W"; mkdir -p "$W/bin"
if [ -n "$BB" ]; then
	for t in awk sed sort cat mv rm wc tr date cut; do ln -s "$BB" "$W/bin/$t"; done
	SH="$BB sh"
else
	SH=sh
fi

# one locate step: <servers list> <kept locations> <addresses waiting> [<data centres' networks>] -> geo.cache, pending, lfawk.lines
run() {
	rm -rf "$W/r"; mkdir -p "$W/r/run" "$W/r/state" "$W/r/data" "$W/r/share"
	cp "$REPO/files/usr/share/lobbyfence/lobbyfence.awk" "$W/r/share/"
	[ -n "$1" ] && cp "$1" "$W/r/share/servers.txt"
	[ -n "$2" ] && cp "$2" "$W/r/data/shared.cache"
	[ -n "$4" ] && cp "$4" "$W/r/share/networks.txt"
	: > "$W/r/state/geo.cache"
	awk '{ print $1, 1797278000 }' "$3" > "$W/r/state/zone1.ips"
	{
		echo "LF_RUN=$W/r/run; LF_STATE=$W/r/state; G_DATA=$W/r/data; LF_SHARE=$W/r/share; LF_AWK=$W/r/share/lobbyfence.awk"
		echo 'SHARED_MAX=20000; GEO_RETRY=604800; G_MAX_BATCHES=4; HARVEST_NEW=1'
		# (how many lines lobbyfence.awk is given to read: its long program costs on every one)
		echo 'lfawk() { local op="$1" f; shift; for f in "$@"; do case "$f" in -v|op=*|*=*) ;; *) [ -f "$f" ] && wc -l < "$f" >> "$LF_RUN/lfawk.lines";; esac; done; awk -v op="$op" -f "$LF_AWK" "$@"; }'
		echo 'lines() { [ -f "$1" ] && awk "END { print NR }" "$1" || echo 0; }'
		echo 'is_uint() { case "$1" in ""|*[!0-9]*) return 1;; esac; }'
		echo 'log() { echo "$*" >> "$LF_RUN/log"; }; mark_dirty() { :; }; geo_budget() { echo 0; }'
		sed -n '/^locate() {/,/^}/p; /^locate_run() {/,/^}/p' "$REPO/files/usr/sbin/lobbyfence"
		echo 'locate 1797278000'
	} > "$W/r/t.sh"
	PATH="$W/bin:$PATH" $SH "$W/r/t.sh"
}

# --- which locations are taken, from where
printf '# the game servers LobbyFence comes with\r\n\r\nlobbyfence-servers 1\r\ngame cod Call of Duty\r\n8.8.8.8 10 10 US 100\r\n9.9.9.9 47.1 8.5 CH 99999999999\r\n4.4.4.4 95 8.5 DE 100\r\n1.1.1.1 -33.9 151.2 AU\r\n' > "$W/servers.txt"
printf '8.8.8.8 1 1 JP 5 cod own\n7.7.7.7 2 2 FR 6 cod\n' > "$W/shared.cache"
printf '8.8.8.8\n9.9.9.9\n4.4.4.4\n1.1.1.1\n6.6.6.6\n' > "$W/pending"
run "$W/servers.txt" "$W/shared.cache" "$W/pending"
got="$(sort "$W/r/state/geo.cache" | tr '\n' '|')"
[ "$got" = "1.1.1.1 -33.9 151.2 AU 1797278000|8.8.8.8 1 1 JP 5|9.9.9.9 47.1 8.5 CH 1797278000|" ] \
	&& pass "known locations: the router's kept ones first, then the list's (checked: a damaged line left out, a future or missing time is now)" \
	|| fail "located: $got"
[ "$(sort "$W/r/run/pending" | tr '\n' ' ')" = "4.4.4.4 6.6.6.6 " ] && grep -q "located 3 server address(es) from known locations" "$W/r/run/log" \
	&& pass "the rest still waits for a lookup, and the log says how many were found" || fail "pending: $(cat "$W/r/run/pending") / $(cat "$W/r/run/log")"
[ -z "$(ls "$W/r/run" | grep -v '^pending$\|^pending.at$\|^log$\|^lfawk.lines$')" ] && pass "no files of its own left behind" || fail "left: $(ls "$W/r/run")"

# --- a file that is not a servers list: nothing from it
printf '<html>not it</html>\n9.9.9.9 47.1 8.5 CH 100\n' > "$W/bad.txt"
run "$W/bad.txt" "" "$W/pending"
[ ! -s "$W/r/state/geo.cache" ] && pass "a list without its header line: nothing taken from it" || fail "bad list: $(cat "$W/r/state/geo.cache")"

# --- no kept locations, no list: nothing, quietly
run "" "" "$W/pending"
[ ! -s "$W/r/state/geo.cache" ] && [ "$(wc -l < "$W/r/run/pending")" -eq 5 ] && pass "nothing known: every address waits for a lookup" || fail "none known"

# --- the real list (10000 lines) and a 230 KB kept file: lobbyfence.awk reads only what is asked for
REAL="$REPO/files/usr/share/lobbyfence/servers.txt"
awk 'BEGIN { srand(7) } { }
	END { for (i = 0; i < 3800; i++) printf "%d.%d.%d.%d 50.%d 8.%d DE 1797000000 cod own\n", 11 + i % 200, i % 250, int(i / 250), 1 + i % 253, i % 90, i % 90 }' /dev/null > "$W/big.cache"
{ grep '^[0-9]' "$REAL" | awk 'NR % 200 == 1 { print $1 }' | head -n 50; seq 1 10 | sed 's/^/203.0.113./'; } > "$W/pending.big"
want="$(grep '^[0-9]' "$REAL" | awk 'NR % 200 == 1 { print $1 }' | head -n 50 | sort -u | wc -l)"
s="$(date +%s%N 2>/dev/null)"
run "$REAL" "$W/big.cache" "$W/pending.big"
e="$(date +%s%N 2>/dev/null)"
n="$(awk '{ s += $1 } END { print s + 0 }' "$W/r/run/lfawk.lines")"
[ "$(wc -l < "$W/r/state/geo.cache")" -eq "$want" ] && [ "$n" -lt 400 ] \
	&& pass "the real list: $want of the 60 addresses found, lobbyfence.awk given $n lines to read (not the list's 10000)$(case "$s$e" in *N*|'') ;; *) echo " - $(( (e - s) / 1000000 )) ms here";; esac)" \
	|| fail "real list: found $(wc -l < "$W/r/state/geo.cache") of $want, lobbyfence.awk read $n lines"

# --- the data centres' networks (networks.txt): a new server in one of them is placed by it, after the known locations
printf '# LobbyFence\nlobbyfence-networks 1\n@1 50.11 8.68 DE\n@2 38.9071 -77.0368 US\n8.221 48/21:2\n9.9 0/16:1\n34.11 0/17:2 128/17:1\n34.110 0/16:1\n' > "$W/networks.txt"
printf '34.11.115.145\n34.11.128.1\n34.11.127.255\n8.221.55.9\n8.221.56.1\n8.221.47.255\n9.9.9.9\n34.1.1.1\n2001:db8::34.11\n' > "$W/pending.net"
run "$W/servers.txt" "" "$W/pending.net" "$W/networks.txt"
got="$(sort "$W/r/state/geo.cache" | tr '\n' '|')"
[ "$got" = "34.11.115.145 38.9071 -77.0368 US 1797278000|34.11.127.255 38.9071 -77.0368 US 1797278000|34.11.128.1 50.11 8.68 DE 1797278000|8.221.55.9 38.9071 -77.0368 US 1797278000|9.9.9.9 47.1 8.5 CH 1797278000|" ] \
	&& pass "a new server in a data centre's network is placed by it - one that is known itself keeps its own place" || fail "by network: $got"
[ "$(sort "$W/r/run/pending" | tr '\n' ' ')" = "2001:db8::34.11 34.1.1.1 8.221.47.255 8.221.56.1 " ] && grep -q "located 4 server address(es) by their data centre's network (no lookup)" "$W/r/run/log" \
	&& [ -z "$(ls "$W/r/run" | grep -v '^pending$\|^pending.at$\|^log$\|^lfawk.lines$')" ] \
	&& pass "...the ones next to them still wait for a lookup, the log says how many were found, nothing left behind" || fail "pending: $(cat "$W/r/run/pending") / $(cat "$W/r/run/log") / $(ls "$W/r/run")"
# the real list: servers LobbyFence knows, as if it didn't
{ grep '^[0-9]' "$REAL" | awk 'NR % 120 == 1 { print $1 }' | head -n 100; } > "$W/pending.real"
s="$(date +%s%N 2>/dev/null)"
run "" "" "$W/pending.real" "$REPO/files/usr/share/lobbyfence/networks.txt"
e="$(date +%s%N 2>/dev/null)"
awk 'NR == FNR { la[$1] = $2; lo[$1] = $3; next } ($1 in la) { n++; a = la[$1] - $2; o = lo[$1] - $3; if (a * a > 1.2 || o * o > 2.5) far = far " " $1 } END { print n + 0, "x" far }' "$REAL" "$W/r/state/geo.cache" > "$W/real.got"
read -r n far < "$W/real.got"
[ "$n" -ge 90 ] && [ "$far" = x ] && pass "the real list: $n of 100 known servers placed by their network alone, each where it was located$(case "$s$e" in *N*|'') ;; *) echo " - $(( (e - s) / 1000000 )) ms here";; esac)" || fail "real networks: $n placed, far off: $far"

# --- the export: the same as with the whole list, but lobbyfence.awk reads only the lines about this router's servers
rm -rf "$W/x"; mkdir -p "$W/x/run" "$W/x/state" "$W/x/data/zones" "$W/x/share"
cp "$REPO/files/usr/share/lobbyfence/lobbyfence.awk" "$REAL" "$W/x/share/"
of() { awk -v g="$1" '$1 == "game" { on = ($2 == g); next } on && NF == 5' "$REAL"; }   # a game's lines of the list
{ of cod | head -n 40; of apex | head -n 15; } | awk '{ print $1, 1797000000 }' > "$W/x/state/z1.ips"      # (15 are another game's in the list)
seq 1 25 | sed 's/^/11.1.1./; s/$/ 1797000000/' >> "$W/x/state/z1.ips"
of fortnite | awk 'NR <= 5 { print $1, 1797000000 }' > "$W/x/state/z2.ips"
awk '{ print $1, 50.1, 8.6, "DE", 1797000000 }' "$W/x/state/z1.ips" "$W/x/state/z2.ips" > "$W/x/state/geo.cache"
{ of cod | tail -n 30 | awk '{ print $1, $2, $3, $4, $5, "cod" }'; seq 1 9 | sed 's/^/11.1.2./; s/$/ 1 2 FR 1797000000 cod/'; echo "11.1.2.77 1 2 FR 1797000000 apex own"; } > "$W/x/data/shared.cache"
{
	echo "LF_RUN=$W/x/run; LF_STATE=$W/x/state; G_DATA=$W/x/data; LF_SHARE=$W/x/share; LF_AWK=$W/x/share/lobbyfence.awk; LF_VERSION=1; ZONES='z1 z2'"
	echo 'load_config() { :; }; ensure_dirs() { :; }; config_get() { eval "$1=\"Zone \$2\""; }; zone_server_list() { [ "$1" = z1 ] && Z_LIST=cod || Z_LIST=fortnite; }'
	echo 'lfawk() { local op="$1"; shift; for f in "$@"; do [ -f "$f" ] && wc -l < "$f" >> "$LF_RUN/lfawk.lines"; done; awk -v op="$op" -f "$LF_AWK" "$@"; }'
	sed -n '/^do_export() {/,/^}/p' "$REPO/files/usr/sbin/lobbyfence"
	echo 'do_export'
} > "$W/x/t.sh"
PATH="$W/bin:$PATH" $SH "$W/x/t.sh" | grep -v '^# exported ' > "$W/x/got.txt"
n="$(awk '{ s += $1 } END { print s + 0 }' "$W/x/run/lfawk.lines")"
printf 'cod Zone z1\nfortnite Zone z2\n' > "$W/x/names"; { sed 's/^/cod /' "$W/x/state/z1.ips"; sed 's/^/fortnite /' "$W/x/state/z2.ips"; } > "$W/x/pairs"
PATH="$W/bin:$PATH" awk -v op=export -v when=x -f "$W/x/share/lobbyfence.awk" "$W/x/state/geo.cache" "$W/x/names" "$W/x/pairs" "$W/x/data/shared.cache" "$REAL" \
	| grep -v '^# exported ' > "$W/x/want.txt"
cmp -s "$W/x/got.txt" "$W/x/want.txt" && grep -qx '# builtin cod 70 Zone z1' "$W/x/got.txt" && [ "$(grep -c '^11[.]1[.]1[.]' "$W/x/got.txt")" -eq 25 ] && [ "$(grep -c ' imported$' "$W/x/got.txt")" -eq 9 ] \
	&& pass "the export leaves out exactly what comes with LobbyFence, as when it read the whole list" || fail "export: $(diff "$W/x/got.txt" "$W/x/want.txt" | head -5) $(grep '^# builtin' "$W/x/got.txt")"
[ "$n" -lt 500 ] && [ -z "$(ls "$W/x/run" | grep -v '^lfawk.lines$')" ] \
	&& pass "lobbyfence.awk was given $n lines for it (not the list's $(grep -c '^[0-9]' "$REAL")), nothing left behind" || fail "export read $n lines, left $(ls "$W/x/run")"

# --- a pass that learned servers: how long it took, step by step (diag and the
# reports say - in strict mode a new server waits for its pass)
rm -rf "$W/p"; mkdir -p "$W/p"
{
	echo "LF_RUN=$W/p; G_ENABLED=1"
	echo 'load_config() { :; }; ensure_dirs() { :; }; restore() { :; }; fw_exists() { :; }; have() { return 1; }; lf_phase() { :; }'
	echo 'now() { echo 1797278000; }; fw_check() { :; }; refresh_sets() { :; }; sweep_live() { :; }; write_status() { :; }; maybe_persist() { :; }'
	echo 'is_uint() { case "$1" in ""|*[!0-9]*) return 1;; esac; }'
	echo 'harvest() { HARVEST_NEW="$LEARNED"; }; locate() { sleep 1; }'
	sed -n '/^cs_now() {/,/^}/p; /^do_cycle() {/,/^}/p; /^pass_line() {/,/^}/p; /^cs_s() /p' "$REPO/files/usr/sbin/lobbyfence"
	echo 'LEARNED=0; do_cycle; [ -f "$LF_RUN/pass.last" ] && echo "written without new servers"'
	echo 'LEARNED=1; do_cycle; pass_line'
} > "$W/p/t.sh"
out="$(PATH="$W/bin:$PATH" $SH "$W/p/t.sh" 2>&1)"
case "$out" in
	"the last pass that learned servers: "[1-9]*" s at "*" (checking the rules 0."?", collecting 0."?", locating 1."?", server lists 0."?")")
		pass "a pass that learned servers is timed step by step: $out";;
	*) fail "pass timing: $out";;
esac

echo
[ "$FAILS" -eq 0 ] && echo "ALL LOCATE TESTS PASSED" || { echo "$FAILS FAILED"; exit 1; }
