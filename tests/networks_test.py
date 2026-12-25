#!/usr/bin/env python3
"""The data centres' networks (files/usr/share/lobbyfence/networks.txt) and tools/make-networks.py.

The list: well-formed, no address in two of its networks, nothing private or smaller than a /24, and it
agrees with where the servers LobbyFence comes with were located. The tool: on a small made-up set of
lists - a region goes by its known servers, a network whose servers are elsewhere goes by them or is left out.
"""
import ipaddress, json, math, re, shutil, subprocess, sys, tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SHARE = REPO / "files/usr/share/lobbyfence"
fails = 0


def check(name, ok, info=""):
    global fails
    print(("PASS: " if ok else "FAIL: ") + name + ("" if ok else f" - {info}"))
    fails += not ok


def km(a, b):
    p = math.radians
    x = math.sin(p(b[0] - a[0]) / 2) ** 2 + math.cos(p(a[0])) * math.cos(p(b[0])) * math.sin(p(b[1] - a[1]) / 2) ** 2
    return 12742 * math.asin(math.sqrt(x))


def read(path):
    """-> {place: (lat, lon, cc)}, [(network, place)], problems"""
    places, nets, bad, head = {}, [], [], False
    for l in path.read_text().splitlines():
        if not l or l[0] == "#":
            continue
        if not head:
            head = True
            if l != "lobbyfence-networks 1":
                bad.append("no header line")
            continue
        m = re.fullmatch(r"@([0-9]+) (-?[0-9.]+) (-?[0-9.]+) ([A-Z]{2})", l)
        if m:
            places[m[1]] = (float(m[2]), float(m[3]), m[4])
            continue
        if not re.fullmatch(r"[0-9]+\.[0-9]+( [0-9]+/[0-9]+:[0-9]+)+", l):
            bad.append(l[:60])
            continue
        two, *rest = l.split(" ")
        for r in rest:
            c, ln, no = re.split("[/:]", r)
            try:
                nets.append((ipaddress.ip_network(f"{two}.{c}.0/{ln}"), no))
            except ValueError as e:
                bad.append(f"{two} {r}: {e}")
    return places, nets, bad


places, nets, bad = read(SHARE / "networks.txt")
check(f"the list: {len(nets)} networks at {len(places)} places, every line well-formed", not bad and len(nets) > 3000 and len(places) > 100, bad[:3])
check("every place is one, and used", all(abs(a) <= 90 and abs(b) <= 180 for a, b, _ in places.values()) and {n for _, n in nets} == set(places),
      {n for _, n in nets} ^ set(places))
check("each network is between a /16 and a /24, and public", all(16 <= n.prefixlen <= 24 and n.is_global for n, _ in nets), [str(n) for n, _ in nets if not (16 <= n.prefixlen <= 24 and n.is_global)][:5])
s = sorted((int(n.network_address), int(n.broadcast_address)) for n, _ in nets)
check("no address is in two of them", all(a[1] < b[0] for a, b in zip(s, s[1:])), next((str(ipaddress.ip_address(b[0])) for a, b in zip(s, s[1:]) if a[1] >= b[0]), ""))
check("small enough for a router (its lines are read when a new server shows up)", (SHARE / "networks.txt").stat().st_size < 120000, (SHARE / "networks.txt").stat().st_size)
cell = {}
for n, no in nets:
    for k in range(int(n.network_address) >> 8, (int(n.broadcast_address) >> 8) + 1):
        cell[k] = no
known = [l.split() for l in (SHARE / "servers.txt").read_text().splitlines() if re.match(r"[0-9]+\.", l)]
hit = [(f, places[cell[int(ipaddress.ip_address(f[0])) >> 8]]) for f in known if int(ipaddress.ip_address(f[0])) >> 8 in cell]
far = [f[0] for f, p in hit if km((float(f[1]), float(f[2])), p) > 100]
check(f"{100 * len(hit) // len(known)} % of the servers LobbyFence comes with are in one of them", len(hit) > 0.95 * len(known), len(hit))
check("...every one of those within 100 km of where it was located", not far, far[:5])

# ---------------------------------------------------------------- the tool
tmp = Path(tempfile.mkdtemp())
try:
    (tmp / "tools").mkdir(); (tmp / "files/usr/share/lobbyfence").mkdir(parents=True)
    shutil.copy(REPO / "tools/make-networks.py", tmp / "tools")
    (tmp / "files/usr/share/lobbyfence/servers.txt").write_text("lobbyfence-servers 1\ngame cod Call of Duty\n"
        "3.0.1.1 50.11 8.68 DE 1\n3.0.2.1 50.11 8.68 DE 1\n"            # Frankfurt: the region's servers
        + "".join(f"3.1.{i}.1 50.11 8.68 DE 1\n" for i in range(60))
        + "3.2.0.1 1.29 103.85 SG 1\n3.2.0.2 1.29 103.85 SG 1\n"         # a network of the region whose servers are all in Singapore
        "3.3.0.1 1.29 103.85 SG 1\n3.3.0.2 50.11 8.68 DE 1\n")           # one whose servers are at both: left out
    (tmp / "aws.json").write_text(json.dumps({"prefixes": [
        dict(ip_prefix=p, region="eu-central-1", service=s, network_border_group=g) for p, s, g in [
            ("3.0.0.0/16", "EC2", "eu-central-1"), ("3.1.0.0/16", "EC2", "eu-central-1"), ("3.2.0.0/24", "EC2", "eu-central-1"), ("3.3.0.0/24", "EC2", "eu-central-1"),
            ("3.0.4.0/24", "EC2", "eu-central-1-waw-1"),                 # a Local Zone inside a network of the region
            ("3.0.9.0/25", "EC2", "ap-northeast-3"),                    # smaller than a /24
            ("99.77.0.0/16", "S3", "eu-central-1"), ("5.5.0.0/16", "EC2", "xx-nowhere-1")]]}))
    (tmp / "all.csv").write_text("cloud_provider,cidr_block,ip_address,ip_address_mask,ip_address_cnt,region\n"
        "Google Cloud,34.128.0.0/15,,,,europe-west8\nGoogle Cloud,2600::/28,,,,europe-west8\nGoogle Cloud,34.200.0.0/20,,,,europe-west8\nGoogle Cloud,34.200.0.0/20,,,,europe-west9\n"
        "Azure,20.1.0.0/22,,,,switzerlandn\nAzure,20.2.0.0/23,,,,switzerlandn\nAzure,20.3.0.0/20,,,,No region\nCloudFlare,104.16.0.0/16,,,,switzerlandn\n")
    r = subprocess.run([sys.executable, str(tmp / "tools/make-networks.py"), "--aws", str(tmp / "aws.json"), "--clouds", str(tmp / "all.csv")], capture_output=True, text=True)
    p, n, b = read(tmp / "files/usr/share/lobbyfence/networks.txt")
    at = {str(k): p[v] for k, v in n}

    def where(ip):
        return next((v for k, v in at.items() if ipaddress.ip_address(ip) in ipaddress.ip_network(k)), None)
    DE, SG, PL, MI, ZH = (50.11, 8.68, "DE"), (1.29, 103.85, "SG"), (52.23, 21.01, "PL"), (45.46, 9.19, "IT"), (47.37, 8.54, "CH")
    check("the tool: a region is where its known servers were located", r.returncode == 0 and not b and where("3.0.200.1") == DE and where("3.1.99.1") == DE, r.stderr[-300:] or at)
    check("...a smaller network of another place inside one of its (a Local Zone) is its own", where("3.0.4.77") == PL and where("3.0.5.1") == DE and where("3.0.3.1") == DE, at)
    check("...a network whose servers are elsewhere goes by them; at two places: left out", where("3.2.0.9") == SG and where("3.3.0.9") is None, at)
    check("...a region without a known server: its city; a bigger network is split at /16", where("34.129.1.1") == MI and where("34.128.1.1") == MI and where("20.1.1.1") == ZH and "34.128.0.0/16" in at, at)
    out = [i for i in ("5.5.0.1", "34.200.0.1", "20.2.0.1", "20.3.0.1", "99.77.0.1", "104.16.0.1") if where(i)]
    check("...left out: unknown regions, a network listed under two, too small ones, other services", not out and len(p) == 6, (out, at))
finally:
    shutil.rmtree(tmp)
print("ALL NETWORKS TESTS PASSED" if not fails else f"{fails} FAILED")
sys.exit(1 if fails else 0)
