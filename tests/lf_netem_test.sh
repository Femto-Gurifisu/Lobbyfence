#!/bin/sh
# lf-netem (DD-WRT: netem where the firmware's tc can't set it up) built for
# this machine and run in a network namespace: the message it sends the
# kernel (strace: netem's options as tc encodes them - ticks of the kernel's
# clock, loss as a share of 2^32-1), the kernel's answers in its words, the
# argument checks. This test kernel has no netem: its "No such file or
# directory" shows the request arrived; a queue kind it has (pfifo) shows one
# that is taken.
#   usage: lf_netem_test.sh <workdir>     (root; clang, lld, unshare, strace)
W="$1"; HERE="$(cd "$(dirname "$0")" && pwd)"
F=0; pass() { echo "PASS: $*"; }; fail() { echo "FAIL: $*"; F=1; }
rm -rf "$W"; mkdir -p "$W"
sh "$HERE/../ddwrt/netem/build.sh" native "$W/lf-netem" >/dev/null || { echo "FAIL: build"; exit 1; }
B="$W/lf-netem"
t() { unshare -n sh -c "$1" > "$W/out" 2>&1; echo "rc=$?" >> "$W/out"; cat "$W/out"; }

o="$(t "$B lo root 1fe: limit 1000")"
[ "$o" = "RTNETLINK answers: No such file or directory
rc=2" ] && pass "a kernel without netem: its own words, exit code 2" || fail "no netem: $o"

o="$(t "$B lo root 1fe: limit 1000 --kind pfifo; $B lo root 1fe: limit 1000 --kind pfifo")"
[ "$o" = "RTNETLINK answers: File exists
rc=2" ] && pass "a queue the kernel takes (pfifo), then the same again: File exists" || fail "pfifo: $o"

o="$(t "$B nosuch0 root 1fe:")"
[ "$o" = 'Cannot find device "nosuch0"
rc=2' ] && pass "no such device: said so" || fail "device: $o"

ok=1
for a in "lo bad 81:" "lo root 81:3" "lo root 81: delay 20" "lo root 81: loss 101%" "lo root 81: limit 0" "lo root 81: what 1" ""; do
	# shellcheck disable=SC2086
	"$B" $a >/dev/null 2>&1; [ $? = 1 ] || { ok=0; echo "  accepted: $a"; }
done
[ "$ok" = 1 ] && pass "wrong arguments: refused (exit code 1)" || fail "argument checks"

# the request itself: RTM_NEWQDISC for lo, parent 7a:4, handle 81:, kind netem,
# options latency 20 ms = 312500 ticks (/proc/net/psched 1000/64/1000000),
# limit 10000, loss 1.5 % = 64424509 of 2^32-1, jitter 5 ms = 78125 ticks
if [ "$(cat /proc/net/psched)" = "000003e8 00000040 000f4240 3b9aca00" ]; then
	unshare -n strace -f -e trace=sendto -xx -s 256 -o "$W/trace" "$B" lo 7a:4 81: limit 10000 delay 20ms 5ms loss 1.5% >/dev/null 2>&1
	l="$(grep -m 1 'sendto(' "$W/trace")"
	m="$(echo "$l" | sed -n 's/.*}, "\([^"]*\)".*/\1/p' | sed 's/\\x//g')"
	# nlmsghdr (strace reads it): 76 bytes, RTM_NEWQDISC (0x24), request + ack + create + excl;
	# tcmsg: ifindex 1, handle 0x00810000, parent 0x007a0004; TCA_KIND "netem"; TCA_OPTIONS
	case "$l" in *"nlmsg_len=76, nlmsg_type=0x24 "*"nlmsg_flags=NLM_F_REQUEST|NLM_F_ACK|0x600,"*) ;; *) m="header: $l";; esac
	want="00000000""01000000""00008100""04007a00""00000000"
	want="${want}0a000100""6e6574656d000000"
	want="${want}1c000200""b4c40400""10270000""3d0ad703""00000000""00000000""2d310100"
	[ "$m" = "$want" ] && pass "the request: netem's options as tc sends them (ticks, limit, loss share, jitter)" || fail "request: $m (want $want)"
else
	echo "SKIP: request bytes (this kernel's clock: $(cat /proc/net/psched))"
fi
# the fw filter (as "tc filter add dev lo parent 7a: protocol all prio 1 handle
# 0x1000000/0x7f000000 fw flowid 7a:4"): RTM_NEWTFILTER, handle = the mark,
# info = prio 1 / ETH_P_ALL, kind fw, classid 7a:4, mask 0x7f000000
unshare -n strace -f -e trace=sendto -xx -s 256 -o "$W/trace2" "$B" filter lo 7a: 1 0x1000000/0x7f000000 7a:4 >/dev/null 2>&1
l="$(grep -m 1 'sendto(' "$W/trace2")"
m="$(echo "$l" | sed -n 's/.*}, "\([^"]*\)".*/\1/p' | sed 's/\\x//g')"
case "$l" in *"nlmsg_len=64, nlmsg_type=0x2c "*"nlmsg_flags=NLM_F_REQUEST|NLM_F_ACK|0x600,"*) ;; *) m="header: $l";; esac
want="00000000""01000000""00000001""00007a00""00030100""07000100""66770000""14000200""08000100""04007a00""08000400""0000007f"
[ "$m" = "$want" ] && pass "the fw filter request: as tc sends it (mark, prio and protocol, class, mask)" || fail "filter request: $m (want $want)"
ok=1
for a in "filter lo 7a: 0 1/1 7a:4" "filter lo 7a: 1 0x1000000 7a:4" "filter lo 7a:1 1 1/1 7a:4" "filter lo 7a: 1 0/1 7a:4" "filter lo"; do
	# shellcheck disable=SC2086
	"$B" $a >/dev/null 2>&1; [ $? = 1 ] || { ok=0; echo "  accepted: $a"; }
done
[ "$ok" = 1 ] && pass "wrong filter arguments: refused" || fail "filter argument checks"

# the shipped ARM program is this source, built by build.sh
if sh "$HERE/../ddwrt/netem/build.sh" arm "$W/lf-netem.arm" >/dev/null 2>&1; then
	cmp -s "$W/lf-netem.arm" "$HERE/../ddwrt/bin/lf-netem" && file "$W/lf-netem.arm" | grep -q "ARM, EABI5.*statically linked" \
		&& ! llvm-objdump -d "$W/lf-netem.arm" | grep -q -E "\s(udiv|sdiv|v[a-z]+)\s" \
		&& pass "ddwrt/bin/lf-netem is this source built for ARM (no FPU, no divide instructions)" || fail "the shipped ARM build differs from the source"
else
	echo "SKIP: ARM build (no clang for ARM here)"
fi
[ "$F" = 0 ] && echo "ALL LF-NETEM TESTS PASSED" || { echo "SOME LF-NETEM TESTS FAILED"; exit 1; }
