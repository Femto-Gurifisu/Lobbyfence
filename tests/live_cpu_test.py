"""Offline live status checks. Run python3 tests/live_cpu_test.py busybox [package-root backend]."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else Path(__file__).resolve().parents[1]
bb = str(Path(shutil.which(sys.argv[1] if len(sys.argv) > 1 else "busybox")).resolve())
core, marker, _ = (root / "files/usr/sbin/lobbyfence").read_text("utf8").partition('\ncmd="$1";')
assert marker
# No real network, firewall or router access. Keep fw_now, rate calculations and
# do_live intact. Supply the same packet counts through each backend's listing.
fixture = r'''
load_config() { G_ENABLED=1; ZONES_ON=game; }
zone_load() { Z_BURST=3; }
counters_load() { COUNTERS="z_game_match 32
z_game_hit 5
z_game_opened 2"; }
fw_open_left() { echo 8; }
uptime_ms() { echo "$ms"; }
now() { echo 100; }
fw_v6() { return 0; }
IPSET=sets
NFT=nft_sample
sets() {
    echo "Name: $2"
    echo "Type: hash:ip"
    echo "Members:"
    case "$2" in
        *_now4) [ -z "$v4" ] || echo " $v4 timeout 13";;
        *_now6) [ -z "$v6" ] || echo "$v6 timeout 11";;
    esac
}
nft_sample() {
    case "$5" in
        *_now4) [ -z "$v4" ] || echo "elements = { $v4 expires 13s counter packets $sample_packets bytes 300 }";;
        *_now6) [ -z "$v6" ] || echo "elements = { $v6 expires 11s }";;
    esac
}
ipt_ct() {
    echo "$ms" >> scans
    [ -z "$v4" ] || echo "$v4 $sample_packets"
}
ct_sent() { ipt_ct; }
ipt_v6_active() { echo "2606:4700:4700::1111 5 22"; }
ms=1000; v4=""; v6=""; do_live
ms=2000; v4=8.8.8.8; sample_packets=10; do_live
ms=2500; sample_packets=12; do_live
ms=3000; sample_packets=16; do_live
ms=4500; sample_packets=20; v6=2606:4700:4700::1111; do_live
ms=7000; sample_packets=1; do_live
ms=9500; v4=""; do_live
ms=12000; v6=""; do_live
[ ! -s run/live.game.prev ] || exit 6
if [ "$LF_FW" != nft ]; then
    : > run/v6.noset
    ms=13000; do_live
fi
'''
for fw in sys.argv[3:] or ["ipt", "merlin", "ddwrt", "unifi", "nft"]:
    with tempfile.TemporaryDirectory() as tmp:
        wd = Path(tmp)
        (wd / "run").mkdir()
        (wd / "empty").touch()
        (wd / "scans").touch()
        (wd / "live.sh").write_bytes((core + fixture).encode("utf8"))
        env = dict(os.environ, LF_FW=fw, LF_FUNCTIONS="./empty", LF_RUN="./run",
                   LF_SHARE=(root / "files/usr/share/lobbyfence").as_posix())
        result = subprocess.check_output([bb, "sh", "live.sh"], cwd=wd, env=env, text=True, timeout=45)
        rows = [json.loads(l)["zones"]["game"] for l in result.splitlines()]
        assert all((z["packets"], z["blocked"], z["opened"], z["open_left"]) == (32, 5, 2, 8) for z in rows)
        assert rows[0]["active"] == rows[0]["rate"] == rows[7]["active"] == rows[7]["rate"] == {}
        v4, v6 = "8.8.8.8", "2606:4700:4700::1111"
        # (20 -> 1 packets: the firewall's own counter started over; in the connection
        # list, one of the server's connections was left out - its last rate stands in)
        assert [z["rate"][v4] for z in rows[1:6]] == [-1, -1, 6, 4, -1 if fw == "nft" else 4], rows
        assert rows[4]["active"] == {v4: 2, v6: 4} and rows[6]["rate"] == {v6: -1}, rows
        scans = (wd / "scans").read_text().splitlines()
        if fw != "nft":
            assert rows[8]["active"] == {v6: 5}
            assert scans == ["2000", "2500", "3000", "4500", "7000", "9500"], scans
        else:
            assert scans == ["9500"], scans
        assert sorted(p.name for p in (wd / "run").iterdir()) == (["live.game.prev"] if fw == "nft" else ["live.game.prev", "v6.noset"])
        print("PASS:", fw, "idle scans, packet rates, concurrent viewers, counter reset, IPv6, expiry and burst counters")
