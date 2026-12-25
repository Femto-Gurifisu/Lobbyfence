#!/bin/sh
# A game's own services in its zones' Always allow (Call of Duty's matchmaking,
# Demonware): a zone made before the map page put it there gets it once, on the
# first apply after the update - and keeps it off once it is taken off the list.
# The same for what a game could get around its zone with (Marvel Rivals: over TCP,
# and through its accelerator). A zone switched to another game: its ports seen start
# again.
# A zone that has it already is left as it is, another game's zone gets none, a
# deleted zone's note goes. Also how long an apply took, step by step (diag).
# The router script runs on the given BusyBox, with FreshTomato's settings file
# (the same on Asus, DD-WRT and UniFi) and a stand-in firewall backend.
#   usage: game_allow_unit.sh <workdir> [busybox]
W="$1"; BB="${2:-busybox}"
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
rm -rf "$W"; mkdir -p "$W/share" "$W/run" "$W/data" "$W/bin" "$W/bb"
BB="$(command -v "$BB")" || { echo "FAIL: no busybox"; exit 1; }
for a in $("$BB" --list); do ln -s "$BB" "$W/bb/$a"; done
rm -f "$W/bb/logger" "$W/bb/logread"
printf '#!/bin/sh\nexit 0\n' > "$W/bin/logger"; chmod +x "$W/bin/logger"
cp "$REPO/files/usr/share/lobbyfence/lobbyfence.awk" "$REPO/files/usr/share/lobbyfence/servers.txt" \
	"$REPO/files/usr/share/lobbyfence/share-games.txt" "$REPO/files/usr/share/lobbyfence/server-networks.txt" \
	"$REPO/freshtomato/functions.sh" "$REPO/freshtomato/conf.awk" "$W/share/"
cat > "$W/share/fw-stub.sh" <<EOF
LF_ZONE_MAXLEN=16
FW_SETS="$W/run/sets.txt"
fw_exists() { return 0; }
fw_build() { :; }; fw_commit() { :; }; fw_post_apply() { :; }; fw_remove() { :; }; fw_check() { :; }
fw_zone_servers() { :; }; fw_zone_mip() { :; }; fw_load_sets() { :; }; fw_override() { :; }
fw_seen() { :; }
fw_now() { :; }; fw_open_left() { echo 0; }; counters_load() { COUNTERS=""; }
fw_status_json() { printf '"platform":"stub",'; }
EOF
cat > "$W/lobbyfence.conf" <<EOF
config globals 'globals'
	option enabled '1'
	option data_dir '$W/data'

config zone 'cod_old'
	option enabled '1'
	option label 'Call of Duty series'
	option game 'cod'
	list device '192.168.1.100'
	list port '3074-3079'
	list allow_ip '185.34.107.128'

config zone 'cod_new'
	option enabled '1'
	option label 'Call of Duty (made on the page)'
	option game 'cod'
	list device '192.168.1.101'
	list port '3074-3079'
	list allow_ip '185.34.106.0/23'

config zone 'mr_old'
	option enabled '1'
	option label 'Marvel Rivals'
	option game 'marvelrivals'
	option proto 'udp'
	list device '192.168.1.103'
	list remote_port '1024-65535'
	list block_ip '9.9.9.9'

config zone 'fn'
	option enabled '1'
	option label 'Fortnite'
	option game 'fortnite'
	list device '192.168.1.102'
	list remote_port '9000-9199'
EOF
FAIL=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAIL=1; }
lf() { env -i PATH="$W/bin:$W/bb" LF_SHARE="$W/share" LF_FW=stub LF_FUNCTIONS="$W/share/functions.sh" LF_CONF_FILE="$W/lobbyfence.conf" \
	LF_RUN="$W/run" LF_DATA_DEFAULT="$W/data" "$BB" sh "$REPO/files/usr/sbin/lobbyfence" "$@"; }
allows() { # zone -> its Always allow entries, one line
	awk -v z="$1" '$1 == "config" { on = ($3 == "\047" z "\047") } on && $1 == "list" && $2 == "allow_ip" { gsub("\047", "", $3); printf "%s%s", s, $3; s = " " } END { print "" }' "$W/lobbyfence.conf"
}

# --- the first apply after the update
lf apply > "$W/apply1.out" 2>&1 || fail "apply: $(cat "$W/apply1.out")"
[ "$(allows cod_old)" = "185.34.107.128 185.34.106.0/23" ] \
	&& pass "an older Call of Duty zone: Demonware (185.34.106.0/23) added to its Always allow, its own entry kept" || fail "cod_old: $(allows cod_old)"
grep -q "zone cod_old: its game's own matchmaking service is always allowed now - added to the zone's Always allow: 185.34.106.0/23" "$W/run/log" \
	&& pass "...and it says so in the log" || fail "log: $(cat "$W/run/log")"
[ "$(allows cod_new)" = "185.34.106.0/23" ] && ! grep -q "zone cod_new: its game" "$W/run/log" \
	&& pass "a zone made on the page (it has it already): left as it is, nothing logged" || fail "cod_new: $(allows cod_new)"
[ -z "$(allows fn)" ] && [ ! -f "$W/data/zones/fn.allowed" ] && pass "another game's zone: nothing added" || fail "fn: $(allows fn)"
opts() { # zone option -> its entries, one line
	awk -v z="$1" -v o="$2" '$1 == "config" { on = ($3 == "\047" z "\047") } on && $1 == "list" && $2 == o { gsub("\047", "", $3); printf "%s%s", s, $3; s = " " } END { print "" }' "$W/lobbyfence.conf"
}
relays() { awk -v z="$1" '$1 == "config" { on = ($3 == "\047" z "\047") } on && $1 == "option" && $2 == "block_relays" { gsub("\047", "", $3); print $3 }' "$W/lobbyfence.conf"; }
[ "$(opts mr_old block_ip) / $(opts mr_old tcp_port) / $(allows mr_old) / $(relays mr_old)" = "9.9.9.9 / 7700-7799 8800-8899 /  / 1" ] \
	&& pass "an older Marvel Rivals zone: filtered over TCP too, relays always blocked, its own entry kept" || fail "mr_old: $(opts mr_old block_ip) / $(opts mr_old tcp_port) / $(allows mr_old) / $(relays mr_old)"
grep -q "zone mr_old: its game could get around it - added to its settings: filter server ports 7700-7799 over TCP too, filter server ports 8800-8899 over TCP too, always block the relays it could reach a blocked server through" "$W/run/log" \
	&& pass "...and it says so in the log" || fail "log: $(grep mr_old "$W/run/log")"
[ -z "$(opts fn tcp_port)$(relays fn)$(opts cod_old tcp_port)$(relays cod_old)" ] || fail "extras in another game's zone"
[ "$(cat "$W/data/zones/cod_old.allowed" 2>/dev/null)" = "185.34.106.0/23" ] && [ "$(cat "$W/data/zones/cod_new.allowed" 2>/dev/null)" = "185.34.106.0/23" ] \
	&& pass "noted as done for both Call of Duty zones" || fail "notes: $(cat "$W/data/zones/"*.allowed 2>&1)"
python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
z = {x['id']: x for x in d['zones']}
assert '185.34.106.0/23' in z['cod_old']['allow'] and '185.34.107.128' in z['cod_old']['allow'], z['cod_old']['allow']
" "$W/run/status.json" && pass "in effect at once: the status the page reads lists it" || fail "status: $(head -c 400 "$W/run/status.json")"

# --- applied again: nothing more
lf apply > /dev/null 2>&1
[ "$(allows cod_old)" = "185.34.107.128 185.34.106.0/23" ] && [ "$(grep -c "its game's own matchmaking" "$W/run/log")" = 1 ] \
	&& pass "applied again: added once only" || fail "second apply: $(allows cod_old) / $(grep -c "its game's own" "$W/run/log")"

# --- taken off the list by the player: stays off
lf unlist cod_old 185.34.106.0/23 > "$W/unlist.out" 2>&1
[ "$(allows cod_old)" = "185.34.107.128" ] || fail "unlist: $(allows cod_old) $(cat "$W/unlist.out")"
lf apply > /dev/null 2>&1
[ "$(allows cod_old)" = "185.34.107.128" ] && pass "taken off the list: not put back on the next apply" || fail "put back: $(allows cod_old)"

sed -i "/list tcp_port '7700-7799'/d; /option block_relays '1'/d" "$W/lobbyfence.conf"
lf apply > /dev/null 2>&1
[ "$(relays mr_old) / $(opts mr_old tcp_port)" = " / 8800-8899" ] && pass "Marvel Rivals' as well: taken out by the player, not put back" || fail "put back: $(relays mr_old) / $(opts mr_old tcp_port)"

# --- a zone switched to another game: the old game's ports are not the new one's
printf 'udp/44998 1 900 100 200 5 900\n' > "$W/run/state/fn.ports"; cp "$W/run/state/fn.ports" "$W/run/state/fn.ps.ports"
lf persist > /dev/null 2>&1
[ -s "$W/data/zones/fn.ports" ] || fail "ports not saved"
lf apply > /dev/null 2>&1
[ -s "$W/run/state/fn.ports" ] && pass "the ports seen stay while the game does" || fail "ports gone without a change"
sed -i "s/option game 'fortnite'/option game 'apex'/" "$W/lobbyfence.conf"
lf apply > /dev/null 2>&1
[ -z "$(ls "$W/run/state/"fn*.ports "$W/data/zones/"fn*.ports 2>/dev/null)" ] && grep -q "zone fn: game changed from fortnite to apex .* learns apex's servers and ports anew" "$W/run/log" \
	&& pass "another game: the ports seen start again" || fail "ports kept: $(ls "$W/run/state/" "$W/data/zones/") $(grep 'game changed' "$W/run/log")"

# --- how long the apply took, step by step
read -r t a w b c d e < "$W/run/apply.last"
case "$t $a $w $b $c $d $e" in *[!0-9\ ]*|*"  "*) fail "apply.last: $(cat "$W/run/apply.last")";; *)
	[ "$a" -ge "$((w + b + c + d + e - 5))" ] && pass "an apply's time is noted: total, waiting for its turn, rules, server lists, loading, lag" || fail "apply.last sums: $(cat "$W/run/apply.last")";;
esac
lf diag > "$W/diag.out" 2>&1
grep -q "^  the last time settings were applied (Save & Apply, lag simulator): [0-9]*\.[0-9] s at [0-9:]* (waiting for its turn [0-9.]*, the rules [0-9.]*, server lists [0-9.]*, loading them [0-9.]*, lag simulator and the rest [0-9.]*)$" "$W/diag.out" \
	&& pass "diag shows it under the learning loop" || fail "diag: $(grep -n "applied\|learning" "$W/diag.out")"

# --- a deleted zone: its note goes
awk '$1 == "config" { skip = ($3 == "\047cod_new\047") } !skip' "$W/lobbyfence.conf" > "$W/conf.new" && mv "$W/conf.new" "$W/lobbyfence.conf"
lf apply > /dev/null 2>&1
[ ! -f "$W/data/zones/cod_new.allowed" ] && [ -f "$W/data/zones/cod_old.allowed" ] \
	&& pass "a deleted zone's note goes (also one that never learned a server)" || fail "notes left: $(ls "$W/data/zones")"

[ "$FAIL" = 0 ] && echo "ALL GAME ALLOW TESTS PASSED" || echo "SOME GAME ALLOW TESTS FAILED"
exit "$FAIL"
