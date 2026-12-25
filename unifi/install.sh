#!/bin/sh
# LobbyFence installer for UniFi OS gateways (Cloud Gateway Ultra / Max / Fiber,
# Dream Machine family - UniFi OS 4 and newer, over SSH as root)
#
#   sh install.sh            install or update (settings and learned servers are kept)
#   sh install.sh remove     uninstall, keep settings and learned servers in /data
#   sh install.sh purge      uninstall and delete everything, settings included
#   sh install.sh hooks      put the boot service back (after a firmware update)
#
# Run it on the gateway from the unpacked folder, e.g.
#   sh /tmp/lobbyfence-install/unifi/install.sh
# A copy stays in the install folder for uninstalling later:
#   sh /data/lobbyfence/install.sh remove
#
# Where things go: everything in /data/lobbyfence (kept by firmware updates);
# the boot service in /etc/systemd/system and the watchdog in /etc/cron.d,
# which a firmware update can reset - so a small package (lobbyfence-boot) in
# /persistent/dpkg/<debian>/packages, which UniFi OS installs again after an
# update, puts them back.
#
# SPDX-License-Identifier: GPL-3.0-or-later

umask 022

set -u
# (closing the SSH window half way must not leave LobbyFence stopped and half copied)
trap '' HUP
SRC="$(cd "$(dirname "$0")/.." && pwd)"
DATA="${LF_DATA_ROOT:-/data}"
DEST="$DATA/lobbyfence"
RUN=/tmp/lobbyfence
UNIT_DIR="${LF_UNIT_DIR:-/etc/systemd/system}"
UNIT="$UNIT_DIR/lobbyfence.service"
CROND="${LF_CROND:-/etc/cron.d}"
PERSIST="${LF_PERSIST:-/persistent/dpkg}"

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
files/usr/share/lobbyfence/fw-unifi.sh:share/fw-unifi.sh:644
asuswrt-merlin/bin/lf-lagd:bin/lf-lagd:755
freshtomato/functions.sh:share/functions.sh:644
freshtomato/conf.awk:share/conf.awk:644
freshtomato/www/lobbyfence.cgi:share/lobbyfence-cgi.sh:755
unifi/lobbyfence:lobbyfence:755
unifi/www/index.html:www/index.html:644
unifi/www/unifi-link.js:www/unifi-link.js:644
unifi/www/cgi-bin/lobbyfence.cgi:www/cgi-bin/lobbyfence.cgi:755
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
unifi/install.sh:install.sh:755
"

# the Debian release UniFi OS is built on (its packages folder in /persistent)
codename() { . /etc/os-release 2>/dev/null; echo "${VERSION_CODENAME:-}"; }

# the boot service and the watchdog
hooks_write() {
	mkdir -p "$UNIT_DIR" || return 1
	cat > "$UNIT.new" <<EOF
# LobbyFence (written by $DEST/install.sh - changes are overwritten)
[Unit]
Description=LobbyFence (game server filter)
After=network-online.target udapi-server.service
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$DEST/lobbyfence start
ExecStop=$DEST/lobbyfence stop
TimeoutStartSec=180
TimeoutStopSec=90

[Install]
WantedBy=multi-user.target
EOF
	mv "$UNIT.new" "$UNIT" || return 1
	if have systemctl; then
		systemctl daemon-reload >/dev/null 2>&1
		systemctl enable lobbyfence.service >/dev/null 2>&1 || return 1
	fi
	return 0
}

hooks_remove() {
	if have systemctl && [ -f "$UNIT" ]; then
		systemctl disable lobbyfence.service >/dev/null 2>&1
	fi
	rm -f "$UNIT" "$CROND/lobbyfence"
	have systemctl && systemctl daemon-reload >/dev/null 2>&1
	return 0
}

# lobbyfence-boot: installed again by UniFi OS after a firmware update, it
# puts the boot service back (LobbyFence itself stays in /data)
boot_pkg() {
	local c dir v
	c="$(codename)"
	[ -n "$c" ] && [ -d "$PERSIST" ] || { say "note: no $PERSIST here - after a firmware update, run: sh $DEST/install.sh hooks"; return 0; }
	have dpkg-deb || { say "note: no dpkg-deb - after a firmware update, run: sh $DEST/install.sh hooks"; return 0; }
	dir="$PERSIST/$c/packages"
	v=1.0
	rm -rf "$RUN/boot-pkg"; mkdir -p "$RUN/boot-pkg/DEBIAN" "$dir" || return 0
	cat > "$RUN/boot-pkg/DEBIAN/control" <<EOF
Package: lobbyfence-boot
Version: $v
Architecture: all
Maintainer: LobbyFence <noreply@users.noreply.github.com>
Section: net
Priority: optional
Description: starts LobbyFence (installed in $DEST) at boot
 Puts LobbyFence's boot service back after a UniFi OS firmware update.
 LobbyFence itself stays in $DEST; uninstall it with
 sh $DEST/install.sh remove
EOF
	cat > "$RUN/boot-pkg/DEBIAN/postinst" <<EOF
#!/bin/sh
[ -f "$DEST/install.sh" ] && sh "$DEST/install.sh" hooks >/dev/null 2>&1
exit 0
EOF
	chmod 755 "$RUN/boot-pkg/DEBIAN/postinst"
	if dpkg-deb --root-owner-group -b "$RUN/boot-pkg" "$dir/lobbyfence-boot_${v}_all.deb" >/dev/null 2>&1 || \
	   dpkg-deb -b "$RUN/boot-pkg" "$dir/lobbyfence-boot_${v}_all.deb" >/dev/null 2>&1; then
		say "boot package kept in $dir (puts the boot service back after a firmware update)"
	else
		say "note: could not build the boot package - after a firmware update, run: sh $DEST/install.sh hooks"
	fi
	rm -rf "$RUN/boot-pkg"
	return 0
}

boot_pkg_remove() {
	rm -f "$PERSIST"/*/packages/lobbyfence-boot_*.deb
	if have dpkg && dpkg -s lobbyfence-boot >/dev/null 2>&1; then
		dpkg -r lobbyfence-boot >/dev/null 2>&1
	fi
	return 0
}

# Anything of LobbyFence's still running is stopped before its files go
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

# LobbyFence's firewall rules and sets - also when the program that would
# take them out is gone already (an earlier "remove")
fw_leftovers() {
	local cmd t c b n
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
	return 0
}

# the sidebar entry - also when the script that would take it out is gone
sidebar_leftovers() {
	local d="${LF_UNIFI_PORTAL:-/usr/share/unifi-core/app/node_modules/@ubnt/unifi-portal/dist/local}"
	if [ -f "$d/index.html" ] && grep -q 'lobbyfence-link.js' "$d/index.html"; then
		sed 's#<script src="/lobbyfence-link.js" defer data-lobbyfence="sidebar"></script>##' "$d/index.html" > "$d/index.html.lf-new" && \
			chmod 644 "$d/index.html.lf-new" && mv "$d/index.html.lf-new" "$d/index.html"
		rm -f "$d/index.html.lf-new"
	fi
	rm -f "$d/lobbyfence-link.js"
	return 0
}

# (LobbyFence behind UniFi's sign-in: its part of UniFi's web server's configuration)
login_leftovers() {
	local f="${LF_UNIFI_HTTP:-/data/unifi-core/config/http}/shared-runnable-lobbyfence.conf" n="${LF_NGINX:-nginx}"
	[ -f "$f" ] || return 0
	rm -f "$f"
	have "$n" && "$n" -t >/dev/null 2>&1 && { systemctl reload nginx >/dev/null 2>&1 || "$n" -s reload >/dev/null 2>&1; }
	return 0
}

uninstall() {
	if have systemctl && systemctl is-active lobbyfence.service >/dev/null 2>&1; then
		systemctl stop lobbyfence.service >/dev/null 2>&1
	fi
	[ -x "$DEST/lobbyfence" ] && "$DEST/lobbyfence" stop >/dev/null 2>&1
	# (LobbyFence's entry in UniFi's sidebar: the line in UniFi's page and the script)
	[ -x "$DEST/lobbyfence" ] && "$DEST/lobbyfence" sidebar-off >/dev/null 2>&1
	sidebar_leftovers
	login_leftovers
	lf_kill
	fw_leftovers
	hooks_remove
	boot_pkg_remove
	rm -rf "$RUN"
	if [ "$1" = purge ]; then
		rm -rf "$DEST"
		say "removed, including settings and learned servers"
	else
		rm -rf "$DEST/bin" "$DEST/share" "$DEST/www" "$DEST/lobbyfence"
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
	kb="$(df -k "$DATA" 2>/dev/null | tail -n 1 | awk '{ print $(NF - 2) }')"
	if [ -x "$DEST/lobbyfence" ]; then
		die "could not write the new files - is the flash full (${kb:-?} KB free on $DATA)? Nothing was changed: the version you have goes on running. Make room there, or take it out first (sh $DEST/install.sh remove - your settings stay) and install again."
	fi
	rmdir "$DEST/data" "$DEST" 2>/dev/null
	die "could not write the files - is the flash full (${kb:-?} KB free on $DATA)?"
}

case "${1:-install}" in
	remove|uninstall) uninstall keep; exit 0;;
	purge) uninstall purge; exit 0;;
	hooks)
		[ -x "$DEST/lobbyfence" ] || die "LobbyFence is not installed in $DEST"
		hooks_write || die "could not write the boot service"
		have systemctl && systemctl start lobbyfence.service >/dev/null 2>&1
		say "boot service back in place"
		exit 0;;
	install) ;;
	*) die "usage: sh install.sh [remove|purge|hooks]";;
esac

# ---------------------------------------------------------------- checks

[ -f "$SRC/files/usr/sbin/lobbyfence" ] || die "run this from the unpacked LobbyFence folder"
[ "$(id -u 2>/dev/null)" = 0 ] || die "run this as root (UniFi OS's SSH login is root)"
if [ -z "${LF_FORCE:-}" ] && ! { [ -x /usr/bin/ubios-udapi-server ] || [ -d /usr/share/unifi-core ] || [ -f /usr/lib/version ]; }; then
	die "this is not a UniFi OS gateway (OpenWrt: install.sh, FreshTomato: freshtomato/install.sh, Asuswrt-Merlin: asuswrt-merlin/install.sh, DD-WRT: ddwrt/install.sh)"
fi
[ -d "$DATA" ] || die "$DATA is missing - this UniFi OS version keeps its data elsewhere (set LF_DATA_ROOT)"
for t in iptables iptables-restore ipset awk; do
	have "$t" || die "'$t' is missing - this UniFi OS version is not supported"
done
have curl || have wget || die "neither curl nor wget found"
ipset list -n >/dev/null 2>&1 || die "the kernel's ipset support is missing"
case "$(iptables -V 2>/dev/null)" in
	*nf_tables*) say "note: iptables talks to nftables on this version - not tried yet; tell us how it goes (lobbyfence debug)";;
esac
have lighttpd || [ -x /usr/sbin/lighttpd ] || [ -n "${LF_LIGHTTPD:-}" ] || say "note: no lighttpd - the filter works, but there is no web page (set it up over SSH)"

# ---------------------------------------------------------------- install

mkdir -p "$DEST/bin" "$DEST/share" "$DEST/www/lobbyfence" "$DEST/www/cgi-bin" "$DEST/data" || die "cannot write to $DEST"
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
			www/index.html|www/cgi-bin/lobbyfence.cgi) page "$SRC/$src" > "./$dst.new" && page "$SRC/$src" | cmp -s - "./$dst.new";;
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
	if have systemctl && systemctl is-active lobbyfence.service >/dev/null 2>&1; then
		systemctl stop lobbyfence.service >/dev/null 2>&1
	fi
	"$DEST/lobbyfence" stop >/dev/null 2>&1
fi
( cd "$DEST" && echo "$FILES" | while IFS=: read -r src dst mode; do
	[ -z "$dst" ] || mv -f "./$dst.new" "./$dst" || exit 1
done ) || die "the new files could not be put in place"

if [ ! -f "$DEST/lobbyfence.conf" ]; then
	cp "$SRC/freshtomato/lobbyfence.conf" "$DEST/lobbyfence.conf"
	sed -i "s#option data_dir .*#option data_dir '$DEST/data'#" "$DEST/lobbyfence.conf"
fi

hooks_write || say "warning: could not set up the boot service ($UNIT) - start it by hand after a reboot: $DEST/lobbyfence start"
boot_pkg

# (through systemd where the service is in place: it then also stops
# LobbyFence - saving the learned servers - when the gateway shuts down)
if [ -z "${LF_NOSTART:-}" ]; then
	if have systemctl && [ -f "$UNIT" ]; then
		systemctl restart lobbyfence.service >/dev/null 2>&1
	else
		"$DEST/lobbyfence" start >/dev/null 2>&1
	fi || say "warning: start reported a problem - see: $DEST/lobbyfence debug"
fi

sync >/dev/null 2>&1 &
say "installed $(sh "$DEST/bin/lobbyfence-main" version) in $DEST"
if [ -f "${LF_UNIFI_HTTP:-/data/unifi-core/config/http}/shared-runnable-lobbyfence.conf" ]; then
	say "open LobbyFence from UniFi's sidebar (any device signed in to UniFi), or https://<gateway>/proxy/network/lobbyfence/"
	say "without UniFi's sign-in, from a device on the gateway's LAN: $(LF_HOME="$DEST" "$DEST/lobbyfence" url 2>/dev/null)"
else
	say "open LobbyFence from a device on the gateway's LAN: $(LF_HOME="$DEST" "$DEST/lobbyfence" url 2>/dev/null)"
fi
say "(that address holds the page's sign-in token - show it again any time with: $DEST/lobbyfence url)"
