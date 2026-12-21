"""Exercise device resolution with local fixtures. No network or firewall access.
Usage: python3 tests/neigh_sources_test.py <busybox> [package-root backend]
"""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else Path(__file__).resolve().parents[1]
fw = sys.argv[3] if len(sys.argv) > 3 else 'nft'
bb = str(Path(shutil.which(sys.argv[1] if len(sys.argv) > 1 else 'busybox')).resolve())
lib, marker, _ = (root / 'files/usr/sbin/lobbyfence').read_text('utf8').partition('\ncmd="$1";')
assert marker
# Keep the whole discovery path, including the read-once cache and generation
# of the zone's device files. Never run a firewall command.
checks = r'''
fail() { echo "FAIL: $*" >&2; cat err log calls out >&2; exit 1; }
pass() { echo "PASS: $LF_FW $*"; }
log() { echo "$*" >> log; }
lf_phase() { echo "$1" > run/phase; }
ip() {
    echo "$*" >> calls
    case "$*" in
        "-4 route show default") [ -f policy ] || echo "default via 192.0.2.1 dev wan0";;
        "-4 route get 8.8.8.8") echo "8.8.8.8 via 192.0.2.1 dev wan0 table 201";;
        "-4 route show table all") echo "default via 192.0.2.1 dev wan0 table 201";;
        "-4 neigh show")
            if [ -f tryagain ]; then rm -f tryagain; return 139; fi
            [ -f bad4 ] && return 1
            cat n4;;
        "-6 neigh show")
            [ -f bad6 ] && return 139
            cat n6;;
    esac
    return 0
}
header() { echo "IP address HW type Flags HW address Mask Device" > arp; }
read_pass() {
    : > calls; : > err; : > log
    echo collecting > run/phase
    NEIGH_TAB=run/current
    rm -f "$NEIGH_TAB"
    resolve_macs "$mac" > out 2>err || fail "could not resolve"
    [ "$(cat run/phase)" = collecting ] || fail "phase not restored"
}
quiet() { [ ! -s err ] && [ ! -s log ] || fail "false error"; }
mac=02:00:00:00:01:23
mkdir -p run
header; : > n4; : > n6
read_pass; quiet
[ ! -s out ] && [ ! -s run/neigh.good ] && ! grep -q -- '-6' calls || fail "empty boot"
pass "empty startup is quiet, no IPv6 queries without kernel support"
echo "192.168.1.23 0x1 0x2 $mac * br0" >> arp
read_pass; quiet
[ "$(cat out)" = 192.168.1.23 ] && ! grep -q -- '-4 neigh' calls || fail "ARP fast path"
pass "normal ARP does not invoke the fallback"
header; touch policy
echo "192.168.1.23 0x1 0x0 00:00:00:00:00:00 * br0" >> arp
echo "192.0.2.1 0x1 0x2 $mac * wan0" >> arp
cat > n4 <<EOF
192.0.2.1 dev wan0 lladdr $mac REACHABLE
192.168.1.24 dev br0 lladdr $mac STALE
192.168.1.25 dev br0 lladdr $mac FAILED
192.168.1.26 dev br0 lladdr $mac INCOMPLETE
192.168.1.27 dev br0 INCOMPLETE
EOF
read_pass; quiet
[ "$(cat out)" = 192.168.1.24 ] && [ "$(wc -l < run/neigh.good)" -eq 1 ] || fail "local IPv4 fallback"
pass "fallback gets the current address, skips WAN, failed and incomplete rows under policy routing"
resolve_macs "$mac" > out2
cmp -s out out2 && [ "$(grep -c '^-4 neigh show' calls)" = 1 ] || fail "read twice"
pass "all zones share a single table per pass"
: > n4
echo "1800001000 $mac 192.168.1.30 Console *" > leases
touch v6
printf 'fe80::1 dev br0 lladdr %s REACHABLE\n2001:db8::30 dev br0 lladdr %s STALE\n2001:db8::2 dev wan0 lladdr %s REACHABLE\n' "$mac" "$mac" "$mac" > n6
read_pass; quiet
[ "$(tr '\n' ' ' < out)" = '192.168.1.30 2001:db8::30 ' ] && lan_neigh | grep -q '192.168.1.30 Console' || fail "DHCP and IPv6"
pass "DHCP names preserved and usable IPv6 addresses retained"
rm -f leases v6 policy
read_pass; quiet
[ -s out ] && [ -f run/neigh.empty ] && [ "$(grep -c '^-4 neigh show' calls)" = 2 ] || fail "grace"
pass "two successful empty reads retain the previous addresses for one pass"
echo "192.168.1.31 dev br0 lladdr $mac REACHABLE" > n4
read_pass; quiet
[ "$(cat out)" = 192.168.1.31 ] && [ ! -f run/neigh.empty ] || fail "return"
pass "a live address immediately replaces the cache and resets the grace period"
: > n4
read_pass; quiet
[ "$(cat out)" = 192.168.1.31 ] || fail "grace reset"
read_pass; quiet
[ ! -s out ] && [ ! -s run/neigh.good ] && [ ! -f run/neigh.empty ] || fail "expiry"
read_pass; quiet
[ ! -s out ] && [ "$(grep -c '^-4 neigh show' calls)" = 1 ] || fail "repeated empty"
pass "confirmed disconnect clears stale mappings and stops unnecessary retries"
rm -f arp
touch bad4
echo "1800001000 $mac 192.168.1.72 Console *" > leases
read_pass; quiet
[ "$(cat out)" = 192.168.1.72 ] || fail "lease fallback"
pass "a working DHCP lease is used even when neither IPv4 lookup is available"
rm -f bad4 leases
echo "192.168.1.88 dev br0 lladdr $mac REACHABLE" > n4
read_pass; quiet
[ "$(cat out)" = 192.168.1.88 ] || fail "missing ARP"
pass "an unreadable ARP file can recover via the local kernel table"
touch bad4
read_pass
[ "$(cat out)" = 192.168.1.88 ] && grep -q 'read failed (exit 1)' err && ! grep -q 'crashed' log && grep -q 'last good' log || fail "real failure"
pass "a failed command gets a retry and an actionable diagnostic without a false crash label"
rm -f bad4
touch tryagain
echo "192.168.1.89 dev br0 lladdr $mac REACHABLE" > n4
read_pass
[ "$(cat out)" = 192.168.1.89 ] && [ ! -s log ] && grep -q 'try 1' err || fail "one crash"
pass "a first read failure recovers on the second try"
touch v6 bad6
echo "192.168.1.90 dev br0 lladdr $mac REACHABLE" > n4
read_pass
[ "$(cat out)" = 192.168.1.89 ] && grep -q 'crashed twice' log && [ ! -f run/neigh.empty ] || fail "crash fallback"
pass "a real repeated reader crash cannot replace the cache with a partial table"
rm -f bad6 v6
: > log; : > err; : > calls
Z_DEV="$mac 192.168.1.50"; Z_GROUPS=""; Z_MDEV="$Z_DEV"
rm -f "$NEIGH_TAB"; zone_devices_safe game 2>err; quiet
[ "$(cat run/game.mip)" = 192.168.1.90 ] && grep -q '^192.168.1.50$' run/game.dev || fail "zone devices"
header; : > n4
for i in 1 2; do rm -f "$NEIGH_TAB"; zone_devices_safe game 2>err; quiet; done
[ ! -s run/game.mip ] && [ "$(cat run/game.dev)" = 192.168.1.50 ] || fail "zone expiry"
pass "zone files forget disconnected MAC mappings while retaining manual addresses"
'''
with tempfile.TemporaryDirectory() as w:
    work = Path(w)
    (work / 'empty').touch()
    (work / 'test.sh').write_bytes((lib + '\n' + checks).encode('utf8'))
    env = dict(os.environ, LF_FW=fw, LF_SHARE=(root / 'files/usr/share/lobbyfence').as_posix(),
               LF_FUNCTIONS='./empty', LF_RUN='./run', LF_ARP='./arp', LF_LEASES='./leases',
               LF_IF_INET6='./v6', LF_DATA_DEFAULT='./data')
    subprocess.run([bb, 'sh', 'test.sh'], cwd=w, env=env, timeout=90, check=True)
