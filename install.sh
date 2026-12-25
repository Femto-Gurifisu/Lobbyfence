#!/bin/sh
# LobbyFence installer for OpenWrt 23.05+ (fw4 / nftables)
#
#   sh install.sh               install or update from this folder (after copying it to the router)
#   sh install.sh --uninstall   remove LobbyFence (keeps /etc/lobbyfence unless --purge)
#
# A copy stays on the router for uninstalling later:
#   sh /usr/share/lobbyfence/install.sh --uninstall [--purge]
#
# To install straight from the repository (needs curl), set LF_SOURCE to its raw base URL:
#   LF_SOURCE=https://raw.githubusercontent.com/Femto-Gurifisu/Lobbyfence/main sh install.sh
#
# SPDX-License-Identifier: GPL-3.0-or-later

# what LobbyFence writes is not writable by every program on the router:
# some firmware (Asus) runs scripts with umask 0
umask 022

set -e

FILES="
files/etc/init.d/lobbyfence:/etc/init.d/lobbyfence:755
files/usr/sbin/lobbyfence:/usr/sbin/lobbyfence:755
files/usr/share/lobbyfence/update.sh:/usr/share/lobbyfence/update.sh:644
files/usr/share/lobbyfence/release.awk:/usr/share/lobbyfence/release.awk:644
files/usr/share/lobbyfence/lobbyfence.awk:/usr/share/lobbyfence/lobbyfence.awk:644
files/usr/share/lobbyfence/fw-nft.sh:/usr/share/lobbyfence/fw-nft.sh:644
files/usr/share/lobbyfence/servers.txt:/usr/share/lobbyfence/servers.txt:644
files/usr/share/lobbyfence/networks.txt:/usr/share/lobbyfence/networks.txt:644
files/usr/share/lobbyfence/server-networks.txt:/usr/share/lobbyfence/server-networks.txt:644
files/usr/share/lobbyfence/share-games.txt:/usr/share/lobbyfence/share-games.txt:644
files/lib/upgrade/keep.d/lobbyfence:/lib/upgrade/keep.d/lobbyfence:644
luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/zones.js:/www/luci-static/resources/view/lobbyfence/zones.js:644
luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/map.js:/www/luci-static/resources/view/lobbyfence/map.js:644
luci-app-lobbyfence/root/usr/share/luci/menu.d/luci-app-lobbyfence.json:/usr/share/luci/menu.d/luci-app-lobbyfence.json:644
luci-app-lobbyfence/root/usr/share/rpcd/acl.d/luci-app-lobbyfence.json:/usr/share/rpcd/acl.d/luci-app-lobbyfence.json:644
luci-app-lobbyfence/htdocs/luci-static/lobbyfence/manifest.json:/www/luci-static/lobbyfence/manifest.json:644
freshtomato/www/lobbyfence/lf-app.js:/www/luci-static/lobbyfence/lf-app.js:644
freshtomato/www/lobbyfence/lf-i18n.js:/www/luci-static/lobbyfence/lf-i18n.js:644
i18n/de.json:/www/luci-static/lobbyfence/i18n-de.json:644
i18n/es.json:/www/luci-static/lobbyfence/i18n-es.json:644
i18n/fr.json:/www/luci-static/lobbyfence/i18n-fr.json:644
i18n/it.json:/www/luci-static/lobbyfence/i18n-it.json:644
i18n/ja.json:/www/luci-static/lobbyfence/i18n-ja.json:644
i18n/ko.json:/www/luci-static/lobbyfence/i18n-ko.json:644
i18n/pt-br.json:/www/luci-static/lobbyfence/i18n-pt-br.json:644
i18n/ru.json:/www/luci-static/lobbyfence/i18n-ru.json:644
i18n/tr.json:/www/luci-static/lobbyfence/i18n-tr.json:644
i18n/zh-cn.json:/www/luci-static/lobbyfence/i18n-zh-cn.json:644
i18n/zh-tw.json:/www/luci-static/lobbyfence/i18n-zh-tw.json:644
app-icon/icon-192.png:/www/luci-static/lobbyfence/icon-192.png:644
app-icon/icon-512.png:/www/luci-static/lobbyfence/icon-512.png:644
app-icon/icon-maskable-512.png:/www/luci-static/lobbyfence/icon-maskable-512.png:644
app-icon/apple-touch-icon.png:/www/luci-static/lobbyfence/apple-touch-icon.png:644
app-icon/favicon-32.png:/www/luci-static/lobbyfence/favicon-32.png:644
install.sh:/usr/share/lobbyfence/install.sh:755
"
CONFIG_SRC="files/etc/config/lobbyfence"
HERE="$(cd "$(dirname "$0")" && pwd)"

say() { echo "lobbyfence: $*"; }
fail() { echo "lobbyfence: $*" >&2; exit 1; }

fetch() { # url dest (only over HTTPS, also when the answer sends it on to another address)
	curl -q -fsSL --proto '=https' --max-redirs 4 -o "$2" "$1"
}

get() { # repo-relative path, destination
	if [ -n "$LF_SOURCE" ]; then
		fetch "$LF_SOURCE/$1" "$2.tmp" || fail "download of $1 failed"
		mv "$2.tmp" "$2"
	else
		[ -f "$HERE/$1" ] || fail "missing $HERE/$1 - run this script from the LobbyFence directory or set LF_SOURCE"
		cp "$HERE/$1" "$2"
	fi
}

refresh_luci() {
	rm -f /tmp/luci-indexcache* 2>/dev/null || true
	rm -rf /tmp/luci-modulecache 2>/dev/null || true
	[ -x /etc/init.d/rpcd ] && /etc/init.d/rpcd reload >/dev/null 2>&1 || true
}

# LuCI's address when it is not on the web's usual port: GL.iNet's firmware has it on 8080
# since 4.7 (without the port its pages open there too, but stay empty: "No related RPC reply")
luci_at() {
	local a http ip port=""
	set -f
	http="$(uci -q get uhttpd.main.listen_http 2>/dev/null)" || return 0
	for a in $http; do
		a="${a##*:}"
		case "$a" in ''|*[!0-9]*) ;; 80) return 0;; *) port="${port:-$a}";; esac
	done
	ip="$(uci -q get network.lan.ipaddr 2>/dev/null)" || return 0
	ip="${ip%% *}"; ip="${ip%%/*}"
	case "$ip" in ''|*[!0-9.]*) return 0;; esac
	[ -z "$port" ] || echo " (http://$ip:$port/cgi-bin/luci)"
}

# Browsers keep the page's files for hours or days without asking again, also after an update and a
# reload: LuCI's address for them never changes and its web server sets no limit. So the page gets
# an address of its own that changes with what is in it: a link in its folder, named after the
# files, which LuCI's menu entry goes through.
page_address() {
	local dir=/www/luci-static/resources/view/lobbyfence menu=/usr/share/luci/menu.d/luci-app-lobbyfence.json tag l
	tag="v$(cat "$dir/map.js" "$dir/zones.js" 2>/dev/null | md5sum 2>/dev/null | cut -c1-8)"
	for l in "$dir"/v????????; do
		if [ -L "$l" ] && [ "$l" != "$dir/$tag" ]; then rm -f "$l"; fi
	done
	case "$tag" in v????????) ;; *) return 0;; esac
	[ -L "$dir/$tag" ] || ln -s . "$dir/$tag" 2>/dev/null || return 0
	sed "s#\"path\": \"lobbyfence/\\(map\\|zones\\)#\"path\": \"lobbyfence/$tag/\\1#" "$menu" > "$menu.new" && [ -s "$menu.new" ] || { rm -f "$menu.new"; return 0; }
	chmod 644 "$menu.new"
	mv "$menu.new" "$menu"
}

# anything of LobbyFence's still running (a command waiting for its turn) is
# stopped before its files go, and its firewall table is taken out even when
# the service could not do it
lf_kill() {
	local d c n=0 left
	while :; do
		left=""
		for d in /proc/[0-9]*; do
			[ "${d#/proc/}" = "$$" ] && continue
			c="$(tr '\000' ' ' < "$d/cmdline" 2>/dev/null)" || continue
			case "$c" in *"/usr/sbin/lobbyfence "*|*"/usr/sbin/lobbyfence") left="$left ${d#/proc/}";; esac
		done
		[ -n "$left" ] || return 0
		# shellcheck disable=SC2086
		if [ "$n" -lt 10 ]; then kill $left 2>/dev/null || true; else kill -9 $left 2>/dev/null || true; fi
		[ "$n" -ge 12 ] && return 0
		n=$((n + 1))
		sleep 1
	done
}

# the lag simulator's queues (lflag<n>) and the hooks that send packets to them
# (tc filters 4914 / 4915 on the LAN devices), also when the service could not
# take them out - found by their names, only hooks that lead to LobbyFence's
# queues or copy its marks
lag_leftovers() {
	local d dir p
	for d in /sys/class/net/*; do
		d="${d##*/}"
		case "$d" in
			lflag[0-9]*) ip link del "$d" >/dev/null 2>&1 || true; continue;;
		esac
		command -v tc >/dev/null 2>&1 || continue
		for dir in egress ingress; do
			tc filter show dev "$d" "$dir" pref 4915 2>/dev/null | grep -q "lflag[0-9]" && \
				{ tc filter del dev "$d" "$dir" pref 4915 >/dev/null 2>&1 || true; }
		done
		for p in 4913 4914; do
			tc filter show dev "$d" ingress pref "$p" 2>/dev/null | grep -q "ctinfo" && \
				{ tc filter del dev "$d" ingress pref "$p" >/dev/null 2>&1 || true; }
		done
	done
	return 0
}

uninstall() {
	[ -x /etc/init.d/lobbyfence ] && {
		/etc/init.d/lobbyfence stop >/dev/null 2>&1 || true
		/etc/init.d/lobbyfence disable >/dev/null 2>&1 || true
	}
	lf_kill
	nft delete table inet lobbyfence >/dev/null 2>&1 || true
	lag_leftovers
	echo "$FILES" | while IFS=: read -r _ dest _; do [ -z "$dest" ] || rm -f "$dest"; done
	rm -rf /www/luci-static/resources/view/lobbyfence /usr/share/lobbyfence \
		/www/luci-static/resources/lobbyfence /www/luci-static/lobbyfence /tmp/lobbyfence
	if [ "$1" = --purge ]; then
		rm -rf /etc/lobbyfence /etc/config/lobbyfence
		say "removed, including configuration and learned data"
	else
		say "removed (configuration and learned servers kept in /etc/config/lobbyfence and /etc/lobbyfence)"
	fi
	refresh_luci
}

case "$1" in
	--uninstall) uninstall "$2"; exit 0;;
	'') ;;
	*) sed -n '2,11p' "$0"; exit 1;;
esac

[ -f /etc/openwrt_release ] || fail "this does not look like OpenWrt"
command -v nft >/dev/null 2>&1 || fail "nftables (fw4) is required - OpenWrt 23.05 or newer"
# the files run as root: only over an encrypted, authenticated connection
case "$LF_SOURCE" in
	''|https://*) ;;
	*) fail "LF_SOURCE must start with https:// (or copy the LobbyFence folder to the router and run install.sh from it)";;
esac
# What LobbyFence installs from the internet (here, and updates from its page) comes through curl:
# that can be told to stay with HTTPS, OpenWrt's own uclient-fetch can't. A standard OpenWrt comes
# without it, so it is fetched from OpenWrt's package server - at the end, when LobbyFence is there
# and running: without curl everything but updates from the page works. (The lists of packages get
# a minute; it takes about 1 MB of the flash, and only when 4 MB are free.)
if command -v apk >/dev/null 2>&1; then curl_how="apk update && apk add curl"; else curl_how="opkg update && opkg install curl"; fi
have_curl() { command -v curl >/dev/null 2>&1; }
get_curl() {
	local pm log=/tmp/lobbyfence-curl.log pid n=0 free
	have_curl && return 0
	if command -v apk >/dev/null 2>&1; then pm=apk; elif command -v opkg >/dev/null 2>&1; then pm=opkg; else return 1; fi
	free="$(df -k / 2>/dev/null | tail -n 1 | awk '{ print $(NF - 2) }')"
	case "$free" in ''|*[!0-9]*) return 1;; esac
	[ "$free" -ge 4096 ] || { say "no curl added: only $free KB of storage are free"; return 1; }
	say "getting curl from OpenWrt's package server, for secure updates (up to a minute) ..."
	"$pm" update </dev/null >"$log" 2>&1 &
	pid=$!
	while kill -0 "$pid" 2>/dev/null; do
		[ "$n" -lt "${LF_PKG_WAIT:-60}" ] || { kill "$pid" 2>/dev/null || true; say "no answer from the package server"; rm -f "$log"; return 1; }
		n=$((n + 1)); sleep 1
	done
	# (one of several lists that can't be had is no reason to stop)
	if [ "$pm" = apk ]; then apk add curl </dev/null >>"$log" 2>&1 || true; else opkg install curl </dev/null >>"$log" 2>&1 || true; fi
	if have_curl; then say "curl is there now"; rm -f "$log"; return 0; fi
	say "curl could not be added: $(tail -n 1 "$log" 2>/dev/null)"
	rm -f "$log"
	return 1
}
if [ -n "$LF_SOURCE" ] && ! get_curl; then
	fail "installing straight from the web needs curl. Run this, then try again:  $curl_how"
fi

# all files first into a folder of their own: a failed download changes nothing
STAGE="$(mktemp -d /tmp/lobbyfence-install.XXXXXX)" || fail "cannot create a temporary folder in /tmp"
trap 'rm -rf "$STAGE"' EXIT
echo "$FILES" | while IFS=: read -r src dest mode; do
	[ -n "$src" ] || continue
	case "$src" in */*) mkdir -p "$STAGE/${src%/*}";; esac
	get "$src" "$STAGE/$src"
done
[ -f /etc/config/lobbyfence ] || { mkdir -p "$STAGE/${CONFIG_SRC%/*}"; get "$CONFIG_SRC" "$STAGE/$CONFIG_SRC"; }

[ -f /usr/share/luci/menu.d/luci-app-lobbyfence.json ] && had_page=1 || had_page=""

# Every new file is written next to the old one first, and compared. Only when all of them are
# there do they take the old ones' places: with a full flash nothing changes then, and the version
# that was there goes on running.
no_room() {
	rm -f /usr/share/lobbyfence/.room
	echo "$FILES" | while IFS=: read -r src dest mode; do [ -z "$dest" ] || rm -f "$dest.new"; done
	kb="$(df -k /usr/share 2>/dev/null | tail -n 1 | awk '{ print $(NF - 2) }')"
	if [ -x /usr/sbin/lobbyfence ]; then
		fail "could not write the new files - is the flash full (${kb:-?} KB free)? Nothing was changed: the version you have goes on running. Make room (System > Software), or take it out first (sh /usr/share/lobbyfence/install.sh --uninstall - your settings stay) and install again."
	fi
	for d in /usr/share/lobbyfence /www/luci-static/resources/view/lobbyfence /www/luci-static/lobbyfence; do rmdir "$d" 2>/dev/null || true; done
	fail "could not write the files - is the flash full (${kb:-?} KB free)?"
}
echo "$FILES" | while IFS=: read -r src dest mode; do
	[ -n "$src" ] || continue
	mkdir -p "${dest%/*}" && cp "$STAGE/$src" "$dest.new" && cmp -s "$STAGE/$src" "$dest.new" && chmod "$mode" "$dest.new" || exit 1
done || no_room
# (a little room has to be left: for putting them in place, and for the settings)
dd if=/dev/urandom bs=1024 count=64 2>/dev/null > /usr/share/lobbyfence/.room || no_room
rm -f /usr/share/lobbyfence/.room
# (onto the flash for good before they take the old files' places: a power cut would leave empty ones otherwise)
sync
echo "$FILES" | while IFS=: read -r src dest mode; do
	[ -z "$dest" ] || mv -f "$dest.new" "$dest" || exit 1
done || fail "the new files could not be put in place"

if [ -f /etc/config/lobbyfence ]; then
	say "keeping existing /etc/config/lobbyfence"
	# earlier versions shipped a disabled example zone - drop it if it was never touched
	if command -v uci >/dev/null 2>&1 &&
	   [ "$(uci -q get lobbyfence.example.label)" = "Example game" ] &&
	   [ "$(uci -q get lobbyfence.example.enabled)" = 0 ]; then
		uci delete lobbyfence.example && uci commit lobbyfence
		say "removed the unused example zone"
	fi
else
	cp "$STAGE/$CONFIG_SRC" /etc/config/lobbyfence.new
	chmod 600 /etc/config/lobbyfence.new
	mv /etc/config/lobbyfence.new /etc/config/lobbyfence
fi

# left over from earlier versions (map library copy, overview page)
rm -rf /www/luci-static/resources/lobbyfence
rm -f /www/luci-static/resources/view/lobbyfence/status.js

# (before the restart: a page left open loads itself again when it sees the new version)
page_address
rm -f /tmp/luci-indexcache* 2>/dev/null || true

/etc/init.d/lobbyfence enable
# (re)start so the new code runs and LuCI's Save & Apply reaches the service
/etc/init.d/lobbyfence restart >/dev/null 2>&1 || say "warning: the service did not start - see: logread -e lobbyfence"
refresh_luci

sync >/dev/null 2>&1 &
grep -q "^config zone" /etc/config/lobbyfence 2>/dev/null && first="" || first=" and create your first zone"
say "installed $(sh /usr/sbin/lobbyfence version). Open LuCI$(luci_at) -> Services -> LobbyFence$first."
# (LuCI keeps its menu as long as someone is signed in)
[ -n "$had_page" ] || say "LuCI is open already? Log out and in again - its menu shows LobbyFence only then."
say "Command line: lobbyfence help"
get_curl || say "To update from the page later, install curl (System > Software, or here: $curl_how)."
