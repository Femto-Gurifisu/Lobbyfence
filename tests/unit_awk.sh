#!/bin/sh
# Unit checks for lobbyfence.awk. Run with BusyBox awk first in PATH.
AWKF="$(cd "$(dirname "$0")/.." && pwd)/files/usr/share/lobbyfence/lobbyfence.awk"
FAIL=0
t() { # name expected actual
	if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1 (expected '$2', got '$3')"; FAIL=1; fi
}
ra() { op="$1"; shift; awk -v op="$op" -f "$AWKF" "$@"; }

t "public filter" "8.8.8.8 1.1.1.1 2606:4700::1111" \
	"$(printf '8.8.8.8 10.1.2.3 192.168.0.1 100.64.1.1 1.1.1.1 172.20.0.1 224.0.0.1 2606:4700::1111 fe80::1 fd00::1 ::1 2001:db8::5 ff02::1 999.1.1.1 1.2.3 8.8.8.8\n' | ra public | tr '\n' ' ' | sed 's/ $//')"

t "addrs families" "4 192.168.1.5 4 10.0.0.0/8 6 fd00::/64 bad 1.2.3.4/33 bad hello" \
	"$(printf '192.168.1.5 10.0.0.0/8 fd00::/64 1.2.3.4/33 hello\n' | ra addrs | tr '\n' ' ' | sed 's/ $//')"
t "IPv6: eight groups at most, :: once, groups of 1-4 hex digits" "6 2001:db8::1|6 ::|6 ::ffff:1.2.3.4|6 1:2:3:4:5:6:7:8|bad 1:2:3:4:5:6:7:8:9|bad 12345::1|bad 2001:db8:::1|bad :::|bad 1::2::3|bad :1:2|bad 1:2:3:4:5:6:7|" \
	"$(echo '2001:db8::1 :: ::ffff:1.2.3.4 1:2:3:4:5:6:7:8 1:2:3:4:5:6:7:8:9 12345::1 2001:db8:::1 ::: 1::2::3 :1:2 1:2:3:4:5:6:7' | ra addrs | tr '\n' '|')"
t "a /0 (everything) is not an address to allow or block" "bad 0.0.0.0/0|bad ::/0|4 10.0.0.0/8|" "$(echo '0.0.0.0/0 ::/0 10.0.0.0/8' | ra addrs | tr '\n' '|')"
t "typed IPv4 with leading zeros is tidied (C libraries read it differently)" "4 192.168.1.5|4 10.0.0.0/8|" "$(echo '192.168.001.05 010.0.0.0/08' | ra addrs | tr '\n' '|')"
A='AA:BB:CC:DD:EE:02 192.168.1.9 10.0.0.0/8 192.168.001.9 fd00::/64 hello aa-bb-cc-dd-ee-01 10.1.2.3 1.2.3.4/33 192.168.1.10 fd00::5'
t "addr_split: a zone's devices by kind, each once, sorted; what is no address goes to a file" \
	"G_DEV4='10.0.0.0/8, 10.1.2.3, 192.168.1.10, 192.168.1.9'|G_DEV6='fd00::/64, fd00::5'|G_MACS='aa:bb:cc:dd:ee:01, aa:bb:cc:dd:ee:02'|hello|1.2.3.4/33|" \
	"$(rm -f /tmp/lf_bad.$$; echo "$A" | ra addr_split -v vars=1 -v badf=/tmp/lf_bad.$$ | tr '\n' '|'; tr '\n' '|' < /tmp/lf_bad.$$)"
t "addr_split: for nft, addresses inside a listed subnet are left out (it refuses overlaps)" "10.0.0.0/8, 192.168.1.10, 192.168.1.9|fd00::/64" \
	"$(echo "$A" | ra addr_split -v only=4 -v nft=1)|$(echo "$A" | ra addr_split -v only=6 -v nft=1)"
t "addr_split: the MACs only; as they come, one per line; and as the page wants them" \
	'aa:bb:cc:dd:ee:01, aa:bb:cc:dd:ee:02/10.0.0.1 fd00::1 192.168.1.5 /"10.0.0.1","fd00::1","192.168.1.5"' \
	"$(echo "$A" | ra addr_split -v only=mac)/$(echo '10.0.0.1 fd00::1 x 192.168.1.05' | ra addr_split -v only=ip | tr '\n' ' ')/$(echo '10.0.0.1 fd00::1 x 192.168.1.05' | ra addr_split -v only=json)"
t "addr_split: nothing in, nothing out; the variables are set all the same" "|G_DEV4='' G_DEV6='' G_MACS='' " \
	"$(echo | ra addr_split -v only=4)|$(echo | ra addr_split -v vars=1 | tr '\n' ' ')"
t "server addresses with leading zeros are not taken (imports, lists)" "45.10.0.1|" "$(echo '45.10.0.1 045.10.0.1' | ra public | tr '\n' '|')"

t "addrs recognises MAC addresses" "mac aa:bb:cc:dd:ee:ff 4 10.0.0.1 mac 01:02:03:0a:0b:0c" \
	"$(printf 'AA:BB:CC:DD:EE:FF 10.0.0.1 01-02-03-0A-0B-0C\n' | ra addrs | tr '\n' ' ' | sed 's/ $//')"

t "neigh picks the zone's MACs, skips link-local" "192.168.1.23 fd00::23 2a02:1:2::23" \
	"$(printf 'aa:bb:cc:dd:ee:01 192.168.1.23\nAA:BB:CC:DD:EE:01 fd00::23\naa:bb:cc:dd:ee:01 fe80::1\naa:bb:cc:dd:ee:02 192.168.1.40\naa:bb:cc:dd:ee:01 2a02:1:2::23\naa:bb:cc:dd:ee:01 192.168.1.23\n' | ra neigh -v macs='aa:bb:cc:dd:ee:01, aa:bb:cc:dd:ee:09' | tr '\n' ' ' | sed 's/ $//')"

t "harvest from nft output" "45.1.2.3 80.9.9.9 2a00:1450:4001::5" "$(ra harvest <<'EOF' | tr '\n' ' ' | sed 's/ $//'
table inet lobbyfence {
	set game_seen4 {
		type ipv4_addr
		size 65535
		flags dynamic,timeout
		timeout 15m
		elements = { 45.1.2.3 timeout 15m expires 14m58s, 10.0.0.1 timeout 15m expires 1m,
			     80.9.9.9 timeout 15m expires 3m2s }
	}
}
table inet lobbyfence {
	set game_seen6 {
		elements = { 2a00:1450:4001::5 timeout 15m expires 9m }
	}
}
EOF
)"

cat > /tmp/lf_cache.$$ <<'EOF'
45.10.0.1 50.1109 8.6821 DE 100
80.20.0.1 40.7128 -74.0060 US 100
51.50.0.1 48.8566 2.3522 FR 100
99.30.0.1 - - -- 100
EOF
printf '45.10.0.1 5\n80.20.0.1 6\n51.50.0.1 7\n99.30.0.1 8\n1.2.3.4 9\n' > /tmp/lf_ips.$$
t "classify circle 800km around Frankfurt" "in out in unloc pending" \
	"$(ra classify -v circles='50.1109,8.6821,800' /tmp/lf_cache.$$ /tmp/lf_ips.$$ | awk '{printf "%s ", $2}' | sed 's/ $//')"
t "classify circle 400km (Paris is ~480km away)" "in out out unloc pending" \
	"$(ra classify -v circles='50.1109,8.6821,400' /tmp/lf_cache.$$ /tmp/lf_ips.$$ | awk '{printf "%s ", $2}' | sed 's/ $//')"
t "classify with country list" "out in out unloc pending" \
	"$(ra classify -v countries='us' /tmp/lf_cache.$$ /tmp/lf_ips.$$ | awk '{printf "%s ", $2}' | sed 's/ $//')"
t "classify without region = nothing is inside (blocked)" "out out out unloc pending" \
	"$(ra classify /tmp/lf_cache.$$ /tmp/lf_ips.$$ | awk '{printf "%s ", $2}' | sed 's/ $//')"
t "classify ignores malformed circles (so no region)" "out out out unloc pending" \
	"$(ra classify -v circles='abc 95,10,100 50,8 50,8,-1' /tmp/lf_cache.$$ /tmp/lf_ips.$$ | awk '{printf "%s ", $2}' | sed 's/ $//')"
t "classify across the antimeridian" "in" \
	"$(printf '5.5.5.5 64.8 179.9 RU 1\n' > /tmp/lf_c2.$$; printf '5.5.5.5 1\n' | ra classify -v circles='64.8,-179.9,50' /tmp/lf_c2.$$ - | awk '{print $2}')"

t "pending skips cached, retries stale failures" "1.2.3.4 99.30.0.1" \
	"$(ra pending -v now=700000 -v retry=604800 /tmp/lf_cache.$$ /tmp/lf_ips.$$ | sort | tr '\n' ' ' | sed 's/ $//')"
t "pending keeps fresh failures cached" "1.2.3.4" \
	"$(ra pending -v now=1000 -v retry=604800 /tmp/lf_cache.$$ /tmp/lf_ips.$$ | tr '\n' ' ' | sed 's/ $//')"

printf '1.1.1.1 100\n2.2.2.2 50\n' > /tmp/lf_old.$$
printf '2.2.2.2\n3.3.3.3\n' > /tmp/lf_new.$$
t "merge adds, touches and expires" "2.2.2.2 1000|3.3.3.3 1000|1 1 1 0" \
	"$(ra merge -v now=1000 -v expire=850 -v statf=/tmp/lf_st.$$ /tmp/lf_old.$$ /tmp/lf_new.$$ | tr '\n' '|')$(cat /tmp/lf_st.$$)"
# a zone that blocks relays looks at every high port too: -v ownf says which servers were used on its own ports
printf '1.1.1.1 100\n2.2.2.2 50 any\n4.4.4.4 50 any\n5.5.5.5 60\n' > /tmp/lf_mk.$$
printf '2.2.2.2\n3.3.3.3\n6.6.6.6\n4.4.4.4\n5.5.5.5\n' > /tmp/lf_new2.$$; printf '2.2.2.2\n6.6.6.6\n9.9.9.9\n' > /tmp/lf_own.$$
t "merge: a new server not seen on the zone's own ports gets a mark, one seen there loses it - one known without keeps being the game's" \
	"1.1.1.1 100|2.2.2.2 1000|4.4.4.4 1000 any|5.5.5.5 1000|3.3.3.3 1000 any|6.6.6.6 1000|2 3 0 0" \
	"$(ra merge -v now=1000 -v ownf=/tmp/lf_own.$$ -v statf=/tmp/lf_st.$$ /tmp/lf_mk.$$ /tmp/lf_new2.$$ | tr '\n' '|')$(cat /tmp/lf_st.$$)"
t "merge: a zone that looks at its own ports only - every server seen is the game's, a mark from before goes" \
	"1.1.1.1 100|2.2.2.2 1000|4.4.4.4 50 any|5.5.5.5 60|3.3.3.3 1000|1 1 0 0" \
	"$(ra merge -v now=1000 -v ownf= -v statf=/tmp/lf_st.$$ /tmp/lf_mk.$$ /tmp/lf_new.$$ | tr '\n' '|')$(cat /tmp/lf_st.$$)"
t "merge: nothing seen on its own ports, or no such file: marked" "7.7.7.7 5 any|8.8.8.8 5 any|" \
	"$(echo 7.7.7.7 | ra merge -v now=5 -v ownf=/dev/null /dev/null - | tr '\n' '|')$(echo 8.8.8.8 | ra merge -v now=5 -v ownf=/nonexistent/lf /dev/null - | tr '\n' '|')"
rm -f /tmp/lf_mk.$$ /tmp/lf_new2.$$ /tmp/lf_own.$$
: > /tmp/lf_empty.$$
t "merge into empty list" "2.2.2.2 5|3.3.3.3 5|2 0 0 0" \
	"$(ra merge -v now=5 -v statf=/tmp/lf_st.$$ /tmp/lf_empty.$$ /tmp/lf_new.$$ | tr '\n' '|')$(cat /tmp/lf_st.$$)"
# a zone keeps its zmax most recently seen servers (ties: in the order learned)
printf '1.0.0.1 100\n1.0.0.2 300\n1.0.0.3 200\n1.0.0.4 300\n1.0.0.5 50\n' > /tmp/lf_cap.$$
t "merge keeps the zmax servers seen last" "1.0.0.2 300|1.0.0.3 200|1.0.0.4 300|0 0 0 2" \
	"$(ra merge -v now=400 -v zmax=3 -v statf=/tmp/lf_st.$$ /tmp/lf_cap.$$ /tmp/lf_empty.$$ | tr '\n' '|')$(cat /tmp/lf_st.$$)"
t "merge: new servers count as seen now, the oldest go" "1.0.0.2 300|1.0.0.4 300|9.9.9.9 400|1 0 0 3" \
	"$(echo 9.9.9.9 | ra merge -v now=400 -v zmax=3 -v statf=/tmp/lf_st.$$ /tmp/lf_cap.$$ - | tr '\n' '|')$(cat /tmp/lf_st.$$)"
t "merge: all seen at once - the first zmax learned stay" "1.0.0.1 7|1.0.0.2 7|0 0 0 3" \
	"$(printf '1.0.0.1 7\n1.0.0.2 7\n1.0.0.3 7\n1.0.0.4 7\n1.0.0.5 7\n' | ra merge -v now=7 -v zmax=2 -v statf=/tmp/lf_st.$$ - /tmp/lf_empty.$$ | tr '\n' '|')$(cat /tmp/lf_st.$$)"
t "merge: at the limit nothing goes" "1.0.0.1 100|1.0.0.2 300|1.0.0.3 200|1.0.0.4 300|1.0.0.5 50|0 0 0 0" \
	"$(ra merge -v now=400 -v zmax=5 -v statf=/tmp/lf_st.$$ /tmp/lf_cap.$$ /tmp/lf_empty.$$ | tr '\n' '|')$(cat /tmp/lf_st.$$)"
seq 1 30000 | awk '{ printf "10.%d.%d.%d %d\n", int($1 / 65536), int($1 / 256) % 256, $1 % 256, 1700000000 + $1 }' > /tmp/lf_big.$$
t "merge: 30000 servers cut to 20000, the newest kept" "20000 1700010001 0 0 0 10000" \
	"$(ra merge -v now=1800000000 -v zmax=20000 -v statf=/tmp/lf_st.$$ /tmp/lf_big.$$ /tmp/lf_empty.$$ | awk 'NR == 1 || $2 < m { m = $2 } END { printf "%d %d ", NR, m }')$(cat /tmp/lf_st.$$)"
rm -f /tmp/lf_cap.$$ /tmp/lf_big.$$
# the clock not set yet (an Asus router just after a boot says 2024): servers
# seen then get the newest time known, and no time goes back
printf '1.0.0.1 1790000000\n1.0.0.2 1795000000\n' > /tmp/lf_clk.$$
t "merge, clock not set: a known server keeps its time, a new one gets the newest known" "1.0.0.1 1795000000|1.0.0.2 1795000000|9.9.9.9 1795000000|1 1 0 0" \
	"$(printf '1.0.0.1\n1.0.0.2\n9.9.9.9\n' | ra merge -v now=1704067300 -v unset=1 -v statf=/tmp/lf_st.$$ /tmp/lf_clk.$$ - | tr '\n' '|')$(cat /tmp/lf_st.$$)"
t "merge, clock not set but ahead of what is known: now is used" "1.0.0.1 1800000000|1.0.0.2 1795000000|0 1 0 0" \
	"$(echo 1.0.0.1 | ra merge -v now=1800000000 -v unset=1 -v statf=/tmp/lf_st.$$ /tmp/lf_clk.$$ - | tr '\n' '|')$(cat /tmp/lf_st.$$)"
t "merge, clock set: a time from the future is put right (as before)" "1.0.0.1 1790000000|1.0.0.2 1792000000|0 0 0 0" \
	"$(echo 1.0.0.2 | ra merge -v now=1792000000 -v statf=/tmp/lf_st.$$ /tmp/lf_clk.$$ - | tr '\n' '|')$(cat /tmp/lf_st.$$)"
rm -f /tmp/lf_clk.$$

t "geojson drops junk" '["8.8.8.8","2606:4700::1111"]' \
	"$(printf '8.8.8.8\n"bad\n10.0.0.1\n2606:4700::1111\n' | ra geojson)"

t "georesp parses ip-api batch output" "8.8.8.8 37.751 -97.822 US 42|1.1.1.1 - - -- 42|" \
	"$(printf '[{"status":"success","countryCode":"US","lat":37.751,"lon":-97.822,"query":"8.8.8.8"},{"status":"fail","message":"invalid query","query":"1.1.1.1"},{"status":"fail","message":"private range","query":"10.0.0.1"}]' | ra georesp -v now=42 | tr '\n' '|')"
t "georesp tolerates pretty-printed JSON" "8.8.4.4 1.5 -2 GB 1|" \
	"$(printf '[\n  {\n    "query" : "8.8.4.4",\n    "status" : "success",\n    "lat" : 1.5,\n    "lon" : -2,\n    "countryCode" : "GB"\n  }\n]\n' | ra georesp -v now=1 | tr '\n' '|')"
t "georesp ignores garbage" "" "$(echo '<html>rate limited</html>' | ra georesp -v now=1)"
t "georesp: a place off the globe counts as not located (the edges of the globe are fine)" "9.9.9.9 - - -- 5|8.8.8.8 -90 180 US 5|1.0.0.1 - - -- 5|" \
	"$(printf '[{"status":"success","countryCode":"US","lat":999.5,"lon":10,"query":"9.9.9.9"},{"status":"success","countryCode":"US","lat":-90,"lon":180,"query":"8.8.8.8"},{"status":"success","countryCode":"AU","lat":-33.9,"lon":-180.5,"query":"1.0.0.1"}]' | ra georesp -v now=5 | tr '\n' '|')"

t "elements output" "flush set inet lf z_in4|flush set inet lf z_in6|flush set inet lf z_out4|flush set inet lf z_out6|add element inet lf z_in4 { 1.1.1.1, 2.2.2.2 }|add element inet lf z_in6 { 2a00::1 }|add element inet lf z_out4 { 3.3.3.3 }|" \
	"$(printf '1.1.1.1 in\n2.2.2.2 in\n3.3.3.3 out\n4.4.4.4 pending\n2a00::1 in\n' | ra elements -v t=lf -v p=z | tr '\n' '|')"
t "elements chunks large sets" 3 \
	"$(i=0; while [ $i -lt 1000 ]; do echo "45.0.$((i / 250)).$((i % 250)) in"; i=$((i + 1)); done | ra elements -v t=lf -v p=z | grep -c 'add element')"

t "prune dedups and drops unreferenced" "45.10.0.1 9 9 DE 200|80.20.0.1 40.7128 -74.0060 US 100|" \
	"$(printf '45.10.0.1 9 9 DE 200\n' >> /tmp/lf_cache.$$; printf '45.10.0.1 1\n80.20.0.1 1\n' > /tmp/lf_r.$$; ra prune /tmp/lf_r.$$ /tmp/lf_cache.$$ | tr '\n' '|')"

# FreshTomato: the connection table (packets per server, IPv6 learning)
printf '192.168.1.100\n2a02:1:2::23\n' > /tmp/lf_dev.$$
cat > /tmp/lf_ct.$$ <<'EOF'
ipv4     2 udp      17 175 src=192.168.1.100 dst=45.10.0.1 sport=3074 dport=30000 packets=120 bytes=9000 src=45.10.0.1 dst=203.0.113.9 sport=30000 dport=3074 packets=118 bytes=9100 [ASSURED] mark=0 use=2
ipv4     2 udp      17 175 src=192.168.1.100 dst=45.10.0.1 sport=3075 dport=30001 packets=5 bytes=900 src=45.10.0.1 dst=203.0.113.9 sport=30001 dport=3075 packets=5 bytes=900 [ASSURED] mark=0 use=2
ipv4     2 udp      17 29 src=192.168.1.100 dst=8.8.8.8 sport=5353 dport=53 packets=1 bytes=60 src=8.8.8.8 dst=203.0.113.9 sport=53 dport=5353 packets=1 bytes=90 mark=0 use=2
ipv4     2 tcp      6 7440 ESTABLISHED src=192.168.1.100 dst=80.20.0.1 sport=50000 dport=443 packets=10 bytes=900 src=80.20.0.1 dst=203.0.113.9 sport=443 dport=50000 packets=12 bytes=9100 [ASSURED] mark=0 use=2
ipv4     2 udp      17 175 src=99.30.0.1 dst=203.0.113.9 sport=40000 dport=3074 src=192.168.1.100 dst=99.30.0.1 sport=3074 dport=40000 [ASSURED] mark=0 use=2
ipv6     10 udp      17 170 src=2a02:0001:0002:0000:0000:0000:0000:0023 dst=2600:0001:0000:0000:0000:0000:0000:0001 sport=3074 dport=3478 packets=40 bytes=4000 src=2600:0001:0000:0000:0000:0000:0000:0001 dst=2a02:0001:0002:0000:0000:0000:0000:0023 sport=3478 dport=3074 packets=41 bytes=4100 [ASSURED] mark=0 use=2
ipv4     2 udp      17 175 src=192.168.1.200 dst=61.0.0.1 sport=3074 dport=3074 packets=9 bytes=900 src=61.0.0.1 dst=203.0.113.9 sport=3074 dport=3074 packets=9 bytes=900 [ASSURED] mark=0 use=2
EOF
t "conntrack: packets the device sent per server (all traffic)" "45.10.0.1 125|8.8.8.8 1|80.20.0.1 10|99.30.0.1 -1|2600:1::1 40|" \
	"$(ra ct_packets -v devs=/tmp/lf_dev.$$ < /tmp/lf_ct.$$ | tr '\n' '|')"
t "conntrack: only the zone's game traffic (udp, device port 3074)" "45.10.0.1 120|99.30.0.1 -1|2600:1::1 40|" \
	"$(ra ct_packets -v devs=/tmp/lf_dev.$$ -v proto=udp -v lp=3074 < /tmp/lf_ct.$$ | tr '\n' '|')"
t "conntrack: server port range" "45.10.0.1 125|" \
	"$(ra ct_packets -v devs=/tmp/lf_dev.$$ -v proto=udp -v rp='30000-30010 40500' < /tmp/lf_ct.$$ | tr '\n' '|')"
t "conntrack: either-side port" "45.10.0.1 120|99.30.0.1 -1|2600:1::1 40|" \
	"$(ra ct_packets -v devs=/tmp/lf_dev.$$ -v proto=both -v pp=3074 < /tmp/lf_ct.$$ | tr '\n' '|')"
t "conntrack: IPv6 only, addresses written short" "2600:1::1 40|" \
	"$(ra ct_packets -v devs=/tmp/lf_dev.$$ -v family=6 < /tmp/lf_ct.$$ | tr '\n' '|')"
t "conntrack: ports the device uses, covered by the zone's ports or not" "udp/30000 1 120 1|udp/30001 1 5 1|udp/53 1 1 0|tcp/443 1 10 0|udp/40000 1 -1 0|udp/3478 1 40 0|" \
	"$(ra ct_ports -v devs=/tmp/lf_dev.$$ -v rp='30000-30010' < /tmp/lf_ct.$$ | tr '\n' '|')"
t "conntrack: ports, one protocol" "udp/30000 1 120 1|udp/30001 1 5 1|udp/53 1 1 1|udp/40000 1 -1 1|udp/3478 1 40 1|" \
	"$(ra ct_ports -v devs=/tmp/lf_dev.$$ -v proto=udp < /tmp/lf_ct.$$ | tr '\n' '|')"
# Ports seen: what each connection sent since the pass before (first pass: all of it)
rm -f /tmp/lf_cl.$$; : > /tmp/lf_cn.$$
t "conntrack: first pass - each connection's packets so far" "udp/30000 1 120 1 120|udp/40000 1 -1 1 -1|udp/3478 1 40 1 40|" \
	"$(ra ct_ports -v devs=/tmp/lf_dev.$$ -v proto=udp -v ctlast=/tmp/lf_cl.$$ -v ctnext=/tmp/lf_cn.$$ < /tmp/lf_ct.$$ | grep -v -e udp/30001 -e udp/53 | tr '\n' '|')"
t "...and their counts kept for the next pass" "4" "$(wc -l < /tmp/lf_cn.$$ | tr -d ' ')"
mv /tmp/lf_cn.$$ /tmp/lf_cl.$$; : > /tmp/lf_cn.$$
sed 's/packets=120 /packets=170 /; s/packets=40 /packets=40 /' /tmp/lf_ct.$$ > /tmp/lf_ct2.$$
t "conntrack: next pass - only what was sent since (a still connection adds nothing)" "udp/30000 1 170 1 50|udp/3478 1 40 1 0|" \
	"$(ra ct_ports -v devs=/tmp/lf_dev.$$ -v proto=udp -v ctlast=/tmp/lf_cl.$$ -v ctnext=/tmp/lf_cn.$$ < /tmp/lf_ct2.$$ | grep -e udp/30000 -e udp/3478 | tr '\n' '|')"
sed 's/packets=170 /packets=20 /' /tmp/lf_ct2.$$ > /tmp/lf_ct3.$$; mv /tmp/lf_cn.$$ /tmp/lf_cl.$$
t "conntrack: a connection that started over counts from 0" "udp/30000 1 20 1 20|" \
	"$(ra ct_ports -v devs=/tmp/lf_dev.$$ -v proto=udp -v ctlast=/tmp/lf_cl.$$ -v ctnext=/dev/null < /tmp/lf_ct3.$$ | grep udp/30000 | tr '\n' '|')"
# Linux 4.9 to 6.17 leave a connection out of the list now and then (one for every expired
# one they meet while it is read): it is counted once all the same
cn() { ra ct_ports -v now="$1" -v devs=/tmp/lf_dev.$$ -v proto="${2:-udp}" -v ctlast=/tmp/lf_cl.$$ -v ctnext=/tmp/lf_cn.$$ | grep -e udp/30000 -e tcp/443 | tr '\n' '|'; mv /tmp/lf_cn.$$ /tmp/lf_cl.$$; : > /tmp/lf_cn.$$; }
rm -f /tmp/lf_cl.$$; : > /tmp/lf_cn.$$
grep -v dport=30000 /tmp/lf_ct.$$ > /tmp/lf_ct4.$$
t "conntrack: a connection the list leaves out for a pass is not counted again" "udp/30000 1 120 1 120||udp/30000 1 170 1 50|" \
	"$(cn 1000 < /tmp/lf_ct.$$; printf '|'; cn 1020 < /tmp/lf_ct4.$$; cn 1040 < /tmp/lf_ct2.$$)"
t "...nor after two passes, one of them with an empty list" "||udp/30000 1 170 1 0|" \
	"$(cn 1060 < /tmp/lf_ct4.$$; printf '|'; cn 1080 < /dev/null; printf '|'; cn 1100 < /tmp/lf_ct2.$$)"
t "...only as long as the router keeps it: its count is gone then, and the list stays short" "1|0" \
	"$(cn 1274 < /tmp/lf_ct4.$$; grep -c '|30000 ' /tmp/lf_cl.$$ | tr '\n' '|'; cn 1276 < /tmp/lf_ct4.$$; grep -c '|30000 ' /tmp/lf_cl.$$ | tr -d '\n')"
t "...5 minutes at most (a web connection the list says lives for hours)" "tcp/443 1 10 1 10|1|0" \
	"$(rm -f /tmp/lf_cl.$$; cn 2000 both < /tmp/lf_ct.$$ | sed 's/^udp[^|]*|//'; grep -v dport=443 /tmp/lf_ct.$$ > /tmp/lf_ct5.$$; cn 2299 both < /tmp/lf_ct5.$$ > /dev/null; grep -c '|443 ' /tmp/lf_cl.$$ | tr '\n' '|'; cn 2300 both < /tmp/lf_ct5.$$ > /dev/null; grep -c '|443 ' /tmp/lf_cl.$$ | tr -d '\n')"
t "...counts kept by an older version (no time in them) are still used" "udp/30000 1 170 1 50|" \
	"$(printf 'udp|192.168.1.100|3074|45.10.0.1|30000 120\n' > /tmp/lf_cl.$$; cn 3000 < /tmp/lf_ct2.$$)"
rm -f /tmp/lf_cl.$$ /tmp/lf_cn.$$ /tmp/lf_ct2.$$ /tmp/lf_ct3.$$ /tmp/lf_ct4.$$ /tmp/lf_ct5.$$
t "ipset ages: unknown packet count is -1" "45.10.0.1 3 120|80.20.0.1 13 -1|" \
	"$(printf '45.10.0.1 120\n' > /tmp/lf_pk.$$; printf 'Name: lf_game_now4\nType: hash:ip\nMembers:\n45.10.0.1 timeout 12\n80.20.0.1 timeout 2\n' | ra ipset_ages -v window=15 -v pk=/tmp/lf_pk.$$ | tr '\n' '|')"
# the nft "now" set: each server's packets from its counter; a kernel without
# counters in sets (Linux 5.4 - GL.iNet's firmware 4.x) lists none - then from
# the connection list (-v agepk), else -1: never 0 (that would read as "idle")
t "nft ages: the element's counter" "45.10.0.1 1 350|80.20.0.1 13 7|" \
	"$(printf '\tset z_game_now4 {\n\t\tflags dynamic,timeout\n\t\tcounter\n\t\telements = { 45.10.0.1 timeout 15s expires 14s200ms counter packets 350 bytes 21000,\n\t\t\t     80.20.0.1 timeout 15s expires 2s counter packets 7 bytes 420 }\n\t}\n' | ra ages -v window=15 | tr '\n' '|')"
t "nft ages, no counters in sets: the connection list's count, else -1 (not 0)" "45.10.0.1 1 120|80.20.0.1 13 -1|" \
	"$(printf '45.10.0.1 120\n' > /tmp/lf_pk.$$; printf '\tset z_game_now4 {\n\t\tflags dynamic,timeout\n\t\telements = { 45.10.0.1 expires 14s200ms, 80.20.0.1 expires 2s }\n\t}\n' | ra ages -v window=15 -v agepk=/tmp/lf_pk.$$ | tr '\n' '|')"
t "nft ages, no counters and no connection list: -1" "45.10.0.1 1 -1|" \
	"$(printf '\tset z_game_now4 {\n\t\telements = { 45.10.0.1 expires 14s200ms }\n\t}\n' | ra ages -v window=15 | tr '\n' '|')"

# learned data read back from flash: damaged lines left out (a location line
# without numbers used to mark its server "outside" for good)
printf '1.2.3.4 51.5 -0.1 GB 1700000000\n5.6.7.8\ngarbage line\n9.9.9.9 abc def XX 1\n\n8.8.4.4 - - -- 1700000001\n8.8.8.8 37.4 -122.1 us 5\n1.1.1.1 95 10 AU 7\n2606:4700::1111 -33.8 151.2 AU x\n' > /tmp/lf_gc.$$
t "clean cache: damaged location lines dropped" "1.2.3.4 51.5 -0.1 GB 1700000000|8.8.4.4 - - -- 1700000001|8.8.8.8 37.4 -122.1 -- 5|2606:4700::1111 -33.8 151.2 AU 99|" \
	"$(ra clean_cache -v now=99 -v statf=/tmp/lf_st.$$ /tmp/lf_gc.$$ | tr '\n' '|')"
t "clean cache: damaged lines counted" "4" "$(cat /tmp/lf_st.$$)"
printf '1.2.3.4 1700000000\n5.6.7.8\nzzz\n9.9.9.9 x y\n10.0.0.1 5\n1.2.3.4 7\n2606:4700::1111 8\n' > /tmp/lf_ip.$$
t "clean server list: bad / private / duplicate addresses dropped, garbled times -> now" "1.2.3.4 1700000000|5.6.7.8 99|9.9.9.9 99|2606:4700::1111 8|" \
	"$(ra clean_ips -v now=99 -v statf=/tmp/lf_st.$$ /tmp/lf_ip.$$ | tr '\n' '|')"
t "clean server list: damaged lines counted" "3" "$(cat /tmp/lf_st.$$)"
t "clean server list: the mark of a server not seen on the game's own ports stays, anything else there goes" \
	"1.2.3.4 5 any|5.6.7.8 6|2606:4700::1111 99 any|" \
	"$(printf '1.2.3.4 5 any\n5.6.7.8 6 xyz\n2606:4700::1111 x any\n' | ra clean_ips -v now=99 -v statf= | tr '\n' '|')"
t "debug report: MAC addresses partly hidden, same device same number, IPv6 untouched" \
	"dev 70:9e:29:**:**:01 and 70:9e:29:**:**:01, 00:11:22:**:**:02|v6 2001:db8:aa:bb:cc:dd:ee:ff stays|" \
	"$(printf 'dev 70:9E:29:AB:CD:EF and 70:9e:29:ab:cd:ef, 00:11:22:33:44:55\nv6 2001:db8:aa:bb:cc:dd:ee:ff stays\n' | ra maskmac | tr '\n' '|')"
t "debug report: credentials in addresses hidden (a paid service's key)" \
	"o 'https://pro.ip-api.com/batch?key=(hidden)&fields=x'|u ?apikey=(hidden)&token=(hidden)|monkey=banana|Password=(hidden) x|" \
	"$(printf "o 'https://pro.ip-api.com/batch?key=SeCr3t&fields=x'\nu ?apikey=AAA&token=BBB\nmonkey=banana\nPassword=hunter2 x\n" | ra maskmac | tr '\n' '|')"
t "debug report: cut at the size limit" "... (the report was cut here: longer than 2000 bytes)" \
	"$(i=0; while [ $i -lt 300 ]; do echo "line $i of the log"; i=$((i + 1)); done | ra maskmac -v max=2000 | tail -n 1)"

# ---- shared server files (export / import-servers)
printf '8.8.8.8 37.75 -97.82 US 100\n1.1.1.1 - - -- 100\n9.9.9.9 47.1 8.5 CH 100\n' > /tmp/lf_gc.$$
printf 'fortnite Fortnite EU\nfortnite Second zone\napex Apex\n' > /tmp/lf_gn.$$
printf 'fortnite 8.8.8.8 500\nfortnite 1.1.1.1 500\napex 9.9.9.9 600\nfortnite 8.8.8.8 500\n' > /tmp/lf_gp.$$
printf '4.4.4.4 10 20 FR 50 cod\n8.8.8.8 37.75 -97.82 US 50 fortnite\n' > /tmp/lf_gs.$$
t "export: located servers by game (first zone's name), unlocated left out, imported ones kept with their game - still imported once a zone has one" \
	"lobbyfence-servers 1|game fortnite Fortnite EU|8.8.8.8 37.75 -97.82 US 500 imported|game apex Apex|9.9.9.9 47.1 8.5 CH 600|game cod|4.4.4.4 10 20 FR 50 imported|" \
	"$(ra export /tmp/lf_gc.$$ /tmp/lf_gn.$$ /tmp/lf_gp.$$ /tmp/lf_gs.$$ | grep -v '^#' | tr '\n' '|')"
printf '# the list LobbyFence comes with\nlobbyfence-servers 1\ngame apex Apex Legends\n9.9.9.9 47.1 8.5 CH 1\ngame cod Call of Duty\n8.8.8.8 1 1 US 1\n' > /tmp/lf_gb.$$
t "export: a zone's server in the list LobbyFence comes with is left out (that game's list only)" \
	"lobbyfence-servers 1|game fortnite Fortnite EU|8.8.8.8 37.75 -97.82 US 500 imported|game cod|4.4.4.4 10 20 FR 50 imported|" \
	"$(ra export /tmp/lf_gc.$$ /tmp/lf_gn.$$ /tmp/lf_gp.$$ /tmp/lf_gs.$$ /tmp/lf_gb.$$ | grep -v '^#' | tr '\n' '|')"
printf 'lobbyfence-servers 1\ngame cod Call of Duty\n4.4.4.4 10 20 FR 1\n' > /tmp/lf_gb2.$$
t "export: ...and so is a kept or imported one" \
	"lobbyfence-servers 1|game fortnite Fortnite EU|8.8.8.8 37.75 -97.82 US 500 imported|game apex Apex|9.9.9.9 47.1 8.5 CH 600|" \
	"$(ra export /tmp/lf_gc.$$ /tmp/lf_gn.$$ /tmp/lf_gp.$$ /tmp/lf_gs.$$ /tmp/lf_gb2.$$ | grep -v '^#' | tr '\n' '|')"
t "export: says per game how many of the router's servers were left out that way (a comment the Servers file window reads)" \
	"# builtin apex 1 Apex|" \
	"$(ra export /tmp/lf_gc.$$ /tmp/lf_gn.$$ /tmp/lf_gp.$$ /tmp/lf_gs.$$ /tmp/lf_gb.$$ | grep '^# builtin ' | tr '\n' '|')"
printf '4.4.4.4 10 20 FR 50 cod\n8.8.8.8 37.75 -97.82 US 50 fortnite\n9.9.9.9 47.1 8.5 CH 50 apex own\n' > /tmp/lf_gs4.$$
printf 'lobbyfence-servers 1\ngame apex Apex Legends\n9.9.9.9 47.1 8.5 CH 1\ngame cod Call of Duty\n4.4.4.4 1 1 FR 1\n' > /tmp/lf_gb4.$$
t "export: ...a server both learned and kept counted once; a game with no zone has no name there" \
	"# builtin apex 1 Apex|# builtin cod 1|lobbyfence-servers 1|game fortnite Fortnite EU|8.8.8.8 37.75 -97.82 US 500 imported|" \
	"$(ra export /tmp/lf_gc.$$ /tmp/lf_gn.$$ /tmp/lf_gp.$$ /tmp/lf_gs4.$$ /tmp/lf_gb4.$$ | grep -v '^# [^b]' | grep -v '^# $' | tr '\n' '|')"
printf '4.4.4.4 10 20 FR 50 fortnite own\n5.5.5.5 10 20 FR 50 fortnite own\n6.6.6.6 10 20 FR 50 fortnite\n9.9.9.9 47.1 8.5 CH 50 fortnite own\n' > /tmp/lf_gs5.$$
printf 'lobbyfence-servers 1\ngame cod Call of Duty\n4.4.4.4 1 1 FR 1\n6.6.6.6 1 1 FR 1\n9.9.9.9 1 1 CH 1\ngame fortnite Fortnite\n9.9.9.9 1 1 CH 1\n' > /tmp/lf_gb5.$$
t "export: a server kept from a zone set to the wrong game stays the game's that the built-in list has it under (not Fortnite's too); imported ones as they came" \
	"# builtin fortnite 1 Fortnite EU|lobbyfence-servers 1|game fortnite Fortnite EU|5.5.5.5 10 20 FR 50|6.6.6.6 10 20 FR 50 imported|" \
	"$(ra export /dev/null /tmp/lf_gn.$$ /dev/null /tmp/lf_gs5.$$ /tmp/lf_gb5.$$ | grep -v '^# [^b]' | grep -v '^# $' | tr '\n' '|')"
rm -f /tmp/lf_gs5.$$ /tmp/lf_gb5.$$
t "export: nothing left out - no such comment" "" \
	"$(ra export /tmp/lf_gc.$$ /tmp/lf_gn.$$ /tmp/lf_gp.$$ /tmp/lf_gs.$$ | grep -i 'builtin')"
rm -f /tmp/lf_gs4.$$ /tmp/lf_gb4.$$
t "export: each game and address once, whatever it came from" "" \
	"$(ra export /tmp/lf_gc.$$ /tmp/lf_gn.$$ /tmp/lf_gp.$$ /tmp/lf_gs.$$ /tmp/lf_gb2.$$ | awk '$1 == "game" { g = $2; next } /^[0-9]/ { print g, $1 }' | sort | uniq -d)"
# a zone set to Apex picks up a server already filed under another game (kept / imported,
# or in the list LobbyFence comes with): it stays that game's, not a "new" Apex server
printf '8.8.8.8 37.75 -97.82 US 100\n9.9.9.9 47.1 8.5 CH 100\n4.4.4.4 10 20 FR 100\n5.5.5.5 1 2 DE 100\n' > /tmp/lf_gc3.$$
printf 'apex 9.9.9.9 600\napex 4.4.4.4 600\napex 5.5.5.5 600\napex 8.8.8.8 600\n' > /tmp/lf_gp3.$$
printf '4.4.4.4 10 20 FR 50 fortnite own\n8.8.8.8 37.75 -97.82 US 50 apex\n8.8.8.8 37.75 -97.82 US 50 fortnite own\n' > /tmp/lf_gs3.$$
printf 'lobbyfence-servers 1\ngame cod Call of Duty\n5.5.5.5 1 2 DE 1\n' > /tmp/lf_gb3.$$
t "export: a zone's server already filed under another game stays that game's (not new for the zone's game); one under both stays in both" \
	"lobbyfence-servers 1|game apex Apex|9.9.9.9 47.1 8.5 CH 600|8.8.8.8 37.75 -97.82 US 600 imported|game fortnite Fortnite EU|4.4.4.4 10 20 FR 50|8.8.8.8 37.75 -97.82 US 50|" \
	"$(ra export /tmp/lf_gc3.$$ /tmp/lf_gn.$$ /tmp/lf_gp3.$$ /tmp/lf_gs3.$$ /tmp/lf_gb3.$$ | grep -v '^#' | tr '\n' '|')"
rm -f /tmp/lf_gc3.$$ /tmp/lf_gp3.$$ /tmp/lf_gs3.$$ /tmp/lf_gb3.$$
# servers not confirmed as the game's are in a list of their own ("<game>_allports"): a server that is
# in the game's own list by now - seen on its own ports, imported or built in - is in that one only
printf '1.1.1.9 1 2 US 9\n2.2.2.9 1 2 US 9\n3.3.3.9 1 2 US 9\n4.4.4.9 1 2 US 9\n5.5.5.9 1 2 US 9\n6.6.6.9 1 2 US 9\n' > /tmp/lf_uc.$$
printf 'apex_allports Zone\napex Zone\n' > /tmp/lf_un.$$
printf 'apex_allports 1.1.1.9 7\napex 2.2.2.9 7\napex_allports 3.3.3.9 7\napex 4.4.4.9 7\napex_allports 5.5.5.9 7\n' > /tmp/lf_up.$$
printf '2.2.2.9 1 2 US 3 apex_allports own\n3.3.3.9 1 2 US 3 apex\n4.4.4.9 1 2 US 3 apex_allports\n6.6.6.9 1 2 US 3 apex_allports own\n6.6.6.9 1 2 US 3 cod own\n' > /tmp/lf_us.$$
printf 'lobbyfence-servers 1\ngame apex Apex Legends\n5.5.5.9 1 2 US 1\n' > /tmp/lf_ub.$$
t "export: servers not confirmed as the game's in a list of their own, last - one confirmed since in the game's only" \
	"game apex Zone|2.2.2.9 1 2 US 7|4.4.4.9 1 2 US 7|3.3.3.9 1 2 US 3 imported|game cod|6.6.6.9 1 2 US 3|game apex_allports Zone|1.1.1.9 1 2 US 7|6.6.6.9 1 2 US 3|" \
	"$(ra export /tmp/lf_uc.$$ /tmp/lf_un.$$ /tmp/lf_up.$$ /tmp/lf_us.$$ /tmp/lf_ub.$$ | grep -v '^#\|^lobbyfence' | tr '\n' '|')"
rm -f /tmp/lf_uc.$$ /tmp/lf_un.$$ /tmp/lf_up.$$ /tmp/lf_us.$$ /tmp/lf_ub.$$
t "export: says what the file is (comments for whoever opens it)" "yes" \
	"$(ra export -v when=today /tmp/lf_gc.$$ /tmp/lf_gn.$$ /tmp/lf_gp.$$ /tmp/lf_gs.$$ | grep -q '^# exported today' && echo yes)"
t "shared_in: checked line by line - private, off-globe, broken and future-dated entries" \
	"8.8.8.8 37.75 -97.82 US 500 fortnite|9.9.9.9 47.1 8.5 CH 1000 other|1.0.0.1 -33.9 151.2 AU 1000 other|3 2 0" \
	"$(printf '# comment\r\nlobbyfence-servers 1\r\ngame fortnite Fortnite\n8.8.8.8 37.75 -97.82 US 500\n10.0.0.1 1 1 US 5\ngame Bad-Id!\n9.9.9.9 47.1 8.5 CH 99999999999\n4.4.4.4 95 1 FR 5\n1.0.0.1 -33.9 151.2 AU x\n' | ra shared_in -v now=1000 -v maxn=50 -v statf=/tmp/lf_st.$$ | tr '\n' '|')$(cat /tmp/lf_st.$$)"
t "shared_in: not a servers file -> nothing, and says so" "|-1 0 0" \
	"$(printf '<html>not it</html>\n8.8.8.8 1 1 US 1\n' | ra shared_in -v now=1000 -v maxn=50 -v statf=/tmp/lf_st.$$ | tr '\n' '|')|$(cat /tmp/lf_st.$$)"
t "shared_in: at most maxn servers" "2 0 1" \
	"$(printf 'lobbyfence-servers 1\n8.8.8.8 1 1 US 1\n8.8.4.4 1 1 US 1\n1.1.1.1 1 1 US 1\n' | ra shared_in -v now=1000 -v maxn=2 -v statf=/tmp/lf_st.$$ >/dev/null; cat /tmp/lf_st.$$)"
printf '8.8.8.8 1 1 US 10 fortnite\n' > /tmp/lf_m1.$$
printf '8.8.8.8 2 2 US 20 fortnite\n8.8.8.8 3 3 US 5 apex\n' > /tmp/lf_m2.$$
t "shared_merge: one line per game and address, the newest wins, counts the new ones" \
	"8.8.8.8 2 2 US 20 fortnite|8.8.8.8 3 3 US 5 apex|1" \
	"$(ra shared_merge -v statf=/tmp/lf_st.$$ /tmp/lf_m1.$$ /tmp/lf_m2.$$ | tr '\n' '|')$(cat /tmp/lf_st.$$)"
printf '45.10.0.1 51 0 GB 100 apex own\n' > /tmp/lf_o1.$$; printf '45.10.0.1 51 0 GB 200 apex\n80.1.1.1 1 1 US 50 apex own\n' > /tmp/lf_o2.$$
t "shared_merge: a server this router had found, then imported: counts as imported from then on" "45.10.0.1 51 0 GB 200 apex|80.1.1.1 1 1 US 50 apex own|1" \
	"$(ra shared_merge -v statf=/tmp/lf_st.$$ /tmp/lf_o1.$$ /tmp/lf_o2.$$ | tr '\n' '|')$(cat /tmp/lf_st.$$)"
printf '45.10.0.1 51 0 GB 100 apex\n' > /tmp/lf_o3.$$; printf '45.10.0.1 51 0 GB 300 apex own\n' > /tmp/lf_o4.$$
t "shared_merge: an imported server kept again by this router (its zone changed game) stays imported" "45.10.0.1 51 0 GB 300 apex|0" \
	"$(ra shared_merge -v statf=/tmp/lf_st.$$ /tmp/lf_o3.$$ /tmp/lf_o4.$$ | tr '\n' '|')$(cat /tmp/lf_st.$$)"
rm -f /tmp/lf_o3.$$ /tmp/lf_o4.$$
t "export: kept servers found by this router are not marked imported" "lobbyfence-servers 1|game apex|45.10.0.1 51 0 GB 100|" \
	"$(: > /tmp/lf_e0.$$; ra export /tmp/lf_e0.$$ /tmp/lf_e0.$$ /tmp/lf_e0.$$ /tmp/lf_o1.$$ | grep -v '^#' | tr '\n' '|')"
rm -f /tmp/lf_o1.$$ /tmp/lf_o2.$$ /tmp/lf_e0.$$
printf 'udp/10200 1 500 100 100 1\nudp/27019 2 8 100 100 1\nbad line\n' > /tmp/lf_pt.$$
printf 'udp/10200 1 900 1\nudp/10600 1 4000 0\nudp/443 3 99 0\ntcp/80 1 5 0\n' > /tmp/lf_pn.$$
t "ports_merge: peaks kept, new ports added, web / DNS ports never counted" "udp/10200 1 900 100 200 2 500|udp/27019 2 8 100 100 1 8|udp/10600 1 4000 200 200 1 0|" \
	"$(ra ports_merge -v now=200 /tmp/lf_pt.$$ /tmp/lf_pn.$$ | tr '\n' '|')"
t "ports_merge: unused for 30 days -> forgotten" "udp/10600 1 4000 2592100 2592100 1 0|" \
	"$(ra ports_merge -v now=2592100 /tmp/lf_pt.$$ /tmp/lf_pn.$$ | grep -v 10200 | tr '\n' '|')"
t "ports_show: covered by the zone's ports or not, then the total (a line from before totals: its peak)" "udp/10200 1 500 100 100 1 1 500|udp/27019 2 8 100 100 1 0 8|" \
	"$(ra ports_show -v rp='10000-10999' /tmp/lf_pt.$$ | tr '\n' '|')"
t "ports_show: a typed port with a leading 0 is the decimal port (BusyBox 1.33's awk: octal)" "udp/3074 1 500 100 100 1 1 500|udp/1596 1 5 100 100 1 0 5|" \
	"$(printf 'udp/3074 1 500 100 100 1\nudp/1596 1 5 100 100 1\n' | ra ports_show -v rp='03074' | tr '\n' '|')"
t "clean_ports: damaged lines left out and counted" "udp/10200 1 500 100 100 1 500|udp/27019 2 8 100 100 1 8|1" \
	"$(ra clean_ports -v statf=/tmp/lf_st.$$ /tmp/lf_pt.$$ | tr '\n' '|')$(cat /tmp/lf_st.$$)"
# a game that goes on over TCP with a server that is blocked over UDP (Marvel Rivals, as seen on a GL.iNet router)
printf '192.168.8.163\n' > /tmp/lf_adev.$$
cat > /tmp/lf_act.$$ <<'EOF'
ipv4     2 tcp      6 7424 ESTABLISHED src=192.168.8.163 dst=35.236.255.68 sport=50054 dport=12101 packets=120 bytes=1 src=35.236.255.68 dst=10.0.0.9 sport=12101 dport=50054 packets=102 bytes=1 [ASSURED] mark=0 use=2
ipv4     2 tcp      6 7439 ESTABLISHED src=192.168.8.163 dst=8.221.54.43 sport=58312 dport=7791 packets=15000 bytes=1 src=8.221.54.43 dst=10.0.0.9 sport=7791 dport=58312 packets=15975 bytes=1 [ASSURED] mark=0 use=2
ipv4     2 tcp      6 7406 ESTABLISHED src=192.168.8.163 dst=8.221.54.43 sport=50023 dport=443 packets=840 bytes=1 src=8.221.54.43 dst=10.0.0.9 sport=443 dport=50023 packets=84 bytes=1 [ASSURED] mark=0 use=2
ipv4     2 udp      17 170 src=192.168.8.163 dst=8.221.53.34 sport=9308 dport=7788 packets=31612 bytes=1 src=8.221.53.34 dst=10.0.0.9 sport=7788 dport=9308 packets=31000 bytes=1 [ASSURED] mark=0 use=2
ipv4     2 udp      17 170 src=192.168.8.163 dst=8.221.52.9 sport=9308 dport=9999 packets=60 bytes=1 src=8.221.52.9 dst=10.0.0.9 sport=9999 dport=9308 packets=50 bytes=1 [ASSURED] mark=0 use=2
EOF
printf '8.221.54.43 out 37.43 -78.65 US 100\n8.221.53.34 in 37.43 -78.65 US 100\n8.221.52.9 unloc - - -- 100\n' > /tmp/lf_asrv.$$
: > /tmp/lf_acl.$$
an() { ra ct_ports -v now=1000 -v devs=/tmp/lf_adev.$$ -v proto=udp -v rp='7700-7799' -v zlist=/tmp/lf_asrv.$$ -v zblocks=1 -v zstrict=1 \
	-v aroundf=/tmp/lf_aar.$$ -v ctlast=/tmp/lf_acl.$$ -v ctnext=/tmp/lf_acn.$$ "$@" < /tmp/lf_act.$$ | tr '\n' '|'; cat /tmp/lf_aar.$$ 2>/dev/null; : > /tmp/lf_aar.$$; }
: > /tmp/lf_aar.$$
t "around: TCP to one of the zone's servers is listed (the lobby's and the web's not), and what goes on with a blocked one is marked" \
	"tcp/7791 1 15000 0 15000 1|udp/7788 1 31612 1 31612|udp/9999 1 60 0 60 1|1000 tcp/7791 udp/9999" "$(an)"
t "around: a server not located yet is not blocked in a zone that is not strict" "tcp/7791 1 15000 0 15000 1|udp/7788 1 31612 1 31612|udp/9999 1 60 0 60|1000 tcp/7791" "$(an -v zstrict=0)"
t "around: that port filtered over TCP too: covered, nothing gets around there" "tcp/7791 1 15000 1 15000|udp/7788 1 31612 1 31612|udp/9999 1 60 0 60 1|1000 udp/9999" "$(an -v tcp='7700-7799')"
t "around: a zone that only watches blocks nothing" "tcp/7791 1 15000 0 15000|udp/7788 1 31612 1 31612|udp/9999 1 60 0 60|" "$(an -v zblocks=)"
t "around: a server always allowed, by its network" "tcp/7791 1 15000 0 15000|udp/7788 1 31612 1 31612|udp/9999 1 60 0 60|" "$(an -v zallow='1.2.3.4 8.221.48.0/21')"
t "around: a server inside the region, always blocked by hand (UDP on other ports)" "tcp/7791 1 15000 1 15000|udp/7788 1 31612 0 31612 1|udp/9999 1 60 0 60 1|1000 udp/7788 udp/9999" \
	"$(an -v tcp=7791 -v rp=5000 -v zblock='8.221.53.34')"
printf 'tcp|192.168.8.163|58312|8.221.54.43|7791 14960 1\n' > /tmp/lf_acl.$$
t "around: a few packets only (40 since the pass before) are not a game going on" "tcp/7791 1 15000 0 40|udp/7788 1 31612 1 31612|udp/9999 1 60 0 60|" "$(an -v zallow=8.221.52.9)"
: > /tmp/lf_acl.$$
t "a zone for UDP with TCP ports: their packets count (the live rates)" "8.221.54.43 15000|8.221.53.34 31612|" \
	"$(ra ct_packets -v devs=/tmp/lf_adev.$$ -v proto=udp -v tcp='7700-7799' -v rp='7700-7799' < /tmp/lf_act.$$ | tr '\n' '|')"
t "...without them only UDP's" "8.221.53.34 31612|" "$(ra ct_packets -v devs=/tmp/lf_adev.$$ -v proto=udp -v rp='7700-7799' < /tmp/lf_act.$$ | tr '\n' '|')"
t "the report lists all TCP ports but the web's" "tcp/12101 1 120 0|tcp/7791 1 15000 0|udp/7788 1 31612 1|udp/9999 1 60 0|" \
	"$(ra ct_ports -v devs=/tmp/lf_adev.$$ -v proto=udp -v tcpall=1 -v rp='7700-7799' < /tmp/lf_act.$$ | tr '\n' '|')"
printf 'udp/3074 1 53 900 990 38 58\ntcp/7000 1 90 900 990 2 90 990\n' > /tmp/lf_apt.$$
printf 'udp/3074 1 53 1 0\ntcp/7791 1 15000 0 15000 1\nudp/44998 1 44856 1 0\nudp/7788 1 31612 1 -1\n' > /tmp/lf_apn.$$
ra ports_merge -v now=1000 /tmp/lf_apt.$$ /tmp/lf_apn.$$ > /tmp/lf_apm.$$
t "ports_merge: when it got around is kept; a port of a connection that is over does not come (back) into the list" \
	"udp/3074 1 53 900 1000 39 58|tcp/7000 1 90 900 990 2 90 990|tcp/7791 1 15000 1000 1000 1 15000 1000|udp/7788 1 31612 1000 1000 1 0|" "$(tr '\n' '|' < /tmp/lf_apm.$$)"
t "ports_show: over TCP only the ports filtered there are covered; a covered one gets around nothing" \
	"udp/3074 1 53 900 1000 39 0 58|tcp/7000 1 90 900 990 2 1 90|tcp/7791 1 15000 1000 1000 1 0 15000 1000|udp/7788 1 31612 1000 1000 1 1 0|" \
	"$(ra ports_show -v proto=udp -v tcp=7000 -v rp='7700-7799' /tmp/lf_apm.$$ | tr '\n' '|')"
t "ports_show: a zone for UDP and TCP covers both on its ports" "tcp/7791 1 15000 1000 1000 1 1 15000|" "$(ra ports_show -v proto=both -v rp='7700-7799' /tmp/lf_apm.$$ | grep tcp/7791 | tr '\n' '|')"
t "clean_ports: the mark stays" "tcp/7791 1 15000 1000 1000 1 15000 1000|" "$(ra clean_ports /tmp/lf_apm.$$ | grep tcp/7791 | tr '\n' '|')"
printf '139.95.29.134 100\n139.95.70.1 100\n8.221.54.43 100\n' > /tmp/lf_nip.$$
printf '139.95.29.134 51.5 -0.12 GB 1\n139.95.70.1 39.04 -77.48 US 1\n8.221.54.43 37.43 -78.65 US 1\n' > /tmp/lf_ngeo.$$
t "nowhere: an accelerator's address has no place, whatever a geolocation service said" "139.95.29.134 unloc - - -- 100|139.95.70.1 out 39.04 -77.48 US 100|8.221.54.43 out 37.43 -78.65 US 100|" \
	"$(ra classify -v circles='51.5,-0.12,500' -v nowhere=139.95.0.0/18 /tmp/lf_ngeo.$$ /tmp/lf_nip.$$ | tr '\n' '|')"
: > /tmp/lf_ngeo.$$
t "nowhere: ...and no lookup is spent on it" "139.95.70.1|8.221.54.43|" "$(ra pending -v now=1 -v retry=1 -v nowhere=139.95.0.0/18 /tmp/lf_ngeo.$$ /tmp/lf_nip.$$ | tr '\n' '|')"
RL='139.95.0.0/18 75.2.0.0/17 166.117.0.0/16 99.83.108.0/23 99.83.128.0/17'
printf '139.95.29.134 100\n166.117.234.156 100\n99.83.109.7 100\n99.83.111.7 100\n75.2.200.1 100\n' > /tmp/lf_nip.$$
printf '166.117.234.156 47.6 -122.3 US 1\n99.83.109.7 47.6 -122.3 US 1\n99.83.111.7 47.6 -122.3 US 1\n75.2.200.1 47.6 -122.3 US 1\n' > /tmp/lf_ngeo.$$
t "relays: a zone that blocks them - its own state, whatever a geolocation service said; the networks next to them are not theirs" \
	"139.95.29.134 relay - - -- 100|166.117.234.156 relay - - -- 100|99.83.109.7 relay - - -- 100|99.83.111.7 in 47.6 -122.3 US 100|75.2.200.1 in 47.6 -122.3 US 100|5 2 3 0 0|" \
	"$(ra classify -v circles='47.6,-122.3,500' -v nowhere=139.95.0.0/18 -v relays="$RL" -v countf=/tmp/lf_ncnt.$$ /tmp/lf_ngeo.$$ /tmp/lf_nip.$$ | tr '\n' '|'; tr '\n' '|' < /tmp/lf_ncnt.$$)"
t "relays: any other zone goes by the location" "139.95.29.134 unloc - - -- 100|166.117.234.156 in 47.6 -122.3 US 100|" \
	"$(ra classify -v circles='47.6,-122.3,500' -v nowhere=139.95.0.0/18 /tmp/lf_ngeo.$$ /tmp/lf_nip.$$ | head -n 2 | tr '\n' '|')"
rm -f /tmp/lf_ncnt.$$
cat > /tmp/lf_act.$$ <<'EOF'
ipv4     2 udp      17 170 src=192.168.8.163 dst=166.117.234.156 sport=9308 dport=33237 packets=7245 bytes=1 src=166.117.234.156 dst=10.0.0.9 sport=33237 dport=9308 packets=7000 bytes=1 [ASSURED] mark=0 use=2
ipv4     2 udp      17 170 src=192.168.8.163 dst=166.117.234.157 sport=9309 dport=7500 packets=900 bytes=1 src=166.117.234.157 dst=10.0.0.9 sport=7500 dport=9309 packets=900 bytes=1 [ASSURED] mark=0 use=2
ipv4     2 tcp      6 7430 ESTABLISHED src=192.168.8.163 dst=166.117.234.156 sport=9310 dport=46920 packets=800 bytes=1 src=166.117.234.156 dst=10.0.0.9 sport=46920 dport=9310 packets=800 bytes=1 [ASSURED] mark=0 use=2
ipv4     2 tcp      6 7430 ESTABLISHED src=192.168.8.163 dst=166.117.234.156 sport=9311 dport=10201 packets=700 bytes=1 src=166.117.234.156 dst=10.0.0.9 sport=10201 dport=9311 packets=700 bytes=1 [ASSURED] mark=0 use=2
EOF
printf '166.117.234.156 relay - - -- 100\n' > /tmp/lf_asrv.$$
cat >> /tmp/lf_act.$$ <<'EOF'
ipv4     2 udp      17 170 src=192.168.8.163 dst=8.221.48.210 sport=9309 dport=40338 packets=600 bytes=1 src=8.221.48.210 dst=10.0.0.9 sport=40338 dport=9309 packets=600 bytes=1 [ASSURED] mark=0 use=2
ipv4     2 tcp      6 7430 ESTABLISHED src=192.168.8.163 dst=8.221.48.210 sport=9312 dport=40339 packets=500 bytes=1 src=8.221.48.210 dst=10.0.0.9 sport=40339 dport=9312 packets=500 bytes=1 [ASSURED] mark=0 use=2
ipv4     2 tcp      6 7430 ESTABLISHED src=192.168.8.163 dst=8.221.48.211 sport=9313 dport=40340 packets=400 bytes=1 src=8.221.48.211 dst=10.0.0.9 sport=40340 dport=9313 packets=400 bytes=1 [ASSURED] mark=0 use=2
ipv4     2 tcp      6 7430 ESTABLISHED src=192.168.8.163 dst=159.153.64.1 sport=9314 dport=42230 packets=300 bytes=1 src=159.153.64.1 dst=10.0.0.9 sport=42230 dport=9314 packets=300 bytes=1 [ASSURED] mark=0 use=2
EOF
printf '8.221.48.210 out 37.43 -78.65 US 100\n8.221.48.211 in 37.43 -78.65 US 100\n' >> /tmp/lf_asrv.$$
t "against relays: any server on a high UDP port is covered; over TCP the ones it blocks are - one inside is not, another game's login is not listed" \
	"udp/40338 1 600 1 600|tcp/40339 1 500 1 500|tcp/40340 1 400 0 400|" "$(an -v relays="$RL" -v relayport="10000 20000" | tr '|' '\n' | grep -E '/(40338|40339|40340|42230) ' | tr '\n' '|')"
t "against relays: ...what the device sends on a high UDP port counts" "8.221.48.210 600|" \
	"$(ra ct_packets -v devs=/tmp/lf_adev.$$ -v proto=udp -v rp='7700-7799' -v relayport="10000 20000" < /tmp/lf_act.$$ | grep '^8.221.48.210 ' | tr '\n' '|')$(ra ct_packets -v devs=/tmp/lf_adev.$$ -v proto=udp -v rp='7700-7799' < /tmp/lf_act.$$ | grep '^8.221.48.210 ')"
t "against relays: the list of ports seen says they are covered" "udp/40338 1 1|tcp/40339 1 1|udp/7500 1 0|tcp/10201 1 0|" \
	"$(printf 'udp/40338 1 500 100 100 1\ntcp/40339 1 500 100 100 1\nudp/7500 1 500 100 100 1\ntcp/10201 1 500 100 100 1\n' | ra ports_show -v proto=udp -v rp='7700-7799' -v relayport="10000 20000" | awk '{ print $1, $2, $7 }' | tr '\n' '|')"
sed -i '/8\.221\.48\.21[01]\|159\.153\.64\.1/d' /tmp/lf_act.$$ /tmp/lf_asrv.$$
t "relays: RustDesk's ports are left alone, those next to them are not" "udp/21114 1|udp/21115 0|udp/21116 0|udp/21119 0|udp/21120 1|tcp/21114 1|tcp/21116 0|tcp/21120 1|" \
	"$(for i in udp/21114 udp/21115 udp/21116 udp/21119 udp/21120 tcp/21114 tcp/21116 tcp/21120; do echo "$i 1 500 100 100 1"; done | ra ports_show -v proto=udp -v rp='7700-7799' -v relayport="10000 20000 21115 21119" | awk '{ print $1, $7 }' | sort | awk '{ k[$1] = $2 } END { n = split("udp/21114 udp/21115 udp/21116 udp/21119 udp/21120 tcp/21114 tcp/21116 tcp/21120", o, " "); for (i = 1; i <= n; i++) print o[i], k[o[i]] }' | tr '\n' '|')"
t "relays: covered on the ports relays use - from 10000 on over UDP, from 20000 on over TCP -, another game's lower one is not" \
	"udp/33237 1 7245 1 7245|udp/7500 1 900 0 900|tcp/46920 1 800 1 800|tcp/10201 1 700 0 700 1|1000 tcp/10201" "$(an -v relays="$RL" -v relayport="10000 20000")"
t "relays: ...a zone that doesn't block them" "udp/33237 1 7245 0 7245 1|udp/7500 1 900 0 900|tcp/46920 1 800 0 800 1|tcp/10201 1 700 0 700 1|1000 udp/33237 tcp/46920 tcp/10201" "$(an)"
printf '139.95.29.134 51.5 -0.12 GB\n166.117.234.156 47.6 -122.3 US\n8.221.54.43 37.43 -78.65 US\n' > /tmp/lf_ngeo.$$; printf 'marvelrivals Marvel Rivals\nvalorant VALORANT\n' > /tmp/lf_nn.$$
printf 'marvelrivals 139.95.29.134 100\nmarvelrivals 166.117.234.156 100\nmarvelrivals 8.221.54.43 100\nvalorant 166.117.234.156 100\n' > /tmp/lf_nip.$$; : > /tmp/lf_nk.$$
t "nowhere: ...and it is in no servers file, nor are the relays of a game with servers of its own" "game marvelrivals Marvel Rivals|8.221.54.43 37.43 -78.65 US 100|game valorant VALORANT|166.117.234.156 47.6 -122.3 US 100|" \
	"$(ra export -v nowhere=139.95.0.0/18 -v relays="$RL" /tmp/lf_ngeo.$$ /tmp/lf_nn.$$ /tmp/lf_nip.$$ /tmp/lf_nk.$$ | grep -v '^#\|^lobbyfence' | tr '\n' '|')"
rm -f /tmp/lf_nn.$$ /tmp/lf_nk.$$
rm -f /tmp/lf_adev.$$ /tmp/lf_act.$$ /tmp/lf_asrv.$$ /tmp/lf_acl.$$ /tmp/lf_acn.$$ /tmp/lf_aar.$$ /tmp/lf_apt.$$ /tmp/lf_apn.$$ /tmp/lf_apm.$$ /tmp/lf_nip.$$ /tmp/lf_ngeo.$$

# totals: what each pass added (5th field from ct_ports) is added up; the peak stays the most in one pass
printf 'udp/10200 1 900 100 200 2 1500\n' > /tmp/lf_pt.$$
printf 'udp/10200 1 700 1 650\nudp/10600 2 30 0 30\nudp/27019 1 -1 0 -1\n' > /tmp/lf_pn.$$
t "ports_merge: the total grows by what was sent since the pass before" "udp/10200 1 900 100 300 3 2150|udp/10600 2 30 300 300 1 30|udp/27019 1 0 300 300 1 0|" \
	"$(ra ports_merge -v now=300 /tmp/lf_pt.$$ /tmp/lf_pn.$$ | tr '\n' '|')"
rm -f /tmp/lf_pt.$$ /tmp/lf_pn.$$
t "shared_hit: the waiting addresses found among the imported locations, as cache lines" "8.8.8.8 2 2 US 20|" \
	"$(printf '8.8.8.8\n7.7.7.7\n' > /tmp/lf_w.$$; printf '8.8.8.8 2 2 US 20 fortnite\n8.8.8.8 3 3 US 5 apex\n1.1.1.1 1 1 AU 1 cod\n' | ra shared_hit /tmp/lf_w.$$ - | tr '\n' '|')"

# ---- the game servers LobbyFence comes with (servers.txt): read like an import
SRV="$(dirname "$AWKF")/servers.txt"
n_srv="$(grep -c '^[0-9]' "$SRV")"
ra shared_in -v now=9999999999 -v maxn=20000 -v statf=/tmp/lf_st.$$ "$SRV" > /tmp/lf_bi.$$
t "servers.txt: a servers file, every server line taken (none damaged or over the limit)" "$n_srv 0 0" "$(cat /tmp/lf_st.$$)"
t "servers.txt: filed under the Apex Legends, Battlefield, Call of Duty, Fortnite, Roblox and THE FINALS presets" "apex battlefield cod fortnite roblox thefinals" \
	"$(awk '{ print $6 }' /tmp/lf_bi.$$ | sort -u | tr '\n' ' ' | sed 's/ $//')"
t "servers.txt: each address once per game" "" "$(awk '{ print $6, $1 }' /tmp/lf_bi.$$ | sort | uniq -d)"
printf '13.113.128.68\n45.32.7.134\n7.7.7.7\n' > /tmp/lf_w.$$
printf '13.113.128.68 1 1 JP 5 apex own\n' > /tmp/lf_sc.$$
t "shared_hit: the router's own / imported locations first, then the ones LobbyFence comes with" \
	"13.113.128.68 1 1 JP 5|45.32.7.134 40.4993 -74.399 US 1794096000|" \
	"$(ra shared_hit /tmp/lf_w.$$ /tmp/lf_sc.$$ /tmp/lf_bi.$$ | tr '\n' '|')"

# share-servers: only this router's own finds, listed games, data-centre
# networks, not sent before (the export has none LobbyFence comes with); newest first
# under the size limit; form-encoded
SH="$(dirname "$AWKF")"
printf 'lobbyfence-servers 1\ngame apex My zone\n155.133.248.200 52.3 4.9 NL 1794416900\n73.1.1.1 1 1 US 1794416900\n3.120.9.77 50.1 8.6 DE 1794416000 imported\n155.133.248.201 52.3 4.9 NL 1794416950\n3.120.9.78 50.1 8.6 DE 1794410000\n3.120.9.79 95 8.6 DE 1794416000\ngame sf6 x\n98.10.20.30 1 1 US 1794416900\n3.4.5.6 40 -70 US 1794416800\ngame minecraft M\n3.4.5.9 40 -70 US 1794416995\ngame fortnite F\n3.120.9.80 50.1 8.6 DE 1794416990\n' > /tmp/lf_ex.$$
printf 'apex 155.133.248.201\n' > /tmp/lf_sent.$$
t "share_pick: own finds of listed games in data-centre networks, not sent before (a peer-to-peer game's own servers too, never its players; never Minecraft)" \
	"1794416990 fortnite 3.120.9.80|1794416900 apex 155.133.248.200|1794416800 sf6 3.4.5.6|1794410000 apex 3.120.9.78|" \
	"$(ra share_pick "$SH/server-networks.txt" "$SH/share-games.txt" /tmp/lf_sent.$$ /tmp/lf_ex.$$ | sort -rn | awk '{ print $1, $2, $3 }' | tr '\n' '|')"
ra share_pick "$SH/server-networks.txt" "$SH/share-games.txt" /tmp/lf_sent.$$ /tmp/lf_ex.$$ | sort -rn |
	ra share_text -v max=40000 -v pairs=/tmp/lf_pairs.$$ -v statf=/tmp/lf_st.$$ -v ver="LobbyFence 9" "$SH/share-games.txt" - > /tmp/lf_txt.$$
t "share_text: a servers file by game (the games' own names), counts and what was sent" \
	"lobbyfence-servers 1|# sent by LobbyFence 9 (share-servers) - game servers in data-centre networks only|game apex Apex Legends|155.133.248.200 52.3 4.9 NL 1794416900|3.120.9.78 50.1 8.6 DE 1794410000|game fortnite Fortnite|3.120.9.80 50.1 8.6 DE 1794416990|game sf6 Street Fighter 6|3.4.5.6 40 -70 US 1794416800|/4 0/fortnite 3.120.9.80 apex 155.133.248.200 sf6 3.4.5.6 apex 3.120.9.78" \
	"$(tr '\n' '|' < /tmp/lf_txt.$$)/$(cat /tmp/lf_st.$$)/$(tr '\n' ' ' < /tmp/lf_pairs.$$ | sed 's/ $//')"
ra share_pick "$SH/server-networks.txt" "$SH/share-games.txt" /tmp/lf_sent.$$ /tmp/lf_ex.$$ | sort -rn |
	ra share_text -v max=390 -v pairs=/tmp/lf_pairs.$$ -v statf=/tmp/lf_st.$$ "$SH/share-games.txt" - > /tmp/lf_txt.$$
t "share_text: too much for one answer - the newest go, the rest is counted for next time" "1 3|fortnite 3.120.9.80" \
	"$(cat /tmp/lf_st.$$)|$(cat /tmp/lf_pairs.$$)"
t "share_enc: one form field, everything but letters, digits and -_.~ encoded" "entry.1=lobbyfence-servers%201%0Agame%20apex%20A%26B%3D1%2B%C3%A9%0A" \
	"$(printf 'lobbyfence-servers 1\ngame apex A&B=1+\303\251\n' | ra share_enc -v field=entry.1)"

rm -f /tmp/lf_*.$$
[ "$FAIL" = 0 ] && echo "ALL UNIT TESTS PASSED"
exit $FAIL
