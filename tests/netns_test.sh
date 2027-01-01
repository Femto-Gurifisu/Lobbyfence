#!/bin/sh
# End-to-end test: LAN client -> router (LobbyFence) -> WAN game servers,
# all in network namespaces. Needs root, nft, python3 and a BusyBox binary.
#   usage: netns_test.sh <workdir> <busybox> <uci-prefix> <openwrt-checkout>
W="$1"; BB="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
sh "$HERE/setup_env.sh" "$@" >/dev/null || exit 1
. "$W/env.sh"
IP="$BB ip"
FAIL=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAIL=1; }
expect() { # description, expected, actual
	if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}

unshare -n sleep 900 & LAN=$!
unshare -n sleep 900 & RTR=$!
unshare -n sleep 900 & WAN=$!
sleep 0.3
inl() { nsenter -t $LAN -n "$@"; }
inr() { nsenter -t $RTR -n "$@"; }
inw() { nsenter -t $WAN -n "$@"; }

# router <-> lan (rl / veth0), router <-> wan (rw / veth1)
inr $IP link add rl type veth
inr $IP link add rw type veth
inr $IP link set dev veth0 netns $LAN
inr $IP link set dev veth1 netns $WAN
for p in $LAN $RTR $WAN; do nsenter -t $p -n $IP link set lo up; done

inr $IP addr add 192.168.1.1/24 dev rl;  inr $IP link set rl up
inr $IP addr add 10.99.0.1/24 dev rw;    inr $IP link set rw up
inr sh -c 'echo 1 > /proc/sys/net/ipv4/ip_forward'

inl $IP addr add 192.168.1.100/24 dev veth0; inl $IP link set veth0 up
inl $IP route add default via 192.168.1.1

inw $IP addr add 10.99.0.2/24 dev veth1; inw $IP link set veth1 up
for s in 45.10.0.1 80.20.0.1 99.30.0.1 77.40.0.1 61.0.0.1 61.0.0.2 61.0.0.3 61.0.0.4 62.0.0.1 63.0.0.1; do
	inw $IP addr add $s/32 dev veth1
	inr $IP route add $s/32 via 10.99.0.2
done
inw $IP route add 192.168.1.0/24 via 10.99.0.1

inw python3 "$HERE/udp.py" serve 3074 & SRV=$!
inw python3 "$HERE/udp.py" serve 5555 & SRV2=$!
inr python3 "$HERE/fake_geo.py" 8080 "$W/geo_calls.log" & GEO=$!
trap 'kill $LAN $RTR $WAN $SRV $SRV2 $GEO 2>/dev/null; pkill -f "^python3 .*(udp|fake_geo|fake_form).py" 2>/dev/null' EXIT INT TERM
sleep 0.5

probe() { inl python3 "$HERE/udp.py" probe 3074 "$@" | tr '\n' ' ' | sed 's/ $//'; }
probe_port() { p="$1"; shift; inl python3 "$HERE/udp.py" probe "$p" "$@" | tr '\n' ' ' | sed 's/ $//'; }
lf() { inr $LF "$@" 2>>"$W/stderr.log"; }   # errors collected, checked at the end
cfg() { "$W/bin/uci" "$@"; }

cfg set lobbyfence.globals.enabled=1
cfg set lobbyfence.globals.geo_url='http://127.0.0.1:8080/batch'
cfg set lobbyfence.globals.data_dir="$W/data"
cfg set lobbyfence.globals.log_blocked=1
# fresh install has no zones: create one the way the map page does
grep -q "config zone" "$W/etc/config/lobbyfence" && fail "default config should have no zones"
cfg set lobbyfence.game=zone
cfg set lobbyfence.game.enabled=1
cfg set lobbyfence.game.label='Test "game"'
cfg set lobbyfence.game.mode=monitor
cfg set lobbyfence.game.strict=0
cfg set lobbyfence.game.burst_servers=0
cfg add_list lobbyfence.game.device=192.168.1.100
cfg set lobbyfence.game.proto=udp
cfg set lobbyfence.game.game=fortnite
cfg add_list lobbyfence.game.remote_port=3074
cfg add_list lobbyfence.game.circle=50.1109,8.6821,800
cfg commit lobbyfence
# a zone whose name starts with a digit must still produce a valid ruleset
cfg set lobbyfence.1st=zone
cfg set lobbyfence.1st.enabled=1
cfg add_list lobbyfence.1st.device=192.168.1.200
cfg add_list lobbyfence.1st.remote_port=9999
cfg commit lobbyfence

# --- 0. sanity: no filter yet
expect "baseline connectivity" "45.10.0.1 ok 80.20.0.1 ok 99.30.0.1 ok" "$(probe 45.10.0.1 80.20.0.1 99.30.0.1)"

# --- 1. apply in monitor mode
lf apply || fail "apply returned error"
inr nft list table inet lobbyfence > "$W/table.txt" 2>&1 && pass "table loaded" || { fail "table not loaded"; cat "$W/run/nft.err"; }
expect "monitor mode lets everything through" "45.10.0.1 ok 80.20.0.1 ok 99.30.0.1 ok" "$(probe 45.10.0.1 80.20.0.1 99.30.0.1)"

# --- 2. learn + locate
lf cycle
expect "three servers learned" 3 "$(wc -l < "$W/run/state/game.ips" | tr -d ' ')"
expect "state of 45.10.0.1" in "$(awk '$1=="45.10.0.1"{print $2}' "$W/run/game.servers")"
expect "state of 80.20.0.1" out "$(awk '$1=="80.20.0.1"{print $2}' "$W/run/game.servers")"
expect "state of 99.30.0.1" unloc "$(awk '$1=="99.30.0.1"{print $2}' "$W/run/game.servers")"
expect "one batch lookup sent" 1 "$(wc -l < "$W/geo_calls.log" | tr -d ' ')"
expect "in4 set holds the inside server" 1 "$(inr nft list set inet lobbyfence z_game_in4 | grep -c 45.10.0.1)"
expect "out4 set holds the outside server" 1 "$(inr nft list set inet lobbyfence z_game_out4 | grep -c 80.20.0.1)"

probe 80.20.0.1 >/dev/null
hits="$(inr nft list chain inet lobbyfence z_game_x | awk '/counter packets/{for(i=1;i<NF;i++) if($i=="packets") print $(i+1)}')"
[ "${hits:-0}" -gt 0 ] && pass "monitor mode counts would-be blocks ($hits)" || fail "monitor hit counter stayed 0"

# second cycle must not look the same addresses up again
lf cycle
expect "no repeated lookups" 1 "$(wc -l < "$W/geo_calls.log" | tr -d ' ')"

# --- 2b. a learning pass between "settings saved" and "apply": the new zone's sets
# are not in the firewall yet. That was "nft rejected ... No such file or directory"
# (shown on the page, sent as a report), and refused the other zones' servers with it
cp "$W/etc/config/lobbyfence" "$W/config.keep"
cfg set lobbyfence.late=zone
cfg set lobbyfence.late.enabled=1
cfg add_list lobbyfence.late.device=192.168.1.201
cfg add_list lobbyfence.late.device=aa:bb:cc:dd:ee:77
cfg add_list lobbyfence.late.remote_port=9998
cfg commit lobbyfence
inr nft flush set inet lobbyfence z_game_in4; rm -f "$W/run/sets.last"; : > "$W/run/sets.force"
rm -f "$W/run/last_error"
lf cycle
[ ! -s "$W/run/last_error" ] && ! grep -q "nft rejected" "$W/run/log" && pass "a new zone saved, its rules not loaded yet: the learning pass says nothing" \
	|| fail "a new zone before its apply: $(cat "$W/run/last_error" 2>/dev/null)"
expect "...the other zones' servers are updated all the same" 1 "$(inr nft list set inet lobbyfence z_game_in4 | grep -c 45.10.0.1)"
[ -s "$W/run/sets.wait" ] && pass "...and the pass remembers that it waits for them" || fail "no sets.wait"
lf allow late 203.0.113.9 >/dev/null && [ ! -s "$W/run/last_error" ] && pass "...Always allow for the new zone: taken, no error" || fail "allow before apply: $(cat "$W/run/last_error" 2>/dev/null)"
lf apply
expect "...its apply loads it, with what was allowed" 1 "$(inr nft list set inet lobbyfence z_late_fa4 | grep -c 203.0.113.9)"
lf cycle
[ ! -e "$W/run/sets.wait" ] && [ ! -s "$W/run/last_error" ] && pass "...nothing left to wait for" || fail "still waiting after the apply"
# no apply ever comes (settings changed by hand): the pass builds the rules itself, after a minute
cfg set lobbyfence.hand=zone; cfg set lobbyfence.hand.enabled=1
cfg add_list lobbyfence.hand.device=192.168.1.202; cfg add_list lobbyfence.hand.remote_port=9997; cfg commit lobbyfence
lf cycle; lf cycle
inr nft list set inet lobbyfence z_hand_in4 >/dev/null 2>&1 && fail "rules built at once, without waiting for apply" || pass "saved by hand, no apply: waited for at first"
echo "$(($(date +%s) - 61))" > "$W/run/sets.wait"
lf cycle
inr nft list set inet lobbyfence z_hand_in4 >/dev/null 2>&1 && [ ! -e "$W/run/sets.wait" ] && [ ! -s "$W/run/last_error" ] \
	&& pass "...a minute later the learning pass puts them in place" || fail "the zone saved by hand never got its rules"
cp "$W/config.keep" "$W/etc/config/lobbyfence"
lf apply

# a full flash (played with a reserve nothing can meet): Always allow is refused with the reason, no setting changes
cp "$W/etc/config/lobbyfence" "$W/config.keep"
out="$(LF_CONF_RESERVE=999999999 inr $LF allow game 9.9.9.9 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && echo "$out" | grep -q "flash is full" && cmp -s "$W/config.keep" "$W/etc/config/lobbyfence" && pass "Always allow on a full flash: refused with the reason, no setting changed" || fail "full flash: $rc $out"

# --- 3. enforce
cfg set lobbyfence.game.mode=enforce; cfg commit lobbyfence
lf apply
expect "enforce: outside blocked, unlocated allowed" \
	"45.10.0.1 ok 80.20.0.1 blocked 99.30.0.1 ok 77.40.0.1 ok" "$(probe 45.10.0.1 80.20.0.1 99.30.0.1 77.40.0.1)"

# --- 4. strict
cfg set lobbyfence.game.strict=1; cfg commit lobbyfence
lf apply
expect "strict: only located inside servers pass" \
	"45.10.0.1 ok 80.20.0.1 blocked 99.30.0.1 blocked 77.40.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1 99.30.0.1 77.40.0.1)"

# --- 5. allow / block overrides
cfg add_list lobbyfence.game.allow_ip=80.20.0.0/24
cfg add_list lobbyfence.game.block_ip=45.10.0.1
cfg commit lobbyfence
lf apply
expect "allow_ip / block_ip override geography" \
	"45.10.0.1 blocked 80.20.0.1 ok" "$(probe 45.10.0.1 80.20.0.1)"
cfg delete lobbyfence.game.allow_ip; cfg delete lobbyfence.game.block_ip; cfg commit lobbyfence

# --- 6. country rule (US allowed in addition to the circle)
cfg add_list lobbyfence.game.country=us; cfg commit lobbyfence
lf apply
expect "country rule allows the US server" "80.20.0.1 ok" "$(probe 80.20.0.1)"
cfg delete lobbyfence.game.country; cfg commit lobbyfence

# --- 6b. polygon region (a box around New York instead of the Frankfurt circle)
cfg delete lobbyfence.game.circle
cfg add_list lobbyfence.game.polygon='38,-80;45,-80;45,-70;38,-70'
cfg commit lobbyfence
lf apply
expect "polygon decides inside/outside" "45.10.0.1 blocked 80.20.0.1 ok" "$(probe 45.10.0.1 80.20.0.1)"
cfg delete lobbyfence.game.polygon; cfg add_list lobbyfence.game.circle=50.1109,8.6821,800; cfg commit lobbyfence
lf apply

# --- 6c. no region drawn: nothing is inside, so strict / enforce block every server
cfg delete lobbyfence.game.circle; cfg commit lobbyfence
lf apply
expect "no region: every server blocked" "45.10.0.1 blocked 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
lf allow game 45.10.0.1 >/dev/null
expect "no region: whitelisted servers still allowed" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
lf unlist game 45.10.0.1 >/dev/null
cfg add_list lobbyfence.game.circle=50.1109,8.6821,800; cfg commit lobbyfence
lf apply

# --- 7. ports outside the zone are untouched
cfg set lobbyfence.game.remote_port=4000; cfg commit lobbyfence
lf apply
expect "traffic on other ports is not filtered" "80.20.0.1 ok" "$(probe 80.20.0.1)"
cfg delete lobbyfence.game.remote_port; cfg add_list lobbyfence.game.remote_port=3074; cfg commit lobbyfence
lf apply

# --- 7b. phone-style zone: device given only by MAC, game port on either side
LANMAC="$(inl $IP link show veth0 | awk '/link\/ether/ { print $2 }')"
cfg delete lobbyfence.game.device; cfg add_list lobbyfence.game.device="$(echo "$LANMAC" | tr 'a-f' 'A-F')"
cfg delete lobbyfence.game.remote_port; cfg add_list lobbyfence.game.port=3074
cfg commit lobbyfence
lf apply || fail "apply with MAC device"
expect "MAC-only device: geography still enforced" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
expect "either-side port: device port 3074 to server port 5555 is filtered" "80.20.0.1 blocked" "$(probe_port 5555 80.20.0.1)"
lf cycle
grep -qx "192.168.1.100" "$W/run/game.mip" && pass "MAC resolved to the device's current IP" || fail "MAC resolution ($(cat "$W/run/game.mip" 2>/dev/null))"
inr nft list set inet lobbyfence z_game_mip4 | grep -q "192.168.1.100" && pass "resolved IP loaded for inbound matching" || fail "z_game_mip4 empty"
python3 -c "import json,sys; z=json.load(open(sys.argv[1]))['zones'][0]; assert z['macs']==1 and '192.168.1.100' in z['devices'], z" "$W/run/status.json" \
	&& pass "status.json lists the device's addresses" || fail "status.json devices"
# the settings' number in the status (an open page in a second window goes by it): one more with a change
no() { lf status >/dev/null; python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['conf'])" "$W/run/status.json"; }
n1="$(no)"; n2="$(no)"; l="$(cfg get lobbyfence.game.label 2>/dev/null)"
cfg set lobbyfence.game.label="Another name"; n3="$(no)"; cfg commit lobbyfence; n4="$(no)"
[ "$n1" -ge 1 ] && [ "$n2" = "$n1" ] && [ "$n3" = "$n1" ] && [ "$n4" = $((n1 + 1)) ] \
	&& pass "the settings' number: one more when a change is committed, not before" || fail "settings' number: $n1 $n2 $n3 $n4"
[ -n "$l" ] && cfg set lobbyfence.game.label="$l" || cfg delete lobbyfence.game.label; cfg commit lobbyfence
devs="$(lf devices)"
python3 -c "import json,sys; d=json.loads(sys.argv[1]); m=sys.argv[2].lower(); e=[x for x in d if x['mac']==m]; assert e and '192.168.1.100' in e[0]['ipv4'], d" "$devs" "$LANMAC" \
	&& pass "devices lists the console with its IP and MAC" || fail "devices: $devs"
# the internet side's neighbours (the ISP's gateway) are not LAN devices
inr $IP route add default via 10.99.0.2
inr $BB ping -c1 -W1 10.99.0.2 >/dev/null 2>&1
inr grep -q "^10.99.0.2 .* rw" /proc/net/arp || fail "test setup: no ARP entry for the WAN gateway"
devs="$(lf devices)"
inr $IP route del default via 10.99.0.2
python3 -c "import sys; d=sys.argv[1]; assert '10.99.0.2' not in d and '192.168.1.100' in d, d" "$devs" \
	&& pass "devices leaves out the WAN side's neighbours (the ISP's gateway)" || fail "devices lists the WAN gateway: $devs"
inr nft list chain inet lobbyfence z_game_o4 | grep -q "update @z_game_seen4" && ! inr nft list chain inet lobbyfence z_game_o4 | grep -q "ct state new update @z_game_seen4" \
	&& pass "outbound traffic keeps servers seen" || fail "seen rule"
# back to the plain IP device for the remaining steps
cfg delete lobbyfence.game.device; cfg add_list lobbyfence.game.device=192.168.1.100
cfg delete lobbyfence.game.port; cfg add_list lobbyfence.game.remote_port=3074
cfg commit lobbyfence
lf apply
expect "remote_port only: other server ports untouched" "80.20.0.1 ok" "$(probe_port 5555 80.20.0.1)"

# --- 7c. click-to-allow / block: live, without Save & Apply
out="$(lf allow game 80.20.0.1)"
expect "allow takes effect at once" "80.20.0.1 ok" "$(probe 80.20.0.1)"
lf block game 45.10.0.1 >/dev/null
expect "block takes effect at once (even inside the region)" "45.10.0.1 blocked" "$(probe 45.10.0.1)"
python3 -c "import json,sys; d=json.load(open(sys.argv[1]))['zones'][0]; assert d['allow']==['80.20.0.1'] and d['block']==['45.10.0.1'], d" "$W/run/status.json" \
	&& pass "rules listed in status.json" || fail "status.json allow/block"
[ "$(cfg -q get lobbyfence.game.allow_ip)" = "80.20.0.1" ] && pass "rule saved in the configuration" || fail "uci allow_ip"
lf block game 80.20.0.1 >/dev/null
expect "switching a server from allow to block" "80.20.0.1 blocked" "$(probe 80.20.0.1)"
[ -z "$(cfg -q get lobbyfence.game.allow_ip)" ] && pass "allow rule removed when blocking" || fail "allow_ip not cleared"
lf unlist game 80.20.0.1 45.10.0.1 >/dev/null
expect "unlist returns to the geographic decision" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
lf allow nosuchzone 1.2.3.4 >/dev/null 2>&1 && fail "allow accepted an unknown zone" || pass "allow rejects unknown zones"
lf allow game garbage >/dev/null 2>&1 && fail "allow accepted garbage" || pass "allow rejects invalid addresses"

# --- 7d. open for server tests: more than 3 servers at once opens the zone briefly
cfg set lobbyfence.game.mode=enforce; cfg set lobbyfence.game.strict=1
cfg set lobbyfence.game.burst_servers=3; cfg set lobbyfence.game.burst_open=4
cfg commit lobbyfence
lf apply || fail "apply with burst"
inr nft list chain inet lobbyfence z_game_b4 >/dev/null 2>&1 && pass "burst chain loaded" || { fail "burst chain missing"; cat "$W/run/nft.err"; }
expect "3 servers: still filtered" "80.20.0.1 blocked 61.0.0.1 blocked 61.0.0.2 blocked" "$(probe 80.20.0.1 61.0.0.1 61.0.0.2)"
expect "4th server at once: zone opens" "61.0.0.3 ok" "$(probe 61.0.0.3)"
expect "while open, outside servers get through" "80.20.0.1 ok" "$(probe 80.20.0.1)"
live="$(lf live)"
python3 -c "import json,sys; z=json.loads(sys.argv[1])['zones']['game']; assert 1 <= z['open_left'] <= 4 and z['opened'] > 0, z" "$live" \
	&& pass "live state shows the zone open ($live)" || fail "live: $live"
sleep 12   # open time (4 s) and the counting window (10 s) both over
expect "after the open time the regions apply again" "80.20.0.1 blocked" "$(probe 80.20.0.1)"
python3 -c "import json,sys; z=json.loads(sys.argv[1])['zones']['game']; assert z['open_left'] == 0, z" "$(lf live)" \
	&& pass "live state shows it closed" || fail "still open"
lf status >/dev/null
python3 -c "import json,sys; z=json.load(open(sys.argv[1]))['zones'][0]; assert z['burst']==3 and z['burst_open']==4 and z['opened']>0, z" "$W/run/status.json" \
	&& pass "status.json reports the setting" || fail "status.json burst fields"
cfg set lobbyfence.game.burst_servers=0; cfg commit lobbyfence; lf apply
inr nft list table inet lobbyfence | grep -q z_game_b4 && fail "burst chain left with 0" || pass "0 turns it off"
inr nft list table inet lobbyfence | grep -q z_1st_b4 && fail "zones without a setting should not open for server tests" || pass "open for server tests is off by default"

# --- 7e. "active now" = traffic within the last 30 seconds
probe 45.10.0.1 >/dev/null
python3 -c "import json,sys; z=json.loads(sys.argv[1])['zones']['game']; assert 0 <= z['active']['45.10.0.1'] <= 3 and z['active_window'] == 15, z" "$(lf live)" \
	&& pass "a server in use is listed as active, with its last-packet age" || fail "active list: $(lf live)"
inr nft list chain inet lobbyfence z_game_i4 | grep -q "@z_game_now4" && fail "server-sent packets count as activity" \
	|| pass "only packets from the device count as activity"
sleep 5
python3 -c "import json,sys; z=json.loads(sys.argv[1])['zones']['game']; assert 4 <= z['active']['45.10.0.1'] <= 7, z" "$(lf live)" \
	&& pass "age grows while the device is quiet" || fail "age: $(lf live)"
sleep 12
python3 -c "import json,sys; z=json.loads(sys.argv[1])['zones']['game']; assert not z['active'], z" "$(lf live)" \
	&& pass "15 s without packets from the device: no longer active" || fail "still active: $(lf live)"

# --- 7f. a brand-new outside server is blocked within seconds (background service running)
cfg set lobbyfence.game.mode=enforce; cfg set lobbyfence.game.strict=0; cfg set lobbyfence.globals.interval=60; cfg commit lobbyfence
lf apply
inr $LF daemon >/dev/null 2>&1 & DAEMON=$!
sleep 3
expect "enforce: an unknown server first gets through" "62.0.0.1 ok" "$(probe 62.0.0.1)"
t0=$(date +%s); res=ok
while [ $(( $(date +%s) - t0 )) -lt 15 ]; do
	res="$(probe 62.0.0.1 | awk '{print $2}')"; [ "$res" = blocked ] && break
done
took=$(( $(date +%s) - t0 ))
[ "$res" = blocked ] && [ "$took" -le 8 ] && pass "new outside server blocked after ${took}s (learning cycle is 60s)" || fail "not blocked fast ($res after ${took}s)"

# --- 7g. "active now" needs real traffic: a busy server vs a single ping
probe 63.0.0.1 >/dev/null      # (one at a time: both use local port 3074)
inl python3 "$HERE/udp.py" stream 3074 45.10.0.1 20 6 & STREAM=$!
sleep 2; lf live >/dev/null; sleep 1.5
live="$(lf live)"
wait $STREAM
python3 -c "import json,sys; z=json.loads(sys.argv[1])['zones']['game']; r=z['rate']; assert r['45.10.0.1'] >= 5 and r.get('63.0.0.1', 0) < 1, r" "$live" \
	&& pass "packet rate tells game traffic from a single ping" || fail "rates: $live"
kill "$(cat "$W/run/daemon.pid")" $DAEMON 2>/dev/null; wait $DAEMON 2>/dev/null
cfg set lobbyfence.globals.interval=20; cfg set lobbyfence.game.strict=1; cfg commit lobbyfence
lf apply

# --- 7h. lag simulator (netem): only this device's game traffic gets the lag,
# in the direction(s) chosen
# (needs an iproute2 "tc"; point LF_REAL_TC at one if it is not on PATH)
if command -v "${LF_REAL_TC:-tc}" >/dev/null 2>&1; then
export LF_TC="$HERE/fake_tc.sh" LF_REAL_TC="${LF_REAL_TC:-tc}" LF_TC_LOG="$W/tc.log" LF_TC_DEVIP=192.168.1.100 LF_IP="$IP"
# answer from the server's own address for these checks (like a real game server)
kill $SRV 2>/dev/null; pkill -f "^python3 .*udp.py serve 3074" 2>/dev/null; sleep 0.2
inw python3 "$HERE/udp.py" serve_from 3074 & SRV=$!
sleep 0.4
# a second table after LobbyFence counts the tagged packets of each direction
inr nft -f - <<'NFT'
table inet lagcheck {
	counter down { }
	counter up { }
	chain f {
		type filter hook forward priority 10; policy accept;
		ip daddr 192.168.1.100 meta mark & 0x7f000000 == 0x01000000 counter name "down"
		ip saddr 192.168.1.100 ct mark & 0x7f000000 == 0x01000000 counter name "up"
	}
}
NFT
cnt() { inr nft list counter inet lagcheck "$1" | awk '/packets/ { for (i = 1; i < NF; i++) if ($i == "packets") print $(i + 1) }'; }
qd() { inr "$LF_REAL_TC" -s qdisc show dev lflag1 | awk '/Sent/ { print $4; exit }'; }
lagrun() { # direction -> probes once; sets R and D U Q (tagged down, tagged up, queue packets)
	: > "$W/tc.log"
	cfg set lobbyfence.game.lag=1; cfg set lobbyfence.game.lag_delay=80; cfg set lobbyfence.game.lag_jitter=10
	cfg set lobbyfence.game.lag_loss=1.5; cfg set lobbyfence.game.lag_direction="$1"; cfg commit lobbyfence
	lf apply
	d0="$(cnt down)"; u0="$(cnt up)"; q0="$(qd)"
	R="$(probe 45.10.0.1)"
	probe_port 5555 45.10.0.1 >/dev/null
	D=$(( $(cnt down) - d0 )); U=$(( $(cnt up) - u0 )); Q=$(( $(qd) - ${q0:-0} ))
}

lagrun down
expect "lag down: the game still works" "45.10.0.1 ok" "$R"
grep -q "root netem limit 10000 delay 80ms 10ms loss 1.5%" "$W/tc.log" && pass "lag down: netem gets ping, jitter and loss" || fail "lag down: netem args: $(cat "$W/tc.log")"
grep -q "filter add dev rl egress pref 4915 protocol all handle 0x1000000/0x7f000000 fw action mirred egress redirect dev lflag1" "$W/tc.log" \
	&& pass "lag down: LAN egress filter redirects the tagged packets" || fail "lag down: filter: $(cat "$W/tc.log")"
grep -q "filter add dev rl ingress" "$W/tc.log" && fail "lag down: upload filters added" || pass "lag down: no upload filters"
[ "$D" = 1 ] && [ "$U" = 0 ] && pass "lag down: only the game's reply is tagged" || fail "lag down: tagged down=$D up=$U"
[ "$Q" -ge 1 ] && pass "lag down: it passes through the lag queue" || fail "lag down: queue saw $Q"

lagrun up
expect "lag up: the game still works" "45.10.0.1 ok" "$R"
grep -q "root netem limit 10000 delay 80ms 10ms loss 1.5%" "$W/tc.log" && pass "lag up: full delay on the way out" || fail "lag up: netem args: $(cat "$W/tc.log")"
grep -q "filter add dev rl ingress pref 4914 protocol ip u32 match ip src 192.168.1.100/32 action ctinfo cpmark 0x7f000000 continue" "$W/tc.log" \
	&& pass "lag up: connection mark copied onto the zone device's uploads" || fail "lag up: ctinfo filter: $(cat "$W/tc.log")"
grep "action ctinfo" "$W/tc.log" | grep -v "match ip src 192.168.1.100/32" | grep -q . \
	&& fail "lag up: the mark is copied for other devices' packets too: $(grep "action ctinfo" "$W/tc.log")" || pass "lag up: other devices' packets are left alone"
grep -q "filter add dev rl ingress pref 4915 protocol all handle 0x1000000/0x7f000000 fw action mirred egress redirect dev lflag1" "$W/tc.log" \
	&& pass "lag up: LAN ingress filter redirects the game's uploads" || fail "lag up: filter: $(cat "$W/tc.log")"
grep -q "filter add dev rl egress pref 4915" "$W/tc.log" && fail "lag up: download filter added" || pass "lag up: no download filter"
[ "$U" -ge 1 ] && [ "$D" = 0 ] && pass "lag up: the game's connection is tagged, its replies are not" || fail "lag up: tagged down=$D up=$U"
[ "$Q" -ge 1 ] && pass "lag up: uploads pass through the lag queue" || fail "lag up: queue saw $Q"

lagrun both
expect "lag both: the game still works" "45.10.0.1 ok" "$R"
grep -q "root netem limit 10000 delay 40ms 5ms loss 1.5%" "$W/tc.log" && pass "lag both: delay split in half each way (adds up to 80 ms)" || fail "lag both: netem args: $(cat "$W/tc.log")"
grep -q " egress pref 4915" "$W/tc.log" && grep -q " ingress pref 4915" "$W/tc.log" && pass "lag both: filters for both directions" || fail "lag both: filters: $(cat "$W/tc.log")"
[ "$D" = 1 ] && [ "$U" -ge 1 ] && pass "lag both: both directions tagged" || fail "lag both: tagged down=$D up=$U"
[ "$Q" -ge 2 ] && pass "lag both: both directions pass through the lag queue ($Q)" || fail "lag both: queue saw $Q"
grep -q "TC-ERROR" "$W/tc.log" && fail "lag: tc rejected a command: $(grep TC-ERROR "$W/tc.log")" || pass "lag: every tc command is valid"
lf status >/dev/null
python3 -c "import json,sys; z=json.load(open(sys.argv[1]))['zones'][0]['lag']; assert z['on'] and z['dir']=='both' and z['delay']==80 and z['jitter']==10 and z['loss']==1.5 and z['active'] and z['error']=='', z" "$W/run/status.json" \
	&& pass "lag: status.json reports it" || fail "lag: status $(cat "$W/run/status.json")"

# hand-edited odd numbers must not break status.json
cfg set lobbyfence.game.lag_delay=007; cfg set lobbyfence.game.lag_loss=5.; cfg set lobbyfence.game.burst_servers=05; cfg commit lobbyfence
lf status >/dev/null
python3 -c "import json,sys; z=json.load(open(sys.argv[1]))['zones'][0]; assert z['lag']['delay']==7 and z['lag']['loss']==0 and z['burst']==5, z" "$W/run/status.json" \
	&& pass "odd hand-edited numbers keep status.json valid" || fail "status.json broken by odd numbers: $(head -c 300 "$W/run/status.json")"
cfg set lobbyfence.game.lag_delay=80; cfg set lobbyfence.game.lag_loss=1.5; cfg set lobbyfence.game.burst_servers=0; cfg commit lobbyfence

# the LAN device restarting wipes its hooks: the next pass puts them back
inr "$LF_REAL_TC" qdisc del dev rl clsact
lf cycle
inr "$LF_REAL_TC" filter show dev rl egress pref 4915 | grep -q . && inr "$LF_REAL_TC" filter show dev rl ingress pref 4915 | grep -q . \
	&& pass "lag: filters come back after the LAN device lost them" || fail "lag: not restored after a network restart"
lf cycle
[ "$(grep -c "went missing" "$W/run.log" 2>/dev/null)" = 1 ] && pass "lag: no repeated repairs once restored" || fail "lag: repairs every pass"
# a device of the zone gets another address (DHCP, a phone given by MAC): its
# upload hook follows on the next pass
: > "$W/tc.log"
cfg add_list lobbyfence.game.device=192.168.1.150; cfg commit lobbyfence
lf cycle; lf cycle
grep -q "ingress pref 4914 protocol ip u32 match ip src 192.168.1.150/32 action ctinfo" "$W/tc.log" \
	&& pass "lag: a device's new address gets its upload hook on the next pass" || fail "lag: no hook for the new address: $(cat "$W/tc.log")"
: > "$W/tc.log"; lf cycle
grep -q "filter add" "$W/tc.log" && fail "lag: hooks set up again with nothing changed" || pass "lag: and only then"
cfg del_list lobbyfence.game.device=192.168.1.150; cfg commit lobbyfence

cfg set lobbyfence.game.lag=0; cfg commit lobbyfence
lf apply
inr $IP link show lflag1 >/dev/null 2>&1 && fail "lag: queue left behind" || pass "lag: switching it off removes the queue"
inr "$LF_REAL_TC" filter show dev rl egress | grep -q . && fail "lag: egress filter left behind" || pass "lag: and the download filter"
inr "$LF_REAL_TC" filter show dev rl ingress | grep -q . && fail "lag: ingress filters left behind" || pass "lag: and the upload filters"
inr "$LF_REAL_TC" qdisc show dev rl | grep -q clsact && fail "lag: clsact left behind" || pass "lag: and the hook LobbyFence added"
inr nft delete table inet lagcheck
kill $SRV 2>/dev/null; pkill -f "^python3 .*udp.py serve_from 3074" 2>/dev/null; sleep 0.2
inw python3 "$HERE/udp.py" serve 3074 & SRV=$!
sleep 0.4
unset LF_TC LF_IP
else
	echo "SKIP: lag simulator checks (no tc program)"
fi

# --- 7i. MediaTek's hardware acceleration (GL.iNet's firmware) takes connections over and hides them from the
# firewall: its limit for that is raised above what a game sends, and it leaves connections with a connection
# helper alone (those going out): the game's get one that does nothing for them - nobody else's
inr nft list table inet lobbyfence | grep -q "ct helper" && fail "hnat: a helper without the accelerator" || pass "hnat: nothing on a router without it"
mkdir -p "$W/hnat"
printf '%s\n' "addr=0x1|ppe=0|index=7|state=BIND|type=IPv4 HNAPT|192.168.1.100:4000->45.10.0.1:3074=>203.0.113.9:4000->45.10.0.1:3074|aa:bb:cc:dd:ee:01=>aa:bb:cc:dd:ee:02|etype=0x0800" \
	"addr=0x2|ppe=0|index=8|state=UNBIND|type=IPv4 HNAPT|45.10.0.1:3074->203.0.113.9:4000=>0.0.0.0:0->0.0.0.0:0|" "addr=0x3|ppe=0|index=9|state=BIND|type=IPv4 HNAPT|192.168.1.7:1->1.2.3.4:443=>203.0.113.9:1->1.2.3.4:443|" > "$W/hnat/all_entry"
echo untouched > "$W/hnat/hnat_setting"
export LF_HNAT="$W/hnat"
# (with address translation, as a real router has it: a helper works on those connections' packets)
inr nft -f - <<'NFT'
table inet hnatcheck {
	chain nat {
		type nat hook postrouting priority 100; policy accept;
		oifname "rw" masquerade
	}
}
NFT
# (connections to a server port that have the helper, asked from the kernel)
helped() { inr python3 "$HERE/cthelper.py" "$1" | grep -c " amanda$"; }
talk() { inl python3 -c "import socket,sys
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(2); s.connect((sys.argv[1], int(sys.argv[2]))); n = 0
for m in (b'x', b'CONNECT ', b'\\x00\\x01abc\\x00octet\\x00', b'', bytes(range(256)) * 4, b'x'):
    s.send(m)
    if s.recv(2048) == m: n += 1
print(n)" "$@"; }
kill $SRV $SRV2 2>/dev/null; pkill -f "^python3 .*udp.py serve (3074|5555)" 2>/dev/null; sleep 0.2
inw python3 "$HERE/udp.py" serve_from 3074 & SRV=$!
inw python3 "$HERE/udp.py" serve_from 5555 & SRV2=$!
lf apply; sleep 0.4
expect "hnat: its limit raised above what a game sends" "1 200" "$(cat "$W/hnat/hnat_setting")"
expect "hnat: the game works, whatever is in its packets" 6 "$(talk 45.10.0.1 3074)"
expect "...another program on the same device too" 6 "$(talk 45.10.0.1 5555)"
expect "hnat: the game's connection has the helper that keeps it out of the accelerator" 1 "$(helped 3074)"
expect "...no other program's has" 0 "$(helped 5555)"
expect "hnat: a server outside the region is blocked as ever" "80.20.0.1 blocked" "$(probe 80.20.0.1)"
lf status > /dev/null
grep -q '"hnat"' "$W/run/status.json" && fail "hnat: a warning though it is kept out" || pass "hnat: no warning on the page"
printf 'nf_conntrack 1 0 - Live 0x0\necm 1236992 0 - Live 0x0\nqca_nss_drv 1 0 - Live 0x0\n' > "$W/modules"
export LF_PROC_MODULES="$W/modules"; lf debug > "$W/hnat.txt" 2>/dev/null; unset LF_PROC_MODULES
grep -q "^hardware acceleration (Qualcomm): loaded: ecm$" "$W/hnat.txt" && pass "the report says when Qualcomm's accelerator is loaded" || fail "ecm: $(grep -i qualcomm "$W/hnat.txt")"
grep -q "hardware acceleration (MediaTek HNAT): takes a connection over from 200 packets a second on (set by LobbyFence; its own limit is 30)" "$W/hnat.txt" \
	&& grep -q 'connection helper "amanda" for the game.s connections: yes' "$W/hnat.txt" \
	&& grep -q "45.10.0.1: taken over (BIND) 1, only seen (UNBIND) 1" "$W/hnat.txt" && pass "hnat: the report says what the accelerator does with the server in use" || fail "hnat report: $(grep -A4 -i hnat "$W/hnat.txt" | head -8)"
grep -A6 "MediaTek HNAT" "$W/hnat.txt" | grep -q "203.0.113\|aa:bb:cc\|1.2.3.4\|192.168.1.7" && fail "hnat report: other connections or addresses in it" || pass "...and nothing of the network's other connections"
# its driver loaded anew has its own limit back (its folder is newer than LobbyFence's note then): set again
echo "its own" > "$W/hnat/hnat_setting"; lf cycle
expect "hnat: the limit is not set again on every pass" "its own" "$(cat "$W/hnat/hnat_setting")"
touch -d "2020-01-01 00:00" "$W/run/hnat.limit"; touch "$W/hnat"; lf cycle
expect "...but when its driver was loaded anew" "1 200" "$(cat "$W/hnat/hnat_setting")"
# (a restart, as an update does: the limit must not go back for that second - a match under way would be taken over)
echo "left alone" > "$W/hnat/hnat_setting"; lf teardown restart
expect "hnat: LobbyFence restarted - the limit stays" "left alone" "$(cat "$W/hnat/hnat_setting")"
lf apply
expect "...and is set when it is back" "1 200" "$(cat "$W/hnat/hnat_setting")"
lf teardown stop
expect "hnat: LobbyFence stopped - its own limit is back" "1 30" "$(cat "$W/hnat/hnat_setting")"
# a firmware with neither: the rules load without the helper, the page and the report say so
rm -f "$W/hnat/hnat_setting"
LF_HNAT_HELPER=nosuch lf apply
inr nft list table inet lobbyfence | grep -q "chain forward" && ! inr nft list table inet lobbyfence | grep -q "ct helper" && pass "hnat, no such helper here: the rules load without it" || fail "hnat without a helper: the rules"
lf status > /dev/null
python3 -c "import json,sys; s=json.load(open(sys.argv[1])); assert s['hnat'] is True and s['offload'] is True and s['conntrack'] in (True, False), s" "$W/run/status.json" && pass "...the page can warn" || fail "status: $(head -c 300 "$W/run/status.json")"
LF_HNAT_HELPER=nosuch lf debug > "$W/hnat.txt" 2>/dev/null
grep -q "30 packets a second on (its own limit - LobbyFence can.t set it here)" "$W/hnat.txt" && grep -q 'connection helper "nosuch" for the game.s connections: no (package kmod-nf-nathelper-extra)' "$W/hnat.txt" \
	&& pass "...and the report says why" || fail "report without a helper: $(grep -A3 HNAT "$W/hnat.txt" | head -5)"
unset LF_HNAT; inr nft delete table inet hnatcheck; rm -rf "$W/hnat"
kill $SRV $SRV2 2>/dev/null; pkill -f "^python3 .*udp.py serve_from (3074|5555)" 2>/dev/null; sleep 0.2
inw python3 "$HERE/udp.py" serve 3074 & SRV=$!
inw python3 "$HERE/udp.py" serve 5555 & SRV2=$!
lf apply; sleep 0.4

# --- 8. status json, list, whereis
lf status >/dev/null
python3 -c "import json,sys; d=json.load(open(sys.argv[1])); z=d['zones'][0]; assert z['id']=='game' and z['inside']==1 and z['outside']==2 and z['rev'] >= 1, z; print('PASS: status.json valid:', z)" "$W/run/status.json" || fail "status.json"
lf list game out | grep -q 80.20.0.1 && pass "list filter" || fail "list filter"
r1=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['zones'][0]['rev'])" "$W/run/status.json")
lf cycle; lf cycle
r2=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['zones'][0]['rev'])" "$W/run/status.json")
[ "$r1" = "$r2" ] && pass "server list revision stays put when nothing changed" || fail "revision moved without changes ($r1 -> $r2)"
# Save & Apply with the same region reuses the classification (fast) and still loads every server
lf apply
r2b=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['zones'][0]['rev'])" "$W/run/status.json")
[ "$r2b" = "$r2" ] && inr nft list set inet lobbyfence z_game_out4 | grep -q 80.20.0.1 \
	&& expect "apply with an unchanged region: same verdicts, nothing reclassified" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)" \
	|| fail "apply with unchanged region: rev $r2 -> $r2b or sets not loaded"
lf forget game 99.30.0.1 >/dev/null; lf status >/dev/null
r3=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['zones'][0]['rev'])" "$W/run/status.json")
[ "$r3" -gt "$r2" ] && pass "...and moves when the list changes ($r2 -> $r3)" || fail "revision did not move after forget ($r2 -> $r3)"
lf whereis 80.20.0.1 | grep -q "zone game: out" && pass "whereis" || fail "whereis"

# --- 8b. debug report; an unexpected stop of the learning loop is recorded
out="$(lf debug)"
echo "$out" | grep -q "^LobbyFence debug report" && echo "$out" | grep -q "^nftables table inet lobbyfence" && echo "$out" | grep -q "^==== End of report" \
	&& pass "debug report with the nftables table" || fail "debug: $(echo "$out" | head -5)"
echo "$out" | grep -q "elements = " && fail "debug report lists the server sets (too long)" || pass "debug report leaves the server lists out"
inr $LF daemon >/dev/null 2>&1 & DAEMON=$!
n=0; while [ ! -f "$W/run/daemon.alive" ] && [ $n -lt 20 ]; do sleep 0.2; n=$((n + 1)); done
kill -9 "$(cat "$W/run/daemon.pid")"; wait $DAEMON 2>/dev/null
inr $LF daemon >/dev/null 2>&1 & DAEMON=$!     # (procd starts it again)
n=0; while ! grep -q "^=== crash" "$W/data/crash.log" 2>/dev/null && [ $n -lt 25 ]; do sleep 0.2; n=$((n + 1)); done
grep -q "^=== crash" "$W/data/crash.log" 2>/dev/null && pass "a killed learning loop is recorded as a crash when it is started again" || fail "no crash record"
kill "$(cat "$W/run/daemon.pid")" 2>/dev/null; wait $DAEMON 2>/dev/null
[ ! -f "$W/run/daemon.alive" ] && pass "a normal stop leaves no crash mark" || fail "daemon.alive left after TERM"
lf status >/dev/null
python3 -c "import json,sys; p=json.load(open(sys.argv[1]))['problems']; assert p['crashes']==1 and p['error_time']>0, p" "$W/run/status.json" && pass "status.json: crash count and last error" || fail "problems: $(cat "$W/run/status.json" | head -c 300)"
# a loop that keeps stopping (procd starts it again every 5 s): one record on
# flash per 10 minutes at most, the others in RAM - the newest 8 of them
m1="$(md5sum < "$W/data/crash.log")"
for i in 1 2 3 4 5 6 7 8 9 10; do
	echo "999999 $(date +%s)" > "$W/run/daemon.alive"
	inr $LF daemon >/dev/null 2>&1 & DAEMON=$!
	n=0; while [ "$(cut -d' ' -f1 "$W/run/daemon.alive" 2>/dev/null)" = 999999 ] && [ $n -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
	kill "$(cat "$W/run/daemon.pid")" 2>/dev/null; wait $DAEMON 2>/dev/null
done
[ "$(md5sum < "$W/data/crash.log")" = "$m1" ] && pass "a crash loop does not write the flash again within 10 minutes" || fail "crash.log on flash rewritten"
expect "...the records go to RAM, the newest 8 kept" 8 "$(grep -c '^=== crash' "$W/run/crash.log" 2>/dev/null)"
lf status >/dev/null
python3 -c "import json,sys; p=json.load(open(sys.argv[1]))['problems']; assert p['crashes']==9, p" "$W/run/status.json" && pass "...and are counted with the one on flash" || fail "problems: $(head -c 300 "$W/run/status.json")"
lf debug clear >/dev/null
python3 -c "import json,sys; p=json.load(open(sys.argv[1]))['problems']; assert p['crashes']==0 and p['error']=='', p" "$W/run/status.json" && pass "debug clear" || fail "debug clear"

# --- 9. import + forget
printf '51.50.0.1, 8.8.8.8\n10.0.0.5 garbage\n' | lf import game - | grep -q "imported 2" && pass "import keeps only public addresses" || fail "import"
lf forget game 8.8.8.8 >/dev/null
grep -q '^8.8.8.8 ' "$W/run/state/game.ips" && fail "forget" || pass "forget"

# --- 9b. IPv6: the same filtering for a device's IPv6 game traffic
if python3 -c "import socket; socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)" 2>/dev/null; then
inl $IP -6 addr add fd00:1::100/64 dev veth0 nodad; inr $IP -6 addr add fd00:1::1/64 dev rl nodad
inr $IP -6 addr add fd99::1/64 dev rw nodad;       inw $IP -6 addr add fd99::2/64 dev veth1 nodad
inr sh -c 'echo 1 > /proc/sys/net/ipv6/conf/all/forwarding'
inl $IP -6 route add default via fd00:1::1
for s in 2a00:1450::1 2600:1::1; do inw $IP -6 addr add $s/128 dev veth1 nodad; inr $IP -6 route add $s/128 via fd99::2; done
inw $IP -6 route add fd00:1::/64 via fd99::1
inw python3 "$HERE/udp.py" serve6 3074 & SRV6=$!
sleep 0.5
cfg add_list lobbyfence.game.device=fd00:1::100; cfg commit lobbyfence
lf apply
probe 2a00:1450::1 2600:1::1 >/dev/null     # strict: unknown servers wait until located
lf cycle
expect "IPv6: server inside the region allowed, outside blocked" "2a00:1450::1 ok 2600:1::1 blocked" "$(probe 2a00:1450::1 2600:1::1)"
inr nft list set inet lobbyfence z_game_out6 | grep -q "2600:1::1" && pass "IPv6: outside server in the IPv6 block set" || fail "IPv6: z_game_out6 lacks 2600:1::1"
lf list game | grep -q "2a00:1450::1 in" && pass "IPv6: listed as inside" || fail "IPv6: list: $(lf list game | grep 2a00)"
kill $SRV6 2>/dev/null; pkill -f "^python3 .*udp.py serve6" 2>/dev/null
cfg del_list lobbyfence.game.device=fd00:1::100; cfg commit lobbyfence
lf apply
else
	echo "SKIP: IPv6 checks (this kernel has no IPv6)"
fi

# --- 10. firewall table self-heals
inr nft delete table inet lobbyfence
lf cycle
inr nft list table inet lobbyfence >/dev/null 2>&1 && pass "table rebuilt by cycle" || fail "table not rebuilt"

# --- 10b. the kernel refuses the new rule set: no rules are left - not the old
# settings' either (the router works as without LobbyFence) - and the next
# learning pass tries again
cat > "$W/nft-refuse" <<'EOF'
#!/bin/sh
# refuses LobbyFence's rule set (like a kernel without a feature it uses), runs the rest
if [ "$1" = -f ] && grep -q "^chain forward" "$2" 2>/dev/null; then echo "Error: Could not process rule: No such file or directory" >&2; exit 1; fi
exec nft "$@"
EOF
chmod +x "$W/nft-refuse"
before="$(probe 45.10.0.1 80.20.0.1)"
inr env NFT="$W/nft-refuse" $LF apply >/dev/null 2>&1 && fail "apply said it worked" || pass "a refused rule set: apply reports the failure"
inr env NFT="$W/nft-refuse" $LF cycle >/dev/null 2>&1   # (a learning pass trying again, still refused)
inr nft list table inet lobbyfence >/dev/null 2>&1 && fail "the old rules were left in place" || pass "...and leaves no rules behind (not the old ones either)"
expect "...so the router works as without LobbyFence" "45.10.0.1 ok 80.20.0.1 ok" "$(probe 45.10.0.1 80.20.0.1)"
python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert d['active'] is False and 'nft rejected' in d['problems']['error'], d['problems']" "$W/run/status.json" \
	&& pass "...the status says so, with the reason" || fail "status after a refused apply: $(head -c 400 "$W/run/status.json")"
lf cycle
inr nft list table inet lobbyfence >/dev/null 2>&1 && expect "the next learning pass puts the rules in place again" "$before" "$(probe 45.10.0.1 80.20.0.1)" \
	|| fail "rules not back after a pass"
[ "$(grep -c "could not be put in place" "$W/run.log")" = 1 ] && pass "said once in the log, not on every pass" || fail "log: $(grep -c "could not be put in place" "$W/run.log")"

# --- 11. persist + teardown + restore after "reboot"
lf teardown
inr nft list table inet lobbyfence >/dev/null 2>&1 && fail "table still present after teardown" || pass "teardown removes table"
[ -s "$W/data/zones/game.ips" ] && [ -s "$W/data/geo.cache" ] && pass "learned data persisted" || fail "persist"
mt() { python3 -c "import os,sys; print(os.stat(sys.argv[1]).st_mtime_ns, os.stat(sys.argv[2]).st_mtime_ns)" "$W/data/geo.cache" "$W/data/zones/game.ips"; }
m1="$(mt)"; sleep 1.1; lf persist; m2="$(mt)"
[ "$m1" = "$m2" ] && pass "saving again with nothing new writes nothing to flash" || fail "unchanged files rewritten ($m1 -> $m2)"
rm -rf "$W/run"                                            # simulate reboot (tmpfs gone)
lf apply
expect "after reboot: restored data enforced immediately" \
	"45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
grep -q "add element inet lobbyfence z_game_out4 {.*80.20.0.1" "$W/run/ruleset.nft" && grep -q "^delete table inet lobbyfence" "$W/run/ruleset.nft" \
	&& pass "rules and learned servers are applied in one transaction (no gap)" || fail "ruleset.nft does not carry the learned server sets"

# --- 11b. deleting a zone removes its rules and learned data
[ -f "$W/run/state/1st.ips" ] || fail "precondition: zone 1st has a state file"
cfg delete lobbyfence.1st; cfg commit lobbyfence
lf apply
[ ! -e "$W/run/state/1st.ips" ] && [ ! -e "$W/data/zones/1st.ips" ] && pass "deleted zone's learned data removed" || fail "1st data left behind"
inr nft list table inet lobbyfence | grep -q "z_1st_" && fail "deleted zone still in the firewall" || pass "deleted zone gone from the firewall"
python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert [z['id'] for z in d['zones']]==['game'], d['zones']" "$W/run/status.json" \
	&& pass "deleted zone gone from status.json" || fail "status.json still lists 1st"
expect "remaining zone unaffected" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"

# --- 12. disabling removes the table
cfg set lobbyfence.globals.enabled=0; cfg commit lobbyfence
lf apply
inr nft list table inet lobbyfence >/dev/null 2>&1 && fail "table present while disabled" || pass "disabled -> no table"
expect "disabled: all traffic passes" "80.20.0.1 ok" "$(probe 80.20.0.1)"

# --- 13. API check: working service, then a dead one
out="$(lf apitest)"
python3 -c "import json,sys; d=json.loads(sys.argv[1]); assert d['ok'] and d['country']=='US' and d['ip']=='8.8.8.8', d" "$out" \
	&& pass "apitest reports a working service ($out)" || fail "apitest ok case: $out"
pkill -f "^python3 .*fake_geo.py" ; sleep 0.3
out="$(lf apitest)"; rc=$?
python3 -c "import json,sys; d=json.loads(sys.argv[1]); assert not d['ok'] and 'no answer' in d['error'], d" "$out" && [ $rc -ne 0 ] \
	&& pass "apitest reports a dead service" || fail "apitest failure case: $out"
python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert 'no answer' in d['geo']['error'], d['geo']" "$W/run/status.json" \
	&& pass "API failure shows up in status.json" || fail "status.json geo error"
lf apitest 10.0.0.1 >/dev/null 2>&1 && fail "apitest accepted a private address" || pass "apitest rejects private addresses"

# --- 13b. servers file: download on this router, import on a "new" one - located with no lookup
cfg set lobbyfence.globals.enabled=1; cfg set lobbyfence.game.game=fortnite; cfg commit lobbyfence
lf apply
lf export > "$W/servers.txt"
grep -qx 'lobbyfence-servers 1' "$W/servers.txt" && grep -q '^game fortnite Test game$' "$W/servers.txt" \
	&& grep -q '^80\.20\.0\.1 -\?[0-9.]* -\?[0-9.]* [A-Z][A-Z] [0-9]*$' "$W/servers.txt" && grep -q '^45\.10\.0\.1 ' "$W/servers.txt" \
	&& pass "export: the located servers under the zone's game" || fail "export: $(head -12 "$W/servers.txt")"

# --- 13c. Send to LobbyFence (share-servers): only this router's own finds for the listed
# games, in data-centre networks, not built in or sent before - to the form
# (here a stand-in on 127.0.0.1:8090; the test addresses count as data centres in a copy
# of the network list, the real list leaves them out)
inr python3 "$HERE/fake_form.py" 8090 "$W/form.log" & FORM=$!
mkdir -p "$W/share"; cp "$LF_SHARE"/* "$W/share/"
echo "45.10.0.0/16 80.20.0.0/16" > "$W/share/server-networks.txt"
shf() { inr env LF_SHARE="$W/share" LF_SHARE_URL="http://127.0.0.1:8090/forms/d/e/x/formResponse" $LF share-servers "$@" 2>>"$W/share.err"; }
sleep 0.4
st="$(shf status)"
python3 -c "import json,sys; d=json.loads(sys.argv[1]); assert d['auto']==0 and d['pending']==2 and d['last']==0 and d['sent']==0, d" "$st" \
	&& pass "share-servers status: off, 2 found servers waiting to be sent" || fail "share status: $st"
pv="$(shf preview)"
echo "$pv" | head -1 | grep -qx 'lobbyfence-servers 1' && echo "$pv" | grep -qx 'game fortnite Fortnite' \
	&& echo "$pv" | grep -q '^45\.10\.0\.1 ' && echo "$pv" | grep -q '^80\.20\.0\.1 ' && ! echo "$pv" | grep -q 'Test' \
	&& pass "preview: a servers file under the game's own name, not the zone's label" || fail "share preview: $pv"
st="$(inr env LF_SHARE_URL=http://127.0.0.1:8090/x $LF share-servers status)"
python3 -c "import json,sys; d=json.loads(sys.argv[1]); assert d['pending']==0, d" "$st" \
	&& pass "with the real network list these addresses (not data centres) would not be sent" || fail "real network list: $st"
out="$(shf now)"; rc=$?
python3 - "$W/form.log" <<'PY' && pass "sent: one answer to the form, in its field, with just the two servers ($out)" || fail "share now: rc=$rc $out $(cat "$W/form.log" "$W/share.err" 2>/dev/null | head -5)"
import json, sys
a = [json.loads(l) for l in open(sys.argv[1])]
assert len(a) == 1 and a[0]["fields"] == ["entry.902986460"] and a[0]["path"].endswith("/formResponse"), a
assert "x-www-form-urlencoded" in a[0]["type"], a
t = a[0]["text"].splitlines()
assert t[0] == "lobbyfence-servers 1" and "game fortnite Fortnite" in t, t
assert sorted(l.split()[0] for l in t if l[:1].isdigit()) == ["45.10.0.1", "80.20.0.1"], t
assert all(len(l.split()) == 5 for l in t if l[:1].isdigit()), t
PY
st="$(shf status)"
python3 -c "import json,sys; d=json.loads(sys.argv[1]); assert d['last_ok']==1 and d['last_n']==2 and d['pending']==0 and d['sent']==2 and d['last']>0, d" "$st" \
	&& pass "after sending: remembered as sent, nothing waiting" || fail "share status after send: $st"
grep -q "sent 2 new game server(s) to LobbyFence" "$W/run.log" 2>/dev/null || grep -rq "sent 2 new game server" "$W/run" 2>/dev/null \
	&& pass "the log says what was sent" || fail "no log line for the send"
out="$(shf now)"
[ "$out" = "nothing new to send" ] && [ "$(wc -l < "$W/form.log")" = 1 ] \
	&& pass "sending again: nothing new, nothing sent" || fail "second send: $out / $(wc -l < "$W/form.log")"
# the form down: nothing marked as sent, the failure is told
rm -f "$W/data/share.sent"; touch "$W/form.log.down"
out="$(shf now 2>&1)"; rc=$?
st="$(shf status)"
[ $rc -ne 0 ] && python3 -c "import json,sys; d=json.loads(sys.argv[1]); assert d['last_ok']==0 and d['sent']==0 and d['pending']==2, d" "$st" \
	&& pass "form not answering: an error, nothing counted as sent" || fail "form down: rc=$rc $out $st"
rm -f "$W/form.log.down"
# an answer the form refuses (400, with its confirmation text in the page) is not taken as sent
inr env LF_SHARE="$W/share" LF_SHARE_URL="http://127.0.0.1:8090/forms/d/e/x/notaform" $LF share-servers now >/dev/null 2>&1; rc=$?
[ $rc -ne 0 ] && [ ! -s "$W/data/share.sent" ] && pass "an answer the form refuses (400) is not counted as sent" || fail "400 counted as sent"
# once a day: on -> the first time within the hour; the learning loop sends when it is time
st="$(shf auto on)"; js="$(shf status)"
python3 -c "import json,sys; d=json.loads(sys.argv[1]); assert d['auto']==1 and d['now']+300 <= d['next'] <= d['now']+3600, d" "$js" \
	&& [ "$st" = on ] && pass "auto on: the first send is within the hour" || fail "auto on: $st $js"
echo 1 > "$W/data/share.next"; : > "$W/form.log"
inr env LF_SHARE="$W/share" LF_SHARE_URL="http://127.0.0.1:8090/forms/d/e/x/formResponse" $LF daemon >/dev/null 2>&1 & DAEMON=$!
n=0; while [ ! -s "$W/form.log" ] && [ $n -lt 60 ]; do sleep 0.5; n=$((n + 1)); done
sleep 1
kill "$(cat "$W/run/daemon.pid" 2>/dev/null)" $DAEMON 2>/dev/null; wait $DAEMON 2>/dev/null
js="$(shf status)"
[ "$(wc -l < "$W/form.log")" = 1 ] && python3 -c "import json,sys; d=json.loads(sys.argv[1]); assert d['last_ok']==1 and d['sent']==2 and abs(d['next'] - d['now'] - 86400) <= 960, d" "$js" \
	&& pass "the learning loop sends by itself when it is time, then again in about a day" || fail "daemon send: $(wc -l < "$W/form.log") $js"
# Google's answer is told apart by its status: after a redirect, without the confirmation text,
# or cut off after the 200 - the form has the answer each time, so it counts as sent (and the
# log says how it went)
for mode in redirect nomarker cut; do
	rm -f "$W/data/share.sent" "$W/data/share.last"; : > "$W/form.log"; echo "$mode" > "$W/form.log.mode"
	out="$(shf now 2>&1)"; rc=$?
	js="$(shf status)"
	[ $rc -eq 0 ] && [ "$(wc -l < "$W/form.log")" = 1 ] \
		&& python3 -c "import json,sys; d=json.loads(sys.argv[1]); assert d['last_ok']==1 and d['sent']==2 and d['pending']==0, d" "$js" \
		&& pass "form answer '$mode': counted as sent, not sent again" || fail "form answer '$mode': rc=$rc $out $js"
done
rm -f "$W/form.log.mode"
lg="$(cat "$W/run.log" "$W/run/log" 2>/dev/null)"
echo "$lg" | grep -q "sent 2 new game server(s) to LobbyFence (curl: HTTP 200, exit 0, no confirmation shown" \
	&& echo "$lg" | grep -q "sent 2 new game server(s) to LobbyFence (curl: HTTP 200, exit 18" \
	&& pass "the log says how each answer came back" || fail "share log lines: $(echo "$lg" | grep 'to LobbyFence' | tail -4)"
# failing again and again: it waits longer each time (2 hours, then 4) instead of every 2 hours
rm -f "$W/data/share.sent" "$W/data/share.last"; touch "$W/form.log.down"
for want in 7200 14400; do
	echo 1 > "$W/data/share.next"
	inr env LF_SHARE="$W/share" LF_SHARE_URL="http://127.0.0.1:8090/forms/d/e/x/formResponse" $LF daemon >/dev/null 2>&1 & DAEMON=$!
	n=0; while [ "$(cat "$W/data/share.next" 2>/dev/null)" = 1 ] && [ $n -lt 60 ]; do sleep 0.5; n=$((n + 1)); done
	sleep 0.5
	kill "$(cat "$W/run/daemon.pid" 2>/dev/null)" $DAEMON 2>/dev/null; wait $DAEMON 2>/dev/null
	js="$(shf status)"
	python3 -c "import json,sys; d=json.loads(sys.argv[1]); assert d['last_ok']==0 and d['sent']==0 and abs(d['next'] - d['now'] - $want) <= 60, d" "$js" \
		&& pass "failure $([ $want = 7200 ] && echo 1 || echo 2) in a row: next try in $((want / 3600)) hours" || fail "backoff $want: $js"
done
rm -f "$W/form.log.down"
st="$(shf auto off)"; js="$(shf status)"
python3 -c "import json,sys; d=json.loads(sys.argv[1]); assert d['auto']==0 and d['next']==0, d" "$js" && [ "$st" = off ] && [ ! -f "$W/data/share.next" ] \
	&& pass "auto off: nothing scheduled any more" || fail "auto off: $st $js"
lf share-servers auto maybe >/dev/null 2>&1 && fail "share-servers accepted a bad argument" || pass "share-servers refuses bad arguments"
kill $FORM 2>/dev/null; wait $FORM 2>/dev/null
rm -f "$W/data/share.sent" "$W/data/share.last"
# the "new router": nothing learned or located yet - and the geolocation service is down (13)
lf teardown
rm -rf "$W/data/geo.cache" "$W/data/zones" "$W/run/state"
out="$(lf import-servers - < "$W/servers.txt")"
echo "$out" | grep -q "^imported [1-9][0-9]* new server location" && [ -s "$W/data/shared.cache" ] \
	&& pass "import-servers keeps the locations ($(echo "$out" | head -1))" || fail "import-servers: $out"
lf apply
printf "45.10.0.1\n80.20.0.1\n" | lf import game - >/dev/null
lf cycle
expect "imported locations: the servers are sorted in or out straight away, with the service down" \
	"45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
grep -q "from known locations (no lookup)" "$W/run/log" 2>/dev/null || grep -rq "from known locations" "$W"/*.log 2>/dev/null \
	&& pass "the log says they came from known locations" || fail "no log line about known locations"
# the game servers LobbyFence comes with (servers.txt): placed straight away too, the service still down
inw $IP addr add 45.32.7.134/32 dev veth1; inr $IP route add 45.32.7.134/32 via 10.99.0.2
printf "45.32.7.134\n" | lf import game - >/dev/null
lf cycle
grep -q '^45\.32\.7\.134 40\.4993 -74\.399 US ' "$W/run/state/geo.cache" \
	&& pass "a Call of Duty server from the list LobbyFence comes with: located with no lookup" \
	|| fail "built-in list: $(grep -c . "$W/run/state/geo.cache") located, log: $(tail -2 "$W/run/log")"
expect "...and sorted out straight away (New Jersey: outside the region)" "45.32.7.134 blocked" "$(probe 45.32.7.134)"
out="$(lf builtin-servers)"
[ "$(echo "$out" | head -1)" = "lobbyfence-builtin 1" ] && echo "$out" | grep -qx 'game apex Apex Legends' && echo "$out" | grep -qx 'game cod Call of Duty series' \
	&& [ "$(echo "$out" | awk '$1 == "count" { n += $3 } END { print n }')" = "$(grep -c '^[0-9]' "$LF_SHARE/servers.txt")" ] && ! echo "$out" | grep -q '^#' \
	&& [ "$(echo "$out" | wc -c)" -lt 65536 ] \
	&& pass "builtin-servers: the list LobbyFence comes with, how many in each country and the first of each game (for the Servers file window, far under rpcd's 256 KB)" || fail "builtin-servers: $(echo "$out" | head -3)"
# (the same from the list itself: each game's countries, the most first, and 500 of its servers in that order)
{ echo "lobbyfence-builtin 1"; printf '%s\n' "$out" | grep '^game ' | while read -r l; do
	echo "$l"; g="${l#game }"; g="${g%% *}"
	awk -v g="$g" '$1 == "game" { on = $2 == g; next } on && /^[0-9]/ { print $1, $4 }' "$LF_SHARE/servers.txt" > "$W/bi"
	awk '{ n[$2]++ } END { for (c in n) print "count", c, n[c] }' "$W/bi" | LC_ALL=C sort -k3,3nr -k2,2
	awk 'NR == FNR { n[$2]++; next } { printf "%d %s %d %s\n", 99999 - n[$2], $2, FNR, $1 }' "$W/bi" "$W/bi" | LC_ALL=C sort -k1,1n -k2,2 -k3,3n | head -n 500 | awk '{ print $4, $2 }'
done; } > "$W/bi.want"
printf '%s\n' "$out" > "$W/bi.got"
cmp -s "$W/bi.want" "$W/bi.got" && pass "...in the window's order, 500 of each game at most" || fail "builtin-servers' order: $(diff "$W/bi.want" "$W/bi.got" | head -4)"
cp "$W/data/shared.cache" "$W/shared.before"
printf '<html>a web page</html>\n' > "$W/notservers.txt"
lf import-servers "$W/notservers.txt" >/dev/null; rc=$?
[ $rc -ne 0 ] && grep -q "not a LobbyFence servers file" "$W/stderr.log" && cmp -s "$W/data/shared.cache" "$W/shared.before" \
	&& pass "a file that is not a servers file is refused (and says why), nothing changed" || fail "bad file: rc=$rc $(tail -2 "$W/stderr.log")"
sed -i '/lobbyfence: not a LobbyFence servers file/d' "$W/stderr.log" 2>/dev/null
out="$(lf import-servers - < "$W/servers.txt")"
echo "$out" | grep -q "^imported 0 new" && [ "$(wc -l < "$W/data/shared.cache")" = "$(wc -l < "$W/shared.before")" ] \
	&& pass "the same file again adds nothing (no duplicates)" || fail "re-import: $out"
# a nearly full flash: LobbyFence leaves the last LF_FLASH_RESERVE KB to the router
cp "$W/data/shared.cache" "$W/shared.before" 2>/dev/null
out="$(inr env LF_FLASH_RESERVE=999999999 $LF import-servers - < "$W/servers.txt" 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && echo "$out" | grep -q "not enough room left on the flash" && cmp -s "$W/data/shared.cache" "$W/shared.before" \
	&& pass "flash nearly full: import refused, saved file untouched" || fail "flash room import: rc=$rc $out"
touch "$W/run/dirty_new"; rm -f "$W/run/persisted_at" "$W/run/persist.err"
inr env LF_FLASH_RESERVE=999999999 $LF persist 2>>"$W/stderr.log"
grep -q "not enough room left on the flash" "$W/run/log" && pass "flash nearly full: saving waits, the learned servers stay in memory" || fail "flash room persist: $(tail -2 "$W/run/log")"
lf persist

# --- 13c. diag: the server ports the device really uses, and which the zone's ports miss
cat > "$W/ct.txt" <<'CTEOF'
ipv4     2 udp      17 175 src=192.168.1.100 dst=45.10.0.1 sport=50000 dport=3074 packets=120 bytes=9000 src=45.10.0.1 dst=10.99.0.1 sport=3074 dport=50000 packets=118 bytes=9100 [ASSURED] mark=0 use=2
ipv4     2 udp      17 175 src=192.168.1.100 dst=80.20.0.1 sport=50001 dport=41215 packets=900 bytes=9000 src=80.20.0.1 dst=10.99.0.1 sport=41215 dport=50001 packets=880 bytes=9100 [ASSURED] mark=0 use=2
ipv4     2 udp      17 175 src=192.168.1.100 dst=80.20.0.2 sport=50002 dport=41215 packets=700 bytes=9000 src=80.20.0.2 dst=10.99.0.1 sport=41215 dport=50002 packets=680 bytes=9100 [ASSURED] mark=0 use=2
ipv4     2 udp      17 175 src=192.168.1.77 dst=80.20.0.3 sport=50003 dport=5000 packets=7 bytes=900 src=80.20.0.3 dst=10.99.0.1 sport=5000 dport=50003 packets=7 bytes=900 [ASSURED] mark=0 use=2
CTEOF
out="$(inr env LF_CONNTRACK="$W/ct.txt" $LF diag 2>&1)"
echo "$out" | grep -q "^    \* udp/41215: 2 server(s), 1600 packets$" && echo "$out" | grep -q "^      udp/3074: 1 server(s), 120 packets$" \
	&& ! echo "$out" | grep -q "udp/5000" \
	&& pass "diag: ports in use, the one the zone misses marked (other devices left out)" || fail "diag ports: $(echo "$out" | grep -A4 'server ports')"

# --- 13c2. "Ports seen": the server ports the device used, tallied on passes with game traffic
# (their packet counts come from the connections: OpenWrt counts none unless asked to)
[ "$(inr cat /proc/sys/net/netfilter/nf_conntrack_acct 2>/dev/null)" = 1 ] && pass "connection packet counts switched on" \
	|| fail "nf_conntrack_acct: $(inr cat /proc/sys/net/netfilter/nf_conntrack_acct 2>&1)"
lf ports game clear > /dev/null
rm -f "$W/run/game.ports.at"   # (a pass in 13b may have tallied moments ago: once a pass at most)
probe 45.10.0.1 > /dev/null
inr env LF_CONNTRACK="$W/ct.txt" $LF cycle 2>>"$W/stderr.log"
out="$(lf ports game)"
echo "$out" | head -1 | grep -q '^udp/41215 2 1600 [0-9]* [0-9]* 1 [01] 1600\( [0-9]*\)*$' && echo "$out" | grep -q '^udp/3074 1 120 ' && ! echo "$out" | grep -q 'udp/5000' \
	&& pass "ports: the device's server ports tallied, busiest first, other devices left out" || fail "ports: $out"
sleep 1; probe 45.10.0.1 > /dev/null
inr env LF_CONNTRACK="$W/ct.txt" $LF cycle 2>>"$W/stderr.log"
lf ports game | grep -q '^udp/41215 2 1600 [0-9]* [0-9]* 1 ' && pass "ports: tallied once a pass at most (passes come every 2 s in a busy moment)" || fail "ports tallied twice: $(lf ports game)"
rm -f "$W/run/game.ports.at"
probe 45.10.0.1 > /dev/null
inr env LF_CONNTRACK="$W/ct.txt" $LF cycle 2>>"$W/stderr.log"
lf ports game | grep -q '^udp/41215 2 1600 [0-9]* [0-9]* 2 [01] 1600\( [0-9]*\)*$' && pass "ports: seen again -> 2 passes (nothing sent since: the total stays)" || fail "ports again: $(lf ports game)"
# the game keeps sending: the total counts it, the peak follows the busiest pass
sed -i 's/packets=900 /packets=1500 /' "$W/ct.txt"
sleep 1; rm -f "$W/run/game.ports.at"; probe 45.10.0.1 > /dev/null
inr env LF_CONNTRACK="$W/ct.txt" $LF cycle 2>>"$W/stderr.log"
lf ports game | grep -q '^udp/41215 2 2200 [0-9]* [0-9]* 3 [01] 2200\( [0-9]*\)*$' && pass "ports: the packets the game sent since the pass before are added" || fail "ports total: $(lf ports game | head -2)"
lf persist
lf teardown; rm -rf "$W/run/state"; lf apply
lf ports game | grep -q '^udp/41215 ' && pass "ports: kept on flash, back after a restart" || fail "ports restore: $(ls "$W/data/zones")"
lf ports game clear | grep -q cleared && [ -z "$(lf ports game)" ] && [ ! -f "$W/data/zones/game.ports" ] && pass "ports: clear" || fail "ports clear"
lf ports nosuchzone; [ $? -ne 0 ] && pass "ports: unknown zone refused" || fail "ports bad zone"
sed -i '/nosuchzone/d' "$W/stderr.log" 2>/dev/null

# --- 13c3. a game that goes on over TCP when its server is blocked over UDP (Marvel Rivals): the port table and
# the status say so, and with that port set (tcp_port) it is blocked there too - and only there
cp "$W/etc/config/lobbyfence" "$W/conf.before-tcp"; cp "$W/run/state/game.ips" "$W/ips.before-tcp"; cp "$W/run/state/geo.cache" "$W/geo.before-tcp"
inw python3 "$HERE/udp.py" tcpserve 3075 >/dev/null 2>&1 & T1=$!
inw python3 "$HERE/udp.py" tcpserve 8443 >/dev/null 2>&1 & T2=$!
sleep 0.5
tprobe() { p="$1"; shift; inl python3 "$HERE/udp.py" tcpprobe "$p" "$@" | tr '\n' ' ' | sed 's/ $//'; }
cfg set lobbyfence.game.mode=enforce; cfg set lobbyfence.game.strict=1; cfg commit lobbyfence
lf apply; probe 45.10.0.1 80.20.0.1 > /dev/null; lf cycle
expect "a zone for UDP: the server is blocked over UDP" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
expect "...and still reached over TCP" "80.20.0.1 ok" "$(tprobe 3075 80.20.0.1)"
cat > "$W/ct2.txt" <<'CTEOF'
ipv4     2 tcp      6 7439 ESTABLISHED src=192.168.1.100 dst=80.20.0.1 sport=58312 dport=3075 packets=5000 bytes=9000 src=80.20.0.1 dst=10.99.0.1 sport=3075 dport=58312 packets=5100 bytes=9100 [ASSURED] mark=0 use=2
ipv4     2 tcp      6 7439 ESTABLISHED src=192.168.1.100 dst=80.20.0.1 sport=58313 dport=443 packets=700 bytes=9000 src=80.20.0.1 dst=10.99.0.1 sport=443 dport=58313 packets=700 bytes=9100 [ASSURED] mark=0 use=2
ipv4     2 tcp      6 7439 ESTABLISHED src=192.168.1.100 dst=52.1.2.3 sport=58314 dport=10201 packets=900 bytes=9000 src=52.1.2.3 dst=10.99.0.1 sport=10201 dport=58314 packets=900 bytes=9100 [ASSURED] mark=0 use=2
CTEOF
rm -f "$W/run/game.ports.at"
inr env LF_CONNTRACK="$W/ct2.txt" $LF cycle 2>>"$W/stderr.log"
out="$(lf ports game)"
echo "$out" | grep -q '^tcp/3075 1 5000 [0-9]* [0-9]* 1 0 5000 [0-9]*$' && ! echo "$out" | grep -q 'tcp/443\|tcp/10201' \
	&& pass "ports: over TCP the one with a blocked server, marked (the web's and the lobby's left out)" || fail "ports over TCP: $out"
python3 -c "import json,sys; z=[z for z in json.load(open(sys.argv[1]))['zones'] if z['id']=='game'][0]; assert z['around']['ports']=='tcp/3075' and z['around']['time'] > 1e9, z.get('around')" "$W/run/status.json" \
	&& pass "status.json says the game gets around the zone" || fail "status around: $(cat "$W/run/status.json")"
out="$(inr env LF_CONNTRACK="$W/ct2.txt" $LF diag 2>&1)"
echo "$out" | grep -q "^    \* tcp/3075: 1 server(s), 5000 packets$" && echo "$out" | grep -q "^    \* tcp/10201: 1 server(s), 900 packets$" && ! echo "$out" | grep -q "tcp/443" \
	&& pass "diag: the device's TCP ports too (not the web's)" || fail "diag over TCP: $(echo "$out" | grep -A6 'server ports')"
cfg add_list lobbyfence.game.tcp_port=3070-3079; cfg commit lobbyfence
lf apply || fail "apply with tcp_port"
expect "that port filtered over TCP too: the server outside is blocked there, the one inside works" "45.10.0.1 ok 80.20.0.1 blocked" "$(tprobe 3075 45.10.0.1 80.20.0.1)"
expect "...its other TCP ports are left alone" "80.20.0.1 ok" "$(tprobe 8443 80.20.0.1)"
expect "...UDP as before" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
expect "...the router's own TCP services are left alone" "0" "$(inr nft list chain inet lobbyfence forward | grep -c 'l4proto tcp.*iifname')"
grep -q '"around"' "$W/run/status.json" && fail "around still in the status after the change" || pass "...and nothing gets around any more"
lf ports game | grep -q '^tcp/3075 1 5000 [0-9]* [0-9]* 1 1 5000$' && pass "ports: now one of the zone's ports" || fail "ports, covered: $(lf ports game)"
# (a server the zone doesn't know)
sed -i '/^61\.0\.0\.1 /d' "$W/run/state/game.ips"; : > "$W/run/game.new"; inr nft flush set inet lobbyfence z_game_seen4; lf cycle
grep -q '^61\.0\.0\.1 ' "$W/run/state/game.ips" && fail "test setup: 61.0.0.1 still known"
expect "...a new server first met over TCP is blocked in strict mode" "61.0.0.1 blocked" "$(tprobe 3075 61.0.0.1)"
lf cycle
grep -q '^61\.0\.0\.1 ' "$W/run/state/game.ips" && pass "...and learned" || fail "not learned over TCP: $(cat "$W/run/state/game.ips")"
lf diag | grep -q "^zone game .*udp, ports: server .*, over TCP too: server 3070-3079$" && pass "diag names the ports it filters over TCP" || fail "diag: $(lf diag | grep '^zone game')"
cfg set lobbyfence.game.proto=both; cfg commit lobbyfence; lf apply || fail "apply with proto both and tcp_port"
expect "a zone for UDP and TCP: those ports are more of its own" "80.20.0.1 blocked 80.20.0.1 blocked 80.20.0.1 ok" "$(tprobe 3075 80.20.0.1) $(probe 80.20.0.1) $(tprobe 8443 80.20.0.1)"
# relays (block_relays): a game that reaches its blocked server through an accelerator, on another high UDP port each time
cp "$W/conf.before-tcp" "$W/etc/config/lobbyfence"; cfg set lobbyfence.game.mode=enforce; cfg set lobbyfence.game.strict=1; cfg commit lobbyfence
for s in 166.117.234.156 75.2.96.95 75.2.200.1 139.95.29.134; do inw $IP addr add $s/32 dev veth1; inr $IP route add $s/32 via 10.99.0.2; done
inw python3 "$HERE/udp.py" serve_from 33237 & T3=$!
inw python3 "$HERE/udp.py" serve 7500 & T4=$!
inw python3 "$HERE/udp.py" tcpserve 33237 >/dev/null 2>&1 & T5=$!
inw python3 "$HERE/udp.py" tcpserve 10201 >/dev/null 2>&1 & T6=$!
sleep 0.5
lf apply
expect "relays: over TCP as well" "166.117.234.156 ok" "$(tprobe 33237 166.117.234.156)"
expect "relays: a zone that doesn't block them leaves them alone outside its ports" "166.117.234.156 ok 75.2.96.95 ok" "$(probe_port 33237 166.117.234.156 75.2.96.95)"
cfg set lobbyfence.game.block_relays=1; cfg commit lobbyfence
lf apply || fail "apply with block_relays"
expect "block_relays: blocked on any high UDP port, Alibaba's and Amazon's" "166.117.234.156 blocked 75.2.96.95 blocked 139.95.29.134 blocked" "$(probe_port 33237 166.117.234.156 75.2.96.95 139.95.29.134)"
expect "...on a low one they are not a relay's (other games' servers are there)" "166.117.234.156 ok 80.20.0.1 ok" "$(probe_port 7500 166.117.234.156 80.20.0.1)"
# (RustDesk, a remote desktop program, reports to its own server on UDP 21116)
inw python3 "$HERE/udp.py" serve 21116 & T7=$!; inw python3 "$HERE/udp.py" serve 21120 & T8=$!; sleep 0.5
expect "...nor on RustDesk's, only on those next to them" "80.20.0.1 ok 80.20.0.1 blocked" "$(probe_port 21116 80.20.0.1) $(probe_port 21120 80.20.0.1)"
kill $T7 $T8 2>/dev/null
expect "...any other server on a high UDP port goes by its location, like on the zone's own ports" "80.20.0.1 blocked 45.10.0.1 ok" "$(probe_port 33237 80.20.0.1 45.10.0.1)"
expect "...over TCP too, on a port as high as theirs: the relays and the servers outside" "166.117.234.156 blocked 75.2.96.95 blocked 80.20.0.1 blocked 45.10.0.1 ok" "$(tprobe 33237 166.117.234.156 75.2.96.95 80.20.0.1 45.10.0.1)"
expect "...one the zone does not know is left alone there (another game's login)" "75.2.200.1 ok" "$(tprobe 33237 75.2.200.1)"
expect "...a login or lobby on a lower one is left alone" "166.117.234.156 ok 80.20.0.1 ok" "$(tprobe 10201 166.117.234.156 80.20.0.1)"
expect "...a network next to theirs is not theirs: a server nobody knows yet, which this strict zone blocks" "75.2.200.1 blocked" "$(probe_port 33237 75.2.200.1)"
expect "...and on the zone's own ports" "166.117.234.156 blocked 45.10.0.1 ok" "$(probe 166.117.234.156 45.10.0.1)"
lf cycle
grep -q '^166\.117\.234\.156 relay ' "$W/run/game.servers" && pass "...the zone's list says what they are" || fail "relay in the list: $(cat "$W/run/game.servers")"
# (whose server it is shows only on the zone's own ports: one met on a high port is marked, until it is used on those)
mark() { awk -v ip="$1" '$1 == ip { print ip, ($3 == "" ? "-" : $3) }' "$W/run/state/game.ips"; }
a="$(mark 75.2.200.1), $(mark 45.10.0.1)"
probe 75.2.200.1 > /dev/null; lf cycle
[ "$a, $(mark 75.2.200.1)" = "75.2.200.1 any, 45.10.0.1 -, 75.2.200.1 -" ] && pass "a server met on a high port only is marked (never sent as the game's) - until the game uses it on the zone's own ports" \
	|| fail "marks: $a, $(mark 75.2.200.1): $(inr nft list set inet lobbyfence z_game_own4)"
lf allow game 166.117.0.0/16 > /dev/null
expect "...one you always allow gets through" "166.117.234.156 ok 75.2.96.95 blocked" "$(probe_port 33237 166.117.234.156 75.2.96.95)"
lf unlist game 166.117.0.0/16 > /dev/null
cfg set lobbyfence.game.strict=0; cfg commit lobbyfence; lf apply
expect "...also in a zone that is not strict" "166.117.234.156 blocked 80.20.0.1 blocked 45.10.0.1 ok 75.2.200.1 ok" "$(probe_port 33237 166.117.234.156 80.20.0.1 45.10.0.1 75.2.200.1)"
cfg set lobbyfence.game.mode=monitor; cfg commit lobbyfence; lf apply
expect "...a zone that only watches lets them through" "166.117.234.156 ok 80.20.0.1 ok" "$(probe_port 33237 166.117.234.156 80.20.0.1)"
a="$(python3 -c "import json,sys; z=[z for z in json.loads(sys.argv[1])['zones'].items() if z[0]=='game'][0][1]; print(z['packets'], z['blocked'])" "$(lf live)")"
expect "...and counts each packet once" "4 4" "$a"
cfg add_list lobbyfence.game.remote_port=33200-33299; cfg commit lobbyfence; lf apply
probe_port 33237 166.117.234.156 80.20.0.1 > /dev/null
a="$(python3 -c "import json,sys; z=[z for z in json.loads(sys.argv[1])['zones'].items() if z[0]=='game'][0][1]; print(z['packets'], z['blocked'])" "$(lf live)")"
expect "...also when that port is one of the zone's own as well" "4 4" "$a"
kill $T3 $T4 $T5 $T6 2>/dev/null
for s in 166.117.234.156 75.2.96.95 75.2.200.1 139.95.29.134; do inr $IP route del $s/32 via 10.99.0.2; inw $IP addr del $s/32 dev veth1; done
# the data centres' networks (networks.txt): a new server in one of them is placed without a lookup, and a strict
# zone lets one inside its region through from the first packet - not only once it is placed
cp "$W/conf.before-tcp" "$W/etc/config/lobbyfence"; cfg set lobbyfence.game.mode=enforce; cfg set lobbyfence.game.strict=1; cfg commit lobbyfence
mkdir -p "$W/share9"; cp "$LF_SHARE"/* "$W/share9/"
printf 'lobbyfence-networks 1\n@1 50.1 8.7 DE\n@2 40.71 -74.01 US\n45.12 0/24:1 1/24:2\n45.13 128/17:1\n' > "$W/share9/networks.txt"
lfn() { inr env LF_SHARE="$W/share9" $LF "$@" 2>>"$W/stderr.log"; }
DC="45.12.0.1 45.12.0.9 45.12.1.1 45.12.1.9 45.13.0.1 45.13.200.1"
for s in $DC; do inw $IP addr add $s/32 dev veth1; inr $IP route add $s/32 via 10.99.0.2; done
lfn apply || fail "apply with the data centres' networks"
expect "data centres: a new server in one inside the region gets through at once; one outside, or in no known one, does not" \
	"45.12.0.1 ok 45.13.200.1 ok 45.12.1.1 blocked 45.13.0.1 blocked" "$(probe 45.12.0.1 45.13.200.1 45.12.1.1 45.13.0.1)"
expect "...the ones it knows as before" "45.10.0.1 ok 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
lfn cycle
grep -q '^45\.12\.0\.1 50\.1 8\.7 DE ' "$W/run/state/geo.cache" && grep -q '^45\.12\.1\.1 40\.71 -74\.01 US ' "$W/run/state/geo.cache" && ! grep -q '^45\.13\.0\.1 ' "$W/run/state/geo.cache" \
	&& grep -q "located 3 server address(es) by their data centre's network (no lookup)" "$W/run/log" && pass "...and are placed by it, the lookup service switched off" || fail "placed by network: $(grep '^45\.1[23]' "$W/run/state/geo.cache") / $(tail -3 "$W/run/log")"
expect "...then their own place decides, the same" "45.12.0.1 ok 45.13.200.1 ok 45.12.1.1 blocked 45.13.0.1 blocked" "$(probe 45.12.0.1 45.13.200.1 45.12.1.1 45.13.0.1)"
sed -i 's/^45\.13\.200\.1 .*/45.13.200.1 40.71 -74.01 US 1797278000/' "$W/run/state/geo.cache"; : > "$W/run/game.new"; lfn cycle
expect "...one that is somewhere else itself goes by that" "45.13.200.1 blocked 45.12.0.1 ok" "$(probe 45.13.200.1 45.12.0.1)"
lfn diag | grep -q "^  data centre networks inside its region: 2 (" && pass "...diag says how many there are" || fail "diag: $(lfn diag | grep 'data centre')"
cfg delete lobbyfence.game.circle; cfg add_list lobbyfence.game.circle=40.7,-74,300; cfg commit lobbyfence; lfn apply
expect "...another region: the ones inside that" "45.12.1.9 ok 45.12.0.9 blocked" "$(probe 45.12.1.9 45.12.0.9)"
cfg set lobbyfence.game.strict=0; cfg commit lobbyfence; lfn apply
inr nft list set inet lobbyfence z_game_dc4 >/dev/null 2>&1 && fail "a zone that is not strict has the networks" || pass "...a zone that is not strict lets an unknown server through anyway: no list"
for s in $DC; do inr $IP route del $s/32 via 10.99.0.2; inw $IP addr del $s/32 dev veth1; done
kill $T1 $T2 2>/dev/null
cp "$W/conf.before-tcp" "$W/etc/config/lobbyfence"; cp "$W/ips.before-tcp" "$W/run/state/game.ips"; cp "$W/geo.before-tcp" "$W/run/state/geo.cache"; : > "$W/run/game.new"
lf apply; lf ports game clear > /dev/null
rm -f "$W/run/geo.backoff" "$W/run/geo.error" "$W/run/geo.calls"   # (the lookup service is switched off at this point: it would be left alone for a while)

# --- 13d. a zone switched to another game: its servers stay filed under the old game
lf cycle
[ -s "$W/run/state/game.ips" ] && pass "zone has learned servers before the switch" || fail "no servers before the switch"
# (one only this router knows. 45.32.7.134, played on before, is in the list LobbyFence comes with: a Call of Duty server)
grep -q '^45\.32\.7\.134 ' "$W/run/state/game.ips" || fail "no Call of Duty server in the zone before the switch"
echo "45.11.0.7 $(date +%s)" >> "$W/run/state/game.ips"; echo "45.11.0.7 48.14 11.58 DE $(date +%s)" >> "$W/run/state/geo.cache"
cfg set lobbyfence.game.game=apex; cfg commit lobbyfence
lf apply
[ ! -s "$W/run/state/game.ips" ] && pass "switched game: the zone learns the new game's servers anew" || fail "switch: $(cat "$W/run/state/game.ips")"
lf export > "$W/servers2.txt"
awk '$1 == "game" { g = $2; next } /^45\.11\.0\.7 / { print g, NF }' "$W/servers2.txt" | grep -qx "fortnite 5" \
	&& ! grep -q '^game apex' "$W/servers2.txt" \
	&& pass "switched game: the old servers stay under the old game, as found by this router" || fail "switch export: $(cat "$W/servers2.txt")"
grep -q '^45\.32\.7\.134 ' "$W/servers2.txt" && fail "a Call of Duty server is listed as Fortnite's: $(cat "$W/servers2.txt")" \
	|| pass "...but not a Call of Duty server the zone picked up (the list LobbyFence comes with has it)"
awk '$1 == "game" { g = $2; next } /^45\.10\.0\.1 / { print g, NF, $6 }' "$W/servers2.txt" | grep -qx "fortnite 6 imported" \
	&& pass "...and one that came from an imported servers file stays imported" || fail "switch export, imported: $(cat "$W/servers2.txt")"
grep -q "game changed from fortnite to apex" "$W/run/log" && pass "switched game: logged" || fail "switch log: $(tail -3 "$W/run/log")"
lf apply
grep -c "game changed" "$W/run/log" | grep -qx 1 && pass "apply again: no second switch" || fail "switch repeated"
cfg set lobbyfence.gone=zone; cfg set lobbyfence.gone.game=valorant; cfg add_list lobbyfence.gone.device=192.168.1.150; cfg add_list lobbyfence.gone.remote_port=7000
cfg add_list lobbyfence.gone.country=US; cfg commit lobbyfence
lf apply
printf '99.30.0.7 %s\n' "$(date +%s)" > "$W/run/state/gone.ips"
printf '99.30.0.7 48.8 2.3 FR %s\n' "$(date +%s)" >> "$W/run/state/geo.cache"
[ "$(cat "$W/data/zones/gone.game" 2>/dev/null)" = valorant ] && pass "a zone's game is recorded" || fail "gone.game: $(ls "$W/data/zones")"
cfg delete lobbyfence.gone; cfg commit lobbyfence
lf apply
[ ! -f "$W/data/zones/gone.game" ] && lf export | awk '$1 == "game" { g = $2; next } /^99\.30\.0\.7 / { print g, NF }' | grep -qx "valorant 5" \
	&& pass "deleted zone: its located servers kept under its game, record removed" || fail "deleted zone: $(lf export | tail -4) | $(ls "$W/data/zones") | $(tail -3 "$W/run/log")"

# --- 13e. remove a game's servers list
lf export | grep -q '^game valorant' || fail "remove: valorant list missing before"
out="$(lf remove-servers valorant)"
! lf export | grep -q '^game valorant' && lf export | grep -q '^game fortnite' && echo "$out" | grep -q "removed 1 server(s) of valorant" \
	&& pass "remove-servers: that game's list gone, the others kept" || fail "remove-servers: $out / $(lf export | grep '^game')"
cfg set lobbyfence.game.game=fortnite; cfg commit lobbyfence; lf apply
printf '45.10.0.1\n80.20.0.1\n' | lf import game -
lf cycle
out="$(lf remove-servers fortnite 80.20.0.1)"
! grep -q '^80\.20\.0\.1 ' "$W/run/state/game.ips" && grep -q '^45\.10\.0\.1 ' "$W/run/state/game.ips" \
	&& ! lf export | grep -q '^80\.20\.0\.1 ' && lf export | grep -q '^45\.10\.0\.1 ' && echo "$out" | grep -q "removed 1 chosen server" \
	&& pass "remove-servers <game> <address>: just that server goes (zone and kept list), the rest stays" || fail "remove one: $out / $(cat "$W/run/state/game.ips")"
lf remove-servers fortnite '1.2.3.4;x'; rc=$?
[ "$rc" -ne 0 ] && grep -q "not an address" "$W/stderr.log" && pass "remove-servers: bad addresses refused" || fail "remove bad addr: $rc"
sed -i '/not an address/d' "$W/stderr.log" 2>/dev/null
[ -s "$W/run/state/game.ips" ] || fail "remove: zone has no servers before"
out="$(lf remove-servers fortnite)"
[ ! -s "$W/run/state/game.ips" ] && [ ! -s "$W/data/zones/game.ips" ] && ! lf export | grep -q '^game fortnite' \
	&& echo "$out" | grep -q "learned by zones set to it" \
	&& pass "remove-servers: the zones set to that game forget their learned servers too (memory and flash)" || fail "remove zone: $out"
lf remove-servers 'x;y'; rc=$?
[ "$rc" -ne 0 ] && grep -q "usage: lobbyfence remove-servers" "$W/stderr.log" && pass "remove-servers: a bad game name is refused" || fail "remove bad: $rc $(tail -1 "$W/stderr.log")"
sed -i '/usage: lobbyfence remove-servers/d' "$W/stderr.log" 2>/dev/null
lf remove-servers all > /dev/null
[ "$(lf export | grep -vc '^#')" = 1 ] && pass "remove-servers all: empty file left (header only)" || fail "remove all: $(lf export)"

# --- 13f. starting from nothing (as after a reset), with the lookup service working: servers
# known from a servers file or from the list LobbyFence comes with are never looked up; the
# Servers file lists each other one once, saying where it came from - also after the device has
# played on it, and when this router had looked it up before the import - and leaves out the
# ones LobbyFence comes with
inr python3 "$HERE/fake_geo.py" 8080 "$W/geo_calls3.log" & GEO3=$!
sleep 0.5
printf '51.50.0.1\n' | lf import game - >/dev/null
lf cycle
expect "a server new to the router is looked up once" 1 "$(grep -c '"51\.50\.0\.1"' "$W/geo_calls3.log" 2>/dev/null)"
printf 'lobbyfence-servers 1\ngame fortnite Fortnite\n51.50.0.1 48.8566 2.3522 FR 1794400000\n62.0.0.1 41.8781 -87.6298 US 1794400000\n' > "$W/friend.txt"
lf import-servers "$W/friend.txt" >/dev/null
FB="$(awk '$1 == "game" { g = $2; next } g == "fortnite" && /^[0-9]/ { print $1; exit }' "$LF_SHARE/servers.txt")"
printf '62.0.0.1\n%s\n8.8.8.8\n' "$FB" | lf import game - >/dev/null
lf cycle; lf cycle
expect "the imported and the built-in server are not looked up at all, nor the first one again" "1 0 0" \
	"$(grep -c '"51\.50\.0\.1"' "$W/geo_calls3.log") $(grep -c '"62\.0\.0\.1"' "$W/geo_calls3.log") $(grep -cF "\"$FB\"" "$W/geo_calls3.log")"
expect "...a new one is (once)" 1 "$(grep -c '"8\.8\.8\.8"' "$W/geo_calls3.log")"
expect "...one location each, no second one" "1 1 1" \
	"$(grep -c '^51\.50\.0\.1 ' "$W/run/state/geo.cache") $(grep -c '^62\.0\.0\.1 ' "$W/run/state/geo.cache") $(grep -c "^$FB " "$W/run/state/geo.cache")"
ex3="$(lf export | awk '$1 == "game" { g = $2; next } /^[0-9]/ { print g, $1, ($6 == "" ? "router" : $6) }')"
echo "$ex3" | grep -qx "fortnite 51.50.0.1 imported" && echo "$ex3" | grep -qx "fortnite 62.0.0.1 imported" && echo "$ex3" | grep -qx "fortnite 8.8.8.8 router" \
	&& [ -z "$(echo "$ex3" | awk '{ print $1, $2 }' | sort | uniq -d)" ] \
	&& pass "the Servers file lists each once: imported (also the one this router had found first), found here" || fail "labels: $ex3"
echo "$ex3" | grep -q " $FB " && fail "built-in server listed: $ex3" || pass "...and not the one LobbyFence comes with, though the device played on it"
{ inr nft list set inet lobbyfence z_game_in4; inr nft list set inet lobbyfence z_game_out4; } 2>/dev/null | grep -qF "$FB" \
	&& pass "...while the zone still has it, filtered like any other" || fail "built-in server not in the zone's sets: $(grep -F "$FB" "$W/run/state/game.ips" 2>&1)"
kill $GEO3 2>/dev/null; wait $GEO3 2>/dev/null
lf remove-servers all > /dev/null

# --- 13g. device types: two devices in one zone - a PC and a PlayStation - each filtered on
# its own type's ports (some games use other ports on each), not on the first device's
inl $IP addr add 192.168.1.101/24 dev veth0
probe_from() { s="$1"; p="$2"; shift 2; inl env UDP_SRC="$s" python3 "$HERE/udp.py" probe "$p" "$@" | tr '\n' ' ' | sed 's/ $//'; }
cfg set lobbyfence.game.mode=enforce; cfg set lobbyfence.game.strict=0
cfg delete lobbyfence.game.device; cfg add_list lobbyfence.game.device=192.168.1.100; cfg add_list lobbyfence.game.device=192.168.1.101
cfg delete lobbyfence.game.port; cfg delete lobbyfence.game.remote_port; cfg add_list lobbyfence.game.remote_port=3074
cfg set lobbyfence.game.platform=pc
cfg add_list lobbyfence.game.device_type=192.168.1.101=ps
cfg add_list lobbyfence.game.remote_port_ps=5555
cfg delete lobbyfence.game.block_ip; cfg add_list lobbyfence.game.block_ip=80.20.0.1
cfg commit lobbyfence
lf apply || fail "apply with device types"
expect "device types: the PC is filtered on the zone's ports" "80.20.0.1 blocked" "$(probe_from 192.168.1.100 3074 80.20.0.1)"
expect "...not on the PlayStation's" "80.20.0.1 ok" "$(probe_from 192.168.1.100 5555 80.20.0.1)"
expect "device types: the PlayStation is filtered on its own ports" "80.20.0.1 blocked" "$(probe_from 192.168.1.101 5555 80.20.0.1)"
expect "...not on the PC's (the first device's type does not decide for both)" "80.20.0.1 ok" "$(probe_from 192.168.1.101 3074 80.20.0.1)"
inr nft list set inet lobbyfence z_game_psdev4 | grep -q '192.168.1.101' && inr nft list set inet lobbyfence z_game_dev4 | grep -q '192.168.1.100' \
	&& ! inr nft list set inet lobbyfence z_game_dev4 | grep -q '192.168.1.101' \
	&& pass "device types: the type's devices in sets of their own" || fail "device type sets: $(inr nft list table inet lobbyfence | grep -A2 'dev4 {')"
# a type the game uses the same ports on (none of its own): the zone's ports
cfg delete lobbyfence.game.device_type; cfg add_list lobbyfence.game.device_type=192.168.1.101=xbox; cfg commit lobbyfence
lf apply
expect "a device type without ports of its own is filtered on the zone's" "80.20.0.1 blocked 80.20.0.1 ok" \
	"$(probe_from 192.168.1.101 3074 80.20.0.1) $(probe_from 192.168.1.101 5555 80.20.0.1)"
inr nft list table inet lobbyfence | grep -q 'z_game_xb\|z_game_ps' && fail "sets for a type without ports of its own" || pass "...with no sets of its own"
# "Ports seen" and diag: each type's ports apart, measured against its own ports
cfg delete lobbyfence.game.device_type; cfg add_list lobbyfence.game.device_type=192.168.1.101=ps; cfg commit lobbyfence
lf apply
cat > "$W/ct2.txt" <<'CTEOF'
ipv4     2 udp      17 175 src=192.168.1.100 dst=45.10.0.1 sport=50000 dport=3074 packets=120 bytes=9000 src=45.10.0.1 dst=10.99.0.1 sport=3074 dport=50000 packets=118 bytes=9100 [ASSURED] mark=0 use=2
ipv4     2 udp      17 175 src=192.168.1.101 dst=45.10.0.1 sport=50010 dport=5555 packets=300 bytes=9000 src=45.10.0.1 dst=10.99.0.1 sport=5555 dport=50010 packets=280 bytes=9100 [ASSURED] mark=0 use=2
ipv4     2 udp      17 175 src=192.168.1.101 dst=80.20.0.2 sport=50011 dport=41000 packets=50 bytes=900 src=80.20.0.2 dst=10.99.0.1 sport=41000 dport=50011 packets=40 bytes=900 [ASSURED] mark=0 use=2
CTEOF
lf ports game clear > /dev/null; lf ports game ps clear | grep -q 'cleared the ports seen for zone game (ps)' || fail "ports <zone> <type> clear"
rm -f "$W/run/game.ports.at" "$W/run/game.ctlast"
probe 45.10.0.1 > /dev/null
inr env LF_CONNTRACK="$W/ct2.txt" $LF cycle 2>>"$W/stderr.log"
out="$(lf ports game)"; outps="$(lf ports game ps)"
echo "$out" | grep -q '^udp/3074 1 120 ' && ! echo "$out" | grep -q 'udp/5555\|udp/41000' \
	&& echo "$outps" | grep -q '^udp/5555 1 300 [0-9]* [0-9]* 1 1 300$' && echo "$outps" | grep -q '^udp/41000 1 50 [0-9]* [0-9]* 1 0 50$' \
	&& ! echo "$outps" | grep -q 'udp/3074' \
	&& pass "Ports seen: each device type's ports apart, each against its own ports" || fail "ports by type: [$out] [$outps]"
[ -f "$W/run/state/game.ps.ports" ] && expect "...ports <zone> pc: the PC is the zone's own type" "$out" "$(lf ports game pc)" || fail "no game.ps.ports: $(ls "$W/run/state")"
out="$(inr env LF_CONNTRACK="$W/ct2.txt" $LF diag 2>&1)"
echo "$out" | grep -q "^  ps devices on their own ports: 192.168.1.101 - ports: server 5555" \
	&& echo "$out" | grep -q "^      ps:udp/5555: 1 server(s), 300 packets$" && echo "$out" | grep -q "^    \* ps:udp/41000: 1 server(s), 50 packets$" \
	&& echo "$out" | grep -q "^      udp/3074: 1 server(s), 120 packets$" \
	&& pass "diag: the device types on their own ports, and which ports they miss" || fail "diag by type: $(echo "$out" | grep -B2 -A6 'own ports')"
# a device given by its MAC address (a phone, a console on Wi-Fi), of a type on its own ports
LANMAC="$(inl $IP link show veth0 | awk '/link\/ether/ { print $2 }')"
cfg delete lobbyfence.game.device; cfg add_list lobbyfence.game.device="$LANMAC"
cfg delete lobbyfence.game.device_type; cfg add_list lobbyfence.game.device_type="$LANMAC=ps"
cfg commit lobbyfence
lf apply
expect "a MAC device of a type with its own ports is filtered on those" "80.20.0.1 blocked 80.20.0.1 ok" "$(probe_port 5555 80.20.0.1) $(probe 80.20.0.1)"
lf cycle
grep -qx "192.168.1.100" "$W/run/game.mip.ps" && [ ! -s "$W/run/game.mip" ] && inr nft list set inet lobbyfence z_game_psmip4 | grep -q "192.168.1.100" \
	&& pass "...its current addresses in the type's own set" || fail "MAC by type: $(cat "$W/run/game.mip.ps" 2>&1) / $(inr nft list set inet lobbyfence z_game_psmip4 2>&1)"
cfg delete lobbyfence.game.device; cfg add_list lobbyfence.game.device=192.168.1.100
for o in device_type remote_port_ps platform block_ip; do cfg delete lobbyfence.game.$o; done
cfg commit lobbyfence
lf apply
inr nft list table inet lobbyfence | grep -q 'z_game_ps' && fail "the type's sets stayed" || pass "device types gone: their sets go too"
[ ! -e "$W/run/game.mip.ps" ] && [ ! -e "$W/run/game.gdev" ] && pass "...and their address files" || fail "left: $(ls "$W/run" | grep 'game\.')"

# --- 14. the RAM folder taken over beforehand (a link, or someone else's folder): not used
rm -rf "$W/run"; mkdir -p "$W/elsewhere"; ln -s "$W/elsewhere" "$W/run"
lf apply >/dev/null 2>&1
[ -d "$W/run" ] && [ ! -L "$W/run" ] && [ -z "$(ls -A "$W/elsewhere")" ] && [ -f "$W/run/status.json" ] \
	&& pass "a link put in place of the RAM folder is replaced, nothing written through it" || fail "RAM folder link: $(ls -la "$W/run" "$W/elsewhere" 2>&1 | head -5)"
rm -rf "$W/run"; mkdir "$W/run"; echo planted > "$W/run/status.json"; chown -R 65534 "$W/run"
lf apply >/dev/null 2>&1
[ "$(ls -ldn "$W/run" | awk '{ print $3 }')" = 0 ] && [ "$(cat "$W/run/status.json")" != planted ] \
	&& pass "a folder someone else made in its place is replaced" || fail "RAM folder of another user: $(ls -ldn "$W/run")"

# --- 15. brick safety: a zone filtering every port and protocol, nothing allowed,
# never cuts the device off the router itself (LuCI, SSH, DNS stand-ins)
inr python3 "$HERE/udp.py" tcpserve 8022 >/dev/null 2>&1 &
inr python3 "$HERE/udp.py" serve 1053 >/dev/null 2>&1 &
sleep 0.5
for o in remote_port port local_port circle polygon country; do cfg delete lobbyfence.game.$o 2>/dev/null; done
cfg add_list lobbyfence.game.remote_port=1-65535
cfg set lobbyfence.game.proto=both
cfg set lobbyfence.game.mode=enforce
cfg set lobbyfence.game.strict=1
cfg set lobbyfence.game.enabled=1
cfg set lobbyfence.globals.enabled=1
cfg commit lobbyfence
lf apply
expect "a zone filtering every port, no region: the device's game servers are blocked" "45.10.0.1 blocked 80.20.0.1 blocked" "$(probe 45.10.0.1 80.20.0.1)"
expect "...the router's own TCP services still answer the device (LuCI / SSH stand-in)" "192.168.1.1 ok" "$(inl python3 "$HERE/udp.py" tcpprobe 8022 192.168.1.1 | tr '\n' ' ' | sed 's/ $//')"
expect "...and its UDP services (DNS stand-in)" "192.168.1.1 ok" "$(probe_port 1053 192.168.1.1)"
inr nft list table inet lobbyfence | grep -q "hook input\|hook output\|hook prerouting\|hook postrouting" \
	&& fail "LobbyFence hooks more than the forward path: $(inr nft list table inet lobbyfence | grep hook)" \
	|| pass "LobbyFence's nft table hooks only the forward path (traffic to the router itself is never filtered)"
pkill -f "udp.py (tcpserve 8022|serve 1053)" 2>/dev/null

# (the background passes must not trip over their own temporary files)
grep -q "state.tmp" "$W/stderr.log" 2>/dev/null && fail "refresh_sets touched a missing state.tmp" || pass "no missing temporary files in learning passes"
echo "---- log ----"; cat "$W/run.log" 2>/dev/null | tail -n 12
[ "$FAIL" = 0 ] && echo "ALL TESTS PASSED" || echo "SOME TESTS FAILED"
exit $FAIL
