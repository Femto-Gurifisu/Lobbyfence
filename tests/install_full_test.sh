#!/bin/sh
# The installers for FreshTomato, Asuswrt-Merlin, DD-WRT and UniFi OS on a flash with too little room.
# An update changes nothing then, and the version that was there stays complete. (It ended half way
# before: LobbyFence stopped, some of its files new and some old, the flash full to the last byte.)
# A first install leaves nothing behind. With room, both work. In a private mount namespace with a
# small tmpfs for the flash; nothing is started.
#   usage: install_full_test.sh <workdir> <busybox>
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

rm -rf "$W"; mkdir -p "$W/bb" "$W/bin" "$W/flash" "$W/unit" "$W/cron" "$W/old" "$W/ext"
for a in $("$BB" --list); do ln -s "$BB" "$W/bb/$a"; done
# (what the installers only look for)
for t in iptables iptables-restore ip6tables ipset curl modprobe; do printf '#!/bin/sh\nexit 0\n' > "$W/bin/$t"; done
printf '#!/bin/sh\n[ "$1 $2" = "get jffs2_scripts" ] && echo 1\nexit 0\n' > "$W/bin/nvram"
chmod 755 "$W/bin"/*
# the version that is there: this one with another number and other contents
for d in files freshtomato asuswrt-merlin ddwrt unifi luci-app-lobbyfence i18n app-icon; do cp -r "$REPO/$d" "$W/old/"; done
sed -i 's/^LF_VERSION=.*/LF_VERSION="0.0.1"/' "$W/old/files/usr/sbin/lobbyfence"
for f in files/usr/share/lobbyfence/servers.txt files/usr/share/lobbyfence/fw-ipt.sh files/usr/share/lobbyfence/lobbyfence.awk; do echo "# LF-TEST-OLDER" >> "$W/old/$f"; done
echo "/* LF-TEST-OLDER */" >> "$W/old/luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/map.js"

inst() { # source folder
	env -i PATH="$W/bin:$W/bb" HOME=/root LF_JFFS="$W/flash" LF_FORCE=1 LF_NOSTART=1 LF_WWWEXT="$W/ext" LF_NVRAM="$W/bin/nvram" LF_DATA_ROOT="$W/flash" \
		LF_UNIT_DIR="$W/unit" LF_CROND="$W/cron" LF_PERSIST="$W/none" LF_UNIFI_PORTAL="$W/none" LF_UNIFI_HTTP="$W/none" "$BB" sh "$1/$P/install.sh" 2>&1
}
sums() { ( cd "$W/flash" && find . -type f ! -name junk | sort | xargs md5sum ); }
free() { df -k "$W/flash" | tail -n 1 | awk '{ print $(NF - 2) }'; }
version() { sed -n 's/^LF_VERSION="\(.*\)"/\1/p' "$D/bin/lobbyfence-main"; }
stray() { find "$W/flash" -name '*.new' -o -name .room | tr '\n' ' '; }

want="$(sed -n 's/^LF_VERSION="\(.*\)"/\1/p' "$REPO/files/usr/sbin/lobbyfence")"
for P in freshtomato asuswrt-merlin ddwrt unifi; do
	# (UniFi OS is a Debian: a router's small BusyBox lacks what its installer needs)
	[ "$P" != unifi ] || [ -e "$W/bb/id" ] || { echo "SKIP: unifi with this BusyBox"; continue; }
	D="$W/flash/lobbyfence"; [ "$P" = asuswrt-merlin ] && D="$W/flash/addons/lobbyfence"
	mount -t tmpfs -o size=30m tmpfs "$W/flash" || { echo "FAIL: cannot mount a tmpfs"; exit 1; }
	out="$(inst "$W/old")"; [ "$(version)" = 0.0.1 ] || { fail "$P: test setup: $out"; umount "$W/flash"; continue; }
	echo "# mine" >> "$D/lobbyfence.conf"
	sums > "$W/before"
	bad=""
	for left in 60 700 1800; do
		dd if=/dev/zero of="$W/flash/junk" bs=1024 count=$(( $(free) - left )) 2>/dev/null
		out="$(inst "$REPO")"; rc=$?
		sums > "$W/after"
		{ [ "$rc" -ne 0 ] && echo "$out" | grep -q "Nothing was changed: the version you have goes on running" && cmp -s "$W/before" "$W/after" && [ -z "$(stray)" ] && [ "$(free)" = "$left" ]; } || \
			bad="$bad [$left KB: rc $rc, $(stray), $(free) KB, $(diff "$W/before" "$W/after" | head -n 3 | tr '\n' ' ') $out]"
		rm -f "$W/flash/junk"
	done
	[ -z "$bad" ] && pass "$P: an update that does not fit says so and changes nothing" || fail "$P: $bad"
	out="$(inst "$REPO")"; rc=$?
	[ "$rc" -eq 0 ] && [ "$(version)" = "$want" ] && [ -z "$(stray)" ] && grep -q "^# mine" "$D/lobbyfence.conf" && \
		! grep -q "@LFVER@\|@LFHOME@" $(find "$D" -type f ! -name install.sh) && ! grep -rq LF-TEST-OLDER "$D/share" "$D/www" \
		&& pass "$P: ...with room it is updated, and the settings stay" || fail "$P: update: rc $rc $(version) $(stray) $out"
	umount "$W/flash"
	mount -t tmpfs -o size=1200k tmpfs "$W/flash"
	out="$(inst "$REPO")"; rc=$?
	[ "$rc" -ne 0 ] && echo "$out" | grep -q "is the flash full" && [ -z "$(find "$W/flash" -type f)" ] \
		&& pass "$P: a first install that does not fit says so and leaves no file" || fail "$P: first install: rc $rc, $(find "$W/flash" -type f | head -n 5 | tr '\n' ' ') $out"
	umount "$W/flash"
done
[ "$FAIL" = 0 ] && echo "ALL FULL-FLASH INSTALL TESTS PASSED"
exit "$FAIL"
