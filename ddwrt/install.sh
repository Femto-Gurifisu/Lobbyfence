#!/bin/sh
# LobbyFence installer for DD-WRT (Broadcom ARM routers such as the Netgear R7000, JFFS)
#
#   sh install.sh            install or update (settings and learned servers are kept)
#   sh install.sh remove     uninstall, keep settings and learned servers on JFFS
#   sh install.sh purge      uninstall and delete everything, settings included
#
# Run it on the router from the unpacked folder, e.g.
#   sh /tmp/lobbyfence-install/ddwrt/install.sh
# A copy stays in the install folder for uninstalling later:
#   sh /jffs/lobbyfence/install.sh remove
#
# SPDX-License-Identifier: GPL-3.0-or-later

# what LobbyFence writes is not writable by every program on the router:
# some firmware (Asus) runs scripts with umask 0
umask 022

set -u
# (closing the SSH window half way must not leave LobbyFence stopped and half copied)
trap '' HUP
SRC="$(cd "$(dirname "$0")/.." && pwd)"
JFFS="${LF_JFFS:-/jffs}"
DEST="$JFFS/lobbyfence"
HOOKS="$JFFS/etc/config"
RUN=/tmp/lobbyfence
NVRAM="${LF_NVRAM:-nvram}"
MYPAGE="$DEST/mypage.sh"

have() { type "$1" >/dev/null 2>&1; }
say() { echo "lobbyfence: $*"; }
die() { echo "lobbyfence: ERROR: $*" >&2; exit 1; }

# file in the package : place under $DEST : mode
FILES="
files/usr/sbin/lobbyfence:bin/lobbyfence-main:755
files/usr/share/lobbyfence/update.sh:share/update.sh:644
files/usr/share/lobbyfence/release.awk:share/release.awk:644
files/usr/share/lobbyfence/lobbyfence.awk:share/lobbyfence.awk:644
files/usr/share/lobbyfence/servers.txt:share/servers.txt:644
files/usr/share/lobbyfence/networks.txt:share/networks.txt:644
files/usr/share/lobbyfence/server-networks.txt:share/server-networks.txt:644
files/usr/share/lobbyfence/share-games.txt:share/share-games.txt:644
files/usr/share/lobbyfence/fw-ipt.sh:share/fw-ipt.sh:644
files/usr/share/lobbyfence/fw-ddwrt.sh:share/fw-ddwrt.sh:644
asuswrt-merlin/bin/lf-lagd:bin/lf-lagd:755
ddwrt/bin/lf-netem:bin/lf-netem:755
freshtomato/functions.sh:share/functions.sh:644
freshtomato/conf.awk:share/conf.awk:644
freshtomato/www/lobbyfence.cgi:share/lobbyfence-cgi.sh:755
ddwrt/lobbyfence:lobbyfence:755
ddwrt/mypage.sh:mypage.sh:755
ddwrt/www/index.html:www/index.html:644
ddwrt/www/cgi-bin/lobbyfence.cgi:www/cgi-bin/lobbyfence.cgi:755
ddwrt/www/lobbyfence/manifest.json:www/lobbyfence/manifest.json:644
freshtomato/www/lobbyfence/lf-shim.js:www/lobbyfence/lf-shim.js:644
freshtomato/www/lobbyfence/settings.js:www/lobbyfence/settings.js:644
freshtomato/www/lobbyfence/lf-app.js:www/lobbyfence/lf-app.js:644
freshtomato/www/lobbyfence/lf-i18n.js:www/lobbyfence/lf-i18n.js:644
i18n/de.json:www/lobbyfence/i18n-de.json:644
i18n/es.json:www/lobbyfence/i18n-es.json:644
i18n/fr.json:www/lobbyfence/i18n-fr.json:644
i18n/it.json:www/lobbyfence/i18n-it.json:644
i18n/ja.json:www/lobbyfence/i18n-ja.json:644
i18n/ko.json:www/lobbyfence/i18n-ko.json:644
i18n/pt-br.json:www/lobbyfence/i18n-pt-br.json:644
i18n/ru.json:www/lobbyfence/i18n-ru.json:644
i18n/tr.json:www/lobbyfence/i18n-tr.json:644
i18n/zh-cn.json:www/lobbyfence/i18n-zh-cn.json:644
i18n/zh-tw.json:www/lobbyfence/i18n-zh-tw.json:644
app-icon/icon-192.png:www/lobbyfence/icon-192.png:644
app-icon/icon-512.png:www/lobbyfence/icon-512.png:644
app-icon/icon-maskable-512.png:www/lobbyfence/icon-maskable-512.png:644
app-icon/apple-touch-icon.png:www/lobbyfence/apple-touch-icon.png:644
app-icon/favicon-32.png:www/lobbyfence/favicon-32.png:644
luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/map.js:www/lobbyfence/map.js:644
ddwrt/install.sh:install.sh:755
"

# Status > My Page: DD-WRT runs the scripts listed in nvram mypage_scripts
mypage_add() {
	local l
	l="$($NVRAM get mypage_scripts 2>/dev/null)"
	case " $l " in *" $MYPAGE "*) return 0;; esac
	$NVRAM set mypage_scripts="$(echo "$l $MYPAGE" | sed 's/^ *//')" && $NVRAM commit >/dev/null 2>&1
}
mypage_remove() {
	local l n
	l="$($NVRAM get mypage_scripts 2>/dev/null)"
	case " $l " in *" $MYPAGE "*) ;; *) return 0;; esac
	n="$(echo " $l " | sed "s# $MYPAGE # #g; s/^ *//; s/ *\$//")"
	if [ -n "$n" ]; then $NVRAM set mypage_scripts="$n"; else $NVRAM unset mypage_scripts; fi
	$NVRAM commit >/dev/null 2>&1
}
# which My Page entry is ours (DD-WRT's menu opens the first one)
mypage_url() {
	local i=0 s
	for s in $($NVRAM get mypage_scripts 2>/dev/null); do
		i=$((i + 1))
		[ "$s" = "$MYPAGE" ] && { [ "$i" = 1 ] && echo "MyPage.asp" || echo "MyPage.asp?$i"; return; }
	done
	echo "MyPage.asp"
}

hooks_remove() {
	rm -f "$HOOKS/lobbyfence.startup" "$HOOKS/lobbyfence.firewall" "$HOOKS/K90lobbyfence"
}

# Anything of LobbyFence's still running is stopped before its files go - a
# start or firewall hook waiting for its turn would otherwise put the filter
# back after the uninstall (until the next reboot).
lf_kill() {
	local d c n=0 left
	while :; do
		left=""
		for d in /proc/[0-9]*; do
			[ "${d#/proc/}" = "$$" ] && continue
			c="$(tr '\000' ' ' < "$d/cmdline" 2>/dev/null)"
			case "$c" in
				*"$DEST/bin/"*|*"$DEST/share/"*|*"$DEST/lobbyfence "*|*"$DEST/lobbyfence") left="$left ${d#/proc/}";;
			esac
		done
		[ -n "$left" ] || return 0
		# shellcheck disable=SC2086
		if [ "$n" -lt 10 ]; then kill $left 2>/dev/null; else kill -9 $left 2>/dev/null; fi
		[ "$n" -ge 12 ] && return 0
		n=$((n + 1))
		sleep 1
	done
}

# LobbyFence's firewall rules, sets and lag queues - also when the program
# that would take them out is gone already (an earlier "remove")
fw_leftovers() {
	local cmd t c b n d
	for cmd in iptables ip6tables; do
		have "$cmd" || continue
		for t in filter mangle; do
			for c in $($cmd -t "$t" -S 2>/dev/null | awk '$1 == "-N" && $2 ~ /^LF_/ { print $2 }'); do
				for b in PREROUTING INPUT FORWARD OUTPUT POSTROUTING; do
					while $cmd -t "$t" -D "$b" -j "$c" 2>/dev/null; do :; done
				done
				$cmd -t "$t" -F "$c" 2>/dev/null
			done
			for c in $($cmd -t "$t" -S 2>/dev/null | awk '$1 == "-N" && $2 ~ /^LF_/ { print $2 }'); do
				$cmd -t "$t" -X "$c" 2>/dev/null
			done
		done
	done
	if have ipset; then
		for n in $(ipset list -n 2>/dev/null | grep '^lf_'); do ipset destroy "$n" 2>/dev/null; done
	fi
	if have tc; then
		for d in /sys/class/net/*; do
			d="${d##*/}"
			tc qdisc show dev "$d" 2>/dev/null | grep -q '^qdisc prio 7a: root' && tc qdisc del dev "$d" root 2>/dev/null
		done
	fi
	return 0
}

uninstall() {
	[ -x "$DEST/lobbyfence" ] && "$DEST/lobbyfence" stop >/dev/null 2>&1
	lf_kill
	fw_leftovers
	hooks_remove
	mypage_remove
	rm -f /tmp/cron.d/lobbyfence
	rm -rf "$RUN"
	if [ "$1" = purge ]; then
		rm -rf "$DEST"
		say "removed, including settings and learned servers"
	else
		rm -rf "$DEST/bin" "$DEST/share" "$DEST/www" "$DEST/lobbyfence" "$DEST/mypage.sh"
		say "removed - settings and learned servers are still in $DEST (sh $DEST/install.sh purge deletes them)"
	fi
}

# The new files could not all be written: away with them. A version that was
# there goes on running as it is. (All of it from inside LobbyFence's own folder.)
no_room() {
	local kb
	(
		cd "$DEST" || exit 1
		rm -rf ./.room
		echo "$FILES" | while IFS=: read -r src dst mode; do [ -z "$dst" ] || rm -f "./$dst.new"; done
		[ -x ./lobbyfence ] || rm -rf ./bin ./share ./www
	)
	kb="$(df -k "$JFFS" 2>/dev/null | tail -n 1 | awk '{ print $(NF - 2) }')"
	if [ -x "$DEST/lobbyfence" ]; then
		die "could not write the new files - is the flash full (${kb:-?} KB free on $JFFS)? Nothing was changed: the version you have goes on running. Make room there, or take it out first (sh $DEST/install.sh remove - your settings stay) and install again."
	fi
	rmdir "$DEST/data" "$DEST" 2>/dev/null
	die "could not write the files - is the flash full (${kb:-?} KB free on $JFFS)?"
}

case "${1:-install}" in
	remove|uninstall) uninstall keep; exit 0;;
	purge) uninstall purge; exit 0;;
	install) ;;
	*) die "usage: sh install.sh [remove|purge]";;
esac

# ---------------------------------------------------------------- checks

[ -f "$SRC/files/usr/sbin/lobbyfence" ] || die "run this from the unpacked LobbyFence folder"
[ -n "$($NVRAM get DD_BOARD 2>/dev/null)" ] || [ -n "${LF_FORCE:-}" ] || \
	die "this is not DD-WRT (FreshTomato: freshtomato/install.sh, Asuswrt-Merlin: asuswrt-merlin/install.sh, OpenWrt: install.sh)"
if ! grep -q " $JFFS " /proc/mounts 2>/dev/null && [ -z "${LF_FORCE:-}" ]; then
	die "JFFS is not mounted. Turn it on under Administration > Management > JFFS2 Support (Enable, Clean JFFS2 once, Apply Settings), reboot, then run this again."
fi
for t in iptables iptables-restore ipset awk; do
	have "$t" || die "'$t' is missing - this DD-WRT build is not supported (use a recent build for your router)"
done
have curl || have wget || die "neither curl nor wget found"
if ! ipset list -n >/dev/null 2>&1; then
	die "the kernel's ipset support is missing - use a newer DD-WRT build"
fi
have lighttpd || [ -n "${LF_LIGHTTPD:-}" ] || say "note: this build has no lighttpd - the filter works, but there is no web page (set it up over SSH)"
have tc || [ -x /usr/sbin/tc ] || [ -n "${LF_TC:-}" ] || say "note: no tc - the lag simulator is not available"

# ---------------------------------------------------------------- install

mkdir -p "$DEST/bin" "$DEST/share" "$DEST/www/lobbyfence" "$DEST/www/cgi-bin" "$DEST/data" "$HOOKS" || die "cannot write to $DEST"
# (an earlier install where scripts ran with umask 0 left folders every program
# could put files into - the ones the router runs as root among them)
chmod -R go-w "$DEST" 2>/dev/null

# Every new file is written next to the old one first, and compared. Only when all
# of them are there do they take the old ones' places: with a full flash nothing
# changes then, and the version that was there goes on running. (An update ended
# half way before: the filter off, some files new and some old.)
# The page's addresses get a new version number, so browsers fetch the new files; and
# where LobbyFence lives goes into the scripts the web servers run (they get no environment).
v="$(date +%s)"
(
	cd "$DEST" || exit 1
	page() { sed "s/@LFVER@/$v/g; s#@LFHOME@#$DEST#g" "$1"; }
	echo "$FILES" | while IFS=: read -r src dst mode; do
		[ -n "$src" ] || continue
		[ -f "$SRC/$src" ] || { echo "missing $src" >&2; exit 1; }
		case "$dst" in
			www/index.html|mypage.sh|www/cgi-bin/lobbyfence.cgi) page "$SRC/$src" > "./$dst.new" && page "$SRC/$src" | cmp -s - "./$dst.new";;
			*) cp "$SRC/$src" "./$dst.new" && cmp -s "$SRC/$src" "./$dst.new";;
		esac && chmod "$mode" "./$dst.new" || exit 1
	done || exit 1
	# (a little room has to be left: for putting them in place, and for the settings)
	dd if=/dev/urandom bs=1024 count=64 2>/dev/null > ./.room || exit 1
	rm -f ./.room
	# (onto the flash for good before they take the old files' places: a power cut would leave empty ones otherwise)
	sync
) || no_room

# a running copy saves its learned servers and steps aside
if [ -x "$DEST/lobbyfence" ]; then
	say "updating - stopping the running copy"
	"$DEST/lobbyfence" stop >/dev/null 2>&1
fi
( cd "$DEST" && echo "$FILES" | while IFS=: read -r src dst mode; do
	[ -z "$dst" ] || mv -f "./$dst.new" "./$dst" || exit 1
done ) || die "the new files could not be put in place"

if [ ! -f "$DEST/lobbyfence.conf" ]; then
	cp "$SRC/freshtomato/lobbyfence.conf" "$DEST/lobbyfence.conf"
	sed -i "s#option data_dir .*#option data_dir '$DEST/data'#" "$DEST/lobbyfence.conf"
fi

# DD-WRT runs /jffs/etc/config/*.startup at boot, *.firewall after every
# firewall rebuild and K<nn>* before shutting down (and waits for each)
cat > "$HOOKS/lobbyfence.startup" <<EOF
#!/bin/sh
# LobbyFence: start at boot
[ -x "$DEST/lobbyfence" ] && "$DEST/lobbyfence" start </dev/null >/dev/null 2>&1 &
EOF
cat > "$HOOKS/lobbyfence.firewall" <<EOF
#!/bin/sh
# LobbyFence: put the filter rules back after DD-WRT rebuilt its firewall
[ -x "$DEST/lobbyfence" ] && "$DEST/lobbyfence" fwhook
EOF
cat > "$HOOKS/K90lobbyfence" <<EOF
#!/bin/sh
# LobbyFence: save the learned servers before shutting down
[ -x "$DEST/lobbyfence" ] && "$DEST/lobbyfence" stop </dev/null >/dev/null 2>&1
EOF
chmod 755 "$HOOKS/lobbyfence.startup" "$HOOKS/lobbyfence.firewall" "$HOOKS/K90lobbyfence"

mypage_add || say "warning: could not add LobbyFence to Status > My Page"

[ -n "${LF_NOSTART:-}" ] || "$DEST/lobbyfence" start >/dev/null 2>&1 || say "warning: start reported a problem - see Status > Syslog"

sync >/dev/null 2>&1 &
say "installed $(sh "$DEST/bin/lobbyfence-main" version) in $DEST"
say "open the router's page, then Status > My Page ($(mypage_url)) - it takes you to LobbyFence"
