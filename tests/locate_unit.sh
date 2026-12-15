#!/bin/sh
# Locating new servers from known locations (no lookup): the router's kept
# locations first, then the list LobbyFence comes with - checked line by line
# like an import, but only the lines of the addresses being located (checking
# all 10000 lines of the list on every pass that learned a server took 5-6 s on
# an Asus router, while those servers waited, blocked in strict mode). Also the
# pass's own timing, step by step. The real locate step and pass of the router
# script, run by the given shell with its awk.
#   usage: locate_unit.sh <workdir> [busybox]
W="$1"; BB="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"; REPO="$HERE/.."
FAILS=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAILS=$((FAILS + 1)); }
[ -n "$W" ] || { echo "usage: $0 <workdir> [busybox]"; exit 2; }
rm -rf "$W"; mkdir -p "$W/bin"
if [ -n "$BB" ]; then
	for t in awk sed sort cat mv rm wc tr date; do ln -s "$BB" "$W/bin/$t"; done
	SH="$BB sh"
else
	SH=sh
fi

# one locate step: <servers list> <kept locations> <addresses waiting> -> geo.cache, pending, lfawk.lines
run() {
	rm -rf "$W/r"; mkdir -p "$W/r/run" "$W/r/state" "$W/r/data" "$W/r/share"
	cp "$REPO/files/usr/share/lobbyfence/lobbyfence.awk" "$W/r/share/"
	[ -n "$1" ] && cp "$1" "$W/r/share/servers.txt"
	[ -n "$2" ] && cp "$2" "$W/r/data/shared.cache"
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
