#!/bin/sh
# How long a lookup takes on a router without curl (a standard OpenWrt has
# uclient-fetch, others wget): the answer is used the moment it is in. It used
# to be looked for once a second: "Test API" showed a second too much - at
# times on a new BusyBox, whose own "sleep" wakes up when a child ends, and
# always on an older one - and every new server was located a second later.
# Also: an answer that never ends is still cut after 30 seconds, a signal
# while waiting loses nothing, and nothing is left running.
#   usage: lookup_time_test.sh <workdir> <busybox>
W="$1"; BB="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
rm -rf "$W"; mkdir -p "$W/share" "$W/run" "$W/data" "$W/bin" "$W/bb"
W="$(cd "$W" && pwd)"
for a in $("$BB" --list); do ln -s "$BB" "$W/bb/$a"; done
rm -f "$W/bb/logger" "$W/bb/curl" "$W/bb/wget"
printf '#!/bin/sh\n:\n' > "$W/bin/logger"
SLEEP="$(command -v sleep)"      # (the system's: takes parts of a second)
ANSWER='[{"query":"8.8.8.8","status":"success","lat":39.03,"lon":-77.5,"countryCode":"US"}]'
# stand-ins for the downloader: one answers after $W/delay seconds, one never stops answering
cat > "$W/answer" <<EOF
#!/bin/sh
echo "\$0 \$*" >> "$W/asked"
"$SLEEP" "\$(cat "$W/delay")"
echo '$ANSWER'
EOF
cat > "$W/drip" <<EOF
#!/bin/sh
while echo '['; do "$SLEEP" 0.5; done
EOF
chmod +x "$W/bin/logger" "$W/answer" "$W/drip"
cp "$REPO/files/usr/share/lobbyfence/lobbyfence.awk" "$REPO/freshtomato/functions.sh" "$REPO/freshtomato/conf.awk" "$W/share/"
cat > "$W/share/fw-stub.sh" <<EOF
LF_ZONE_MAXLEN=16
fw_exists() { return 0; }
fw_build() { :; }; fw_commit() { :; }; fw_post_apply() { :; }; fw_remove() { :; }; fw_check() { :; }
fw_zone_servers() { :; }; fw_zone_mip() { :; }; fw_load_sets() { :; }; fw_override() { :; }
fw_seen() { :; }; fw_now() { :; }; fw_open_left() { echo 0; }; counters_load() { COUNTERS=""; }
fw_status_json() { printf '"platform":"stub",'; }
EOF
printf "config globals 'globals'\n\toption enabled '1'\n\toption data_dir '%s'\n" "$W/data" > "$W/lobbyfence.conf"
FAIL=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAIL=1; }
lf() { env -i PATH="$W/bin:$W/bb" LF_SHARE="$W/share" LF_FW=stub LF_FUNCTIONS="$W/share/functions.sh" LF_CONF_FILE="$W/lobbyfence.conf" \
	LF_RUN="$W/run" LF_DATA_DEFAULT="$W/data" "$BB" sh "$REPO/files/usr/sbin/lobbyfence" "$@"; }
# <seconds the service takes> <tests>: "<ms> <ms> ..."
show_ms() {
	local i=0
	echo "$1" > "$W/delay"
	while [ "$i" -lt "$2" ]; do
		i=$((i + 1)); rm -f "$W/run/geo.calls"
		lf apitest | sed -n 's/.*"ok":true.*"ms":\([0-9]*\).*/\1/p'
	done | tr '\n' ' '
}
within() { # <list> <how many> <from> <to>
	echo "$1" | awk -v n="$2" -v a="$3" -v b="$4" '{ for (i = 1; i <= NF; i++) if ($i < a || $i > b) bad = 1 } END { exit (NF != n || bad) }'
}

ln -sf "$W/answer" "$W/bin/uclient-fetch"
t="$(show_ms 0.06 20)"
within "$t" 20 50 700 && pass "uclient-fetch, an answer after 60 ms: 20 tests, none a second too long ($t ms)" || fail "uclient-fetch, 60 ms: $t"
t="$(show_ms 0.4 10)"
within "$t" 10 390 990 && pass "...after 400 ms: that is what Test API shows ($t ms)" || fail "uclient-fetch, 400 ms: $t"
rm -f "$W/bin/uclient-fetch"; ln -sf "$W/answer" "$W/bin/wget"; : > "$W/asked"
t="$(show_ms 0.06 10)"
within "$t" 10 50 700 && grep -q 'wget' "$W/asked" && pass "wget (no uclient-fetch): the same ($t ms)" || fail "wget: $t"

# http_post alone, in a shell that catches a signal while it waits
sed -n '/^http_post() {/,/^}/p' "$REPO/files/usr/sbin/lobbyfence" > "$W/http_post.sh"
grep -q '^http_post() {' "$W/http_post.sh" || fail "http_post not found"
cat > "$W/sig.sh" <<EOF
have() { command -v "\$1" >/dev/null 2>&1; }
LF_RUN="$W/run"
trap 'echo caught >> "$W/caught"' USR1
. "$W/http_post.sh"
echo \$\$ > "$W/sig.pid"
http_post http://127.0.0.1/ '[]' "$W/hdr" > "$W/sig.out"
echo "done \$?" >> "$W/sig.out"
EOF
: > "$W/caught"; echo 1 > "$W/delay"
env -i PATH="$W/bin:$W/bb" "$BB" sh "$W/sig.sh" & P=$!
"$SLEEP" 0.4; kill -USR1 "$(cat "$W/sig.pid")"; "$SLEEP" 0.2; kill -USR1 "$(cat "$W/sig.pid")"
wait $P
[ "$(grep -c caught "$W/caught")" = 2 ] && grep -q countryCode "$W/sig.out" && grep -q '^done 0' "$W/sig.out" \
	&& pass "signals while it waits for the answer: caught, and the answer is not lost" || fail "signal: $(cat "$W/caught" "$W/sig.out" | tr '\n' ' ')"

# an answer that never ends: cut after 30 seconds (and nothing keeps running)
ln -sf "$W/drip" "$W/bin/wget"
t0="$(date +%s)"
env -i PATH="$W/bin:$W/bb" "$BB" sh "$W/sig.sh"
t=$(($(date +%s) - t0))
[ "$t" -ge 28 ] && [ "$t" -le 36 ] && pass "an answer that never ends is cut after 30 seconds ($t s)" || fail "never-ending answer: $t s"
"$SLEEP" 1.6
left="$(ps -eo pid,args 2>/dev/null | grep -e "lf-guard" -e "$W/drip" -e "$W/bin/wget" | grep -v grep)"
[ -z "$left" ] && pass "nothing left running afterwards" || fail "left running: $left"
ls "$W/run"/http.* >/dev/null 2>&1 && fail "a file left in RAM" || pass "no file left in RAM"

# the routers know the learning loop by its command line: the helper must not look like one
grep -q "lobbyfence.* daemon" "$W/http_post.sh" && fail "the helper looks like the learning loop" || pass "the helper is not taken for the learning loop"
[ "$FAIL" = 0 ] && echo "ALL LOOKUP TIME TESTS PASSED" || echo "SOME LOOKUP TIME TESTS FAILED"
exit $FAIL
