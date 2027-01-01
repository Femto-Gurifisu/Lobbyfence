#!/bin/bash
# End-to-end test of the RouterOS (MikroTik) port: LAN client -> router -> WAN game servers in
# network namespaces. The router is a stand-in that speaks RouterOS's API and puts its rules and
# lists into the kernel (fake_ros.py); LobbyFence runs in its own container next to it, exactly
# as it is built (tools/build-mikrotik.py): its own BusyBox, web server and files, nothing else.
#   usage: ros_netns_test.sh <workdir> <folder with the base programs>
#   (LAGGY=--lag: with RouterOS's delays; LF_TEST_ARCH=arm64: the programs for that processor, with
#   qemu-user and binfmt_misc on the test machine)
W="$1"; BASE="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"; REPO="$(dirname "$HERE")"
IP=/usr/sbin/ip; [ -x $IP ] || IP="$(command -v ip)"
FAIL=0; N=0
pass() { echo "PASS: $*"; N=$((N + 1)); }
fail() { echo "FAIL: $*"; FAIL=$((FAIL + 1)); }
expect() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi; }
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY
export PYTHONDONTWRITEBYTECODE=1

mkdir -p "$W/ros" "$W/data" && R="$W/root" || exit 1
python3 "$REPO/tools/build-mikrotik.py" "$BASE" "${LF_TEST_ARCH:-amd64}" "$W/image.tar" "$R" > "$W/build.log" 2>&1 || { cat "$W/build.log"; exit 1; }
echo secret123 > "$W/ros/password"
T="$(printf '\t')"
# a MikroTik's own rules as they come from the factory, and the one LobbyFence's installer adds for its container
cat > "$W/ros/seed" <<X
chain=input${T}action=accept${T}in-interface=lobbyfence${T}protocol=tcp${T}dst-port=8728${T}comment=LobbyFence: its container speaks with RouterOS (API)
chain=input${T}action=accept${T}connection-state=established,related,untracked${T}comment=defconf: accept established,related,untracked
chain=input${T}action=drop${T}connection-state=invalid${T}comment=defconf: drop invalid
chain=input${T}action=accept${T}protocol=icmp${T}comment=defconf: accept ICMP
chain=input${T}action=accept${T}in-interface=lo
chain=input${T}action=drop${T}in-interface-list=!LAN${T}comment=defconf: drop all not coming from LAN
chain=forward${T}action=fasttrack-connection${T}connection-state=established,related${T}comment=defconf: fasttrack
chain=forward${T}action=accept${T}connection-state=established,related,untracked${T}comment=defconf: accept established,related, untracked
chain=forward${T}action=drop${T}connection-state=invalid${T}comment=defconf: drop invalid
X

unshare -n sleep 1500 & LAN=$!
unshare -n -m --propagation private sleep 1500 & RTR=$!
unshare -n sleep 1500 & WAN=$!
# the container: its own network, processes and files
unshare -n -m -p --fork --propagation private bash -c "mount --bind $R $R && mount -t proc proc $R/proc && mount -t tmpfs tmpfs $R/tmp && mount --bind $W/data $R/data && mount --rbind /dev $R/dev && exec chroot $R /bin/sh -c 'trap : TERM; while :; do sleep 1500 & wait \$!; done'" & CTU=$!
sleep 1
CT="$(pgrep -P $CTU | head -n 1)"
inl() { nsenter -t $LAN -n "$@"; }
inr() { nsenter -t $RTR -n -m "$@"; }
inw() { nsenter -t $WAN -n "$@"; }
CENV="PATH=/lobbyfence/bin:/bin HOME=/root LF_REPORT_URL=http://127.0.0.1:9/forms/d/e/test/formResponse"
inc() { nsenter -t $CT -n -m -p -r -w env -i $CENV "$@"; }
# a program that goes on in the background: bg <namespace> <program...> - $! is the program itself, so it can be ended by its number
BG=""
bg() { local w="$1"; shift; ( exec nsenter -t "$w" -n "$@" ) & BG="$BG $!"; }

inr $IP link add rl type veth; inr $IP link add rw type veth; inr $IP link add lobbyfence type veth peer name eth0
inr $IP link set dev veth0 netns $LAN; inr $IP link set dev veth1 netns $WAN; inr $IP link set dev eth0 netns $CT
for p in $LAN $RTR $WAN $CT; do nsenter -t $p -n $IP link set lo up; done
inr $IP addr add 192.168.88.1/24 dev rl; inr $IP link set rl up
inr $IP addr add 10.99.0.1/24 dev rw; inr $IP link set rw up; inr $IP route add default via 10.99.0.2
inr $IP addr add 172.31.77.1/30 dev lobbyfence; inr $IP link set lobbyfence up
nsenter -t $CT -n $IP addr add 172.31.77.2/30 dev eth0; nsenter -t $CT -n $IP link set eth0 up; nsenter -t $CT -n $IP route add default via 172.31.77.1
inr sh -c 'echo 1 > /proc/sys/net/ipv4/ip_forward; echo 1 > /proc/sys/net/netfilter/nf_conntrack_acct'
inl $IP addr add 192.168.88.100/24 dev veth0; inl $IP link set veth0 up; inl $IP route add default via 192.168.88.1
inw $IP addr add 10.99.0.2/24 dev veth1; inw $IP link set veth1 up
for s in 45.10.0.1 80.20.0.1 99.30.0.1 77.40.0.1 61.0.0.1 61.0.0.2 61.0.0.3 61.0.0.4 62.0.0.1 62.0.0.2 63.0.0.1; do inw $IP addr add $s/32 dev veth1; done
inw $IP route add 192.168.88.0/24 via 10.99.0.1; inw $IP route add 172.31.77.0/30 via 10.99.0.1
LANMAC="$(inl $IP link show veth0 | awk '/link\/ether/ { print $2 }')"
echo "$LANMAC 192.168.88.100 My-PS5" > "$W/ros/leases"

bg $WAN python3 "$HERE/udp.py" serve_from 3074; bg $WAN python3 "$HERE/udp.py" serve_from 5555
bg $WAN python3 "$HERE/udp.py" tcpserve 443 > /dev/null 2>&1; bg $WAN python3 "$HERE/udp.py" tcpserve 8443 > /dev/null 2>&1
bg $CT python3 "$HERE/fake_geo.py" 8080 "$W/geo_calls.log"
fake() { ( exec nsenter -t $RTR -n -m env LF_FAKE_WAN=rw LF_FAKE_LAN=rl python3 "$HERE/fake_ros.py" 0.0.0.0 8728 "$W/ros" ${LAGGY:-} 2>> "$W/ros/err" ) & FAKE=$!; BG="$BG $!"; }
fake
cleanup() { trap - EXIT INT TERM; kill -9 $CT $BG 2>/dev/null; kill $LAN $RTR $WAN $CTU 2>/dev/null; exit ${1:-1}; }
trap 'cleanup $?' EXIT; trap 'cleanup 1' INT TERM
sleep 2

probe() { inl python3 "$HERE/udp.py" probe 3074 "$@" | tr '\n' ' ' | sed 's/ $//'; }
probe_port() { p="$1"; shift; inl python3 "$HERE/udp.py" probe "$p" "$@" | tr '\n' ' ' | sed 's/ $//'; }
tprobe() { p="$1"; shift; inl python3 "$HERE/udp.py" tcpprobe "$p" "$@" | tr '\n' ' ' | sed 's/ $//'; }
lf() { inc /lobbyfence/lobbyfence "$@" 2>> "$W/stderr.log"; }
ros() { inc env LF_RUN=/tmp/lobbyfence LF_ROS_PASSFILE=/data/.routeros /lobbyfence/bin/lf-ros "$@"; }
cfg() { inc env LF_SHARE=/lobbyfence/share LF_CONF_FILE=/data/lobbyfence.conf LF_CONF_STAGED=/tmp/lobbyfence/staged.conf sh -c '. "$LF_SHARE/functions.sh"; uci "$@"' sh "$@"; }
LR="/proc/$CT/root/tmp/lobbyfence"      # LobbyFence's RAM folder, seen from here
RUN="$LR"
st() { python3 -c "import json,sys; d=json.load(open(sys.argv[1])); $1" "$RUN/status.json"; }
inlist() { ros members "4:$1" 2>/dev/null | grep -q "^$2 "; }
rules() { ros get /ip/firewall/filter chain,action,jump-target,protocol,src-port,dst-port,port,src-address-list,dst-address-list,src-mac-address,connection-state,comment | tr '\t' ' ' | tr -s ' '; }
fw_first() { ros get /ip/firewall/filter chain,action,jump-target,dynamic | awk -F'\t' '$1 == "forward" && $4 != "true" { print $2, $3; exit }'; }

expect "baseline connectivity" "45.10.0.1 ok 80.20.0.1 ok 99.30.0.1 ok" "$(probe 45.10.0.1 80.20.0.1 99.30.0.1)"
# --- 0. the container's first start: what it was given goes into files, the page answers
# (what the installer does: it asks with setup.txt, puts the password it gets into the account, takes the answer away)
installer() {
	local n=0
	while [ ! -s "$W/data/setup-answer.txt" ] && [ $n -lt 100 ]; do sleep 0.2; n=$((n + 1)); done
	sed -n 1p "$W/data/setup-answer.txt" > "$W/ros/password"; sed -n 2p "$W/data/setup-answer.txt" > "$W/code"; rm -f "$W/data/setup-answer.txt"
}
TOKEN=0123456789abcdef0123456789abcdef
printf 'LF_ROS_PORT=8728\nLF_TOKEN=%s\n' $TOKEN > "$W/data/setup.txt"
installer & INS=$!; inc /lobbyfence/lobbyfence setup 2>> "$W/stderr.log"; wait $INS
inc /lobbyfence/lobbyfence start 2>> "$W/stderr.log"
PASS="$(cat "$W/ros/password")"
[ "${#PASS}" = 52 ] && [ "$(cat "$W/data/.webtoken")" = $TOKEN ] && [ "$(cat "$W/data/.routeros")" = "$PASS" ] && [ "$(stat -c %a "$W/data/.routeros" "$W/data/.webtoken" | tr '\n' ' ')" = "600 600 " ] && [ -s "$W/data/lobbyfence.conf" ] \
	&& [ ! -e "$W/data/setup.txt" ] && pass "first start: password and token made, handed to the installer, kept in files only root can read; default settings" || fail "first start: $(ls -la "$W/data")"
expect "...the account refused nobody" 0 "$(grep -c REFUSED "$W/ros/logins")"
expect "the page's address" "http://172.31.77.2/#t=$TOKEN" "$(lf url)"
expect "...its token handed back to the installer" $TOKEN "$(cat "$W/code")"
inl curl -s -m 5 http://172.31.77.2/ | grep -q "LF_PLATFORM = 'mikrotik'" && pass "the page answers from the LAN" || fail "page: $(inl curl -s -m 5 -i http://172.31.77.2/ | head -5)"
inl curl -s -m 5 http://172.31.77.2/lobbyfence/map.js | cmp -s - "$REPO/luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/map.js" && pass "...and its files" || fail "map.js"
expect "switched off: no rules in RouterOS" 0 "$(rules | grep -c '^lf[ab]-')"
cgi() { printf '%s\n' "$@" | inl curl -s -m 60 --data-binary @- http://172.31.77.2/cgi-bin/lobbyfence.cgi; }

cfg set lobbyfence.globals.enabled=1
cfg set lobbyfence.globals.geo_url=http://127.0.0.1:8080/batch
cfg set lobbyfence.globals.log_blocked=1
cfg set lobbyfence.game=zone
cfg set lobbyfence.game.enabled=1
cfg set lobbyfence.game.label='Test "game"'
cfg set lobbyfence.game.mode=monitor
cfg set lobbyfence.game.strict=0
cfg add_list lobbyfence.game.device=192.168.88.100
cfg add_list lobbyfence.game.remote_port=3074
cfg add_list lobbyfence.game.circle=50.1109,8.6821,800
cfg set lobbyfence.1st=zone
cfg set lobbyfence.1st.enabled=1
cfg add_list lobbyfence.1st.device=192.168.88.200
cfg add_list lobbyfence.1st.remote_port=9999

# --- 1. apply in monitor mode
lf apply || fail "apply returned an error: $(tail -3 "$W/stderr.log")"
fw_first | grep -q "^jump lf[ab]-fwd$" && pass "the way into the rules comes first in forward, before FastTrack" || fail "first rule of forward: $(fw_first)"
rules | grep -q "^lf[ab]-game-o " && rules | grep -q "^lf[ab]-1st-o " && pass "chains of both zones (one's name starts with a digit)" || fail "chains: $(rules | cut -d' ' -f1 | sort -u | tr '\n' ' ')"
inlist lf-priv 10.0.0.0/8 && inlist lf-on 0.0.0.0/0 && pass "lists filled, rules switched on" || fail "lists: $(ros get /ip/firewall/address-list list | sort | uniq -c)"
expect "monitor mode lets everything through" "45.10.0.1 ok 80.20.0.1 ok 99.30.0.1 ok" "$(probe 45.10.0.1 80.20.0.1 99.30.0.1)"

# --- 2. learn + locate
[ -z "$LAGGY" ] || sleep 2
lf cycle
expect "three servers learned" 3 "$(wc -l < "$RUN/state/game.ips" | tr -d ' ')"
expect "state of 45.10.0.1" in "$(awk '$1=="45.10.0.1"{print $2}' "$RUN/game.servers")"
expect "state of 80.20.0.1" out "$(awk '$1=="80.20.0.1"{print $2}' "$RUN/game.servers")"
expect "state of 99.30.0.1" unloc "$(awk '$1=="99.30.0.1"{print $2}' "$RUN/game.servers")"
expect "one batch lookup sent (curl)" 1 "$(wc -l < "$W/geo_calls.log" | tr -d ' ')"
inlist lf-game-in 45.10.0.1 && pass "the list of those inside has it" || fail "lf-game-in"
inlist lf-game-out 80.20.0.1 && pass "the list of those outside has it" || fail "lf-game-out"
probe 80.20.0.1 >/dev/null
lf status >/dev/null
st "z=d['zones'][0]; assert z['blocked'] > 0 and z['packets'] > 0, z" && pass "monitor mode counts would-be blocks" || fail "monitor counters: $(cat "$RUN/status.json")"
lf cycle
expect "no repeated lookups" 1 "$(wc -l < "$W/geo_calls.log" | tr -d ' ')"
c0="$(wc -l < "$W/ros/calls")"; lf cycle; lf cycle
expect "a pass with nothing new changes nothing in RouterOS (but the note that a pass was made)" 0 "$(tail -n +$((c0 + 1)) "$W/ros/calls" | grep -v "address-list/remove\|address-list/set" | wc -l)"

# --- 3. enforce / 4. strict
cfg set lobbyfence.game.mode=enforce
lf apply
# (the page in a real browser instead of the rest: LF_BROWSER=<maplibre's dist folder> [LF_SHOTS=<folder>])
if [ -n "${LF_BROWSER:-}" ]; then
	echo "$LANMAC 192.168.88.100 <img_src=x_onerror=window.__xss=1>Console" > "$W/ros/leases"
	cfg set lobbyfence.game.label=Game; cfg delete lobbyfence.1st; lf stop; lf start; probe 45.10.0.1 80.20.0.1 > /dev/null
	nsenter -t $LAN -n python3 "$HERE/browser_mikrotik.py" "$W" "$CT" "$LF_BROWSER" ${LF_SHOTS:-} || FAIL=$((FAIL + 1))
	exit $FAIL
fi
expect "enforce: outside blocked, unlocated allowed" "45.10.0.1 ok 80.20.0.1 blocked 99.30.0.1 ok 77.40.0.1 ok" "$(probe 45.10.0.1 80.20.0.1 99.30.0.1 77.40.0.1)"
cfg set lobbyfence.game.strict=1
lf apply
expect "strict: only located inside servers pass" "45.10.0.1 ok 80.20.0.1 blocked 99.30.0.1 blocked 77.40.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1 99.30.0.1 77.40.0.1)"
c0="$(grep -c 'filter/' "$W/ros/calls")"; lf apply
expect "the same settings applied again: RouterOS's rules are not touched (nothing written to its flash)" "$c0" "$(grep -c 'filter/' "$W/ros/calls")"

# --- 4b. FastTrack: the game's connections never go past the rules
inl python3 "$HERE/udp.py" stream 3074 45.10.0.1 20 3 >/dev/null
ros ct 4 192.168.88.100 > "$W/ct.txt"
grep "dst=45.10.0.1 " "$W/ct.txt" | grep "dport=3074" | grep -q FASTTRACK && fail "a game connection was taken past the firewall: $(cat "$W/ct.txt")" || pass "a game's running connection stays in LobbyFence's rules"
inl python3 "$HERE/udp.py" stream 5555 45.10.0.1 20 1 >/dev/null
ros ct 4 192.168.88.100 | grep "dport=5555" | grep -q FASTTRACK && pass "...anything else is taken past the firewall as always" || fail "FastTrack is off for the rest: $(ros ct 4 192.168.88.100)"
# one that was taken past it before LobbyFence was there: ended by the next apply, back through the rules
lf stop; bg $LAN python3 "$HERE/udp.py" stream 3074 80.20.0.1 20 12 > "$W/stream.txt"; S=$!
sleep 1.5; ros ct 4 192.168.88.100 | grep "dst=80.20.0.1" | grep -q FASTTRACK && f=1 || f=0
lf start; sleep 1
[ "$f" = 1 ] && ! ros ct 4 192.168.88.100 | grep "dst=80.20.0.1" | grep "dport=3074" | grep -q FASTTRACK && pass "a connection from before LobbyFence started comes back through the rules" || fail "old connection: fast before=$f, now: $(ros ct 4 192.168.88.100 | grep 80.20)"
kill $S; wait $S 2>/dev/null
lf stop; lf apply

# --- 5. allow / block lists, subnet allowed
cfg add_list lobbyfence.game.allow_ip=80.20.0.0/24
cfg add_list lobbyfence.game.block_ip=45.10.0.1
lf apply
expect "allow_ip / block_ip override geography" "45.10.0.1 blocked 80.20.0.1 ok" "$(probe 45.10.0.1 80.20.0.1)"
cfg delete lobbyfence.game.allow_ip; cfg delete lobbyfence.game.block_ip

# --- 6. country, polygon, no region
cfg add_list lobbyfence.game.country=us
lf apply
expect "country rule allows the US server" "80.20.0.1 ok" "$(probe 80.20.0.1)"
cfg delete lobbyfence.game.country; cfg delete lobbyfence.game.circle
cfg add_list lobbyfence.game.polygon='38,-80;45,-80;45,-70;38,-70'
lf apply
expect "polygon decides inside/outside" "45.10.0.1 blocked 80.20.0.1 ok" "$(probe 45.10.0.1 80.20.0.1)"
cfg delete lobbyfence.game.polygon
lf apply
expect "no region: every server blocked" "45.10.0.1 blocked 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
lf allow game 45.10.0.1 >/dev/null
expect "no region: whitelisted servers still allowed" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
lf unlist game 45.10.0.1 >/dev/null
cfg add_list lobbyfence.game.circle=50.1109,8.6821,800
lf apply

# --- 7. ports
cfg delete lobbyfence.game.remote_port; cfg add_list lobbyfence.game.remote_port=4000
lf apply
expect "traffic on other ports is not filtered" "80.20.0.1 ok" "$(probe 80.20.0.1)"
cfg delete lobbyfence.game.remote_port
for p in 1000 1001 1002 1003 1004 1005 1006 1007 1008 1009 1010 1011 1012 1013 3000-3050 3074 4000-4001 5000; do cfg add_list lobbyfence.game.remote_port=$p; done
lf apply || fail "apply with 18 port entries: $(tail -2 "$W/stderr.log")"
expect "long port list: split over several rules, still filtered" "80.20.0.1 blocked" "$(probe 80.20.0.1)"
cfg delete lobbyfence.game.remote_port; cfg add_list lobbyfence.game.remote_port=3074

# --- 7b. device by MAC, port on either side
cfg delete lobbyfence.game.device; cfg add_list lobbyfence.game.device="$(echo "$LANMAC" | tr 'a-f' 'A-F')"
cfg delete lobbyfence.game.remote_port; cfg add_list lobbyfence.game.port=3074
lf apply || fail "apply with MAC device"
expect "MAC-only device: geography still enforced" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
expect "either-side port: device port 3074 to server port 5555 is filtered" "80.20.0.1 blocked" "$(probe_port 5555 80.20.0.1)"
lf cycle
grep -qx "192.168.88.100" "$RUN/game.mip" && inlist lf-game-mip 192.168.88.100 && pass "MAC resolved to the device's current address" || fail "MAC: $(cat "$RUN/game.mip"; cat "$RUN/ros.arp")"
inl python3 "$HERE/udp.py" stream 3074 45.10.0.1 20 2 >/dev/null
ros ct 4 192.168.88.100 | grep "dst=45.10.0.1" | grep "dport=3074" | grep -q FASTTRACK && fail "FastTrack with a MAC device" || pass "...its running connections stay in the rules as well"
python3 -c "import json,sys; d=json.loads(sys.argv[1]); m=sys.argv[2].lower(); e=[x for x in d if x['mac']==m]; assert e and '192.168.88.100' in e[0]['ipv4'] and e[0]['name']=='My-PS5' and not any('10.99.0.2' in x['ipv4'] or '172.31.77.2' in x['ipv4'] for x in d), d" "$(lf devices)" "$LANMAC" \
	&& pass "devices: the console with its name, address and MAC - not the internet side, not the container" || fail "devices: $(lf devices)"
cfg delete lobbyfence.game.device; cfg add_list lobbyfence.game.device=192.168.88.100
cfg delete lobbyfence.game.port; cfg add_list lobbyfence.game.remote_port=3074
lf apply
expect "remote_port only: other server ports untouched" "80.20.0.1 ok" "$(probe_port 5555 80.20.0.1)"

# --- 7b2. device types: a PC and a PlayStation in one zone
inl $IP addr add 192.168.88.101/24 dev veth0
probe_from() { s="$1"; p="$2"; shift 2; inl env UDP_SRC="$s" python3 "$HERE/udp.py" probe "$p" "$@" | tr '\n' ' ' | sed 's/ $//'; }
cfg add_list lobbyfence.game.device=192.168.88.101
cfg set lobbyfence.game.platform=pc
cfg add_list lobbyfence.game.device_type=192.168.88.101=ps
cfg add_list lobbyfence.game.remote_port_ps=5555
lf apply || fail "apply with device types"
expect "device types: the PC on the zone's ports, the PlayStation on its own" "80.20.0.1 blocked 80.20.0.1 ok 80.20.0.1 blocked 80.20.0.1 ok" \
	"$(probe_from 192.168.88.100 3074 80.20.0.1) $(probe_from 192.168.88.100 5555 80.20.0.1) $(probe_from 192.168.88.101 5555 80.20.0.1) $(probe_from 192.168.88.101 3074 80.20.0.1)"
inlist lf-game-psdev 192.168.88.101 && ! inlist lf-game-dev 192.168.88.101 && inlist lf-game-dev 192.168.88.100 && pass "...the type's devices in lists of their own" || fail "type lists: $(ros get /ip/firewall/address-list list,address | grep dev)"
cfg del_list lobbyfence.game.device=192.168.88.101
for o in device_type remote_port_ps platform; do cfg delete lobbyfence.game.$o; done
lf apply
[ -z "$(ros members 4:lf-game-psdev)" ] && ! rules | grep -q 'game-ps' && pass "...gone again with the type" || fail "type left over"

# --- 7b3. the same device in two zones: both see all of its packets
cfg delete lobbyfence.1st.device; cfg add_list lobbyfence.1st.device=192.168.88.100
cfg delete lobbyfence.1st.remote_port; cfg add_list lobbyfence.1st.remote_port=3000-3100
cfg set lobbyfence.1st.mode=enforce; cfg set lobbyfence.1st.strict=0
cfg add_list lobbyfence.1st.circle=50.1109,8.6821,800
lf apply || fail "apply with two zones for one device"
probe 45.10.0.1 >/dev/null; [ -z "$LAGGY" ] || sleep 2; lf cycle
grep -q "^45.10.0.1 in" "$RUN/1st.servers" && grep -q "^45.10.0.1 in" "$RUN/game.servers" && pass "two zones, one device: both learn its server" || fail "two zones: $(cat "$RUN/1st.servers")"
bg $LAN python3 "$HERE/udp.py" stream 3074 45.10.0.1 20 9 > "$W/stream.txt"; S=$!
sleep 2; lf block 1st 45.10.0.1 >/dev/null; sleep 1
a="$(ros counters 4 | awk -F'\t' '$1 == "LobbyFence 1st: blocked" { print $2 }')"; sleep 2
b="$(ros counters 4 | awk -F'\t' '$1 == "LobbyFence 1st: blocked" { print $2 }')"
wait $S; [ "${b:-0}" -gt "${a:-0}" ] && pass "...what one of them blocks is blocked at once, in the middle of a match" || fail "second zone: blocked $a -> $b"
ros ct 4 192.168.88.100 | grep " sport=3074 dport=3074 " | grep -q FASTTRACK && fail "FastTrack with two zones: $(ros ct 4 192.168.88.100)" || pass "...and nothing goes past them"
lf unlist 1st 45.10.0.1 >/dev/null
cfg delete lobbyfence.1st.device; cfg add_list lobbyfence.1st.device=192.168.88.200; cfg delete lobbyfence.1st.circle; cfg delete lobbyfence.1st.remote_port; cfg add_list lobbyfence.1st.remote_port=9999
lf apply

# --- 7c. click to allow / block: live; also kept in changes waiting on the web page
cp "$W/data/lobbyfence.conf" "$RUN/staged.conf"
lf allow game 80.20.0.1 >/dev/null
expect "allow takes effect at once" "80.20.0.1 ok" "$(probe 80.20.0.1)"
grep -q "allow_ip '80.20.0.1'" "$W/data/lobbyfence.conf" && grep -q "allow_ip '80.20.0.1'" "$RUN/staged.conf" && pass "rule saved, also into the changes waiting on the web page" || fail "allow_ip not saved everywhere"
rm -f "$RUN/staged.conf"
lf block game 45.10.0.1 >/dev/null
expect "block takes effect at once (even inside the region)" "45.10.0.1 blocked" "$(probe 45.10.0.1)"
lf unlist game 80.20.0.1 45.10.0.1 >/dev/null
expect "unlist returns to the geographic decision" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"

# --- 7d. open for server tests
cfg set lobbyfence.game.burst_servers=3; cfg set lobbyfence.game.burst_open=4
lf apply || fail "apply with burst: $(tail -2 "$W/stderr.log")"
rules | grep -q "^lf[ab]-game-b " && pass "burst chain loaded" || fail "burst chain missing"
expect "3 servers: still filtered" "61.0.0.4 blocked 61.0.0.1 blocked 61.0.0.2 blocked" "$(probe 61.0.0.4 61.0.0.1 61.0.0.2)"
expect "4th server at once: zone opens" "61.0.0.3 ok" "$(probe 61.0.0.3)"
expect "while open, outside servers get through" "80.20.0.1 ok" "$(probe 80.20.0.1)"
live="$(lf live)"
python3 -c "import json,sys; z=json.loads(sys.argv[1])['zones']['game']; assert 0 <= z['open_left'] <= 4 and z['opened'] > 0, z" "$live" && pass "live state shows the zone open" || fail "live: $live"
sleep 12
expect "after the open time the regions apply again" "80.20.0.1 blocked" "$(probe 80.20.0.1)"
cfg set lobbyfence.game.burst_servers=0
lf apply
rules | grep -q "game-b " && fail "burst chain left with 0" || pass "0 turns it off (chain removed)"

# --- 7e. active now / packet rate
probe 45.10.0.1 >/dev/null; [ -z "$LAGGY" ] || sleep 2
python3 -c "import json,sys; z=json.loads(sys.argv[1])['zones']['game']; assert 0 <= z['active']['45.10.0.1'] <= 3, z" "$(lf live)" && pass "a server in use is listed as active" || fail "active: $(lf live)"
sleep 4
python3 -c "import json,sys; z=json.loads(sys.argv[1])['zones']['game']; assert 3 <= z['active']['45.10.0.1'] <= 7, z" "$(lf live)" && pass "its age grows while the device is quiet" || fail "age: $(lf live)"
bg $LAN python3 "$HERE/udp.py" stream 3074 45.10.0.1 20 7 >/dev/null; S=$!
sleep 2; lf live >/dev/null; sleep 2; live="$(lf live)"; wait $S
python3 -c "import json,sys; z=json.loads(sys.argv[1])['zones']['game']; assert z['rate']['45.10.0.1'] >= 5, z" "$live" && pass "packet rate from connection counts (game traffic ~20/s)" || fail "rate: $live"
out="$(lf diag)"
echo "$out" | grep -q "zone game" && echo "$out" | grep -q "RouterOS: 7.23.7" && echo "$out" | grep -q "in place, on for" && echo "$out" | grep -q "45.10.0.1" && pass "diag explains what the map shows, and RouterOS's part" || fail "diag: $out"
grep -q "^udp/3074" "$RUN/state/game.ports" && pass "ports seen: from RouterOS's connection list" || fail "ports: $(cat "$RUN/state/game.ports")"

# --- 7f. background service: a new outside server is blocked within seconds
cfg set lobbyfence.game.strict=0; cfg set lobbyfence.globals.interval=60
lf stop; lf start
sleep 3
inc sh -c 'kill -0 "$(cat /tmp/lobbyfence/daemon.pid)"' && pass "start runs the learning loop" || fail "no daemon"
expect "enforce: an unknown server first gets through" "62.0.0.1 ok" "$(probe 62.0.0.1)"
t0=$(date +%s); res=ok
while [ $(( $(date +%s) - t0 )) -lt 15 ]; do res="$(probe 62.0.0.1 | awk '{print $2}')"; [ "$res" = blocked ] && break; done
took=$(( $(date +%s) - t0 ))
[ "$res" = blocked ] && [ "$took" -le 9 ] && pass "new outside server blocked after ${took}s (learning pass is 60s)" || fail "not blocked fast ($res after ${took}s)"
probe 62.0.0.2 >/dev/null; [ -z "$LAGGY" ] || sleep 2; lf cycle; sleep 1
[ -z "$(ros members 4:lf-game-nw)" ] && pass "a learning pass empties the quick-check list" || fail "nw after cycle: $(ros members 4:lf-game-nw)"
t0=$(date +%s); lf reload; rc=$?; took=$(( $(date +%s) - t0 ))
[ "$rc" = 0 ] && [ "$took" -lt 20 ] && pass "reload: done in ${took}s" || fail "reload took ${took}s (rc $rc)"
! grep -q "=== crash" "$W/data/learned/crash.log" "$RUN/crash.log" 2>/dev/null && pass "...and nothing put on record as a crash" || fail "crash recorded: $(cat "$W/data/learned/crash.log" "$RUN/crash.log" 2>/dev/null | head -8)"
expect "all of it with one sign-in to RouterOS since the start" 1 "$(tail -n +"$(( $(grep -c . "$W/ros/logins") ))" "$W/ros/logins" | grep -c '^ok')"

# --- 7h. TCP ports of a zone for UDP, relays, data centres
cfg add_list lobbyfence.game.tcp_port=8400-8499; lf apply
expect "tcp_port: the server outside is blocked there too, other TCP ports are left alone" "45.10.0.1 ok 80.20.0.1 blocked 80.20.0.1 ok" "$(tprobe 8443 45.10.0.1 80.20.0.1) $(tprobe 443 80.20.0.1)"
cfg delete lobbyfence.game.tcp_port
for s in 166.117.234.156 75.2.200.1; do inw $IP addr add $s/32 dev veth1; done
bg $WAN python3 "$HERE/udp.py" serve_from 33237; T3=$!; bg $WAN python3 "$HERE/udp.py" serve_from 7500; T4=$!; bg $WAN python3 "$HERE/udp.py" tcpserve 33237 >/dev/null 2>&1; T5=$!; bg $WAN python3 "$HERE/udp.py" tcpserve 10201 >/dev/null 2>&1; T6=$!
bg $WAN python3 "$HERE/udp.py" serve_from 21116; T7=$!
sleep 0.7
expect "relays: left alone by a zone that doesn't block them" "166.117.234.156 ok" "$(probe_port 33237 166.117.234.156)"
cfg set lobbyfence.game.block_relays=1; lf apply || fail "apply with block_relays: $(tail -2 "$W/stderr.log")"
expect "block_relays: blocked on any high UDP port, not on a low one, not on RustDesk's" "166.117.234.156 blocked 166.117.234.156 ok 80.20.0.1 ok" "$(probe_port 33237 166.117.234.156) $(probe_port 7500 166.117.234.156) $(probe_port 21116 80.20.0.1)"
expect "...any other server on a high UDP port goes by its location" "80.20.0.1 blocked 45.10.0.1 ok" "$(probe_port 33237 80.20.0.1 45.10.0.1)"
expect "...over TCP the relays and the servers outside" "166.117.234.156 blocked 80.20.0.1 blocked 45.10.0.1 ok 75.2.200.1 ok" "$(tprobe 33237 166.117.234.156 80.20.0.1 45.10.0.1 75.2.200.1)"
expect "...a login or lobby on a lower one is left alone" "166.117.234.156 ok 80.20.0.1 ok" "$(tprobe 10201 166.117.234.156 80.20.0.1)"
kill $T3 $T4 $T5 $T6 $T7 2>/dev/null
cfg delete lobbyfence.game.block_relays
cp "$R/lobbyfence/share/networks.txt" "$W/networks.real"
printf 'lobbyfence-networks 1\n@1 50.1 8.7 DE\n@2 40.71 -74.01 US\n45.12 0/24:1 1/24:2\n' > "/proc/$CT/root/lobbyfence/share/networks.txt"
for s in 45.12.0.1 45.12.1.1; do inw $IP addr add $s/32 dev veth1; done
cfg set lobbyfence.game.strict=1; lf apply
expect "data centres: a new server in one inside the region gets through at once, one outside does not" "45.12.0.1 ok 45.12.1.1 blocked 45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.12.0.1 45.12.1.1 45.10.0.1 80.20.0.1)"
cat "$W/networks.real" > "/proc/$CT/root/lobbyfence/share/networks.txt"; rm -f "$RUN/game.nets"
t0=$(date +%s%N); lf apply; t1=$(date +%s%N)
n="$(ros members 4:lf-game-dc | wc -l)"; [ "$n" -gt 100 ] && pass "the real list of data centres: $n networks, applied in $(( (t1 - t0) / 1000000 )) ms" || fail "dc: $n"
cfg set lobbyfence.game.strict=0; lf apply
[ -z "$(ros members 4:lf-game-dc)" ] && pass "...no list in a zone that is not strict" || fail "dc left"

# --- 8. somebody changes RouterOS's rules by hand
id="$(ros get /ip/firewall/filter .id,chain | awk '$2 ~ /^lf[ab]-game-do$/ { print $1; exit }')"
ros do /ip/firewall/filter/remove "=.id=$id" >/dev/null
lf cycle
ros check 4 $(cat "$RUN/ros.sum4") && pass "a rule taken out by hand is back after a pass" || fail "not repaired: $(ros check 4 $(cat "$RUN/ros.sum4") 2>&1)"
h="$(ros get /ip/firewall/filter .id,jump-target | awk '$2 ~ /-fwd$/ { print $1; exit }')"
ros do /ip/firewall/filter/move "=numbers=$h" >/dev/null; lf cycle
fw_first | grep -q "^jump lf[ab]-fwd$" && pass "the way in moved behind FastTrack: back in front after a pass" || fail "first: $(fw_first)"
h="$(ros get /ip/firewall/filter .id,jump-target | awk '$2 ~ /-fwd$/ { print $1; exit }')"; ros do /ip/firewall/filter/remove "=.id=$h" >/dev/null
lf cycle; fw_first | grep -q "^jump lf[ab]-fwd$" && expect "...taken out altogether: back as well, one set of rules" 1 "$(rules | cut -c1-4 | grep '^lf[ab]-' | sort -u | wc -l)" || fail "first: $(fw_first)"

# --- 8b. RouterOS away for a while (its API restarts), and lists gone (the router restarted, the container did not)
kill $FAKE; sleep 1; lf cycle
grep -q "RouterOS can't be asked" "$RUN/log" && pass "RouterOS away: said once" || fail "no word: $(tail -3 "$RUN/log")"
lf cycle; expect "...only once" 1 "$(grep -c "RouterOS can't be asked" "$RUN/log")"
inr sh -c 'iptables-legacy -F; iptables-legacy -X; for s in $(ipset list -n); do ipset destroy $s; done'
fake; sleep 2; lf cycle; sleep 1
expect "...back, with nothing of LobbyFence's left: all of it is put in place again" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
grep -q "RouterOS answers again" "$RUN/log" && pass "...and said" || fail "log: $(tail -3 "$RUN/log")"

# --- 9. status for the page, the page's link through the web server
lf status >/dev/null
st "assert d['platform']=='mikrotik' and d['lag_supported'] is False and d['active'] is True and d['daemon'] is True, d" && pass "status.json: platform, no lag simulator, active" || fail "status.json: $(head -c 400 "$RUN/status.json")"
out="$(cgi wrongtoken "read status")"; echo "$out" | grep -q '"error"' && pass "the page's link refuses a wrong token" || fail "token: $out"
out="$(cgi $TOKEN "read status")"; echo "$out" | grep -q '"platform":"mikrotik"' && pass "...status" || fail "status: $out"
out="$(cgi $TOKEN "exec live")"; python3 -c "import json,sys; d=json.loads(sys.argv[1]); assert d['code']==0 and 'game' in json.loads(d['stdout'])['zones']" "$out" && pass "...live counters" || fail "live: $out"
out="$(cgi $TOKEN "exec devices")"; echo "$out" | grep -q "My-PS5" && pass "...devices" || fail "devices: $out"
cp "$W/data/lobbyfence.conf" "$W/conf.keep"
new="$(sed "s/option strict '0'/option strict '1'/" "$W/conf.keep")"
out="$(cgi $TOKEN "stage" "$new")"; echo "$out" | grep -q '"staged":true' && cgi $TOKEN apply | grep -q '"code":0' && grep -q "option strict '1'" "$W/data/lobbyfence.conf" && [ ! -e "$RUN/staged.conf" ] && pass "...Save & Apply" || fail "stage/apply: $out"
expect "...in effect" "45.10.0.1 ok 80.20.0.1 blocked 99.30.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1 99.30.0.1)"
out="$(cgi $TOKEN "exec debug")"; echo "$out" > "$W/debug.json"
python3 -c "import json,sys; o=json.load(open(sys.argv[1]))['stdout']; assert '==== RouterOS' in o and 'End of report' in o and sys.argv[2] not in o and sys.argv[3] not in o and 'secrettoken' not in o and 'lf-game-in' in o and 'model: MikroTik stand-in (RouterOS 7.23.7' in o and 'script: LobbyFence: started' in o, o" "$W/debug.json" "$PASS" "$TOKEN" && pass "...the debug report (without password and token)" || fail "debug: $(head -c 600 "$W/debug.json")"
expect "the page's web server hands out nothing but the page" "404 404 404" "$(for u in /../data/.routeros /data/.webtoken /share/fw-ros.sh; do inl curl -s -m 5 -o /dev/null -w '%{http_code} ' --path-as-is "http://172.31.77.2$u"; done | sed 's/ $//')"

# --- 10. the container as RouterOS runs it: init is the first program; stopped with SIGTERM
lf stop
printf 'LF_ROS_PORT=8728\nLF_TOKEN=%s\n' ffffffffffffffffffffffffffffffff > "$W/data/setup.txt"; installer & INS=$!     # (the installer doesn't know the token there is)
echo "+00:00" > "$W/ros/offset"     # (the router has just started: its time zone comes later)
( exec nsenter -t $CT -n -m -p -r -w env -i $CENV /lobbyfence/init ) > "$W/init.log" 2>&1 & I=$!; BG="$BG $!"
n=0; while ! grep -q "is running" "$W/init.log" && [ $n -lt 40 ]; do sleep 0.5; n=$((n + 1)); done
[ "$(cat "$W/data/.webtoken")" = "$TOKEN" ] && [ "$(cat "$W/code")" = "$TOKEN" ] && [ "$(cat "$W/ros/password")" != "$PASS" ] && [ "$(wc -c < "$W/ros/password")" = 53 ] && pass "installed again: a new password, the page's address stays - whatever the installer thinks it is" || fail "installed again: $(cat "$W/code")"
grep -q "LobbyFence is running: http://172.31.77.2/ " "$W/init.log" && ! grep -q "$TOKEN" "$W/init.log" && pass "init starts LobbyFence (and leaves the token out of the router's log)" || fail "init: $(cat "$W/init.log")"
expect "...it filters" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
loop_tz() { inc sh -c 'tr "\000" "\n" < /proc/$(cat /tmp/lobbyfence/daemon.pid)/environ' | grep '^TZ='; }
expect "...with the time zone the router says" "TZ=<+00>-0:00" "$(loop_tz)"
rm -f "$W/ros/offset"; inc sh -c 'kill -USR1 $(cat /tmp/lobbyfence/init.pid)'; sleep 6
expect "...and the right one as soon as the router knows it" "TZ=<-05>5:00" "$(loop_tz)"
a="$(inc sh -c 'grep "learning loop: intentional reload" /tmp/lobbyfence/log | tail -n 1; grep "learning loop started" /tmp/lobbyfence/log | tail -n 1' | awk '{ split($2, t, ":"); s[NR] = t[2] * 60 + t[3] } END { print (s[2] - s[1] + 3600) % 3600 }')"
[ "$a" -le 2 ] && pass "...the learning loop is back at once (${a}s)" || fail "loop away for ${a}s: $(inc tail -n 6 /tmp/lobbyfence/log)"
expect "...it still filters" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
# (its DNS servers: RouterOS leaves them to LobbyFence)
names() { tr '\n' ' ' < "$R/etc/resolv.conf" | sed 's/nameserver //g; s/ $//'; }
look() { inc sh -c 'kill -USR1 $(cat /tmp/lobbyfence/init.pid)'; sleep 3; names; }
expect "init asks RouterOS which DNS servers to use: the router itself and the ones it asks" "172.31.77.1 10.99.0.2" "$(names)"
bg $WAN python3 -c '
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(("10.99.0.2", 53))
while True:
    q, a = s.recvfrom(512)
    v4 = q[-4:-2] == b"\0\1"
    s.sendto(q[:2] + b"\x81\x80\0\1" + (b"\0\1" if v4 else b"\0\0") + b"\0\0\0\0" + q[12:] + (b"\xc0\x0c\0\1\0\1\0\0\0\x3c\0\4" + socket.inet_aton("10.99.0.2") if v4 else b""), a)
'
sleep 0.5
a="$(inc curl -s -m 5 -o /dev/null -w '%{remote_ip} %{time_namelookup}' http://lobbyfence.test:8443/)"
echo "$a" | awk '{ exit !($1 == "10.99.0.2" && $2 < 1) }' && pass "...a name is found at once, though the router itself doesn't answer (${a#* } s)" || fail "lookup of a name: $a"
printf '%s\n' allow-remote-requests=false servers=1.1.1.1,2606:4700::1111 dynamic-servers=10.99.0.2,1.1.1.1,10.99.0.3,10.99.0.4 > "$W/ros/dns"
expect "...the internet provider has given others: taken over (IPv4, three at most, each once)" "1.1.1.1 10.99.0.2 10.99.0.3" "$(look)"
printf '%s\n' use-doh-server=https://1.1.1.1/dns-query servers=1.1.1.1 > "$W/ros/dns"
expect "...a router with DNS over HTTPS: only the router is asked" 172.31.77.1 "$(look)"
printf '%s\n' allow-remote-requests=false dynamic-servers= > "$W/ros/dns"
expect "...none known yet (a restart, before the internet is there): the router" 172.31.77.1 "$(look)"
rm -f "$W/ros/dns"; echo 9.9.9.9 > "$W/ros/container-dns"; echo "nameserver 9.9.9.9" > "$R/etc/resolv.conf"
expect "...one that was set for the container by hand stays" 9.9.9.9 "$(look)"
: > "$W/ros/container-dns"
expect "...and back" "172.31.77.1 10.99.0.2" "$(look)"
rm -f "$W/ros/container-dns"
inc env LF_MARK=1 /lobbyfence/lobbyfence reload 2>> "$W/stderr.log"
p="$(inc cat /tmp/lobbyfence/daemon.pid)"; inc sh -c "kill -0 $p" && ! inc sh -c "tr '\\000' '\\n' < /proc/$p/environ" | grep -q LF_MARK && pass "...a command that restarts the learning loop has it started by init (RouterOS ends what a command starts)" || fail "loop $p: $(inc ps | tail -8)"
# (a new token: the page's address in the container's comment changes with it)
out="$(lf newtoken)"; t="$(cat "$W/data/.webtoken")"
[ "$t" != "$TOKEN" ] && [ "${#t}" = 32 ] && echo "$out" | grep -q "#t=$t$" && [ "$(ros get /container comment "?name=lobbyfence")" = "LobbyFence - its page: http://172.31.77.2/#t=$t" ] && ! echo "$out" | grep -q "still shows" \
	&& pass "a new token: the old address is out, the new one stands in the container's comment too" || fail "newtoken: $out / $(ros get /container name,comment)"
echo "$(cgi $TOKEN "exec live")" | grep -q '"code":0' && fail "the old token still works" || pass "...the old one is refused"
echo "$TOKEN" > "$W/data/.webtoken"
# (the page's update: the new package's installer runs in the container, under the same init)
mkdir -p "$LR-update/tree/lobbyfence-install"
tar -C "$REPO" --exclude=base --exclude=__pycache__ -cf - files freshtomato mikrotik i18n app-icon ddwrt/www luci-app-lobbyfence | tar -xf - -C "$LR-update/tree/lobbyfence-install"
sed -i 's/^LF_VERSION=.*/LF_VERSION="9.9.9"/' "$LR-update/tree/lobbyfence-install/files/usr/sbin/lobbyfence"
cp "$W/data/lobbyfence.conf" "$W/conf.before"
out="$(inc sh /tmp/lobbyfence-update/tree/lobbyfence-install/mikrotik/install.sh 2>&1)"
echo "$out" | grep -q "installed 9.9.9" && [ "$(lf version)" = 9.9.9 ] && cmp -s "$W/conf.before" "$W/data/lobbyfence.conf" && inl curl -s -m 5 http://172.31.77.2/ | grep -q "LF_PLATFORM = 'mikrotik'" && kill -0 $I && pass "the page's update: the new version runs, the settings stay, the page answers" || fail "update: $out / $(lf version)"
expect "...it filters" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
rm -rf "$LR-update"
IP1="$(pgrep -P $I | head -n 1)"
t0=$(date +%s); kill -TERM "$IP1"; wait $I; t1=$(date +%s)
grep -q "LobbyFence has stopped" "$W/init.log" && [ $((t1 - t0)) -le 8 ] && pass "...and stops properly within $((t1 - t0)) s when RouterOS stops the container" || fail "stop: $((t1 - t0)) s $(cat "$W/init.log")"
expect "stopped: everything passes at once" "45.10.0.1 ok 80.20.0.1 ok 99.30.0.1 ok" "$(probe 45.10.0.1 80.20.0.1 99.30.0.1)"
[ -s "$W/data/learned/zones/game.ips" ] && [ -s "$W/data/learned/geo.cache" ] && pass "learned servers saved" || fail "nothing saved: $(ls -R "$W/data")"
c0="$(grep -c 'filter/' "$W/ros/calls")"; inc rm -rf /tmp/lobbyfence; lf start
expect "started again: filters right away with what it learned" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
expect "...the rules were still there: RouterOS's flash is not written" "$c0" "$(grep -c 'filter/' "$W/ros/calls")"
# the container crashes (killed): five minutes later the rules lead nowhere - here the time is turned forward
sleep 4; inc sh -c 'kill -9 $(cat /tmp/lobbyfence/daemon.pid)'; sleep 1; ros on 2 4; sleep 5
expect "nobody says that the rules go on (a crash): they stop working by themselves" "80.20.0.1 ok" "$(probe 80.20.0.1)"
lf watchdog; sleep 4; expect "...the watchdog brings LobbyFence back" "80.20.0.1 blocked" "$(probe 80.20.0.1)"

# --- 11. zone removed / switched off / taken out
cfg delete lobbyfence.1st; lf apply
rules | grep -q -- "-1st-" && fail "deleted zone's chains left" || pass "deleted zone's chains removed"
[ -z "$(ros get /ip/firewall/address-list list | grep '^lf-1st-')" ] && pass "...and its lists" || fail "lists left: $(ros get /ip/firewall/address-list list | grep '^lf-1st-')"
cfg set lobbyfence.globals.enabled=0; lf apply
# (an entry the rules put into "...-now" in their last second can show up after the lists were cleared: RouterOS
# takes those out by itself, 15 seconds later)
n=0; while [ -n "$LAGGY" ] && [ $n -lt 17 ] && ros get /ip/firewall/address-list list | grep -q '^lf-.*-now$'; do sleep 1; n=$((n + 1)); done
[ "$(rules | grep -c 'lf[ab]-')" = 0 ] && [ -z "$(ros get /ip/firewall/address-list list | grep '^lf-')" ] && pass "switched off in the settings: no rules, no lists" || fail "left: $(rules | grep 'lf[ab]-') $(ros get /ip/firewall/address-list list | sort | uniq -c)"
cfg set lobbyfence.globals.enabled=1; lf reload
expect "...and on again" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
before="$(printf '%s\n' "$(sed 's/\t/ /g' "$W/ros/seed" | wc -l)")"
lf uninstall > /dev/null
[ "$(rules | grep -v '^lf[ab]-' | wc -l)" = "$((before + 1))" ] && [ "$(rules | grep -c 'lf[ab]-')" = 0 ] && [ -z "$(ros get /ip/firewall/address-list list)" ] && pass "uninstall: RouterOS has its own rules, nothing else" || fail "uninstall left: $(rules)"

real="$(grep -v -e "no valid address given" -e "is not a public address" -e "RouterOS's API" -e "RouterOS closed" "$W/stderr.log" 2>/dev/null)"
[ -z "$real" ] && pass "no error messages" || fail "errors: $(echo "$real" | sort | uniq -c | head -5)"
[ ! -s "$W/ros/err" ] && pass "the stand-in found nothing wrong with what it was asked" || fail "stand-in: $(head -c 800 "$W/ros/err")"
[ ! -s "/proc/$CT/root/tmp/lobbyfence/daemon.err" ] || { real="$(grep -v -e '^  \^ during' -e "RouterOS" "/proc/$CT/root/tmp/lobbyfence/daemon.err")"; [ -z "$real" ] && pass "...the learning loop neither" || fail "loop: $real"; }
echo "$N passed, $FAIL failed"
[ "$FAIL" = 0 ] && echo "ALL ROUTEROS TESTS PASSED"
exit $FAIL
