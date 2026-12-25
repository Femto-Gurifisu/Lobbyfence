#!/usr/bin/env python3
"""The big data centres' networks and where they are -> files/usr/share/lobbyfence/networks.txt

A game server LobbyFence has never seen is looked up first; that takes a pass (2-3 seconds), and
a strict zone blocks it until then. The clouds most game servers run in publish which of their
networks are in which city - 98 % of the servers LobbyFence comes with (servers.txt) are in one of
them - so a router can tell where a new server is from its first packet.

  python3 tools/make-networks.py --aws ip-ranges.json --clouds all.csv [--out FILE]

  --aws     Amazon's own list, https://ip-ranges.amazonaws.com/ip-ranges.json
  --clouds  Google Cloud's, Microsoft Azure's and Vultr's as one table (cloud_provider,cidr_block,
            ...,region), e.g. data/providers/all.csv of github.com/tobilg/public-cloud-provider-ip-ranges
            (it collects Google's cloud.json, Microsoft's Service Tags and Vultr's geofeed)

Where a region is: at the place its servers in servers.txt were located at - or, when there is
none, at the city below. A network whose known servers are somewhere else than its region says
goes by them when they agree, and is left out when they don't: then its servers are looked up as before.
"""
import argparse, collections, csv, ipaddress, json, math, re, sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
DATA = REPO / "files/usr/share/lobbyfence"
# networks smaller than this are left out: hardly any game server is in one, and there are thousands
SMALLEST = {"AWS": 24, "Google": 24, "Vultr": 24, "Azure": 22}
FAR = 100          # km: "somewhere else"

CITY = {
    "Atlanta": (33.75, -84.39, "US"), "Auckland": (-36.85, 174.76, "NZ"), "Bangalore": (12.97, 77.59, "IN"),
    "Bangkok": (13.75, 100.5, "TH"), "Berlin": (52.52, 13.4, "DE"), "Bogota": (4.71, -74.07, "CO"), "Boston": (42.36, -71.06, "US"),
    "Brussels": (50.85, 4.35, "BE"), "Buenos Aires": (-34.6, -58.38, "AR"), "Busan": (35.18, 129.08, "KR"),
    "Calgary": (51.05, -114.07, "CA"), "Canberra": (-35.28, 149.13, "AU"), "Cape Town": (-33.93, 18.42, "ZA"),
    "Cardiff": (51.48, -3.18, "GB"), "Chennai": (13.08, 80.27, "IN"), "Chicago": (41.88, -87.63, "US"),
    "Columbus": (39.96, -83.0, "US"), "Copenhagen": (55.68, 12.57, "DK"), "Delhi": (28.61, 77.21, "IN"), "Denver": (39.74, -104.99, "US"),
    "Doha": (25.29, 51.53, "QA"), "Dubai": (25.27, 55.3, "AE"), "Geneva": (46.2, 6.14, "CH"), "Abu Dhabi": (24.45, 54.38, "AE"),
    "Hamburg": (53.55, 9.99, "DE"), "Hanoi": (21.03, 105.85, "VN"), "Helsinki": (60.17, 24.94, "FI"), "Honolulu": (21.31, -157.86, "US"),
    "Houston": (29.76, -95.37, "US"), "Hyderabad": (17.39, 78.49, "IN"), "Istanbul": (41.01, 28.98, "TR"), "Jakarta": (-6.21, 106.85, "ID"),
    "Kansas City": (39.1, -94.58, "US"), "Kolkata": (22.57, 88.36, "IN"), "Kuala Lumpur": (3.14, 101.69, "MY"), "Las Vegas": (36.17, -115.14, "US"),
    "Lima": (-12.05, -77.04, "PE"), "Los Angeles": (34.05, -118.24, "US"), "Madrid": (40.42, -3.7, "ES"), "Manchester": (53.48, -2.24, "GB"),
    "Manila": (14.6, 120.98, "PH"), "Marseille": (43.3, 5.37, "FR"), "Melbourne": (-37.81, 144.96, "AU"), "Mexico City": (19.43, -99.13, "MX"),
    "Miami": (25.76, -80.19, "US"), "Milan": (45.46, 9.19, "IT"), "Minneapolis": (44.98, -93.27, "US"), "Montreal": (45.5, -73.57, "CA"),
    "Mumbai": (19.08, 72.88, "IN"), "Muscat": (23.59, 58.41, "OM"), "New York": (40.71, -74.01, "US"), "Osaka": (34.69, 135.5, "JP"),
    "Oslo": (59.91, 10.75, "NO"), "Paris": (48.86, 2.35, "FR"), "Perth": (-31.95, 115.86, "AU"), "Philadelphia": (39.95, -75.17, "US"),
    "Phoenix": (33.45, -112.07, "US"), "Portland": (45.52, -122.68, "US"), "Pune": (18.52, 73.86, "IN"), "Quebec": (46.81, -71.21, "CA"),
    "Queretaro": (20.59, -100.39, "MX"), "Rio de Janeiro": (-22.91, -43.17, "BR"), "Santiago": (-33.45, -70.67, "CL"), "Seattle": (47.61, -122.33, "US"),
    "Singapore": (1.29, 103.85, "SG"), "Stavanger": (58.97, 5.73, "NO"), "Stockholm": (59.33, 18.07, "SE"), "Taipei": (25.03, 121.56, "TW"),
    "Tel Aviv": (32.08, 34.78, "IL"), "Toronto": (43.65, -79.38, "CA"), "Turin": (45.07, 7.69, "IT"), "Vienna": (48.21, 16.37, "AT"),
    "Warsaw": (52.23, 21.01, "PL"), "Zurich": (47.37, 8.54, "CH"), "Athens": (37.98, 23.73, "GR"),
}
# regions without a server in servers.txt (Amazon's Local Zones by their airport: below)
REGION = {
    "Google": {"asia-northeast2": "Osaka", "asia-south2": "Delhi", "asia-southeast2": "Jakarta", "asia-southeast3": "Bangkok", "europe-southwest1": "Madrid",
               "europe-west10": "Berlin", "europe-west12": "Turin", "europe-west8": "Milan", "europe-west9": "Paris", "me-west1": "Tel Aviv",
               "northamerica-northeast1": "Montreal", "northamerica-northeast2": "Toronto", "us-west4": "Las Vegas"},
    "AWS": {"ap-northeast-3": "Osaka", "ap-south-2": "Hyderabad", "ap-southeast-3": "Jakarta", "ap-southeast-4": "Melbourne", "ap-southeast-6": "Auckland",
            "ap-southeast-7": "Bangkok", "ca-central-1": "Montreal", "ca-west-1": "Calgary", "eu-central-2": "Zurich", "eu-south-1": "Milan", "me-central-1": "Dubai"},
    "Azure": {"australiacentral": "Canberra", "australiacentral2": "Canberra", "austriaeast": "Vienna", "belgiumcentral": "Brussels", "brazilse": "Rio de Janeiro",
              "canadacentral": "Toronto", "canadaeast": "Quebec", "centralindia": "Pune", "chilec": "Santiago", "denmarkeast": "Copenhagen", "germanyn": "Berlin",
              "indonesiacentral": "Jakarta", "israelcentral": "Tel Aviv", "koreasouth": "Busan", "malaysiawest": "Kuala Lumpur", "mexicocentral": "Queretaro",
              "newzealandnorth": "Auckland", "norwaye": "Oslo", "norwayw": "Stavanger", "qatarcentral": "Doha", "southafricawest": "Cape Town", "southfrance": "Marseille",
              "southindia": "Chennai", "switzerlandn": "Zurich", "switzerlandw": "Geneva", "taiwannorth": "Taipei", "uaecentral": "Abu Dhabi", "ukwest": "Cardiff",
              "westindia": "Mumbai"},
    "Vultr": {"AU-VIC": "Melbourne", "CA-ON": "Toronto", "GB-MAN": "Manchester", "IL-TA": "Tel Aviv", "IN-DL": "Delhi", "IN-KA": "Bangalore", "IN-MH": "Mumbai",
              "JP-27": "Osaka", "MX-CMX": "Mexico City", "SE-AB": "Stockholm", "US-HI": "Honolulu"},
}
AIRPORT = {"akl": "Auckland", "ath": "Athens", "atl": "Atlanta", "bkk": "Bangkok", "bog": "Bogota", "bos": "Boston", "bue": "Buenos Aires", "ccu": "Kolkata",
           "chi": "Chicago", "cph": "Copenhagen", "del": "Delhi", "den": "Denver", "ham": "Hamburg", "han": "Hanoi", "hel": "Helsinki", "hnl": "Honolulu",
           "iah": "Houston", "ist": "Istanbul", "las": "Las Vegas", "lax": "Los Angeles", "lim": "Lima", "mci": "Kansas City", "mct": "Muscat", "mia": "Miami",
           "mnl": "Manila", "msp": "Minneapolis", "nyc": "New York", "pdx": "Portland", "per": "Perth", "phl": "Philadelphia", "phx": "Phoenix",
           "qro": "Queretaro", "scl": "Santiago", "sea": "Seattle", "tpe": "Taipei", "waw": "Warsaw"}
# seen by players' routers, published by nobody: Alibaba Cloud in Virginia (Marvel Rivals' match
# servers, December 2026 - a dozen in all, every one located there, 20-26 ms from the US East Coast)
SEEN = [("8.221.48.0/21", (37.4316, -78.6569, "US"), "Alibaba Cloud, Virginia")]


def km(a, b):
    p = math.radians
    x = math.sin(p(b[0] - a[0]) / 2) ** 2 + math.cos(p(a[0])) * math.cos(p(b[0])) * math.sin(p(b[1] - a[1]) / 2) ** 2
    return 12742 * math.asin(math.sqrt(x))


def deg(v):
    """as servers.txt has it: servers at one place are one spot on the map, however they were placed"""
    return f"{v:.5f}".rstrip("0").rstrip(".")


def city_of(cloud, region):
    c = REGION.get(cloud, {}).get(region)
    if not c and cloud == "AWS":
        m = re.fullmatch(r"[a-z]+(?:-[a-z]+)+-[0-9]+-([a-z]{3})-[0-9]", region)
        c = AIRPORT.get(m.group(1)) if m else None
    return CITY.get(c)


def regions(aws, clouds):
    """{"<cloud>:<region>": [its IPv4 networks, neighbours joined]}"""
    by = collections.defaultdict(set)
    for p in json.loads(Path(aws).read_text())["prefixes"]:
        if p["service"] == "EC2" and p["network_border_group"] != "GLOBAL":
            by["AWS:" + p["network_border_group"]].add(ipaddress.ip_network(p["ip_prefix"]))
    names = {"Google Cloud": "Google", "Azure": "Azure", "Vultr": "Vultr"}
    with open(clouds, newline="") as f:
        for r in csv.DictReader(f):
            if r["cloud_provider"] in names and ":" not in r["cidr_block"] and r["region"].lower() not in ("", "no region", "global"):
                by[names[r["cloud_provider"]] + ":" + r["region"]].add(ipaddress.ip_network(r["cidr_block"]))
    # (a network listed under two regions is in none)
    twice = {n for n, c in collections.Counter(n for s in by.values() for n in s).items() if c > 1}
    return {k: list(ipaddress.collapse_addresses(sorted(s - twice))) for k, s in by.items() if s - twice}


def known_servers():
    out = []
    for line in (DATA / "servers.txt").read_text().splitlines():
        f = line.split()
        if len(f) >= 4 and re.fullmatch(r"[0-9.]+", f[0]):
            out.append((int(ipaddress.ip_address(f[0])), (float(f[1]), float(f[2]), f[3])))
    return sorted(out)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--aws", required=True); ap.add_argument("--clouds", required=True)
    ap.add_argument("--out", default=str(DATA / "networks.txt"))
    a = ap.parse_args()
    col, srv = regions(a.aws, a.clouds), known_servers()
    import bisect
    keys = [s[0] for s in srv]

    def inside(n):
        return [p for _, p in srv[bisect.bisect_left(keys, int(n.network_address)):bisect.bisect_right(keys, int(n.broadcast_address))]]
    nets, stat = [], collections.Counter()   # [(network, place, name)]
    for reg in sorted(col):
        cloud, name = reg.split(":")
        there = [p for n in col[reg] for p in inside(n)]
        place = None
        if there:
            place, n = collections.Counter(there).most_common(1)[0]
            if sum(km(p, place) <= FAR for p in there) < 0.95 * len(there):
                place = None            # more than one place under one name: network by network
        elif city_of(cloud, name):
            place = city_of(cloud, name)
        for net in col[reg]:
            if net.prefixlen > SMALLEST[cloud]:
                stat["too small"] += 1
                continue
            here = inside(net)
            best = collections.Counter(here).most_common(1)[0][0] if here else None
            if here and place and all(km(p, place) <= FAR for p in here):
                best = place
            elif here and (len(here) < 2 or any(km(p, best) > FAR for p in here)):
                best = None
            elif not here:
                best = place
            if best is None:
                stat["left out"] += 1
                continue
            nets.append((net, best, f"{cloud} {name}")); stat[cloud] += 1
    for n, p, name in SEEN:
        nets.append((ipaddress.ip_network(n), p, name)); stat["seen"] += 1
    # painted on a map of /24s, the big ones first: a smaller network of another place inside a big
    # one (Amazon's Local Zones) counts, no address is in two of the list's networks, neighbours are joined
    cell = {}
    for net, p, _ in sorted(nets, key=lambda x: x[0].prefixlen):
        s = int(net.network_address) >> 8
        for k in range(s, s + (1 << (24 - net.prefixlen))):
            cell[k] = p
    places = {p: i for i, p in enumerate(sorted(set(cell.values()), key=lambda p: (p[2], p[0], p[1])), 1)}
    lines = collections.defaultdict(list)
    for p in places:
        for n in ipaddress.collapse_addresses(ipaddress.ip_network((k << 8, 24)) for k, q in cell.items() if q == p):
            for s in (n.subnets(new_prefix=16) if n.prefixlen < 16 else [n]):
                o = str(s.network_address).split(".")
                lines[(int(o[0]), int(o[1]))].append((int(o[2]), s.prefixlen, places[p]))
    count = sum(len(l) for l in lines.values())
    out = ["# LobbyFence - where the big data centres' networks are: a router that sees a new",
           "# server in one of them knows its place at once, with no lookup. Amazon's, Google",
           "# Cloud's, Microsoft Azure's and Vultr's own lists (made with tools/make-networks.py).",
           "# @<number> <latitude> <longitude> <country>, then a line for each /16:",
           "#   <its two numbers> <third number>/<length>:<place> ...",
           "lobbyfence-networks 1"]
    for p, i in places.items():
        out.append(f"@{i} {deg(p[0])} {deg(p[1])} {p[2]}")
    for k in sorted(lines):
        out.append(f"{k[0]}.{k[1]} " + " ".join(f"{c}/{l}:{no}" for c, l, no in sorted(lines[k])))
    Path(a.out).write_text("\n".join(out) + "\n")
    # how many of the servers LobbyFence comes with would be placed, and where wrong
    table = collections.defaultdict(list)
    for k, l in lines.items():
        for c, ln, no in l:
            table[k].append((ipaddress.ip_network(f"{k[0]}.{k[1]}.{c}.0/{ln}"), no))
    back = {i: p for p, i in places.items()}
    hit = wrong = 0
    for v, p in srv:
        ip = ipaddress.ip_address(v)
        for n, no in table.get((v >> 24, v >> 16 & 255), []):
            if ip in n:
                hit += 1; wrong += km(back[no], p) > FAR
                break
    print(f"{len(nets)} networks, {count} joined and split at /16, at {len(places)} places ({dict(stat)}), {len(lines)} lines, {Path(a.out).stat().st_size} bytes")
    print(f"of the {len(srv)} servers LobbyFence comes with, {hit} ({100 * hit / len(srv):.1f} %) are in one of them - {wrong} of those more than {FAR} km from its place")
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main())
