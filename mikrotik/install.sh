#!/bin/sh
# LobbyFence for RouterOS (MikroTik) - puts LobbyFence's files into its container
#
# Not the way to install LobbyFence on a MikroTik: that is lobbyfence.rsc, a script for
# RouterOS that makes the container (see mikrotik/README.md). This one runs
#   * in the container, when LobbyFence updates itself from its page: the new files
#     take the old ones' places, the settings and learned servers stay;
#   * when the container's image is made (LF_ROOT: the folder that becomes it).
#
# SPDX-License-Identifier: GPL-3.0-or-later

umask 022

set -u
trap '' HUP
SRC="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${LF_ROOT:-}"
DEST="$ROOT/lobbyfence"

have() { type "$1" >/dev/null 2>&1; }
say() { echo "lobbyfence: $*"; }
die() { echo "lobbyfence: ERROR: $*" >&2; exit 1; }

# file in the package : place under /lobbyfence : mode
FILES="
files/usr/sbin/lobbyfence:bin/lobbyfence-main:755
files/usr/share/lobbyfence/update.sh:share/update.sh:644
files/usr/share/lobbyfence/release.awk:share/release.awk:644
files/usr/share/lobbyfence/lobbyfence.awk:share/lobbyfence.awk:644
files/usr/share/lobbyfence/servers.txt:share/servers.txt:644
files/usr/share/lobbyfence/networks.txt:share/networks.txt:644
files/usr/share/lobbyfence/server-networks.txt:share/server-networks.txt:644
files/usr/share/lobbyfence/share-games.txt:share/share-games.txt:644
files/usr/share/lobbyfence/fw-ros.sh:share/fw-ros.sh:644
freshtomato/functions.sh:share/functions.sh:644
freshtomato/conf.awk:share/conf.awk:644
freshtomato/www/lobbyfence.cgi:share/lobbyfence-cgi.sh:755
freshtomato/lobbyfence.conf:lobbyfence.conf.default:644
mikrotik/lobbyfence:lobbyfence:755
mikrotik/init:init:755
mikrotik/www/index.html:www/index.html:644
mikrotik/www/cgi-bin/lobbyfence.cgi:www/cgi-bin/lobbyfence.cgi:755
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
"

# (lf-ros, the link to RouterOS: one for each kind of processor)
case "${LF_ARCH:-$(uname -m)}" in
	aarch64|arm64) ARCH=arm64;;
	x86_64|amd64) ARCH=amd64;;
	arm*) ARCH=arm;;
	*) die "no LobbyFence for this kind of processor ($(uname -m))";;
esac
[ -f "$SRC/files/usr/sbin/lobbyfence" ] || die "run this from the unpacked LobbyFence folder"
[ -n "$ROOT" ] || { [ -x "$DEST/lobbyfence" ] && [ -f "$DEST/share/fw-ros.sh" ]; } || die "this is LobbyFence's container's own installer - on a MikroTik, LobbyFence is installed with lobbyfence.rsc (see mikrotik/README.md)"
have lf-ros || [ -f "$SRC/mikrotik/bin/lf-ros-$ARCH" ] || die "lf-ros is missing for this kind of processor ($ARCH)"

mkdir -p "$DEST/bin" "$DEST/share" "$DEST/www/lobbyfence" "$DEST/www/cgi-bin" || die "cannot write to $DEST"

# Every new file is written next to the old one first, and compared. Only when all of them are
# there do they take the old ones' places: with a full flash nothing changes then, and the
# version that was there goes on running. The page's addresses get a new version number, so
# browsers fetch the new files.
v="${LF_PAGE_VERSION:-$(date +%s)}"
FILES="$FILES
mikrotik/bin/lf-ros-$ARCH:bin/lf-ros:755"
(
	cd "$DEST" || exit 1
	page() { sed "s/@LFVER@/$v/g" "$1"; }
	echo "$FILES" | while IFS=: read -r src dst mode; do
		[ -n "$src" ] || continue
		[ -f "$SRC/$src" ] || { echo "missing $src" >&2; exit 1; }
		case "$dst" in
			www/index.html) page "$SRC/$src" > "./$dst.new" && page "$SRC/$src" | cmp -s - "./$dst.new";;
			*) cp "$SRC/$src" "./$dst.new" && cmp -s "$SRC/$src" "./$dst.new";;
		esac && chmod "$mode" "./$dst.new" || exit 1
	done || exit 1
	# (a little room has to be left: for putting them in place, and for the settings)
	dd if=/dev/urandom bs=1024 count=64 2>/dev/null > ./.room || exit 1
	rm -f ./.room
	sync
) || {
	( cd "$DEST" && rm -f ./.room && echo "$FILES" | while IFS=: read -r src dst mode; do [ -z "$dst" ] || rm -f "./$dst.new"; done )
	die "could not write the new files - is the flash full ($(df -k "$DEST" 2>/dev/null | tail -n 1 | awk '{ print $(NF - 2) }') KB free)? Nothing was changed: the version you have goes on running."
}

# a running copy saves its learned servers and steps aside
[ -n "$ROOT" ] || { [ -x "$DEST/lobbyfence" ] && { say "updating - stopping the running copy"; "$DEST/lobbyfence" stop >/dev/null 2>&1; }; }
( cd "$DEST" && echo "$FILES" | while IFS=: read -r src dst mode; do
	[ -z "$dst" ] || mv -f "./$dst.new" "./$dst" || exit 1
done ) || die "the new files could not be put in place"
sed -i "s#option data_dir .*#option data_dir '/data/learned'#" "$DEST/lobbyfence.conf.default"
sync

[ -n "$ROOT" ] || "$DEST/lobbyfence" start >/dev/null 2>&1 || say "warning: start reported a problem - see the debug report"
say "installed $(sh "$DEST/bin/lobbyfence-main" version)"
