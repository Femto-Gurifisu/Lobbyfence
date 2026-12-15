#!/bin/sh
# lf-lagd against the real kernel queue (NFQUEUE), with traffic like a game's:
# a packet every 16 ms. Every delay - small ones too - is added in full, on
# average and per packet (1.4.9-test27's lf-lagd read the clock before
# waiting for packets, so with a steady stream +10 ms added nothing and
# +20 ms only some). Also: jitter spreads around the delay, loss drops its
# share, a stop lets every waiting packet go, and the usage message.
# Needs root (network namespaces), iptables with NFQUEUE, clang + lld.
#   usage: lagd_timing_test.sh <workdir> [lf-lagd binary]   (LF_TEST_BUSYBOX: a BusyBox for ip, when there is no ip)
W="$1"; HERE="$(cd "$(dirname "$0")" && pwd)"
FAILS=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAILS=$((FAILS + 1)); }
rm -rf "$W"; mkdir -p "$W"
LAGD="${2:-$W/lf-lagd}"
[ -n "${2:-}" ] || sh "$HERE/../asuswrt-merlin/lagd/build.sh" native "$LAGD" >/dev/null || { echo "FAIL: build"; exit 1; }

# (the ip command: the system's, or BusyBox's - LF_TEST_BUSYBOX)
if command -v ip >/dev/null 2>&1; then IP=ip; else IP="${LF_TEST_BUSYBOX:-busybox} ip"; fi
unshare -n sleep 600 & C=$!
unshare -n sleep 600 & S=$!
sleep 0.3
inc() { nsenter -t $C -n "$@"; }
ins() { nsenter -t $S -n "$@"; }
LPID=""; SRV=""
trap 'kill $LPID $SRV $C $S 2>/dev/null' EXIT INT TERM
# (its other end is veth0: BusyBox's ip can't name it)
ins $IP link add vs type veth
ins $IP link set veth0 netns $C
inc $IP link set lo up; ins $IP link set lo up
inc $IP addr add 10.77.0.1/24 dev veth0; inc $IP link set veth0 up
ins $IP addr add 10.77.0.2/24 dev vs; ins $IP link set vs up
nsenter -t $S -n python3 "$HERE/udp.py" serve 3074 & SRV=$!; sleep 0.3
ins iptables -t mangle -A INPUT -p udp --dport 3074 -j NFQUEUE --queue-num 7401 --queue-bypass || { echo "FAIL: no NFQUEUE here"; exit 1; }

# a packet every 16 ms (or the given seconds) for 3 s; prints "median p10 p90 lost" in ms
cat > "$W/stream.py" <<'EOF'
import socket, struct, sys, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.setblocking(False)
dst = ("10.77.0.2", 3074); sent = {}; rtts = []
gap = float(sys.argv[1]) if len(sys.argv) > 1 else 0.016
t0 = time.monotonic(); n = 0; nxt = t0
while time.monotonic() - t0 < 3.0 or (sent and time.monotonic() - t0 < 6.0):
    now = time.monotonic()
    if now >= nxt and now - t0 < 3.0:
        s.sendto(struct.pack("!I", n), dst); sent[n] = now; n += 1; nxt += gap
    try:
        while True:
            d, _ = s.recvfrom(64); k = struct.unpack("!I", d[:4])[0]
            if k in sent: rtts.append((time.monotonic() - sent.pop(k)) * 1000)
    except BlockingIOError:
        pass
    time.sleep(0.0005)
rtts.sort()
q = lambda f: rtts[min(len(rtts) - 1, int(f * len(rtts)))] if rtts else -1
print("%.1f %.1f %.1f %d %d" % (q(0.5), q(0.1), q(0.9), len(sent), n))
EOF
stream() { inc python3 "$W/stream.py" "$@"; }
# (stopped by its pid - not by name: a name would match this script too)
lagd() { nsenter -t $S -n "$LAGD" -q 7401 "$@" 2>"$W/lagd.err" & LPID=$!; sleep 0.4; }   # (nsenter becomes lf-lagd: $! is its pid)
stop() { [ -n "$LPID" ] && kill "$LPID" 2>/dev/null; wait "$LPID" 2>/dev/null; LPID=""; sleep 0.2; }

lagd -d 0; base="$(stream)"; stop
b="${base%% *}"
echo "  base (no delay): $base"
for d in 5 10 15 20 40; do
	lagd -d "$d"; r="$(stream)"; stop
	m="${r%% *}"; p10="$(echo "$r" | cut -d' ' -f2)"
	echo "  -d $d: median p10 p90 lost sent = $r"
	awk -v m="$m" -v p="$p10" -v b="$b" -v d="$d" 'BEGIN { exit !(m - b >= d - 1 && m - b <= d + 4 && p - b >= d - 1.5) }' \
		&& pass "+$d ms with a packet every 16 ms: every packet held about $d ms (median +$(awk -v m="$m" -v b="$b" 'BEGIN { printf "%.1f", m - b }'))" \
		|| fail "+$d ms: base $b, got $r"
done
# the next packet due 16.1 ms after the one before was let go: waiting in whole
# milliseconds (1.4.9-test45 and older) rounded that up to 17 - every packet
# 0.9 ms late; to the microsecond it is on time
lagd -d 20; r="$(stream 0.0161)"; stop
m="${r%% *}"
awk -v m="$m" -v b="$b" 'BEGIN { exit !(m - b >= 19.6 && m - b <= 20.5) }' \
	&& pass "+20 ms with a packet every 16.1 ms: held to the microsecond, not rounded up to whole milliseconds (median +$(awk -v m="$m" -v b="$b" 'BEGIN { printf "%.1f", m - b }'))" \
	|| fail "+20 ms, a packet every 16.1 ms: base $b, got $r"
# half milliseconds ("both ways" gives each way half of an odd delay)
lagd -d 7.5; r="$(stream)"; stop
m="${r%% *}"
awk -v m="$m" -v b="$b" 'BEGIN { exit !(m - b >= 7.1 && m - b <= 8.1) }' && grep -q "delay 7.5 ms, jitter 0 ms" "$W/lagd.err" \
	&& pass "+7.5 ms: half milliseconds taken (median +$(awk -v m="$m" -v b="$b" 'BEGIN { printf "%.1f", m - b }'))" \
	|| fail "+7.5 ms: base $b, got $r ($(cat "$W/lagd.err"))"
lagd -d 30 -j 10; r="$(stream)"; stop
p10="$(echo "$r" | cut -d' ' -f2)"; p90="$(echo "$r" | cut -d' ' -f3)"; m="${r%% *}"
awk -v m="$m" -v lo="$p10" -v hi="$p90" -v b="$b" 'BEGIN { exit !(m - b >= 27 && m - b <= 34 && hi - lo >= 8) }' \
	&& pass "jitter: 30 ± 10 ms spreads around 30 ($r)" || fail "jitter: base $b, got $r"
lagd -d 10 -l 50; r="$(stream)"; stop
lost="$(echo "$r" | cut -d' ' -f4)"; sent="$(echo "$r" | cut -d' ' -f5)"
awk -v l="$lost" -v s="$sent" 'BEGIN { exit !(l > 0.35 * s && l < 0.65 * s) }' && pass "loss: about half dropped at 50 % ($lost of $sent)" || fail "loss: $r"
grep -q "^lf-lagd: queue 7401: delay 10 ms, jitter 0 ms, loss 50.0000 %$" "$W/lagd.err" && pass "start message: queue, delay, jitter, loss" || fail "message: $(cat "$W/lagd.err")"
# stopped while packets wait: they are let go, not dropped
lagd -d 2000
inc python3 -c 'import socket; s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(3); s.sendto(b"x", ("10.77.0.2", 3074)); print(s.recvfrom(8)[0].decode())' > "$W/late.out" 2>&1 &
sleep 0.5; stop; wait $! 2>/dev/null
[ "$(cat "$W/late.out")" = x ] && pass "stopped (SIGTERM): the packet still waiting is let through" || fail "stop: $(cat "$W/late.out")"
"$LAGD" -q 1 -d 6000 2>"$W/u.err"; rc=$?
[ "$rc" = 2 ] && grep -q "^usage: lf-lagd -q" "$W/u.err" && pass "a delay over 5000 ms: usage, exit 2" || fail "usage: rc=$rc $(cat "$W/u.err")"

[ "$FAILS" = 0 ] && echo "ALL LF-LAGD TIMING TESTS PASSED" || { echo "$FAILS FAILED"; exit 1; }
