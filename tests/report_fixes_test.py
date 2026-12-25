"""Offline regressions. Run python3 tests/report_fixes_test.py <busybox> [unpacked-root backend].
No router access. All HTTP clients, process lists and firewall operations are local stand-ins.
"""
import ipaddress
import json
import os
from pathlib import Path
import random
import shutil
import subprocess
import sys
import tempfile

REPO = Path(__file__).resolve().parents[1]
ROOT = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else REPO
FW = sys.argv[3] if len(sys.argv) > 3 else "nft"
BB = str(Path(shutil.which(sys.argv[1] if len(sys.argv) > 1 else "busybox")).resolve())
SHARE = ROOT / "files/usr/share/lobbyfence"
CORE = (ROOT / "files/usr/sbin/lobbyfence").read_text(encoding="utf-8")
AWK = (SHARE / "lobbyfence.awk").as_posix()


def check(ok, text):
    if not ok:
        raise AssertionError(text)
    print("PASS:", FW, text)


def addr_test(family):
    # Compare arbitrary host bits, nested ranges and aliases to an independent
    # network implementation. In particular, cover every legal prefix length.
    ip = ipaddress.IPv4Address if family == 4 else ipaddress.IPv6Address
    width = ip(0).max_prefixlen
    rand = random.Random(23)
    for subset in (range(1, 9), range(9, width + 1)):
        tokens = []
        for bits in subset:
            host = ip(rand.getrandbits(width))
            net = ipaddress.ip_network(f"{host}/{bits}", strict=False)
            tokens += [str(host), f"{host}/{bits}", str(net.broadcast_address),
                       str(net), str(net.network_address.exploded)]
        if family == 6:
            tokens.extend(["::ffff:192.0.2.4", "::ffff:c000:204", "::1", "ffff::"])
        rand.shuffle(tokens)
        expected = {ipaddress.ip_network(s, strict=False) for s in tokens}
        expected = {n for n in expected if not any(n != m and n.subnet_of(m) for m in expected)}
        result = subprocess.check_output([BB, "awk", "-v", "op=addrs", "-v", f"nft_family={family}", "-f", AWK],
                                         input="\n".join(tokens) + "\n", text=True)
        got = [ipaddress.ip_network(s.split()[1]) for s in result.splitlines()]
        check(len(got) == len(expected) and set(got) == expected, f"IPv{family} ranges {subset.start}–{subset.stop-1}")


# Cut off CLI dispatch only. Never start a service or contact a form.
LIB, marker, _ = CORE.partition('\ncmd="$1";')
assert marker
STUBS = r'''
G_DATA="$LF_DATA_DEFAULT"
mkdir -p "$G_DATA/zones" "$LF_RUN/state"
echo 1234abcd > "$G_DATA/reports.id"
load_config() { :; }
ensure_dirs() { :; }
config_get() { eval "$1=''"; }
log() { echo "$*" >> events; }
now() { echo 1800000000; }
share_rand() { echo 10800; }
report_system() { echo "backend $LF_FW"; }
report_zones() { :; }
report_settings() { :; }
debug_tools() { :; }
debug_open_files() { :; }
fw_diag() { :; }
fw_debug() { :; }
debug_syslog() {
    echo 'uhttpd: luci: failed login on /admin/services/lobbyfence/map for xy from 192.168.1.101'
    echo 'uhttpd: luci: accepted login on /admin/services/lobbyfence/map for NotPublic from 192.168.1.102'
}
ps() {
    echo ' 2700 NotPublic 2100 S /bin/sh /usr/sbin/lobbyfence daemon --user SecretArg'
    echo ' 2701 xy 2100 S sh /usr/sbin/lobbyfence reports _auto error'
    echo ' 2702 Private+ 2100 S /bin/lf-lagd -d 5'
    echo ' 2703 0 2100 S /bin/lighttpd -f /home/NotPublic/config'
}
ls() {
    case "$1" in
        -ln) echo '-rw------- 1 0 0 42 Dec 19 05:24 daemon.err';;
        *) echo '-rw------- 1 NotPublic PrivateGroup 42 Dec 19 05:24 daemon.err';;
    esac
}
have() { [ "$1" = "$CLIENT" ]; }
# (uclient-fetch is a script on PATH - see UCLIENT - so it needs MODE exported)
export MODE
wget() { echo wget >> calls; return 4; }
curl() {
    echo curl >> calls
    case "$MODE" in
        posted) echo "000 $(cat "$LF_RUN"/*.body | wc -c | tr -d ' ')"; return 28;;
        failed) echo "000 0"; return 7;;
        rejected) echo "503 1234"; return 0;;
        ok) echo "200 1234"; return 0;;
    esac
    return 1
}
'''


UCLIENT = r'''#!/bin/sh
# uclient-fetch's stand-in (a script: BusyBox sh allows no '-' in a function name)
echo uclient >> calls
echo "PrivateProgress" >&2
[ "$MODE" = refused ] && echo "Connection refused" >&2
# its real words when it cannot connect or resolve at all (uclient-fetch.c:
# init_request failed, exit 4) - nothing was sent
[ "$MODE" = nosend ] && echo "Failed to send request: Operation not permitted" >&2
[ "$MODE" = ok ] && exit 0
exit 4
'''


def shell(script):
    (tmp / "test.sh").write_bytes((LIB + "\n" + STUBS + "\n" + script).encode("utf-8"))
    return subprocess.check_output([BB, "sh", "test.sh"], cwd=tmp, env=env, text=True, timeout=40)


with tempfile.TemporaryDirectory() as work:
    tmp = Path(work)
    env = dict(os.environ, LF_SHARE=SHARE.as_posix(), LF_FW=FW, LF_FUNCTIONS="./empty",
               LF_RUN="./run", LF_DATA_DEFAULT="./data", LF_HOSTNAME_FILE="./empty",
               LF_LEASES="./empty", LF_DEBUG_EXTRA="", LF_REPORT_URL="http://127.0.0.1:1/unused")
    (tmp / "empty").touch()
    (tmp / "bin").mkdir()
    (tmp / "bin/uclient-fetch").write_text(UCLIENT)
    os.chmod(tmp / "bin/uclient-fetch", 0o755)
    env["PATH"] = (tmp / "bin").as_posix() + os.pathsep + env.get("PATH", "")
    if FW == "nft":
        for family in (4, 6):
            addr_test(family)
        shell(r'''
G_INTERVAL=20; G_PRIORITY=-5; G_LOG=0; ZONES_ON=game
zone_load() {
    Z_ID=game; Z_PROTO=udp; Z_MDEV="aa:bb:cc:dd:ee:01"; Z_RPORT=3074; Z_GROUPS=""
    Z_BURST=0; Z_STRICT=1; Z_MODE=enforce; Z_LAG=0; Z_HAS_REGION=1
    Z_ALLOW="185.34.107.128 185.34.106.0/23 185.34.107.0/24 185.34.108.1 2001:db8::3 2001:db8::/63"
    Z_BLOCK="185.34.107.128 192.0.2.3/24 192.0.2.4 2001:db8::1 2001:0db8::1"
}
nft_apply() { cp "$1" live; }
build_ruleset full
fw_override game
cp live first
Z_ALLOW="185.34.107.128"
fw_override game
''')
        for f in ("full", "first"):
            text = (tmp / f).read_text()
            for key, entries in (("fa4", "185.34.106.0/23, 185.34.108.1"), ("fb4", "185.34.107.128, 192.0.2.0/24"),
                                 ("fa6", "2001:db8::/63"), ("fb6", "2001:db8::1")):
                check(f"z_game_{key} {{ {entries} }}" in text, f"{f} {key} has only disjoint entries")
        check("z_game_fa4 { 185.34.107.128 }" in (tmp / "live").read_text(), "removing a subnet reveals the saved host")
    else:
        check(shell("addr_list 4 185.34.107.128 185.34.106.0/23").strip() == "185.34.106.0/23, 185.34.107.128",
              "ipset inputs unchanged")
    # a router without a zone yet has no data folder: the flash's space is there all the same, and no error text
    out = shell("""G_DATA="$PWD/etc-like/lobbyfence"; mkdir -p etc-like; ZONES=""
debug_system 2>&1 | sed -n '/^space/,$p'; echo ----; saved_files 40; echo ----; mkdir -p "$G_DATA/zones"; saved_files 40""").split("----\n")
    check(out[0].count("%") >= 3 and "No such file" not in "".join(out) and out[1] == "(nothing yet)\n" and "42 Dec" in out[2],
          "debug report before the first zone: free flash, 'nothing yet' instead of errors")
    preview = shell("do_reports preview")
    check(all(x not in preview for x in ["NotPublic", " xy ", "PrivateGroup", "SecretArg", "Private+", "192.168.1."]),
          "preview strips account names, arguments and LAN addresses")
    check(all(x in preview for x in ["2700 lobbyfence daemon", "2701 lobbyfence reports", "2702 lf-lagd",
                                      "2703 lighttpd", "for <user> from <lan", "1 0 0 42 Dec", "==== End of report"]),
          "preview keeps process roles, login outcome, numeric owners and complete sections")
    for client, mode, expected in (("uclient-fetch", "lost", 2), ("uclient-fetch", "refused", 1),
                                   ("uclient-fetch", "nosend", 1),
                                   ("curl", "posted", 2), ("curl", "failed", 1), ("curl", "rejected", 1),
                                   ("wget", "lost", 2), ("uclient-fetch", "ok", 0), ("curl", "ok", 0)):
        status = json.loads(shell(f"CLIENT={client}; MODE={mode}\n" + r'''
rm -f data/reports.last data/reports.next calls
echo 1799999900 > data/reports.next
do_reports _auto weekly > answer 2>err
echo $? > rc
do_reports status
'''))
        assert (tmp / "calls").read_text().count("\n") == 1
        assert int((tmp / "rc").read_text()) == expected, (client, mode, status)
        assert status["last_ok"] == int(expected == 0) and status["last_unconfirmed"] == int(expected == 2), status
        assert status["next"] == (1799999900 if expected == 1 else 1800604800), status
        if expected != 1:
            shell(f"CLIENT={client}; MODE=ok\ndo_reports _auto weekly")
            assert len((tmp / "calls").read_text().splitlines()) == 1
        else:
            assert (tmp / "data/reports.last").read_text().split()[3] == "1"
        check(True, f"{client} {mode} status and next scheduled attempt")
    output = shell(r'''
CLIENT=uclient-fetch; MODE=lost
echo error > run/report.due
do_reports _auto error > answer
cat data/reports.last
test ! -f run/report.due && test -s data/reports.seen || exit 1
do_reports auto off >/dev/null
do_reports _auto crash
do_reports now
echo "manual=$?"
''')
    check("1800000000 2 error 0 1800000000" in output and "unconfirmed\nmanual=2" in output
          and len((tmp / "calls").read_text().splitlines()) == 3, "problem cooldown, opt-out and explicit manual send")
    check("PrivateProgress" not in (tmp / "events").read_text() and not (tmp / "run/report.lock").exists()
          and not list((tmp / "run").glob("report.*")), "no client progress, lock or report scratch left behind")
    # the servers found, sent once a day: the same questions
    for client, mode, done in (("uclient-fetch", "lost", True), ("uclient-fetch", "refused", False), ("uclient-fetch", "nosend", False),
                               ("curl", "posted", True), ("curl", "failed", False), ("curl", "rejected", False),
                               ("wget", "lost", True), ("uclient-fetch", "ok", True), ("curl", "ok", True)):
        out = shell(f"CLIENT={client}; MODE={mode}\n" + r'''
rm -f data/share.* calls events; : > events
share_build() { # one server that is new until it counts as sent
    grep -q 45.10.0.1 data/share.sent 2>/dev/null && { : > "$1"; : > "$2"; echo "0 0"; return; }
    echo "fortnite 45.10.0.1" | tee "$2" > "$1"; echo "1 0"
}
for i in 1 2; do share_send auto; cat data/share.last; done 2>/dev/null
cat events
''')
        calls, sent = (tmp / "calls").read_text().count("\n"), "45.10.0.1" in ((tmp / "data/share.sent").read_text() if (tmp / "data/share.sent").exists() else "")
        check(calls == (1 if done else 2) and sent == done and ("sent 1 new game server(s)" in out) == done and ("trying again" in out) == (not done)
              and ("its answer got lost" in out) == (mode in ("lost", "posted")) and "PrivateProgress" not in out,
              f"servers: {client} {mode}: " + ("sent once" if done else "tried again later"))
