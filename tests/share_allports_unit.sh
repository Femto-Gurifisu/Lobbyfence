#!/bin/sh
# Servers sent to LobbyFence come only from zones whose ports are the game's
# own: a zone on a listed game that watches every server port (1024-65535 -
# Battlefield's, PUBG's, THE FINALS' wide presets) finds other programs'
# servers too (voice chat, launchers), so its finds are exported as
# <game>_allports and never sent - like a zone on Any game. So are the ones a
# zone that blocks relays only saw on other ports than its own. Also: a device
# type with every port of its own, a zone with only device ports, and the
# ports check itself. The real router script (dash, mawk / any awk).
#   usage: share_allports_unit.sh <workdir> [shell]
W="$1"; SH="${2:-sh}"
HERE="$(cd "$(dirname "$0")" && pwd)"; REPO="$HERE/.."
FAILS=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAILS=$((FAILS + 1)); }
rm -rf "$W"; mkdir -p "$W/share" "$W/run/state" "$W/data/zones"
for f in lobbyfence.awk server-networks.txt share-games.txt fw-ipt.sh fw-unifi.sh; do ln -s "$REPO/files/usr/share/lobbyfence/$f" "$W/share/$f"; done
ln -s "$REPO/freshtomato/functions.sh" "$W/share/functions.sh"; ln -s "$REPO/freshtomato/conf.awk" "$W/share/conf.awk"
: > "$W/share/servers.txt"            # (none built in: every found server counts as new)

cat > "$W/lobbyfence.conf" <<EOF
config globals 'globals'
	option enabled '1'
	option data_dir '$W/data'

config zone 'bf_all'
	option enabled '1'
	option label 'BF wide'
	option game 'battlefield'
	list remote_port '1024-65535'

config zone 'bf_own'
	option enabled '1'
	option label 'BF narrowed'
	option game 'battlefield'
	list remote_port '25200-25300'

config zone 'cod'
	option enabled '1'
	option label 'CoD'
	option game 'cod'
	list port '3074-3079'

config zone 'cod_ps_all'
	option enabled '1'
	option label 'CoD PS wide'
	option game 'cod'
	list port '3074-3079'
	list remote_port_ps '1024-40000'
	list remote_port_ps '40000-65535'
EOF
# each zone found one server (Vultr's network: a data-centre address)
now="$(date +%s)"
i=1
for z in bf_all bf_own cod cod_ps_all; do
	echo "45.76.10.$i $now" > "$W/run/state/$z.ips"
	echo "45.76.10.$i 40.71 -74.01 US $now" >> "$W/run/state/geo.cache"
	i=$((i + 1))
done
touch "$W/run/state/.restored"

backend=unifi
lf() { env PATH="$PATH" LF_FW="$backend" LF_SHARE="$W/share" LF_FUNCTIONS="$W/share/functions.sh" LF_CONF_FILE="$W/lobbyfence.conf" \
	LF_RUN="$W/run" LF_DATA_DEFAULT="$W/data" LF_HOME="$W" LF_LAGD=/nonexistent $SH "$REPO/files/usr/sbin/lobbyfence" "$@"; }

lf export > "$W/export.txt" 2>"$W/err"
sec() { awk -v g="$1" '$1 == "game" { on = ($2 == g); next } on && $1 ~ /^[0-9]/ { print $1 }' "$W/export.txt"; }
[ "$(sec battlefield_allports)" = 45.76.10.1 ] && [ "$(sec battlefield)" = 45.76.10.2 ] \
	&& pass "export: the every-port Battlefield zone's finds under battlefield_allports, the narrowed zone's under battlefield" \
	|| fail "export battlefield: $(cat "$W/export.txt" "$W/err")"
[ "$(sec cod)" = 45.76.10.3 ] && [ "$(sec cod_allports)" = 45.76.10.4 ] \
	&& pass "export: a zone whose PlayStation ports cover every port (two ranges) is every-port too; its own ports alone are not" \
	|| fail "export cod: $(cat "$W/export.txt")"

lf share-servers preview > "$W/preview.txt" 2>>"$W/err"
grep -q "45.76.10.2" "$W/preview.txt" && grep -q "45.76.10.3" "$W/preview.txt" \
	&& ! grep -q "45.76.10.1" "$W/preview.txt" && ! grep -q "45.76.10.4" "$W/preview.txt" && ! grep -q "_allports" "$W/preview.txt" \
	&& pass "share-servers: the narrowed zones' servers go, the every-port zones' never" || fail "preview: $(cat "$W/preview.txt" "$W/err")"

# Use a stand-in firewall for commands that refresh the router's sets.
backend=stub
cat > "$W/share/fw-stub.sh" <<EOF
LF_ZONE_MAXLEN=16
FW_SETS="$W/run/sets.txt"
fw_exists() { return 0; }
fw_build() { :; }; fw_commit() { :; }; fw_post_apply() { :; }
fw_zone_servers() { :; }; fw_zone_mip() { :; }; fw_load_sets() { :; }; fw_check() { :; }
fw_seen() { cat "$W/seen.\$1" 2>/dev/null; }; fw_own() { cat "$W/own.\$1" 2>/dev/null; }
fw_now() { :; }; fw_open_left() { echo 0; }; counters_load() { COUNTERS=""; }
fw_status_json() { printf '"platform":"stub",'; }
EOF
lf apply > "$W/apply.out" 2>&1 || fail "apply: $(cat "$W/apply.out")"
lf remove-servers battlefield > "$W/remove.out" 2>&1 && lf export > "$W/export.txt" 2>>"$W/err"
[ -z "$(sec battlefield)" ] && [ "$(sec battlefield_allports)" = 45.76.10.1 ] \
	&& pass "removing a game's list leaves its every-port list alone" || fail "removed the wrong list: $(cat "$W/export.txt")"
lf remove-servers cod_allports 45.76.10.4 >> "$W/remove.out" 2>&1 && lf export > "$W/export.txt" 2>>"$W/err"
[ -z "$(sec cod_allports)" ] && [ "$(sec cod)" = 45.76.10.3 ] \
	&& pass "a selection in the every-port list is removed from that list" || fail "every-port selection: $(cat "$W/export.txt")"

# A deleted zone or a change of game moves the old list to the kept servers.
# Its finds still belong to the same list and still must not be shared.
echo "45.76.10.5 $now" > "$W/run/state/cod_ps_all.ips"
echo "45.76.10.5 40.71 -74.01 US $now" >> "$W/run/state/geo.cache"
awk '$1 == "config" { skip = ($3 == "\047bf_all\047"); change = ($3 == "\047cod_ps_all\047") }
     change && $2 == "game" { sub(/cod/, "apex") } !skip' "$W/lobbyfence.conf" > "$W/next.conf"
mv "$W/next.conf" "$W/lobbyfence.conf"
lf apply >> "$W/apply.out" 2>&1 && lf export > "$W/export.txt" 2>>"$W/err"
[ "$(sec battlefield_allports)" = 45.76.10.1 ] && [ "$(sec cod_allports)" = 45.76.10.5 ] \
	&& pass "delete or change game: the kept finds stay under their every-port ids" || fail "kept lists: $(cat "$W/export.txt")"
lf share-servers preview > "$W/preview.txt" 2>>"$W/err"
grep -q '45.76.10.3' "$W/preview.txt" && ! grep -Eq '45[.]76[.]10[.][15] ' "$W/preview.txt" \
	&& pass "a kept every-port list stays out of sharing" || fail "kept preview: $(cat "$W/preview.txt")"

# A zone that blocks relays looks at every high port as well: what its devices used on the zone's own
# ports is the game's, the rest is kept apart.
sed "s/^config zone 'bf_own'/&\\n\\toption block_relays '1'/" "$W/lobbyfence.conf" > "$W/relays.conf"
grep -q block_relays "$W/relays.conf" || fail "test setup: no zone that blocks relays"
cp "$W/lobbyfence.conf" "$W/norelays.conf"; cp "$W/relays.conf" "$W/lobbyfence.conf"
for i in 7 8 9 11; do echo "45.76.10.$i 40.71 -74.01 US $now" >> "$W/run/state/geo.cache"; done
echo "45.76.10.7 $now" > "$W/run/state/bf_own.ips"; rm -f "$W/run/bf_own.merged"
printf '45.76.10.8\n45.76.10.9\n45.76.10.11\n' > "$W/seen.bf_own"; echo 45.76.10.8 > "$W/own.bf_own"
marks() { awk '{ printf "%s%s ", $1, ($3 != "" ? ":" $3 : "") }' "$W/run/state/bf_own.ips"; }
sent() { lf share-servers preview 2>>"$W/err" | grep -o '^45[.]76[.]10[.][0-9]*' | sort -u | tr '\n' ' '; }
lf cycle > "$W/cycle.out" 2>&1 || fail "cycle: $(cat "$W/cycle.out")"
[ "$(marks)" = "45.76.10.7 45.76.10.8 45.76.10.9:any 45.76.10.11:any " ] \
	&& pass "a zone that blocks relays: what it saw on other ports than its own is marked, what it knew before is not" || fail "marks: $(marks) $(cat "$W/cycle.out")"
lf export > "$W/export.txt" 2>>"$W/err"
sec battlefield | grep -qx 45.76.10.7 && sec battlefield | grep -qx 45.76.10.8 && ! sec battlefield | grep -Eq '45.76.10.(9|11)$' \
	&& sec battlefield_allports | grep -qx 45.76.10.9 && sec battlefield_allports | grep -qx 45.76.10.11 && ! sec battlefield_allports | grep -Eq '45.76.10.[78]$' \
	&& pass "...the marked ones are in a list of their own" || fail "relays, export: $(cat "$W/export.txt")"
[ "$(sent)" = "45.76.10.3 45.76.10.7 45.76.10.8 " ] && pass "...and never sent; the others go" || fail "relays, sent: $(sent)"
rm -f "$W/run/bf_own.merged"; echo 45.76.10.9 > "$W/own.bf_own"; echo 45.76.10.9 > "$W/seen.bf_own"; lf cycle > "$W/cycle.out" 2>&1
[ "$(marks)" = "45.76.10.7 45.76.10.8 45.76.10.9 45.76.10.11:any " ] && [ "$(sent)" = "45.76.10.3 45.76.10.7 45.76.10.8 45.76.10.9 " ] \
	&& pass "...one the game uses on the zone's own ports later on is the game's then" || fail "confirmed: $(marks) / $(sent)"
lf debug 2>/dev/null | grep -q '^zone bf_own: 4 server address(es) learned (1 not seen on its own ports yet: never sent), ' && pass "...the report says how many are not" \
	|| fail "report: $(lf debug 2>/dev/null | grep '^zone bf_own')"
cp "$W/run/state/bf_own.ips" "$W/four.ips"
# (a removed server's location goes as well)
four() { cp "$W/four.ips" "$W/run/state/bf_own.ips"; for i in 7 8 9 11; do echo "45.76.10.$i 40.71 -74.01 US $now" >> "$W/run/state/geo.cache"; done; }
lf remove-servers battlefield 45.76.10.7 45.76.10.11 > "$W/remove.out" 2>&1; a="$(marks)"
lf remove-servers battlefield_allports 45.76.10.11 45.76.10.8 >> "$W/remove.out" 2>&1; b="$(marks)"
four; lf remove-servers battlefield >> "$W/remove.out" 2>&1; c="$(marks)"
four; lf remove-servers battlefield_allports >> "$W/remove.out" 2>&1; d="$(marks)"
[ "$a|$b|$c|$d" = "45.76.10.8 45.76.10.9 45.76.10.11:any |45.76.10.8 45.76.10.9 |45.76.10.11:any |45.76.10.7 45.76.10.8 45.76.10.9 " ] \
	&& pass "removing servers, or a list: only from that list" || fail "removed: $a|$b|$c|$d"
four
cp "$W/norelays.conf" "$W/lobbyfence.conf"
[ "$(sent)" = "45.76.10.3 45.76.10.7 45.76.10.8 45.76.10.9 " ] && pass "relays no longer blocked: the marks stay" || fail "relays off: $(sent)"
# (the zone gone, its finds are kept - in the same two lists)
awk '$1 == "config" { skip = ($3 == "\047bf_own\047") } !skip' "$W/norelays.conf" > "$W/lobbyfence.conf"
lf apply >> "$W/apply.out" 2>&1; lf export > "$W/export.txt" 2>>"$W/err"
[ "$(sec battlefield | sort -t. -k4n | tr '\n' ' ')" = "45.76.10.7 45.76.10.8 45.76.10.9 " ] && sec battlefield_allports | grep -qx 45.76.10.11 && [ "$(sent)" = "45.76.10.3 45.76.10.7 45.76.10.8 45.76.10.9 " ] \
	&& pass "the zone deleted: its finds are kept in the same two lists" || fail "kept: $(cat "$W/export.txt")"
lf remove-servers battlefield > /dev/null 2>&1; lf remove-servers battlefield_allports > /dev/null 2>&1
cp "$W/norelays.conf" "$W/lobbyfence.conf"
rm -f "$W/run/state/bf_own.ips" "$W/seen.bf_own" "$W/own.bf_own"

# Narrowing ports leaves the game and its learned servers in place.
echo "45.76.10.6 $now" > "$W/run/state/cod_ps_all.ips"
echo "45.76.10.6 40.71 -74.01 US $now" >> "$W/run/state/geo.cache"
sed '/remote_port_ps/d' "$W/lobbyfence.conf" > "$W/next.conf"
mv "$W/next.conf" "$W/lobbyfence.conf"
lf apply >> "$W/apply.out" 2>&1 && lf export > "$W/export.txt" 2>>"$W/err"
[ "$(cut -d' ' -f1 "$W/run/state/cod_ps_all.ips")" = 45.76.10.6 ] && [ ! -f "$W/data/zones/cod_ps_all.allports" ] && [ ! -f "$W/data/zones/bf_all.allports" ] \
	&& pass "narrowing ports keeps the zone's servers and clears the every-port note" || fail "narrowed: $(cat "$W/export.txt")"
[ -z "$(sec apex)" ] && [ "$(sec apex_allports)" = 45.76.10.6 ] && ! lf share-servers preview | grep -q '45.76.10.6' \
	&& pass "...they were found on any port: not sent" || fail "narrowed, sent: $(cat "$W/export.txt")"
echo 45.76.10.6 > "$W/seen.cod_ps_all"; rm -f "$W/run/cod_ps_all.merged"; lf cycle > "$W/cycle.out" 2>&1; lf export > "$W/export.txt" 2>>"$W/err"
[ "$(sec apex)" = 45.76.10.6 ] && [ -z "$(sec apex_allports)" ] && lf share-servers preview | grep -q '45.76.10.6' \
	&& pass "...until the game uses them on its own ports" || fail "seen again: $(cat "$W/export.txt" "$W/cycle.out")"
rm -f "$W/seen.cod_ps_all"

# the ports check on its own (as the router script has it)
sed -n '/^ports_cover_all()/,/^}/p' "$REPO/files/usr/sbin/lobbyfence" > "$W/pca.sh"
r=""
for a in "1024-65535" "1-65535" "1024-40000 40001-65535" "1024-40000,40000-65535" "100-2000 1500-65535"; do
	$SH -c ". '$W/pca.sh'; ports_cover_all $a" || r="$r [$a: not all]"
done
for a in "3074-3079" "12000-64000" "49152-65535" "1025-65535" "1024-65534" "3478-3479 5060 5062 6250 12000-64000" "x-y"; do
	$SH -c ". '$W/pca.sh'; ports_cover_all $a" && r="$r [$a: all]"
done
[ -z "$r" ] && pass "every port means 1024-65535 covered, in any pieces; the games' own wide ranges (Overwatch's, Roblox's) are not every port" || fail "ports_cover_all:$r"

[ "$FAILS" = 0 ] && echo "ALL ALL-PORTS SHARING TESTS PASSED" || { echo "$FAILS FAILED"; exit 1; }
