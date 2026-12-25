#!/bin/sh
# A full flash (JFFS) must not cost anybody's files. BusyBox's awk and sed write nothing there and still say
# that it worked: "Always allow" left LobbyFence's settings empty that way (every zone gone), and on
# Asuswrt-Merlin taking LobbyFence's lines out of the user scripts and the add-on settings - which other
# add-ons use as well - would have emptied those. In a private mount namespace, on a small tmpfs.
#   usage: full_flash_test.sh <workdir> <busybox>
# SPDX-License-Identifier: GPL-3.0-or-later
W="$1"; BB="$2"
case "$W" in /*) ;; *) W="$PWD/$W";; esac
if [ -z "${LF_IN_NS:-}" ]; then
	LF_IN_NS=1 exec unshare -m --propagation private sh "$0" "$W" "$BB"
fi
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
FAIL=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAIL=1; }

rm -rf "$W"; mkdir -p "$W/bb" "$W/bin" "$W/flash" "$W/run"
for a in $("$BB" --list); do ln -s "$BB" "$W/bb/$a"; done
for t in iptables iptables-restore ip6tables ipset curl modprobe; do printf '#!/bin/sh\nexit 0\n' > "$W/bin/$t"; done
printf '#!/bin/sh\n[ "$1 $2" = "get jffs2_scripts" ] && echo 1\n[ "$1 $2" = "get http_id" ] && echo TID1\nexit 0\n' > "$W/bin/nvram"
chmod 755 "$W/bin"/*
P="$W/bin:$W/bb"
free() { df -k "$W/flash" | tail -n 1 | awk '{ print $(NF - 2) }'; }
fill() { dd if=/dev/zero of="$W/flash/junk" bs=1024 count=$(( $(free) - $1 )) 2>/dev/null; }      # KB to leave
flash() { mount -t tmpfs -o size="$1" tmpfs "$W/flash" || { echo "FAIL: cannot mount a tmpfs"; exit 1; }; }

# ---- the settings: 150 rules, a name with odd characters
conf() {
	printf "config globals 'globals'\n\toption enabled '1'\n\nconfig zone 'game'\n\toption label 'My \"game\" %%s \\\\ Zoë'\n\tlist device '192.168.1.100'\n"
	i=0; while [ $i -lt 150 ]; do echo "	list block_ip '10.0.$i.0/24'"; i=$((i + 1)); done
}
edit() { # what uci is asked to do
	env -i PATH="$P" LF_SHARE="$REPO/freshtomato" LF_CONF_FILE="$W/flash/lobbyfence.conf" LF_CONF_STAGED="$W/none" \
		"$BB" sh -c '. "$LF_SHARE/functions.sh"; uci "$@"' sh "$@" 2>&1
}
flash 256k; bad=""
for left in 0 4 100; do
	conf > "$W/flash/lobbyfence.conf"; fill $left
	out="$(edit add_list lobbyfence.game.allow_ip=1.2.3.4)"; rc=$?
	n="$(grep -c . "$W/flash/lobbyfence.conf")"
	if [ "$left" = 100 ]; then
		[ "$rc" = 0 ] && [ "$n" = 156 ] && grep -q "list allow_ip '1.2.3.4'" "$W/flash/lobbyfence.conf" && grep -qF "label 'My \"game\" %s \\ Zoë'" "$W/flash/lobbyfence.conf" || bad="$bad [room: rc $rc, $n lines $out]"
	else
		[ "$rc" != 0 ] && conf | cmp -s - "$W/flash/lobbyfence.conf" || bad="$bad [$left KB: rc $rc, $n lines $out]"
	fi
	[ "$(ls "$W/flash" | tr '\n' ' ')" = "junk lobbyfence.conf " ] || bad="$bad [left over: $(ls "$W/flash")]"
	rm -f "$W/flash/junk"
done
[ -z "$bad" ] && pass "settings: a change on a full flash is refused and nothing is lost; with room it is saved" || fail "settings: $bad"

# room on a disk: the data folder can be on a USB one, and the KB free on 4 TB are too many for a 32-bit shell
mkdir -p "$W/df"
room() { # KB in all and free, as df says them; bytes to write; KB to leave
	printf '#!/bin/sh\necho "Filesystem 1024-blocks Used Available Capacity Mounted on"\necho "/dev/sda1 %s 5 %s 1%% /mnt"\n' "$1" "$2" > "$W/df/df"; chmod 755 "$W/df/df"
	env -i PATH="$W/df:$P" "$BB" sh -c "$(sed -n '/^flash_room() {/,/^}/p' "$REPO/files/usr/sbin/lobbyfence")
flash_room /mnt $3 $4 && printf 'fits ' || printf 'full '" 2>&1
}
got="$(room 3907018584 3900000000 5000; room 3907018584 300 5000; room 3907018584 200 5000; room 8192 2100 5000; room 8192 260 5000; room 8192 260 5000 4; room 0 0 5000)"
[ "$got" = "fits fits full fits full fits fits " ] && pass "room for the learned servers: also on a 4 TB disk; the last 256 KB of a small one stay free" || fail "room: $got"

# "Block all": every address in one change, the file written once - and none of it on a full flash
batch() { # stdin: what "uci batch" is asked to do
	env -i PATH="$W/count:$P" LF_SHARE="$REPO/freshtomato" LF_CONF_FILE="$W/flash/lobbyfence.conf" LF_CONF_STAGED="$W/staged.conf" \
		"$BB" sh -c '. "$LF_SHARE/functions.sh"; uci -q batch' 2>&1
}
mkdir -p "$W/count"; printf '#!/bin/sh\necho "$2" >> "%s/writes"\nexec "%s" mv "$@"\n' "$W" "$BB" > "$W/count/mv"; chmod 755 "$W/count/mv"
conf > "$W/flash/lobbyfence.conf"; { conf; echo "	list allow_ip '7.7.7.7'"; } > "$W/staged.conf"
all() { i=0; while [ $i -lt 250 ]; do for ip in "8.8.$i.0/24" "2a01:4f8:$i::1"; do printf 'del_list lobbyfence.game.allow_ip=%s\ndel_list lobbyfence.game.block_ip=%s\nadd_list lobbyfence.game.block_ip=%s\n' "$ip" "$ip" "$ip"; done; i=$((i + 1)); done
	echo "del_list lobbyfence.game.block_ip=10.0.9.0/24"; echo "add_list lobbyfence.game.allow_ip=10.0.9.0/24"; echo "add_list lobbyfence.nozone.allow_ip=6.6.6.6"; echo "add_list other.game.allow_ip=6.6.6.6"; }
out="$(all | batch)"; rc=$?; bad=""
for f in "$W/flash/lobbyfence.conf" "$W/staged.conf"; do
	[ "$(grep -c "list block_ip" "$f")" = 649 ] && [ "$(grep -c "list allow_ip '10.0.9.0/24'" "$f")" = 1 ] && [ "$(grep -c "2a01:4f8:249::1'" "$f")" = 1 ] && ! grep -q "6\.6\.6\.6\|10\.0\.9\.0.*block" "$f" || bad="$bad [$f: $(grep -c "list block_ip" "$f") blocked]"
done
[ "$rc" = 0 ] && [ -z "$bad" ] && grep -q "7\.7\.7\.7" "$W/staged.conf" && ! grep -q "7\.7\.7\.7" "$W/flash/lobbyfence.conf" && [ "$(grep -c "flash/lobbyfence.conf" "$W/writes")" = 1 ] \
	&& pass "settings: 500 addresses blocked at once are one write, in the waiting changes too" || fail "many at once: rc $rc $bad $out $(grep -c . "$W/writes") writes"
# (a power cut: a file that takes the old one's place before its contents are on the flash is empty after it, on UBIFS)
rm -f "$W/writes"; printf '#!/bin/sh\n[ -s "$1" ] && echo "written out: $1" >> "%s/writes"\n' "$W" > "$W/count/fsync"; chmod 755 "$W/count/fsync"
echo "add_list lobbyfence.game.allow_ip=1.2.3.4" | batch
[ "$(sed "s,$W/,," "$W/writes" | tr '\n' ' ')" = "written out: flash/lobbyfence.conf.tmp flash/lobbyfence.conf written out: staged.conf.tmp staged.conf " ] \
	&& pass "settings: written out to the flash before they take the old ones' place" || fail "order: $(cat "$W/writes")"
conf > "$W/flash/lobbyfence.conf"; rm -f "$W/staged.conf"; fill 8; out="$(all | batch)"; rc=$?
[ "$rc" != 0 ] && conf | cmp -s - "$W/flash/lobbyfence.conf" && pass "...and on a full flash none of them" || fail "many at once, full: rc $rc $out"
rm -f "$W/flash/junk" "$W/flash/lobbyfence.conf"

# ---- the page's changes
mkdir -p "$W/flash/lf"; printf '#!/bin/sh\necho "$*" >> "%s/calls"\n' "$W" > "$W/flash/lf/lobbyfence"; chmod 755 "$W/flash/lf/lobbyfence"
mkdir -p "$W/flash/lf/share"; cp "$REPO/freshtomato/conf.awk" "$W/flash/lf/share/"
cgi() { # command, body
	{ printf 'TID1\n%s\n' "$1"; printf '%s' "$2"; } | env -i PATH="${CGIPATH:-$P}" LF_HOME="$W/flash/lf" LF_RUN="$W/run" LF_NVRAM="$W/bin/nvram" "$BB" sh "$REPO/freshtomato/www/lobbyfence.cgi" 2>&1
}
conf > "$W/flash/lf/lobbyfence.conf"
new="$(conf | sed 's/10\.0\.7\.0/10.7.7.0/')"; size="$(printf '%s' "$new" | wc -c | tr -d ' ')"
out="$(cgi "stage $size" "$(printf '%s' "$new" | head -c 900)")"
echo "$out" | grep -q '"error":"the changes did not arrive complete' && [ ! -e "$W/run/staged.conf" ] && pass "page: changes that arrive cut short are refused" || fail "cut short: $out"
out="$(cgi "stage $size" "$new")"
[ "$out" = '{"ok":true,"staged":true}' ] && grep -q 10.7.7.0 "$W/run/staged.conf" && [ "$(grep -c . "$W/run/staged.conf")" = 155 ] && pass "page: complete ones are kept until Save & Apply" || fail "stage: $out"
fill 0; out="$(cgi apply "")"
echo "$out" | grep -q "error.*flash full.*Nothing was changed" && conf | cmp -s - "$W/flash/lf/lobbyfence.conf" && [ -s "$W/run/staged.conf" ] && [ ! -e "$W/calls" ] && [ ! -e "$W/flash/lf/lobbyfence.conf.new" ] \
	&& pass "page: Save & Apply on a full flash says so; the settings stay, and so do the changes" || fail "apply, full: $out $(ls "$W/flash/lf" | tr '\n' ' ')"
rm -f "$W/flash/junk" "$W/writes"; out="$(CGIPATH="$W/count:$P"; cgi apply "")"
grep -q 10.7.7.0 "$W/flash/lf/lobbyfence.conf" && [ ! -e "$W/run/staged.conf" ] && [ "$(cat "$W/calls")" = reload ] && pass "...and goes through once there is room" || fail "apply: $out"
[ "$(sed "s,$W/,," "$W/writes" | tr '\n' ' ')" = "written out: flash/lf/lobbyfence.conf.new flash/lf/lobbyfence.conf " ] && pass "...written out before it takes the old one's place" || fail "apply, order: $(cat "$W/writes")"
out="$(cgi "stage $size" "$new")"
[ "$out" = '{"ok":true,"staged":false}' ] && [ ! -e "$W/run/staged.conf" ] && pass "page: the settings as they are: nothing waits" || fail "same again: $out"
umount "$W/flash"

# ---- Asuswrt-Merlin: other add-ons' lines in the user scripts and the add-on settings
flash 12m; S="$W/flash/scripts"; mkdir -p "$S" "$W/flash/addons"
other() { printf '#!/bin/sh\n# mine\n/jffs/addons/other start & # other add-on\n'; i=0; while [ $i -lt 40 ]; do echo "echo \"line $i of another add-on\" > /dev/null"; i=$((i + 1)); done; }
for h in services-start firewall-start service-event; do other > "$S/$h"; chmod 755 "$S/$h"; done
printf 'other_setting 1\nuidivstats_version 4.0.8\nlobbyfence_cmd abc 1/1 live\nzz_last %%20x\n' > "$W/flash/addons/custom_settings.txt"
inst() { env -i PATH="$P" HOME=/root LF_JFFS="$W/flash" LF_FORCE=1 LF_NOSTART=1 "$BB" sh "$1" $2 2>&1; }
out="$(inst "$REPO/asuswrt-merlin/install.sh")"
D="$W/flash/addons/lobbyfence"; bad=""
for h in services-start firewall-start service-event; do
	[ "$(grep -c "$D/lobbyfence" "$S/$h")" = 1 ] && grep -v "$D/lobbyfence" "$S/$h" | { other | cmp -s - /dev/stdin; } && [ -x "$S/$h" ] || bad="$bad $h"
done
[ -z "$bad" ] && pass "Asuswrt-Merlin: one line of LobbyFence's in each user script, the others' untouched" || fail "hooks in:$bad $out"
fill 0; out="$(inst "$D/install.sh" remove)"; bad=""
for h in services-start firewall-start service-event; do other | cmp -s - "$S/$h" && [ -x "$S/$h" ] || bad="$bad [$h: $(grep -c . "$S/$h") lines]"; done
[ -z "$bad" ] && [ ! -e "$S/services-stop" ] && pass "...uninstalled on a full flash: the user scripts are as they were before LobbyFence" || fail "scripts after the uninstall:$bad $out"
[ "$(cat "$W/flash/addons/custom_settings.txt")" = "$(printf 'other_setting 1\nuidivstats_version 4.0.8\nzz_last %%20x')" ] \
	&& pass "...and so are the other add-ons' settings" || fail "add-on settings: $(cat "$W/flash/addons/custom_settings.txt")"
[ -s "$D/lobbyfence.conf" ] && [ ! -e "$D/bin" ] && pass "...LobbyFence's settings stay, its program is gone" || fail "after the uninstall: $(ls "$D" | tr '\n' ' ')"
umount "$W/flash"
[ "$FAIL" = 0 ] && echo "ALL FULL-FLASH TESTS PASSED"
exit "$FAIL"
