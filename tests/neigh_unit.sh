#!/bin/sh
# Reading the router's neighbour table (where the zones' devices are) when a
# program crashes while doing it - DD-WRT r66951's learning loop hit
# "Segmentation fault" there now and then: read again once, else the last
# good table stands in (the devices keep their addresses, their filter stays
# on); and no IPv6 questions to a kernel without IPv6.
#   usage: neigh_unit.sh <workdir> [shell]
W="$1"; SH="${2:-sh}"; HERE="$(cd "$(dirname "$0")" && pwd)"
F=0; pass() { echo "PASS: $*"; }; fail() { echo "FAIL: $*"; F=1; }
rm -rf "$W"; mkdir -p "$W/run" "$W/bin"
# a stand-in for a reader that crashes (a flag file per try)
cat > "$W/bin/crashy" <<EOT
#!/bin/sh
n=\$(cat "$W/tries" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > "$W/tries"
[ -f "$W/crash.\$n" ] && kill -SEGV \$\$
cat "$W/table"
EOT
cat > "$W/bin/ip" <<EOT
#!/bin/sh
echo "ip \$*" >> "$W/ip.log"
# (UniFi OS: no default route in the main table - policy routing, its own tables)
if [ -f "$W/unifi" ]; then
	case "\$*" in
		"-4 route get 8.8.8.8") echo "8.8.8.8 via 192.168.1.1 dev eth4 table 201 src 192.168.1.147 uid 0";;
		"-4 route show table all") echo "default via 192.168.1.1 dev eth4 table 201 proto static metric 1"; echo "192.168.0.0/24 dev br0 proto kernel scope link src 192.168.0.1";;
	esac
fi
EOT
chmod +x "$W/bin/"*
cat > "$W/t.sh" <<EOT
PATH="$W/bin:\$PATH"; LF_RUN="$W/run"; LF_ARP="$W/arp"; LF_LEASES="$W/none"; LF_IF_INET6="$W/if_inet6"
log() { echo "\$*" >> "$W/log"; }
lf_phase() { echo "\$1" >> "$W/phases"; }
$(sed -n '/^v6_kernel() {/p; /^CRASH_WORDS=/p; /^wan_devs() {/,/^}/p; /^ip_neigh() {/,/^}/p; /^lan_neigh() {/,/^}/p; /^neigh_table_file() {/,/^}/p; /^zone_devices_safe() {/,/^}/p' "$HERE/../files/usr/sbin/lobbyfence")
# (a zone's devices found: a stand-in that crashes on the tries flagged)
zone_devices() {
	n=\$(cat "$W/tries" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > "$W/tries"
	echo "192.168.1.\$n" > "\$LF_RUN/\$1.dev"; echo "aa:bb:cc:dd:ee:01" > "\$LF_RUN/\$1.macs"; echo "192.168.1.\$n" > "\$LF_RUN/\$1.mip"
	[ -f "$W/crash.\$n" ] && { sh -c 'kill -SEGV \$\$'; echo "crashed: awk (signal 11)" >&2; }
	echo "a default route note" >&2
}
case "\$1" in
	file) neigh_table() { crashy; }; neigh_table_file "$W/out";;
	lan) lan_neigh;;
	devs) zone_devices_safe fortnite;;
esac
EOT
printf 'aa:bb:cc:dd:ee:01 192.168.1.50\n' > "$W/table"
run() { rm -f "$W/tries" "$W/out"; : > "$W/log"; $SH "$W/t.sh" file 2> "$W/err"; }

run
[ "$(cat "$W/out")" = "aa:bb:cc:dd:ee:01 192.168.1.50" ] && [ "$(cat "$W/tries")" = 1 ] && cmp -s "$W/out" "$W/run/neigh.good" \
	&& pass "read once, kept as the last good table" || fail "normal: $(cat "$W/out") tries=$(cat "$W/tries")"
touch "$W/crash.1"; run; rm -f "$W/crash.1"
[ "$(cat "$W/out")" = "aa:bb:cc:dd:ee:01 192.168.1.50" ] && [ "$(cat "$W/tries")" = 2 ] && grep -q "neighbour table: .*(try 1)" "$W/err" && [ ! -s "$W/log" ] \
	&& pass "a crash: read again, the second read stands" || fail "one crash: out=$(cat "$W/out") tries=$(cat "$W/tries") err=$(cat "$W/err")"
printf 'aa:bb:cc:dd:ee:01 192.168.1.77\n' > "$W/table"; touch "$W/crash.1" "$W/crash.2"; run; rm -f "$W/crash.1" "$W/crash.2"
[ "$(cat "$W/out")" = "aa:bb:cc:dd:ee:01 192.168.1.50" ] && grep -q "crashed twice - the last good one stands in" "$W/log" \
	&& pass "two crashes: the last good table stands in (the device keeps its address)" || fail "two crashes: out=$(cat "$W/out") log=$(cat "$W/log")"
: > "$W/table"; run
[ "$(cat "$W/out")" = "aa:bb:cc:dd:ee:01 192.168.1.50" ] && [ "$(cat "$W/tries")" = 2 ] && [ ! -s "$W/err" ] && [ ! -s "$W/log" ] \
	&& pass "first clean empty pass: read again and keep the previous table quietly" || fail "empty: out=$(cat "$W/out") tries=$(cat "$W/tries")"
run
[ ! -s "$W/out" ] && [ ! -s "$W/run/neigh.good" ] && [ ! -f "$W/run/neigh.empty" ] && [ ! -s "$W/err" ] && [ ! -s "$W/log" ] \
	&& pass "second clean empty pass: stale addresses retired without a crash report" || fail "old addresses remained after disconnect"
printf 'aa:bb:cc:dd:ee:01 192.168.1.81\n' > "$W/table"; run
cmp -s "$W/table" "$W/out" && cmp -s "$W/table" "$W/run/neigh.good" && [ "$(cat "$W/tries")" = 1 ] \
	&& pass "the returning device takes its new address immediately" || fail "new address after disconnect"
grep -q "reading the router's neighbour table (try 2)" "$W/phases" \
	&& pass "the steps are named (a crash is pinned to them in the debug report)" || fail "phases: $(cat "$W/phases")"

# a zone's devices: a crash while finding them - found again; crashing twice,
# the last pass's addresses stand (and "default" on the error output is no crash)
dev() { rm -f "$W/tries"; : > "$W/log"; $SH "$W/t.sh" devs 2> "$W/err"; }
dev
[ "$(cat "$W/run/fortnite.dev")" = "192.168.1.1" ] && [ "$(cat "$W/tries")" = 1 ] && grep -q "a default route note" "$W/err" \
	&& pass "a zone's devices: found once, the error output passed on" || fail "devs: $(cat "$W/run/fortnite.dev") tries=$(cat "$W/tries")"
touch "$W/crash.1"; dev; rm -f "$W/crash.1"
[ "$(cat "$W/run/fortnite.dev")" = "192.168.1.2" ] && [ "$(cat "$W/tries")" = 2 ] && grep -q "finding fortnite's devices: .*Segmentation fault.* (try 1)" "$W/err" && grep -q "^crashed: awk (signal 11)$" "$W/err" \
	&& pass "a crash finding a zone's devices: found again, the program that crashed named" || fail "devs crash once: $(cat "$W/run/fortnite.dev") err=$(cat "$W/err")"
touch "$W/crash.1" "$W/crash.2"; dev; rm -f "$W/crash.1" "$W/crash.2"
[ "$(cat "$W/run/fortnite.dev")" = "192.168.1.2" ] && [ "$(cat "$W/run/fortnite.mip")" = "192.168.1.2" ] && [ "$(cat "$W/run/fortnite.macs")" = "aa:bb:cc:dd:ee:01" ] \
	&& grep -q "finding zone fortnite's devices crashed twice - the last pass's addresses stand in" "$W/log" && ! ls "$W/run" | grep -q "devs\." \
	&& pass "crashing twice: the last pass's addresses stand in, nothing left behind" || fail "devs crash twice: $(cat "$W/run/fortnite.dev") $(ls "$W/run") log=$(cat "$W/log")"

# no IPv6 in the kernel: "ip -6" is not asked; with it, it is
printf 'IP address HW type Flags HW address Mask Device\n192.168.1.50 0x1 0x2 aa:bb:cc:dd:ee:01 * br0\n' > "$W/arp"
: > "$W/ip.log"; o="$($SH "$W/t.sh" lan)"
[ "$o" = "ip aa:bb:cc:dd:ee:01 192.168.1.50" ] && ! grep -q -- "-6" "$W/ip.log" && pass "no IPv6 in the kernel: ip -6 not asked" || fail "no v6: $o / $(cat "$W/ip.log")"
touch "$W/if_inet6"; : > "$W/ip.log"; $SH "$W/t.sh" lan >/dev/null
grep -q "ip -6 neigh show" "$W/ip.log" && grep -q "ip -6 route show default" "$W/ip.log" && pass "IPv6 in the kernel: its neighbours read too" || fail "v6: $(cat "$W/ip.log")"
# UniFi OS: the internet side's neighbours (the upstream router, other devices
# on that network) are not offered as devices - its default routes are in tables
# of their own, none in the main one
rm -f "$W/if_inet6"; touch "$W/unifi"
printf 'IP address HW type Flags HW address Mask Device\n192.168.0.90 0x1 0x2 00:e4:21:aa:bb:01 * br0\n192.168.1.1 0x1 0x2 94:83:c4:aa:bb:02 * eth4\n192.168.1.174 0x1 0x2 72:aa:bb:cc:dd:03 * eth4\n' > "$W/arp"
o="$($SH "$W/t.sh" lan)"
[ "$o" = "ip 00:e4:21:aa:bb:01 192.168.0.90" ] && pass "UniFi OS (no default route in the main table): the internet side's neighbours left out" || fail "unifi wan: $o"
rm -f "$W/unifi"
# OpenWrt / GL.iNet: LuCI's own list, mixed in by the map page, also has the router's network cards and
# its neighbours on the internet side: their MACs go along, for the page to leave them out
cat > "$W/bin/ip" <<'EOT'
#!/bin/sh
case "$*" in
	"-4 route show default") echo "default via 198.51.100.1 dev eth1 proto static src 198.51.100.7 metric 10";;
	"-4 neigh show") echo "198.51.100.1 dev eth1 lladdr 00:1c:73:aa:bb:99 REACHABLE"; echo "192.168.8.119 dev br-lan lladdr 30:c5:99:aa:bb:01 REACHABLE"; echo "198.51.100.9 dev eth1  FAILED";;
esac
EOT
printf 'IP address HW type Flags HW address Mask Device\n192.168.8.119 0x1 0x2 30:c5:99:aa:bb:01 * br-lan\n198.51.100.1 0x1 0x2 00:1c:73:aa:bb:99 * eth1\n198.51.100.2 0x1 0x2 00:1c:73:aa:bb:98 * eth1\n' > "$W/arp"
mkdir -p "$W/luci" "$W/net/lo" "$W/net/br-lan" "$W/net/eth1"
echo 00:00:00:00:00:00 > "$W/net/lo/address"; echo 94:83:c4:aa:bb:b9 > "$W/net/br-lan/address"; echo 94:83:C4:AA:BB:B7 > "$W/net/eth1/address"
cat >> "$W/t.sh" <<EOT
lfawk() { local op="\$1"; shift; awk -v op="\$op" -f "$HERE/../files/usr/share/lobbyfence/lobbyfence.awk" "\$@"; }
$(sed -n '/^not_lan() {/,/^}/p; /^do_devices() {/,/^}/p' "$HERE/../files/usr/sbin/lobbyfence")
[ "\$1" != devices ] || do_devices
EOT
o="$(LF_LUCI="$W/luci" LF_NETDEVS="$W/net" $SH "$W/t.sh" devices)"
[ "$o" = '[{"mac":"30:c5:99:aa:bb:01","name":"","ipv4":["192.168.8.119"],"ipv6":[],"notlan":["94:83:c4:aa:bb:b9","94:83:c4:aa:bb:b7","00:1c:73:aa:bb:99","00:1c:73:aa:bb:98"]}]' ] \
	&& pass "the device list: the LAN's devices, and the MACs of the router and of its internet side to leave out" || fail "devices: $o"
o="$(LF_LUCI="$W/none" LF_NETDEVS="$W/net" $SH "$W/t.sh" devices)"
[ "$o" = '[{"mac":"30:c5:99:aa:bb:01","name":"","ipv4":["192.168.8.119"],"ipv6":[]}]' ] && pass "...only where there is LuCI" || fail "devices without LuCI: $o"
[ "$F" = 0 ] && echo "ALL NEIGHBOUR TABLE TESTS PASSED" || { echo "SOME NEIGHBOUR TABLE TESTS FAILED"; exit 1; }
