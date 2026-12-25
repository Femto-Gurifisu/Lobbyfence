#!/bin/sh
# LobbyFence installer for Asuswrt-Merlin (ASUS RT-AX / GT-AX and newer)
#
#   sh install.sh            install or update (settings and learned servers are kept)
#   sh install.sh remove     uninstall, keep settings and learned servers on JFFS
#   sh install.sh purge      uninstall and delete everything, settings included
#
# Run it on the router from the unpacked folder, e.g.
#   sh /tmp/lobbyfence-install/asuswrt-merlin/install.sh
# A copy stays in the install folder for uninstalling later:
#   sh /jffs/addons/lobbyfence/install.sh remove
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
DEST="$JFFS/addons/lobbyfence"
SCRIPTS="$JFFS/scripts"
RUN=/tmp/lobbyfence
MARK="# LobbyFence"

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
files/usr/share/lobbyfence/fw-merlin.sh:share/fw-merlin.sh:644
freshtomato/functions.sh:share/functions.sh:644
freshtomato/conf.awk:share/conf.awk:644
asuswrt-merlin/lobbyfence:lobbyfence:755
asuswrt-merlin/bin/lf-lagd:bin/lf-lagd:755
asuswrt-merlin/www/lobbyfence.asp:www/lobbyfence.asp:644
asuswrt-merlin/www/lobbyfence/app.asp:www/lobbyfence/app.asp:644
asuswrt-merlin/www/lobbyfence/lf-merlin.js:www/lobbyfence/lf-merlin.js:644
freshtomato/www/lobbyfence/lf-shim.js:www/lobbyfence/lf-shim.js:644
freshtomato/www/lobbyfence/settings.js:www/lobbyfence/settings.js:644
asuswrt-merlin/www/lobbyfence/manifest.json:www/lobbyfence/manifest.json:644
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
asuswrt-merlin/install.sh:install.sh:755
"

# the lines LobbyFence adds to Merlin's user scripts (between other add-ons' lines)
hook_line() { # script
	case "$1" in
		services-start) echo "[ -x $DEST/lobbyfence ] && $DEST/lobbyfence start </dev/null >/dev/null 2>&1 & $MARK";;
		firewall-start) echo "[ -x $DEST/lobbyfence ] && $DEST/lobbyfence fwhook $MARK";;
		service-event) echo "[ -x $DEST/lobbyfence ] && $DEST/lobbyfence service-event \"\$1\" \"\$2\" $MARK";;
		services-stop) echo "[ -x $DEST/lobbyfence ] && $DEST/lobbyfence stop </dev/null >/dev/null 2>&1 $MARK";;
	esac
}
HOOKS="services-start firewall-start service-event services-stop"

# A file on the flash that is not LobbyFence's alone (Merlin's user scripts, the
# add-on settings) gets new contents: all of them, or it stays as it is. (On a
# full flash BusyBox's sed and awk write nothing and still say that it worked.)
flash_edit() { # file command [argument...]
	local f="$1" new nl="
"
	shift
	new="$("$@" < "$f" && echo "#lf-all")"
	case "$new" in *"#lf-all") new="${new%"#lf-all"}"; new="${new%"$nl"}";; *) return 1;; esac
	_flash_text 2>/dev/null > "$f.lf-new" && _flash_text | cmp -s - "$f.lf-new" && \
		{ [ ! -x "$f" ] || chmod 755 "$f.lf-new"; } && _flash_sync "$f.lf-new" && mv "$f.lf-new" "$f" && return 0
	rm -f "$f.lf-new"
	return 1
}
# A new file's contents onto the flash for good, before it takes the old one's
# place: on UBIFS (newer Asus routers) a power cut in the half minute after a
# save left an empty file otherwise.
_flash_sync() { # file
	if type fsync >/dev/null 2>&1; then fsync "$1"; elif sync --help 2>&1 | grep -q FILE; then sync "$1"; fi 2>/dev/null
	return 0
}
# (its $new, as a here-document: in Asuswrt-Merlin's shell "printf" and "[" are
# programs, and a program takes no more than 128 KB)
_flash_text() {
	case "$new" in '') return 0;; esac
	cat <<EOF
$new
EOF
}

hooks_remove() {
	local h
	for h in $HOOKS; do
		[ -f "$SCRIPTS/$h" ] || continue
		# (a line that stays does nothing without LobbyFence)
		! grep -q "$MARK\$" "$SCRIPTS/$h" || flash_edit "$SCRIPTS/$h" sed "/$MARK\$/d" || \
			{ say "warning: could not take LobbyFence's line out of $SCRIPTS/$h - is JFFS full?"; continue; }
		# a script LobbyFence made (nothing left but its first line) goes too
		grep -v -e '^#!' -e '^[[:space:]]*$' "$SCRIPTS/$h" | grep -q . || rm -f "$SCRIPTS/$h"
	done
}

hooks_add() {
	local h
	mkdir -p "$SCRIPTS" || return 1
	hooks_remove
	for h in $HOOKS; do
		[ -f "$SCRIPTS/$h" ] || printf '#!/bin/sh\n' > "$SCRIPTS/$h"
		# a script without its first line (#!/bin/sh) would not run
		head -n 1 "$SCRIPTS/$h" | grep -q '^#!' || flash_edit "$SCRIPTS/$h" sed '1i #!/bin/sh' || return 1
		# a script ending in "exit" would never reach a line after it: ours goes before
		flash_edit "$SCRIPTS/$h" awk -v l="$(hook_line "$h")" '{ a[++n] = $0 }
			END { e = n; while (e > 0 && a[e] ~ /^[ \t]*$/) e--
			      for (i = 1; i <= n; i++) { if (i == e && a[e] ~ /^[ \t]*exit([ \t;].*)?$/) print l; print a[i] }
			      if (!(e > 0 && a[e] ~ /^[ \t]*exit([ \t;].*)?$/)) print l }' || return 1
		grep -n '^[[:space:]]*exit\b' "$SCRIPTS/$h" | grep -qv "$(grep -n "$MARK\$" "$SCRIPTS/$h" | cut -d: -f1):" && \
			awk -v m="$MARK" '/^[ \t]*exit([ \t;].*)?$/ { x = NR } index($0, m) { r = NR } END { exit !(x && r && x < r) }' "$SCRIPTS/$h" && \
			say "warning: $SCRIPTS/$h has an 'exit' before LobbyFence's line - LobbyFence's line may never run there"
		chmod 755 "$SCRIPTS/$h"
	done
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
	[ -x "$DEST/lobbyfence" ] && "$DEST/lobbyfence" web-remove >/dev/null 2>&1
	rm -rf "$RUN"
	have cru && cru d lobbyfence
	# (its own files first: on a full flash there is room then to write the scripts anew)
	if [ "$1" = purge ]; then
		rm -rf "$DEST"
		say "removed, including settings and learned servers"
	else
		rm -rf "$DEST/bin" "$DEST/share" "$DEST/www" "$DEST/netem" "$DEST/lobbyfence"
		say "removed - settings and learned servers are still in $DEST (sh $DEST/install.sh purge deletes them)"
	fi
	hooks_remove
	# the page's requests to the router (add-on settings file): none left behind
	if grep -q '^lobbyfence_' "$JFFS/addons/custom_settings.txt" 2>/dev/null; then
		flash_edit "$JFFS/addons/custom_settings.txt" sed '/^lobbyfence_/d'
	fi
	return 0
}

# The new files could not all be written: away with them. A version that was
# there goes on running as it is. (All of it from inside LobbyFence's own folder.)
no_room() {
	local kb
	(
		cd "$DEST" || exit 1
		rm -rf ./.room ./netem.new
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
if [ -z "${LF_FORCE:-}" ]; then
	have nvram || die "this is not Asuswrt-Merlin (for OpenWrt use the install.sh in the main folder)"
	nvram get rc_support 2>/dev/null | grep -qw am_addons || \
		die "this firmware has no add-on support - Asuswrt-Merlin 384.15 or newer is needed (stock ASUS firmware can't run add-ons)"
	grep -q " $JFFS " /proc/mounts 2>/dev/null || die "JFFS is not mounted. Turn it on under Administration > System > Persistent JFFS2 partition, reboot, then run this again."
	# older Wi-Fi 5 models (kernel 2.6, CTF acceleration) are not supported:
	# their acceleration would let game traffic skip the filter
	case "$(uname -r)" in
		2.*|3.*) die "this router's platform is not supported (kernel $(uname -r): an older Wi-Fi 5 model). LobbyFence on Asuswrt-Merlin needs a Wi-Fi 6 / 6E / 7 model (RT-AX..., GT-AX..., RT-BE...). Many older ASUS models can run FreshTomato instead, which LobbyFence supports.";;
	esac
fi
for t in iptables iptables-restore ipset awk; do
	have "$t" || die "'$t' is missing - this firmware build is not supported"
done
have curl || have wget || die "neither curl nor wget found"
for m in ip_set ip_set_hash_ip ip_set_hash_net xt_set; do modprobe "$m" >/dev/null 2>&1; done
ipset list -n >/dev/null 2>&1 || die "the kernel's ipset support is missing (modules ip_set / xt_set)"

# Merlin runs /jffs/scripts only with "Enable JFFS custom scripts and configs" on
if have nvram && [ "$(nvram get jffs2_scripts 2>/dev/null)" != 1 ]; then
	nvram set jffs2_scripts=1 && nvram commit
	say "switched on 'Enable JFFS custom scripts and configs' (Administration > System) - LobbyFence starts from them"
fi

# ---------------------------------------------------------------- install

mkdir -p "$DEST/bin" "$DEST/share" "$DEST/www/lobbyfence" "$DEST/data" || die "cannot write to $DEST"
# (an earlier install where scripts ran with umask 0 left folders every program
# could put files into - the ones the router runs as root among them)
chmod -R go-w "$DEST" 2>/dev/null

# the netem module for this router's model and kernel (if the package has
# one), with the list of its kernel's options - LobbyFence compares that
# with the running kernel's configuration before it loads the module
NETEM_FOR=""
if have nvram; then
	for m in "$(nvram get productid 2>/dev/null)" "$(nvram get odmpid 2>/dev/null)"; do
		m="$(echo "$m" | tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz')-$(uname -r)"
		[ -f "$SRC/asuswrt-merlin/netem/$m/sch_netem.ko" ] && NETEM_FOR="$NETEM_FOR $m"
	done
fi

# Every new file is written next to the old one first, and compared. Only when all
# of them are there do they take the old ones' places: with a full flash nothing
# changes then, and the version that was there goes on running. (An update ended
# half way before: the filter off, some files new and some old.)
# The page's addresses get a new version number, so browsers fetch the new files.
v="$(date +%s)"
(
	cd "$DEST" || exit 1
	page() { sed "s/@LFVER@/$v/g" "$1"; }
	# (this firmware's shell starts a program for every "[": see shell-test.sh)
	script() { sed -e "1r $SRC/asuswrt-merlin/shell-test.sh" -e 's/^\[ /_T /; s/\([[:space:](;{]\)\[ /\1_T /g' "$1"; }
	echo "$FILES" | while IFS=: read -r src dst mode; do
		[ -n "$src" ] || continue
		[ -f "$SRC/$src" ] || { echo "missing $src" >&2; exit 1; }
		mkdir -p "$(dirname "./$dst")" || exit 1
		case "$dst" in
			www/lobbyfence.asp|www/lobbyfence/app.asp) page "$SRC/$src" > "./$dst.new" && page "$SRC/$src" | cmp -s - "./$dst.new";;
			lobbyfence|bin/lobbyfence-main|share/*.sh) script "$SRC/$src" > "./$dst.new" && script "$SRC/$src" | cmp -s - "./$dst.new";;
			*) cp "$SRC/$src" "./$dst.new" && cmp -s "$SRC/$src" "./$dst.new";;
		esac && chmod "$mode" "./$dst.new" || exit 1
	done || exit 1
	rm -rf ./netem.new
	for m in $NETEM_FOR; do
		n="$SRC/asuswrt-merlin/netem/$m"
		mkdir -p "./netem.new/$m" && cp "$n/sch_netem.ko" "$n/kernel-options.gz" "./netem.new/$m/" && cmp -s "$n/sch_netem.ko" "./netem.new/$m/sch_netem.ko" && \
			cmp -s "$n/kernel-options.gz" "./netem.new/$m/kernel-options.gz" || exit 1
	done
	# (a little room has to be left: for putting them in place, and for the settings)
	dd if=/dev/urandom bs=1024 count=64 2>/dev/null > ./.room || exit 1
	rm -f ./.room
	# (onto the flash for good before they take the old files' places: a power cut would leave empty ones otherwise)
	sync
) || no_room

if [ -x "$DEST/lobbyfence" ]; then
	say "updating - stopping the running copy"
	"$DEST/lobbyfence" stop >/dev/null 2>&1
	# its page and tab go too: Merlin's helper finds a page's slot by its
	# text, which the update changes - the old page would keep its slot (of
	# the 20 all add-ons share) and the menu would show LobbyFence twice
	"$DEST/lobbyfence" web-remove >/dev/null 2>&1
fi
( cd "$DEST" && echo "$FILES" | while IFS=: read -r src dst mode; do
	[ -z "$dst" ] || mv -f "./$dst.new" "./$dst" || exit 1
done ) || die "the new files could not be put in place"
# the netem modules of this package only (a model dropped from it goes too);
# a new module starts a new trial by itself (.netem-ok names the module), and
# the record of a restart while netem was in use (.netem-loading) stays
( cd "$DEST" && rm -rf ./netem && { [ ! -d ./netem.new ] || mv ./netem.new ./netem; } )

if [ ! -f "$DEST/lobbyfence.conf" ]; then
	cp "$SRC/freshtomato/lobbyfence.conf" "$DEST/lobbyfence.conf"
	sed -i "s#option data_dir .*#option data_dir '$DEST/data'#" "$DEST/lobbyfence.conf"
fi

hooks_add || die "cannot write to $SCRIPTS"

[ -n "${LF_NOSTART:-}" ] || "$DEST/lobbyfence" start >/dev/null 2>&1 || say "warning: start reported a problem - see System Log"
[ -n "${LF_NOSTART:-}" ] || "$DEST/lobbyfence" menu 2>&1 | sed 's/^/lobbyfence: menu: /'
sync >/dev/null 2>&1 &
say "installed $(sh "$DEST/bin/lobbyfence-main" version) in $DEST"
if have nvram; then
	if [ -n "$NETEM_FOR" ]; then
		say "lag simulator: netem module for this $(nvram get productid) (kernel $(uname -r)) included - it is checked against this firmware's kernel and self-tested before first use"
	else
		say "lag simulator: uses LobbyFence's lf-lagd on this model (netem is only included for: $(ls "$SRC/asuswrt-merlin/netem" 2>/dev/null | sed -n 's/-[0-9][0-9.]*$//p' | tr '\n' ' '))"
	fi
fi
page="$(cat "$RUN/webui_page" 2>/dev/null)"
say "open http://$(nvram get lan_ipaddr 2>/dev/null || echo '<router>')/${page:-userN.asp} (also in the router's left menu: LobbyFence, at the end)"
