#!/bin/sh
# The OpenWrt installer, run from the release package on BusyBox, in a private
# mount + network namespace: empty /etc, /usr/sbin, /usr/share, /www and
# /lib/upgrade (tmpfs) stand in for the router's. Checks that it installs
# where LuCI and procd expect, that an update keeps the settings, and that
# --uninstall --purge leaves those folders exactly as they were (nothing of
# the router's touched, nothing of LobbyFence's left).
#   usage: openwrt_install_test.sh <workdir> <busybox>
# SPDX-License-Identifier: GPL-3.0-or-later
W="$1"; BB="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
case "$W" in /*) ;; *) W="$PWD/$W";; esac
rm -rf "$W"; mkdir -p "$W/bb" "$W/fake" "$W/pkg"
for a in $("$BB" --list); do ln -s "$BB" "$W/bb/$a"; done
sh "$HERE/../tools/build-packages.sh" "$W/dist" >/dev/null || { echo "FAIL: packages not built"; exit 1; }
( cd "$W/pkg" && "$W/bb/tar" -xzf "$W/dist/lobbyfence-openwrt.tar.gz" ) || { echo "FAIL: package does not unpack"; exit 1; }

# stand-ins for the router's tools: nft (the installer only checks for it), uci,
# procd's rc.common (records what the init script was asked to do)
cat > "$W/fake/nft" <<'EOF'
#!/bin/sh
echo "nft $*" >> /tmp/lf-test.log
exit 0
EOF
cat > "$W/fake/uci" <<'EOF'
#!/bin/sh
# (LuCI's web server and the router's address, as set in LF_FAKE_HTTP / LF_FAKE_LAN)
case "$*" in
	"-q get uhttpd.main.listen_http") [ -n "$LF_FAKE_HTTP" ] && echo "$LF_FAKE_HTTP" || exit 1;;
	"-q get network.lan.ipaddr") [ -n "$LF_FAKE_LAN" ] && echo "$LF_FAKE_LAN" || exit 1;;
esac
exit 0
EOF
chmod 755 "$W/fake/nft" "$W/fake/uci"
# mount points for the stand-in folders (made here when this system has none; removed again)
made=""
for d in /www /lib/upgrade; do [ -d "$d" ] || { mkdir -p "$d" && made="$made $d"; }; done

cat > "$W/inside.sh" <<'EOF'
W="$1"
FAIL=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAIL=1; }
for d in /etc /usr/sbin /usr/share /www /lib/upgrade; do mount -t tmpfs tmpfs "$d" || { echo "FAIL: cannot mount $d"; exit 1; }; done
# (this namespace's own network devices in /sys/class/net)
mount -t sysfs sysfs /sys 2>/dev/null
export PATH="$W/fake:$W/bb"
# the router before LobbyFence: its own files in those folders
printf "DISTRIB_ID='OpenWrt'\nDISTRIB_RELEASE='24.10.4'\n" > /etc/openwrt_release
mkdir -p /etc/config /etc/init.d /etc/rc.d /usr/share/luci/menu.d /usr/share/rpcd/acl.d /www/luci-static/resources/view/status
echo "config system" > /etc/config/system
echo "router's own page" > /www/luci-static/resources/view/status/index.js
echo '{}' > /usr/share/luci/menu.d/luci-base.json
mkdir -p /lib/upgrade/keep.d; echo "/etc/config/" > /lib/upgrade/keep.d/base-files-essential
cat > /etc/rc.common <<'RC'
#!/bin/sh
# rc.common stand-in: "<init script> <action>"
. "$1"
n="${1##*/}"
echo "init $n $2" >> /tmp/lf-test.log
case "$2" in
	enable) ln -sf "../init.d/$n" "/etc/rc.d/S${START}$n"; ln -sf "../init.d/$n" "/etc/rc.d/K${STOP}$n";;
	disable) rm -f /etc/rc.d/S??"$n" /etc/rc.d/K??"$n";;
esac
exit 0
RC
printf '#!/bin/sh\necho "rpcd $*" >> /tmp/lf-test.log\n' > /etc/init.d/rpcd
chmod 755 /etc/rc.common /etc/init.d/rpcd
snap() { find /etc /usr/sbin /usr/share /www /lib/upgrade \( -type f -o -type l \) -exec md5sum {} \; 2>/dev/null | sort -k2; find /etc /usr/sbin /usr/share /www /lib/upgrade -type d | sort; }
snap > /tmp/before.txt

out="$(sh "$W/pkg/lobbyfence-install/install.sh" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && pass "installs from the release package" || fail "install: rc=$rc $out"
echo "$out" | grep -q "and create your first zone" && pass "...and says what comes next" || fail "last words: $out"
echo "$out" | grep -q "To update from the page later, install curl (System > Software, or here: opkg update && opkg install curl)" \
	&& pass "...and how to get curl, which OpenWrt comes without" || fail "no word about curl: $out"
echo "$out" | grep -q "Log out and in again" && pass "...and says that a LuCI that is open shows it only after signing in anew" || fail "no word about LuCI's menu: $out"
for f in /usr/sbin/lobbyfence:755 /etc/init.d/lobbyfence:755 /usr/share/lobbyfence/lobbyfence.awk:644 /usr/share/lobbyfence/fw-nft.sh:644 /usr/share/lobbyfence/servers.txt:644 \
	/www/luci-static/resources/view/lobbyfence/map.js:644 /www/luci-static/resources/view/lobbyfence/zones.js:644 \
	/usr/share/luci/menu.d/luci-app-lobbyfence.json:644 /usr/share/rpcd/acl.d/luci-app-lobbyfence.json:644 \
	/www/luci-static/lobbyfence/manifest.json:644 /www/luci-static/lobbyfence/lf-app.js:644 /lib/upgrade/keep.d/lobbyfence:644 \
	/usr/share/lobbyfence/install.sh:755 /etc/config/lobbyfence:600; do
	p="${f%:*}"; m="${f##*:}"
	[ -f "$p" ] && [ "$(stat -c %a "$p")" = "$m" ] || { fail "installed: $p (mode $(stat -c %a "$p" 2>/dev/null), want $m)"; bad=1; }
done
[ -z "$bad" ] && pass "files where LuCI and procd expect them, with the right modes"
grep -q "init lobbyfence enable" /tmp/lf-test.log && [ -L /etc/rc.d/S99lobbyfence ] && pass "enabled at boot (S99)" || fail "not enabled: $(cat /tmp/lf-test.log)"
grep -q "init lobbyfence restart" /tmp/lf-test.log && pass "service (re)started" || fail "not started"
grep -q "option enabled '0'" /etc/config/lobbyfence && pass "new install: filtering off until a zone is made" || fail "default config"

# the address of LuCI: only said when it is not on the usual port (GL.iNet's firmware 4.7+ has it on 8080)
said() { LF_FAKE_HTTP="$1" LF_FAKE_LAN="$2" sh "$W/pkg/lobbyfence-install/install.sh" 2>&1 | grep 'Open LuCI'; }
want="Open LuCI (http://192.168.8.1:8080/cgi-bin/luci) -> Services -> LobbyFence"
s="$(said '0.0.0.0:8080 [::]:8080' 192.168.8.1)"; echo "$s" | grep -qF "$want" && pass "GL.iNet's firmware: the installer gives LuCI's address with its port" || fail "LuCI on 8080: $s"
s="$(said '0.0.0.0:8080 [::]:8080' '192.168.8.1/24 10.0.0.1/8')"; echo "$s" | grep -qF "$want" && pass "...also with the router's address written with its network size" || fail "address list: $s"
ok=1; for h in '0.0.0.0:80 [::]:80' '0.0.0.0:8080 0.0.0.0:80' '' 'odd'; do s="$(said "$h" 192.168.1.1)"; echo "$s" | grep -qF 'Open LuCI -> Services' || { ok=""; fail "LuCI at '$h': $s"; }; done
[ -n "$ok" ] && pass "LuCI on the usual port (or unknown): no address needed"
s="$(said '0.0.0.0:8080' '')"; echo "$s" | grep -qF 'Open LuCI -> Services' && pass "router address unknown: none made up" || fail "no address: $s"

# browsers keep the page's files without asking again: LuCI opens them at an address that changes with them
v=/www/luci-static/resources/view/lobbyfence m=/usr/share/luci/menu.d/luci-app-lobbyfence.json
at() { sed -n 's#.*"path": "lobbyfence/\(v[0-9a-f]*\)/map".*#\1#p' "$m"; }
a="$(at)"; [ -n "$a" ] && [ -L "$v/$a" ] && cmp -s "$v/$a/map.js" "$v/map.js" && grep -q "\"path\": \"lobbyfence/$a/zones\"" "$m" && [ "$(stat -c %a "$m")" = 644 ] \
	&& pass "LuCI's menu opens the page at an address made from its files" || fail "page address: '$a' $(ls -la "$v") $(cat "$m")"
sh "$W/pkg/lobbyfence-install/install.sh" >/dev/null 2>&1; [ "$(at)" = "$a" ] && pass "...the same one while the files are the same" || fail "address changed without a reason: $a -> $(at)"
cp -r "$W/pkg/lobbyfence-install" "$W/pkg-new"; echo '/* newer */' >> "$W/pkg-new/luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/map.js"
sh "$W/pkg-new/install.sh" >/dev/null 2>&1; b="$(at)"
[ -n "$b" ] && [ "$b" != "$a" ] && [ -f "$v/$b/map.js" ] && [ ! -e "$v/$a" ] && [ ! -L "$v/$a" ] && [ "$(ls -d "$v"/v???????? | wc -l)" = 1 ] \
	&& pass "...a new one after an update, and the old one is gone" || fail "after an update: $a -> $b, $(ls -la "$v")"
sh "$W/pkg/lobbyfence-install/install.sh" >/dev/null 2>&1

# an update keeps the settings
echo "	option interval '30'" >> /etc/config/lobbyfence
sh "$W/pkg/lobbyfence-install/install.sh" >/dev/null 2>&1
grep -q "option interval '30'" /etc/config/lobbyfence && pass "an update keeps the settings" || fail "update replaced the settings"
printf "\nconfig zone 'game'\n\toption label 'Game'\n" >> /etc/config/lobbyfence
out="$(sh "$W/pkg/lobbyfence-install/install.sh" 2>&1)"
echo "$out" | grep -q "Services -> LobbyFence\.$" && ! echo "$out" | grep -q "first zone\|Log out" && pass "...and with zones there, no word of a first one" || fail "last words of an update: $out"

# an update on a flash with too little room changes nothing: the version that was there stays complete
sums() { find /etc /usr/sbin /usr/share /www /lib/upgrade -type f ! -name junk -exec md5sum {} \; | sort -k2; }
stray() { find /etc /usr/sbin /usr/share /www /lib/upgrade -name '*.new' -o -name .room | tr '\n' ' '; }
sums > /tmp/sums.before; : > /tmp/lf-test.log; bad=""
kfree() { df -k /usr/share | tail -n 1 | awk '{ print $(NF - 2) }'; }
for left in 60 400; do
	mount -o remount,size=40m /usr/share; dd if=/dev/zero of=/usr/share/junk bs=1024 count=$(( $(kfree) - left )) 2>/dev/null
	out="$(sh "$W/pkg-new/install.sh" 2>&1)"; rc=$?
	sums > /tmp/sums.after
	{ [ "$rc" -ne 0 ] && echo "$out" | grep -q "Nothing was changed: the version you have goes on running" && cmp -s /tmp/sums.before /tmp/sums.after && [ -z "$(stray)" ]; } || \
		bad="$bad [$left KB: rc $rc, $(stray) $(diff /tmp/sums.before /tmp/sums.after | head -n 3 | tr '\n' ' ') $out]"
	rm -f /usr/share/junk
done
[ -z "$bad" ] && [ ! -s /tmp/lf-test.log ] && pass "an update that does not fit says so, changes nothing and leaves the service alone" || fail "full flash: $bad $(cat /tmp/lf-test.log)"
sh "$W/pkg-new/install.sh" >/dev/null 2>&1 && cmp -s "$W/pkg-new/luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/map.js" "$v/map.js" && [ -z "$(stray)" ] \
	&& pass "...with room it is updated" || fail "update after making room: $(stray)"
sh "$W/pkg/lobbyfence-install/install.sh" >/dev/null 2>&1

# install straight from the repository: only over https
out="$(LF_SOURCE=http://example.com/lobbyfence sh "$W/pkg/lobbyfence-install/install.sh" 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && echo "$out" | grep -q "https" && pass "LF_SOURCE over plain http is refused" || fail "http source: $out"
# ...and only with curl, which is told to stay with it (OpenWrt's own uclient-fetch can't be)
printf '#!/bin/sh\necho "$0 $*" >> /tmp/others\nexit 1\n' > "$W/fake/uclient-fetch"
# (OpenWrt 25's package manager, and older ones': PKG says how it goes)
for t in apk opkg; do
	cat > "$W/fake/$t" <<'EOK'
#!/bin/sh
echo "${0##*/} $*" >> /tmp/pkg.log
case "$PKG $1" in
	"slow update") exec sleep 30;;
	"offline "*) echo "ERROR: unable to select packages"; exit 1;;
	"half update") exit 1;;   # (one of the lists)
	*" add"|*" install") cp "$W/curl.program" "$W/fake/curl"; chmod 755 "$W/fake/curl";;
esac
exit 0
EOK
	chmod 755 "$W/fake/$t"
done
export W
chmod 755 "$W/fake/uclient-fetch"
sums > /tmp/sums.before; : > /tmp/lf-test.log; : > /tmp/pkg.log
out="$(PKG=offline LF_SOURCE=https://example.com/lf sh "$W/pkg/lobbyfence-install/install.sh" 2>&1)"; rc=$?
sums > /tmp/sums.after
[ "$rc" -ne 0 ] && echo "$out" | grep -q "needs curl.*apk update && apk add curl$" && echo "$out" | grep -q "curl could not be added: ERROR: unable to select packages" \
	&& cmp -s /tmp/sums.before /tmp/sums.after && [ ! -s /tmp/lf-test.log ] && [ ! -e /tmp/others ] \
	&& pass "straight from the web, no curl to be had: says how to get it, nothing else is used, nothing changes" || fail "web without curl: rc=$rc $out $(cat /tmp/others /tmp/lf-test.log 2>/dev/null)"
cat > "$W/curl.program" <<EOC
#!/bin/sh
case " \$* " in *" --proto =https "*) ;; *) exit 1;; esac
while [ "\$1" != -o ]; do shift; done
[ "\${3#https://example.com/lf/}" != "\$3" ] && [ "\${3##*/}" != "\$LF_MISSING" ] && cp "$W/pkg-new/\${3#https://example.com/lf/}" "\$2"
EOC
cp "$W/curl.program" "$W/fake/curl"; chmod 755 "$W/fake/curl"
out="$(LF_MISSING=map.js LF_SOURCE=https://example.com/lf sh "$W/pkg/lobbyfence-install/install.sh" 2>&1)"; rc=$?
sums > /tmp/sums.after
[ "$rc" -ne 0 ] && echo "$out" | grep -q "download of .*map.js failed" && cmp -s /tmp/sums.before /tmp/sums.after && pass "...with curl, a download that fails changes nothing" || fail "failed download: rc=$rc $out"
out="$(LF_SOURCE=https://example.com/lf sh "$W/pkg/lobbyfence-install/install.sh" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && cmp -s "$W/pkg-new/luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/map.js" "$v/map.js" && ! echo "$out" | grep -q curl && [ ! -e /tmp/others ] \
	&& pass "...else it installs, and with curl there it needs no word" || fail "web install: rc=$rc $out"
rm -f "$W/fake/curl"; : > /tmp/pkg.log
out="$(LF_SOURCE=https://example.com/lf sh "$W/pkg/lobbyfence-install/install.sh" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ "$(tr '\n' ';' < /tmp/pkg.log)" = "apk update;apk add curl;" ] && echo "$out" | grep -q "curl is there now" \
	&& pass "straight from the web without curl: it gets curl first, then installs" || fail "web, curl first: rc=$rc $(cat /tmp/pkg.log) $out"
# a package install: LobbyFence first, then curl from OpenWrt's package server
inst() { rm -f "$W/fake/curl"; : > /tmp/pkg.log; : > /tmp/lf-test.log; out="$(sh "$W/pkg/lobbyfence-install/install.sh" 2>&1)"; rc=$?; }
inst
[ "$rc" -eq 0 ] && [ -x "$W/fake/curl" ] && [ "$(tr '\n' ';' < /tmp/pkg.log)" = "apk update;apk add curl;" ] && ! echo "$out" | grep -q "install curl" \
	&& [ "$(echo "$out" | grep -n "installed 1\|getting curl" | cut -d: -f1 | tr '\n' ' ')" = "$(echo "$out" | grep -n "installed 1" | cut -d: -f1) $(echo "$out" | grep -n "getting curl" | cut -d: -f1) " ] \
	&& pass "no curl on the router: added with apk, after LobbyFence is in place" || fail "curl with apk: rc=$rc $(cat /tmp/pkg.log) $out"
: > /tmp/pkg.log; sh "$W/pkg/lobbyfence-install/install.sh" >/dev/null 2>&1
[ ! -s /tmp/pkg.log ] && pass "...with curl there the package manager isn't touched" || fail "package manager used again: $(cat /tmp/pkg.log)"
export PKG=half; inst
[ -x "$W/fake/curl" ] && pass "...one list that can't be had doesn't stop it" || fail "half an update: $(cat /tmp/pkg.log) $out"
mv "$W/fake/apk" "$W/apk.away"; export PKG=; inst
[ "$rc" -eq 0 ] && [ -x "$W/fake/curl" ] && [ "$(tr '\n' ';' < /tmp/pkg.log)" = "opkg update;opkg install curl;" ] && pass "...on OpenWrt 24.10 and older with opkg" || fail "curl with opkg: rc=$rc $(cat /tmp/pkg.log) $out"
mv "$W/apk.away" "$W/fake/apk"
export PKG=offline; inst
[ "$rc" -eq 0 ] && [ ! -e "$W/fake/curl" ] && echo "$out" | grep -q "curl could not be added" && echo "$out" | grep -q "install curl (System > Software, or here: apk update && apk add curl)" \
	&& grep -q "init lobbyfence restart" /tmp/lf-test.log && pass "no internet: LobbyFence is installed all the same, and it says how to get curl" || fail "offline: rc=$rc $out"
export PKG=slow LF_PKG_WAIT=2; t0="$(date +%s)"; inst; t1="$(date +%s)"
[ "$rc" -eq 0 ] && [ "$((t1 - t0))" -lt 20 ] && echo "$out" | grep -q "no answer from the package server" && [ "$(cat /tmp/pkg.log)" = "apk update" ] \
	&& pass "a package server that doesn't answer is given up on" || fail "slow: rc=$rc $((t1 - t0)) s $(cat /tmp/pkg.log) $out"
unset LF_PKG_WAIT; export PKG=
printf '#!/bin/sh\necho "Filesystem 1K-blocks Used Available Use%% Mounted on"\necho "overlayfs:/overlay 8000 6900 1100 87%% /"\n' > "$W/fake/df"; chmod 755 "$W/fake/df"
inst
[ "$rc" -eq 0 ] && [ ! -s /tmp/pkg.log ] && echo "$out" | grep -q "only 1100 KB of storage are free" && echo "$out" | grep -q "install curl (System" \
	&& pass "too little storage: left alone, and said so" || fail "little storage: rc=$rc $(cat /tmp/pkg.log) $out"
[ ! -e /tmp/others ] && [ ! -e /tmp/lobbyfence-curl.log ] && pass "...and nothing left in /tmp" || fail "left over: $(ls /tmp)"
rm -f "$W/fake/df" "$W/fake/curl" "$W/fake/apk" "$W/fake/opkg" "$W/fake/uclient-fetch"
sh "$W/pkg/lobbyfence-install/install.sh" >/dev/null 2>&1

# uninstall with the copy kept on the router: settings and data stay
mkdir -p /etc/lobbyfence/zones; echo "1.2.3.4 1700000000" > /etc/lobbyfence/zones/game.ips
# a lag queue the service did not take out (its state in RAM lost), next to another device
lagq=0; ip link add lflag2 type ifb 2>/dev/null && ip link add other0 type ifb 2>/dev/null && lagq=1
sh /usr/share/lobbyfence/install.sh --uninstall >/dev/null 2>&1
if [ "$lagq" = 1 ]; then
	[ ! -e /sys/class/net/lflag2 ] && [ -e /sys/class/net/other0 ] && pass "--uninstall removes a lag queue left behind (and nothing else)" \
		|| fail "lag queues after uninstall: $(ls /sys/class/net)"
	ip link del other0 2>/dev/null
else
	echo "SKIP: lag queue leftovers (no ifb devices in this kernel)"
fi
[ ! -e /usr/sbin/lobbyfence ] && [ ! -e /etc/init.d/lobbyfence ] && [ ! -e /www/luci-static/resources/view/lobbyfence ] && [ ! -e /usr/share/lobbyfence ] \
	&& [ ! -e /etc/rc.d/S99lobbyfence ] && [ -f /etc/config/lobbyfence ] && [ -f /etc/lobbyfence/zones/game.ips ] \
	&& pass "--uninstall removes the program, keeps settings and learned servers" || fail "uninstall: $(find /etc /usr/sbin /usr/share /www /lib/upgrade -path '*lobbyfence*' 2>/dev/null | head)"
grep -q "nft delete table inet lobbyfence" /tmp/lf-test.log && pass "...and takes its firewall table out" || fail "nft table not removed"

# install again, then purge: the router's folders exactly as before LobbyFence
sh "$W/pkg/lobbyfence-install/install.sh" >/dev/null 2>&1
sh /usr/share/lobbyfence/install.sh --uninstall --purge >/dev/null 2>&1
snap > /tmp/after.txt
if cmp -s /tmp/before.txt /tmp/after.txt; then
	pass "--uninstall --purge: /etc, /usr/sbin, /usr/share, /www, /lib/upgrade exactly as before"
else
	fail "purge left differences: $(diff /tmp/before.txt /tmp/after.txt | head -20)"
fi
[ -f /etc/config/system ] && [ -f /www/luci-static/resources/view/status/index.js ] && pass "the router's own files untouched" || fail "router files touched"
[ "$FAIL" = 0 ] && echo "ALL OPENWRT INSTALL TESTS PASSED"
exit $FAIL
EOF
rm -f /tmp/lf-test.log
unshare -m -n --propagation private "$W/bb/sh" "$W/inside.sh" "$W"
rc=$?
rm -f /tmp/lf-test.log
for d in $made; do rmdir "$d" 2>/dev/null; done
exit $rc
