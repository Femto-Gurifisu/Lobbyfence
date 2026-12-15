#!/bin/sh
# The nft ruleset with an older nft (OpenWrt 21.02 - GL.iNet's firmware 4.x has
# nft 0.9.6): there, a file that replaces the table can't fill the new table's
# sets after its block ("No such file or directory" at the set's name - what a
# GL-MT6000 on GL.iNet's firmware did on every pass). The real ruleset writer
# and loader, with the real nft of this system in a network namespace of its
# own, and a stand-in for nft 0.9.6 that refuses those files the way it does.
#   usage: nft_old_unit.sh <workdir> <busybox>
# SPDX-License-Identifier: GPL-3.0-or-later
W="$1"; BB="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
case "$W" in /*) ;; *) W="$PWD/$W";; esac
command -v nft >/dev/null 2>&1 || { echo "SKIP: no nft on this system"; exit 0; }
unshare -rn nft list ruleset >/dev/null 2>&1 || { echo "SKIP: can't use nft in a network namespace here"; exit 0; }
rm -rf "$W"; mkdir -p "$W/run" "$W/bin"
REAL_NFT="$(command -v nft)"

# nft 0.9.6 as far as this goes: says so, and refuses a file that removes the
# table and then fills sets after the table's block; the rest goes to the real nft
cat > "$W/bin/nft096" <<EOF
#!/bin/sh
case "\$1" in --version|-v) echo "nftables v0.9.6 (Capital Idea #2)"; exit 0;; esac
if [ "\$1" = -f ] && grep -q '^delete table ' "\$2" && grep -q -E '^(add element|flush set) ' "\$2"; then
	n="\$(grep -n -E '^(add element|flush set) ' "\$2" | head -n 1 | cut -d: -f1)"
	echo "\$2:\$n:29-42: Error: No such file or directory" >&2
	exit 1
fi
exec "$REAL_NFT" "\$@"
EOF
chmod 755 "$W/bin/nft096"

# the script that runs inside the namespace: the main script's helpers, a zone
# with a MAC device and an allowed server, two learned servers
{
	echo "LF_RUN='$W/run'; LF_TABLE=lobbyfence; LF_AWK='$REPO/files/usr/share/lobbyfence/lobbyfence.awk'"
	echo "G_INTERVAL=20; LF_NOW_TIMEOUT=15; G_PRIORITY=-5; G_LOG=0; G_LAG_DEV=''; ZONES_ON=game"
	echo "log() { echo \"\$*\" >> '$W/log'; }"
	for f in have lfawk num_fix group_tag zone_group port_set addr_list mac_list; do
		awk -v f="$f" '$0 ~ "^" f "\\(\\) *\\{" { on = 1 } on { print } on && /^}/ { on = 0 } on && /\}$/ && $0 ~ "^" f "\\(" { on = 0 }' "$REPO/files/usr/sbin/lobbyfence"
	done
	cat <<'EOF'
zone_load() { Z_ID=game; Z_PROTO=udp; Z_MDEV="aa:bb:cc:dd:ee:01"; Z_LPORT=""; Z_RPORT=3074; Z_PORT=""; Z_GROUPS=""
	Z_BURST=0; Z_STRICT=1; Z_MODE=enforce; Z_LAG=0; Z_ALLOW="203.0.113.7"; Z_BLOCK=""; Z_HAS_REGION=1; }
EOF
	echo ". '$REPO/files/usr/share/lobbyfence/fw-nft.sh'"
	cat <<'EOF'
# what the learning loop keeps in the zone's server sets
printf 'flush set inet lobbyfence z_game_in4\nflush set inet lobbyfence z_game_out4\nadd element inet lobbyfence z_game_in4 { 45.10.0.1 }\nadd element inet lobbyfence z_game_out4 { 80.20.0.1 }\n' > "$FW_SETS"
fw_build && fw_commit; echo "rc=$?"
for s in mac in4 out4 fa4; do echo "$s: $(nft list set inet lobbyfence z_game_$s 2>&1 | tr -d '\n\t' | sed 's/.*elements = { *//; s/ *}.*//')"; done
echo "chain: $(nft list chain inet lobbyfence forward 2>/dev/null | grep -c '@z_game_mac')"
echo "left: $(ls "$LF_RUN" | grep -c 'ruleset.nft.')"
EOF
} > "$W/inside.sh"

FAIL=0
ok() { echo "PASS: $*"; }
no() { echo "FAIL: $*"; FAIL=1; }
run() { # nft, NFT_OLD (empty: as nft says), runs
	( cd "$W" && unshare -rn sh -c "
		for i in \$(seq 1 $3); do NFT='$1' NFT_OLD='$2' '$BB' sh '$W/inside.sh'; done" ) 2>&1
}
want() { # output
	echo "$1" | grep -q '^rc=0$' && echo "$1" | grep -q '^mac: aa:bb:cc:dd:ee:01$' && echo "$1" | grep -q '^in4: 45.10.0.1$' \
		&& echo "$1" | grep -q '^out4: 80.20.0.1$' && echo "$1" | grep -q '^fa4: 203.0.113.7$' && echo "$1" | grep -q '^chain: [1-9]'
}

# the old way, with nft 0.9.6: refused, as on the GL-MT6000
o="$(run "$W/bin/nft096" 0 1)"
echo "$o" | grep -q '^rc=1$' && grep -q 'nft rejected .*No such file or directory' "$W/log" \
	&& ok "one file with nft 0.9.6: refused (\"No such file or directory\", as on GL.iNet's firmware)" || no "the stand-in didn't refuse: $o"

# nft 0.9.6: the table, then its sets' contents
: > "$W/log"
o="$(run "$W/bin/nft096" "" 1)"
want "$o" && echo "$o" | grep -q '^left: 0$' && [ ! -s "$W/log" ] \
	&& ok "nft 0.9.6 (told by its version): the table, then its sets' contents - device, learned and allowed servers all in, nothing left over" \
	|| no "nft 0.9.6: $o / $(cat "$W/log")"

# again, over a table that is there already (an apply after the first)
o="$(run "$W/bin/nft096" "" 2 | tail -n 7)"
want "$o" && ok "nft 0.9.6, applied again over its own table: still all in" || no "nft 0.9.6 again: $o"

# this system's nft (1.x): one file, as before
: > "$W/log"
o="$(run nft "" 1)"
want "$o" && [ ! -s "$W/log" ] && ok "nft $("$REAL_NFT" --version | awk '{ print $2 }'): one file, all in" || no "nft 1.x: $o / $(cat "$W/log")"

# "Active now" with a kernel that keeps no counters in sets (Linux 5.4 - GL.iNet's
# firmware 4.x lists the "now" set's elements without packets): each server's
# packets come from the connection list then. Without them the map took a
# server the game was playing on for one that only pings now and then, and
# dropped it from "Active now" a few seconds after the page opened.
cat > "$W/bin/nftnc" <<EOF
#!/bin/sh
# (a kernel without counters in sets: nothing about them in what nft lists)
case " \$* " in *" list "*) "$REAL_NFT" "\$@" | sed -e 's/ counter packets [0-9]* bytes [0-9]*//g' -e '/^[[:space:]]*counter$/d'; exit;; esac
exec "$REAL_NFT" "\$@"
EOF
chmod 755 "$W/bin/nftnc"
printf 'ipv4     2 udp      17 29 src=192.168.1.23 dst=45.10.0.1 sport=50000 dport=3074 packets=120 bytes=9000 src=45.10.0.1 dst=203.0.113.1 sport=3074 dport=50000 packets=100 bytes=8000 [ASSURED] mark=0 zone=0 use=2\n' > "$W/ct"
{
	sed -n '1,/^\. /p' "$W/inside.sh"
	for f in ct_file ct_sift ct_sent; do
		awk -v f="$f" '$0 ~ "^" f "\\(\\) *\\{" { on = 1 } on { print } on && /^}/ { on = 0 }' "$REPO/files/usr/sbin/lobbyfence"
	done
	cat <<EOF
LF_CONNTRACK='$W/ct'
printf 'flush set inet lobbyfence z_game_in4\nadd element inet lobbyfence z_game_in4 { 45.10.0.1 }\n' > "\$FW_SETS"
NFT=nft fw_build && NFT=nft fw_commit || echo "rules not loaded"
echo 192.168.1.23 > "\$LF_RUN/game.dev"
zone_load
nft add element inet lobbyfence z_game_now4 { 45.10.0.1 }
echo "counters: \$(NFT=nft fw_now game)"
echo "none: \$(NFT='$W/bin/nftnc' fw_now game)"
echo "left: \$(ls "\$LF_RUN" | grep -c 'now')"
EOF
} > "$W/inside_now.sh"
o="$( ( cd "$W" && unshare -rn "$BB" sh "$W/inside_now.sh" ) 2>&1 )"
echo "$o" | grep -q '^counters: 45\.10\.0\.1 [0-9]* 0$' && echo "$o" | grep -q '^none: 45\.10\.0\.1 [0-9]* 120$' && echo "$o" | grep -q '^left: 0$' \
	&& ok "active servers' packets: the set's counters - and a kernel without them, the connection list's (not 0, which read as idle)" \
	|| no "active servers' packets: $o"

[ "$FAIL" = 0 ] && echo "ALL OLD NFT TESTS PASSED" || exit 1
