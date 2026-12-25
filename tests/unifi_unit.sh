#!/bin/sh
# UniFi OS's backend without a gateway: the lag simulator goes straight to
# lf-lagd (UniFi kernels have no netem) - NFQUEUE as the last rule of mangle
# POSTROUTING, the zone's number in mark bits 8-11 (UniFi's own marks are
# 0x3ffe0000 and 0x10000), started again when it stops, stopped with the lag;
# no NFQUEUE / no lf-lagd said so; the status and debug report; and the
# service script's LAN address, token and leases file.
#   usage: unifi_unit.sh <workdir> [shell]
W="$1"; SH="${2:-sh}"
HERE="$(cd "$(dirname "$0")" && pwd)"
FAILS=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAILS=$((FAILS + 1)); }
rm -rf "$W"; mkdir -p "$W/bin" "$W/kmods" "$W/home/bin"
cat > "$W/bin/ip" <<'EOT'
#!/bin/sh
case "$*" in
	*"addr show dev br0"*) echo "5: br0    inet 192.168.0.1/24 brd 192.168.0.255 scope global br0\       valid_lft forever preferred_lft forever";;
	*"addr show dev br9"*) ;;
	*"8.8.8.8"*) echo "8.8.8.8 via 192.168.1.1 dev eth4 src 192.168.1.147";;
	*) echo "$3 dev br0 src 192.168.0.1";;
esac
EOT
cat > "$W/bin/insmod" <<EOT
#!/bin/sh
echo "insmod \$*" >> "$W/insmod.log"
EOT
cat > "$W/bin/iptables" <<EOT
#!/bin/sh
echo "iptables \$*" >> "$W/ipt.log"
case "\$*" in *"filter -S") [ -f "$W/ipt.S" ] && cat "$W/ipt.S";; esac
exit 0
EOT
cp "$W/bin/iptables" "$W/bin/ip6tables"
cat > "$W/bin/iptables-restore" <<EOT
#!/bin/sh
in="\$(cat)"
case "\$in" in *NFQUEUE*) [ -f "$W/no-nfqueue" ] && { echo "iptables-restore: line 3 failed" >&2; exit 1; };; esac
{ echo "\$in"; echo "----"; } >> "$W/restore.log"
exit 0
EOT
cp "$W/bin/iptables-restore" "$W/bin/ip6tables-restore"
cat > "$W/home/bin/lf-lagd" <<EOT
#!/bin/sh
[ -f "$W/lagd-dies" ] && { echo "lf-lagd: netlink socket: Protocol not supported" >&2; exit 3; }
echo "lf-lagd: queue \$2: delay \$4 ms, jitter \$6 ms, loss \$8 %" >&2
echo "\$*" >> "$W/lagd.args"
trap 'kill \$! 2>/dev/null; exit 0' TERM INT
sleep 30 & wait
EOT
chmod +x "$W/bin/"* "$W/home/bin/lf-lagd"
cat > "$W/run.sh" <<EOT
PATH="$W/bin:\$PATH"
LF_RUN="$W/run"; mkdir -p "\$LF_RUN"
LF_SHARE="$HERE/../files/usr/share/lobbyfence" LF_IP="$W/bin/ip" LF_TC="$W/bin/no-tc-here"
LF_PROC_MODULES="$W/modules" LF_KMODS="$W/kmods" LF_HOME="$W/home"
LF_IPV6=0
have() { type "\$1" >/dev/null 2>&1; }
log() { echo "\$*" >> "$W/log"; }
is_uint() { case "\$1" in ''|*[!0-9]*) return 1;; esac; }
. "$HERE/../files/usr/share/lobbyfence/fw-unifi.sh"
zone_load() { Z_LAG=1; Z_LAG_DIR=both; Z_LAG_DELAY=40; Z_LAG_JITTER=10; Z_LAG_LOSS=0; Z_ENABLED=1; }
ZONES_ON="game"
case "\$1" in
	apply) ipt_lag_apply;;
	check) ipt_lag_check;;
	clear) ipt_lag_clear;;
	diag) fw_diag;;
	json) fw_status_json;;
	debug) fw_debug | head -n 150;;
	mark) ipt_lag_zones; ipt_lag_mark game;;
	mangle) ipt_lag_zones; fw_mangle_extra 4; echo "hooks end:\$MANGLE_HOOKS_END";;
	supported) echo "\$LAG_SUPPORTED";;
esac
EOT
touch "$W/modules"
run() { $SH "$W/run.sh" "$@" 2>>"$W/stderr.log"; }
err() { cat "$W/run/lag.game.err" 2>/dev/null; }
lagd_running() { for p in $(cat "$W/run"/lagd.*.pid 2>/dev/null); do grep -q lf-lagd "/proc/$p/cmdline" 2>/dev/null && echo "$p"; done; }

# 1. the lag: lf-lagd straight away (no tc, no netem needed), the mark in bits 8-11
[ "$(run mark)" = 0x00000100 ] && pass "a lag zone's mark is in bits 8-11 (0x00000100), clear of UniFi's 0x3ffe0000 and 0x10000" || fail "mark: $(run mark)"
: > "$W/log"; : > "$W/restore.log"; : > "$W/ipt.log"
run apply
q="-A LF_LAGQ -m mark --mark 0x00000100/0x00000f00 -j NFQUEUE --queue-num 7401 --queue-bypass"
[ -z "$(err)" ] && [ "$(cat "$W/run/lag.kind" 2>/dev/null)" = nfqueue ] && [ "$(cat "$W/run/lag.why" 2>/dev/null)" = nonetem ] \
	&& grep -qx "queue7401" "$W/run/lag.devs" && [ -n "$(lagd_running)" ] && grep -qx -- "-q 7401 -d 20 -j 5 -l 0" "$W/lagd.args" \
	&& grep -qx -- "$q" "$W/restore.log" && grep -qx -- "-A POSTROUTING -j LF_LAGQ" "$W/restore.log" \
	&& grep -q "zone game: lag simulator on with lf-lagd (both: -d 20 -j 5 -l 0)" "$W/log" && [ ! -s "$W/stderr.log" ] \
	&& pass "lf-lagd carries the lag without tc: its queue's rule appended to mangle POSTROUTING, half the delay and jitter each way" \
	|| fail "lf-lagd: err=$(err) kind=$(cat "$W/run/lag.kind" 2>/dev/null) args=$(cat "$W/lagd.args" 2>/dev/null) restore=$(cat "$W/restore.log") log=$(cat "$W/log") stderr=$(cat "$W/stderr.log")"
j="{$(run json | sed 's/,$//')}"
echo "$j" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["platform"]=="unifi" and d["lag_kind"]=="nfqueue" and d["lag_why"]=="nonetem" and d["netem"] is False and d["lag_supported"] is True' \
	&& pass "status: platform unifi, lf-lagd (nfqueue), why: no netem - valid JSON" || fail "json: $j"
d="$(run diag)"
echo "$d" | grep -q "^lag simulator: lf-lagd, running for: game" && echo "$d" | grep -q "^  lf-lagd: installed, NFQUEUE: yes" \
	&& pass "debug report: lf-lagd running, NFQUEUE there" || fail "diag: $d"
m="$(run mangle)"
echo "$m" | grep -qx -- "$q" && echo "$m" | grep -qx "hooks end: POSTROUTING:LF_LAGQ" && ! echo "$m" | grep -q LF_CTF \
	&& pass "rules file: the hand-over chain with its rules, hooked in last, no CTF chains" || fail "mangle: $m"
for p in $(lagd_running); do kill "$p"; done; sleep 1; : > "$W/log"
run check
[ -n "$(lagd_running)" ] && grep -q "lf-lagd was not running - starting it again" "$W/log" && [ -z "$(err)" ] \
	&& pass "an lf-lagd that stopped is started again" || fail "restart: running=$(lagd_running) log=$(cat "$W/log")"
run clear
[ -z "$(lagd_running)" ] && grep -q -- "-t mangle -F LF_LAGQ" "$W/ipt.log" && [ ! -f "$W/run/lag.kind" ] && [ ! -f "$W/run/lag.devs" ] \
	&& pass "lag off: lf-lagd stopped, the hand-over rules flushed" || fail "clear: running=$(lagd_running) ipt=$(cat "$W/ipt.log")"

# 2. ECM (Qualcomm's acceleration) loaded: said so
echo "ecm 1236992 0 - Live 0x0000000000000000" >> "$W/modules"
run json | grep -q '"offload":true' && run diag | grep -q "^hardware acceleration (Qualcomm ECM): ON" \
	&& pass "ECM loaded: offload in the status, said in the debug report" || fail "ecm: $(run json) $(run diag)"
: > "$W/modules"

# 3. no NFQUEUE: noqueue, with the reason
rm -rf "$W/run"; touch "$W/no-nfqueue"; : > "$W/log"; rm -f "$W/lagd.args"
run apply
[ "$(err)" = noqueue ] && grep -q "NFQUEUE" "$W/run/lag.detail" && [ ! -f "$W/lagd.args" ] && [ ! -f "$W/run/lag.kind" ] \
	&& pass "no NFQUEUE: noqueue, the reason kept for the page" || fail "no nfqueue: err=$(err) detail=$(cat "$W/run/lag.detail" 2>/dev/null)"
rm -f "$W/no-nfqueue"

# 4. lf-lagd can't bind its queue: noqueue for the zone
rm -rf "$W/run"; touch "$W/lagd-dies"
run apply
[ "$(err)" = noqueue ] && [ -z "$(lagd_running)" ] && pass "lf-lagd can't bind its queue: noqueue" || fail "lagd dies: err=$(err)"
rm -f "$W/lagd-dies"

# 5. no lf-lagd installed: no lag simulator on this gateway
mv "$W/home/bin/lf-lagd" "$W/lf-lagd.away"
[ "$(run supported)" = 0 ] && pass "without lf-lagd the lag simulator is not offered" || fail "supported: $(run supported)"
mv "$W/lf-lagd.away" "$W/home/bin/lf-lagd"

# 5b. the debug report's firewall part on a UDM Pro (kernel 4.19: every ipset
# command warns about its older protocol): the short state first - the automatic
# report keeps 150 lines of it - then the sets, one line a zone, then the rules
for z in zone1 zone2; do
	for n in $(seq 1 29); do echo "-A LF_${z}_o4 -m set --match-set lf_${z}_out4 dst -g LF_${z}_x"; done
done > "$W/ipt.S"
cat > "$W/bin/ipset" <<'EOT'
#!/bin/sh
echo "Warning: Kernel support protocol versions 6-6 while userspace supports protocol versions 6-7" >&2
[ "$*" = "list" ] || exit 0
for s in priv4:13 zone1_dev4:0 zone1_mip4:7 zone1_in4:0 zone1_out4:3 zone2_dev4:0 zone2_mip4:2 zone2_out4:0; do
	printf 'Name: lf_%s\nType: hash:ip\nRevision: 4\nHeader: family inet hashsize 1024 maxelem 65536\nSize in memory: 136\nReferences: 1\nNumber of entries: %s\nMembers:\n' "${s%:*}" "${s#*:}"
	i=0; while [ "$i" -lt "${s#*:}" ]; do i=$((i + 1)); echo "10.0.0.$i"; done; echo
done
# a kernel whose header has no count (DD-WRT, kernel 4.4): the members are counted
printf 'Name: lf_zone2_in4\nType: hash:ip\nReferences: 1\nMembers:\n1.2.3.4\n5.6.7.8\n\n'
printf 'Name: someone_elses\nType: hash:ip\nNumber of entries: 5\n\n'
EOT
chmod +x "$W/bin/ipset"
d="$(run debug)"
first="$(echo "$d" | head -n 8)"
echo "$first" | grep -q "^lag simulator: supported" && echo "$first" | grep -q "^IPv6 state: " \
	&& echo "$d" | grep -qx "  lf_\*: priv4 13" && echo "$d" | grep -qx "  lf_zone1_\*: dev4 0, mip4 7, in4 0, out4 3" \
	&& echo "$d" | grep -qx "  lf_zone2_\*: dev4 0, mip4 2, out4 0, in4 2" && ! echo "$d" | grep -q "someone_elses\|protocol versions" \
	&& [ "$(echo "$d" | grep -c "^-A LF_zone")" -gt 50 ] && [ "$(echo "$d" | wc -l)" -le 150 ] \
	&& pass "debug report, firewall part: the state first, the sets one line a zone (counted where the kernel gives no count), then the rules (cut at 150 lines)" \
	|| fail "fw_debug: $(echo "$d" | head -n 20)"
rm -f "$W/ipt.S" "$W/bin/ipset"

# 6. the service script: the LAN address of br0, a 32-digit token, the leases file, the env file
mkdir -p "$W/svc/home"
cat > "$W/svc/run.sh" <<EOT
PATH="$W/bin:\$PATH"
export LF_HOME="$W/svc/home" LF_RUN="$W/svc/run" LF_MAIN=/bin/true
. "$HERE/../unifi/lobbyfence" none >/dev/null 2>&1
EOT
svc() { (
	PATH="$W/bin:$PATH" LF_HOME="$W/svc/home" LF_RUN="$W/svc/run" LF_MAIN=/bin/true LF_CROND="$W/svc/cron.d" \
		$SH "$HERE/../unifi/lobbyfence" "$@"
) 2>>"$W/stderr.log"; }
u="$(svc url)"
echo "$u" | grep -Eq '^http://192\.168\.0\.1:8055/#t=[0-9a-f]{32}$' && [ "$(stat -c %a "$W/svc/home/.webtoken" 2>/dev/null)" = 600 ] \
	&& pass "the page's address: br0's address, port 8055, a 32-digit token kept readable by root only" || fail "url: $u"
[ "$(svc url)" = "$u" ] && pass "the token stays the same" || fail "token changed: $(svc url)"
echo "LF_LAN_IF=br9" > "$W/svc/home/env"; echo 'LF_WEB_PORT=8$(id)' >> "$W/svc/home/env"
u2="$(svc url)"
echo "$u2" | grep -q '^http://<router>:8055/' && pass "env file: LF_LAN_IF used, a value with shell characters ignored" || fail "env: $u2"
rm -f "$W/svc/home/env"
grep -q 'for LF_LEASES in /run/dnsmasq.lease ' "$HERE/../unifi/lobbyfence" && pass "leases: UniFi's dnsmasq file in /run" || fail "leases"

# 7. the entry in UniFi's sidebar: one line in UniFi's page, the script next to it with the page's address
P="$W/portal"; mkdir -p "$P" "$W/svc/home/www"
cp "$HERE/../unifi/www/unifi-link.js" "$W/svc/home/www/unifi-link.js"
printf '<!doctype html><html><head><meta charset="utf-8"><script src="/runtime.1.js"></script></head><body></body></html>\n' > "$P/index.html"
cp "$P/index.html" "$W/portal.orig"
sv() { ( PATH="$W/bin:$PATH" LF_HOME="$W/svc/home" LF_RUN="$W/svc/run" LF_MAIN=/bin/true LF_CROND="$W/svc/cron.d" LF_UNIFI_PORTAL="$P" \
	$SH "$HERE/../unifi/lobbyfence" "$@" ) 2>>"$W/stderr.log"; }
sv sidebar; sv sidebar
[ "$(grep -o 'lobbyfence-link.js' "$P/index.html" | wc -l)" = 1 ] && grep -q '<script src="/lobbyfence-link.js" defer data-lobbyfence="sidebar"></script></head>' "$P/index.html" \
	&& grep -q "var URL = 'http://192.168.0.1:8055/';" "$P/lobbyfence-link.js" && [ "$(stat -c %a "$P/lobbyfence-link.js")" = 644 ] && [ "$(stat -c %a "$P/index.html")" = 644 ] \
	&& node --check "$P/lobbyfence-link.js" 2>/dev/null \
	&& pass "sidebar: one line in UniFi's page (not twice), the script beside it with the page's address" || fail "sidebar: $(cat "$P/index.html")"
cp "$W/portal.orig" "$P/index.html"; sv watchdog
grep -q 'lobbyfence-link.js' "$P/index.html" && pass "sidebar: a UniFi update's new page gets the line again (watchdog)" || fail "after update: $(cat "$P/index.html")"
echo "LF_UNIFI_SIDEBAR=0" > "$W/svc/home/env"; sv sidebar; rm -f "$W/svc/home/env"
cmp -s "$P/index.html" "$W/portal.orig" && [ ! -f "$P/lobbyfence-link.js" ] && pass "sidebar switched off: UniFi's page exactly as it was" || fail "off: $(cat "$P/index.html")"
sv sidebar; sv sidebar-off
cmp -s "$P/index.html" "$W/portal.orig" && [ ! -f "$P/lobbyfence-link.js" ] && pass "sidebar-off: UniFi's page exactly as it was, the script gone" || fail "sidebar-off: $(cat "$P/index.html")"
grep -q 'sidebar_leftovers' "$HERE/../unifi/install.sh" && pass "uninstall takes the entry out (also without the service script)" || fail "uninstall"

# 8. behind UniFi's sign-in: LobbyFence's part of UniFi's web server's configuration
#    (tested before it is loaded, taken out when UniFi's web server doesn't take it,
#    put back when UniFi drops it), the sidebar entry opening it, and the CGI taking
#    only what UniFi's web server passed on for someone signed in
H="$W/uhttp"; I="$W/uinc"; mkdir -p "$H" "$I"
for f in cors.conf security.conf auth.conf proxy.conf; do echo "# $f" > "$I/$f"; done
cat > "$W/bin/nginx" <<EOT
#!/bin/sh
case "\$1" in
	-t) echo "nginx -t" >> "$W/nginx.log"
		if [ -f "$W/nginx-fails" ] && [ -f "$H/shared-runnable-lobbyfence.conf" ]; then
			echo 'nginx: [emerg] unknown directive "auth_request" in $H/shared-runnable-lobbyfence.conf:7' >&2; exit 1; fi
		echo "nginx: configuration file /etc/nginx/nginx.conf test is successful" >&2;;
	-s) echo "nginx -s \$2" >> "$W/nginx.log";;
esac
EOT
cat > "$W/bin/systemctl" <<EOT
#!/bin/sh
echo "systemctl \$*" >> "$W/nginx.log"
EOT
chmod +x "$W/bin/nginx" "$W/bin/systemctl"
lv() { ( PATH="$W/bin:$PATH" LF_HOME="$W/svc/home" LF_RUN="$W/svc/run" LF_MAIN=/bin/true LF_CROND="$W/svc/cron.d" LF_UNIFI_PORTAL="$P" \
	LF_UNIFI_HTTP="$H" LF_UNIFI_HTTP_INC="$I" $SH "$HERE/../unifi/lobbyfence" "$@" ) 2>>"$W/stderr.log"; }
reloads() { grep -c 'reload nginx' "$W/nginx.log" 2>/dev/null; }
C="$H/shared-runnable-lobbyfence.conf"
: > "$W/nginx.log"
lv watchdog
key="$(cat "$W/svc/home/.proxykey" 2>/dev/null)"
[ -f "$C" ] && [ "$(stat -c %a "$C")" = 644 ] && grep -q '^location /proxy/network/lobbyfence/ {$' "$C" && grep -q "include $I/auth.conf;" "$C" \
	&& grep -q "proxy_set_header X-LF-Proxy-Key \"$key\";" "$C" && grep -q 'proxy_pass http://127.0.0.1:8055/;' "$C" \
	&& echo "$key" | grep -Eq '^[0-9a-f]{32}$' && [ "$(stat -c %a "$W/svc/home/.proxykey")" = 600 ] \
	&& pass "UniFi's sign-in: /proxy/network/lobbyfence/ checked with UniFi's own auth.conf, passed on to 127.0.0.1 with a 32-digit key only root can read" || fail "conf: $(cat "$C" 2>/dev/null)"
[ "$(reloads)" = 1 ] && grep -q '^nginx -t$' "$W/nginx.log" && [ "$(head -n 1 "$W/nginx.log")" = "nginx -t" ] \
	&& pass "UniFi's web server: its configuration tested, then read again (once)" || fail "reload: $(cat "$W/nginx.log")"
grep -q "var URL = '/proxy/network/lobbyfence/';" "$P/lobbyfence-link.js" && pass "the sidebar entry opens LobbyFence behind UniFi's sign-in" || fail "sidebar url: $(grep 'var URL' "$P/lobbyfence-link.js")"
lv watchdog
[ "$(reloads)" = 1 ] && pass "nothing changed: UniFi's web server not touched again (every minute)" || fail "reloaded again: $(cat "$W/nginx.log")"
rm -f "$C"; lv watchdog
[ -f "$C" ] && [ "$(reloads)" = 2 ] && pass "UniFi dropped the file (an update, its clean-up): put back within a minute" || fail "not back"
# UniFi's web server not running yet (the gateway starting up): the file stays, read when it starts
rm -f "$C"; touch "$W/nginx-down"
cat > "$W/bin/systemctl" <<EOT
#!/bin/sh
echo "systemctl \$*" >> "$W/nginx.log"
[ -f "$W/nginx-down" ] && exit 1
exit 0
EOT
cat > "$W/bin/nginx" <<EOT
#!/bin/sh
case "\$1" in
	-t) echo "nginx -t" >> "$W/nginx.log"
		if [ -f "$W/nginx-fails" ] && [ -f "$H/shared-runnable-lobbyfence.conf" ]; then
			echo 'nginx: [emerg] unknown directive "auth_request" in $H/shared-runnable-lobbyfence.conf:7' >&2; exit 1; fi
		echo "nginx: configuration file /etc/nginx/nginx.conf test is successful" >&2;;
	-s) [ -f "$W/nginx-down" ] && { echo "nginx: [error] invalid PID number" >&2; exit 1; }; echo "nginx -s \$2" >> "$W/nginx.log";;
esac
EOT
lv watchdog
[ -f "$C" ] && [ ! -f "$W/svc/run/login.failed" ] && pass "UniFi's web server not running yet (start-up): the file stays for when it starts" || fail "nginx down: file removed"
rm -f "$W/nginx-down"
# UniFi's web server doesn't take it: out again at once, never loaded; the sidebar back to LobbyFence's own address
rm -f "$C"; touch "$W/nginx-fails"; : > "$W/nginx.log"
lv watchdog
[ ! -f "$C" ] && [ "$(reloads)" = 0 ] && [ -f "$W/svc/run/login.failed" ] && grep -q "var URL = 'http://192.168.0.1:8055/';" "$P/lobbyfence-link.js" \
	&& pass "UniFi's web server doesn't take it: taken out at once, never loaded, the sidebar on LobbyFence's own address" || fail "fails: $(ls "$H") / $(cat "$W/nginx.log")"
lv debug-extra | grep -q "behind UniFi's sign-in: UniFi's web server did not take it: nginx: \[emerg\]" && pass "the debug report says why" || fail "debug: $(lv debug-extra | grep sign-in)"
: > "$W/nginx.log"; lv watchdog
[ ! -s "$W/nginx.log" ] && pass "not tried again every minute (after an hour)" || fail "retried: $(cat "$W/nginx.log")"
rm -f "$W/nginx-fails"; lv login > /dev/null
[ -f "$C" ] && grep -q "var URL = '/proxy/network/lobbyfence/';" "$P/lobbyfence-link.js" && pass "lobbyfence login: tried again at once" || fail "login"
lv login-off > /dev/null
off_ok=no; [ ! -f "$C" ] && [ -f "$W/svc/home/.nologin" ] && grep -q "var URL = 'http://192.168.0.1:8055/';" "$P/lobbyfence-link.js" && off_ok=yes
lv watchdog
[ "$off_ok" = yes ] && [ ! -f "$C" ] \
	&& pass "lobbyfence login-off: out, and the watchdog leaves it out" || fail "login-off"
lv login > /dev/null; echo "LF_UNIFI_LOGIN=0" > "$W/svc/home/env"; lv watchdog; rm -f "$W/svc/home/env"
[ ! -f "$C" ] && pass "LF_UNIFI_LOGIN=0: not set up" || fail "LF_UNIFI_LOGIN=0"
lv watchdog
# LobbyFence's web server also on 127.0.0.1 (for UniFi's), still on the LAN address only otherwise
cat > "$W/bin/fake-lighttpd" <<EOT
#!/bin/sh
cp "\$2" "$W/lighttpd.conf.seen"
EOT
chmod +x "$W/bin/fake-lighttpd"
( PATH="$W/bin:$PATH" LF_HOME="$W/svc/home" LF_RUN="$W/svc/run" LF_MAIN=/bin/true LF_LIGHTTPD="$W/bin/fake-lighttpd" $SH "$HERE/../unifi/lobbyfence" web ) >/dev/null 2>&1
grep -q '^server.bind = "192.168.0.1"$' "$W/lighttpd.conf.seen" && grep -q '^\$SERVER\["socket"\] == "127.0.0.1:8055" { }$' "$W/lighttpd.conf.seen" \
	&& pass "LobbyFence's web server: the LAN address, and 127.0.0.1 for UniFi's web server" || fail "lighttpd: $(cat "$W/lighttpd.conf.seen")"
grep -q 'login_leftovers' "$HERE/../unifi/install.sh" && pass "uninstall takes it out of UniFi's web server" || fail "uninstall login"

# stopping it: found among all the gateway's programs with one look, not one "tr" for each of them (a
# Cloud Gateway has a few hundred: a second every time, ten in an update) - only LobbyFence's own server
mkdir -p "$W/many" "$W/tools"
printf '#!/bin/sh\ntrap '\''kill $! 2>/dev/null; exit 0'\'' TERM\nsleep 60 & wait\n' > "$W/many/lighttpd"
printf '#!/bin/sh\necho x >> "%s/tr.log"\nexec %s "$@"\n' "$W" "$(command -v tr)" > "$W/tools/tr"
chmod +x "$W/many/lighttpd" "$W/tools/tr"
"$W/many/lighttpd" -f "$W/svc/run/lighttpd.conf" & S1=$!
"$W/many/lighttpd" -f "$W/other.conf" & S2=$!
sh -c 'sleep 60; :' editor "$W/svc/run/lighttpd.conf" & S3=$!
many=""; n=0; while [ "$n" -lt 60 ]; do sleep 60 & many="$many $!"; n=$((n + 1)); done
sleep 1; rm -f "$W/svc/run/lighttpd.pid" "$W/tr.log"; : > "$W/tr.log"
( PATH="$W/tools:$W/bin:$PATH" LF_HOME="$W/svc/home" LF_RUN="$W/svc/run" LF_MAIN=/bin/true sh "$HERE/../unifi/lobbyfence" web-stop ) >/dev/null 2>&1
up() { [ -n "$(tr '\000' ' ' 2>/dev/null < "/proc/$1/cmdline")" ]; }
if up "$S1"; then fail "the web server still runs"; elif up "$S2" && up "$S3"; then pass "stopping the web server: LobbyFence's own (its pid file lost), nobody else's"; else fail "stopped another program"; fi
n="$(grep -c x "$W/tr.log")"; [ "$n" -lt 40 ] && pass "...found with one look through the programs ($n checked)" || fail "asked about every program: $n times"
# shellcheck disable=SC2086
kill $S1 $S2 $S3 $many 2>/dev/null; wait 2>/dev/null

# the CGI: the token on LobbyFence's own address; behind UniFi's sign-in, only what
# UniFi's web server passed on (from 127.0.0.1, with the key) for a signed-in user with matching CSRF tokens
mkdir -p "$W/svc/home/share" "$W/svc/run"
cp "$HERE/../freshtomato/www/lobbyfence.cgi" "$W/svc/home/share/lobbyfence-cgi.sh"
echo '{"version":"t"}' > "$W/svc/run/status.json"
tok="$(cat "$W/svc/home/.webtoken")"
cgi() { # remote-addr first-line [VAR=value...]
	local addr="$1" first="$2"; shift 2
	printf '%s\nread status\n' "$first" | env -i PATH="$PATH" LF_HOME="$W/svc/home" LF_RUN="$W/svc/run" REQUEST_METHOD=POST REMOTE_ADDR="$addr" "$@" \
		$SH "$HERE/../unifi/www/cgi-bin/lobbyfence.cgi" | tail -n 1
}
ok='{"version":"t"}'
[ "$(cgi 192.168.0.50 "$tok")" = "$ok" ] && pass "CGI: LobbyFence's own address with the token" || fail "cgi token: $(cgi 192.168.0.50 "$tok")"
cgi 192.168.0.50 wrong | grep -q '"signin":true' && pass "CGI: a wrong token is turned away" || fail "cgi wrong token"
U="HTTP_X_USERID=1234-abcd HTTP_X_EXPECTED_CSRF_TOKEN=c5f HTTP_X_PROVIDED_CSRF_TOKEN=c5f"
[ "$(cgi 127.0.0.1 unifi HTTP_X_LF_PROXY_KEY="$key" $U)" = "$ok" ] && pass "CGI: behind UniFi's sign-in (127.0.0.1, the key, a UniFi user, matching CSRF tokens) - no token" || fail "cgi unifi: $(cgi 127.0.0.1 unifi HTTP_X_LF_PROXY_KEY="$key" $U)"
cgi 127.0.0.1 unifi HTTP_X_LF_PROXY_KEY="$key" HTTP_X_USERID=1234-abcd HTTP_X_EXPECTED_CSRF_TOKEN=c5f HTTP_X_PROVIDED_CSRF_TOKEN=bad | grep -q '"signin":true' \
	&& cgi 127.0.0.1 unifi HTTP_X_LF_PROXY_KEY="$key" HTTP_X_USERID=1234-abcd HTTP_X_EXPECTED_CSRF_TOKEN= HTTP_X_PROVIDED_CSRF_TOKEN= | grep -q '"signin":true' \
	&& pass "CGI: CSRF tokens that don't match (another web site in the same browser), or none: turned away" || fail "cgi csrf"
cgi 127.0.0.1 unifi HTTP_X_LF_PROXY_KEY="$key" HTTP_X_EXPECTED_CSRF_TOKEN=c5f HTTP_X_PROVIDED_CSRF_TOKEN=c5f | grep -q 'not signed in to UniFi' \
	&& pass "CGI: no UniFi user (not signed in): turned away" || fail "cgi no user"
cgi 127.0.0.1 unifi HTTP_X_LF_PROXY_KEY=0123456789abcdef0123456789abcdef $U | grep -q '"signin":true' && pass "CGI: a wrong key: turned away" || fail "cgi wrong key"
cgi 192.168.0.50 unifi HTTP_X_LF_PROXY_KEY="$key" $U | grep -q '"signin":true' \
	&& pass "CGI: UniFi's headers sent from the network (even with the key): only the token counts there" || fail "cgi spoof from LAN"
[ "$(cgi 127.0.0.1 "$tok")" = "$ok" ] && pass "CGI: from the gateway itself without UniFi's headers: the token, as before" || fail "cgi local token"
cgi 192.168.0.50 wrong LF_TRUSTED=yes | grep -q '"signin":true' && pass "CGI: LF_TRUSTED from outside counts for nothing" || fail "cgi LF_TRUSTED env"
# (the automatic reports from the page: what the Debug window does, nothing else)
cgix() { printf '%s\n%s\n' "$tok" "$1" | env -i PATH="$PATH" LF_HOME="$W/svc/home" LF_RUN="$W/svc/run" REQUEST_METHOD=POST REMOTE_ADDR=192.168.0.50 \
	$SH "$HERE/../unifi/www/cgi-bin/lobbyfence.cgi" | tail -n 1; }
r=ok
for a in "exec reports" "exec reports send" "exec reports now x" "exec reports auto"; do
	cgix "$a" | grep -q '"error":"not allowed"' || { r="$a: $(cgix "$a")"; break; }
done
[ "$r" = ok ] && cgix "exec reports status" | grep -q '^{"code":' && pass "CGI: reports - only what the Debug window asks (status, preview, now, auto on/off)" || fail "cgi reports: $r"

[ "$FAILS" = 0 ] && echo "ALL UNIFI TESTS PASSED" || { echo "$FAILS FAILED"; exit 1; }
