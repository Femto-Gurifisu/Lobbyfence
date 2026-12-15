#!/bin/sh
# Servers sent to LobbyFence come only from zones whose ports are the game's
# own: a zone on a listed game that watches every server port (1024-65535 -
# Battlefield's, PUBG's, THE FINALS' wide presets) finds other programs'
# servers too (voice chat, launchers), so its finds are exported as
# <game>_allports and never sent - like a zone on Any game. Also: a device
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

lf() { env PATH="$PATH" LF_FW=unifi LF_SHARE="$W/share" LF_FUNCTIONS="$W/share/functions.sh" LF_CONF_FILE="$W/lobbyfence.conf" \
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
