"""Does the firewall do what the settings say? Random zones, and for each packet of thousands what a plain model of the
settings says must happen to it: let through or blocked. Compared with what comes out on the other side of the pretend
router, with the zones' counts, and with what the zones have learned from it (which servers, and which of them they have
seen on their own ports). Started by fw_model_test.sh, which explains the switches.
   usage: fw_model.py nft|ipt <seeds from-to>
"""
import bisect
import ctypes
import ipaddress
import json
import math
import os
import pathlib
import random
import re
import signal
import socket
import struct
import subprocess
import sys
import time

KIND, SEEDS = sys.argv[1], sys.argv[2]
W, LAN, RTR, WAN, IP = pathlib.Path(os.environ["W"]), os.environ["LAN"], os.environ["RTR"], os.environ["WAN"], os.environ["HOSTIP"]
REPO = pathlib.Path(__file__).resolve().parent.parent
MAIN = (REPO / "files/usr/sbin/lobbyfence").read_text()
PACKETS = int(os.environ.get("PACKETS", "1500"))
SIM = os.environ.get("SIM", "")
V6 = bool(SIM)
RUN = W / "run"
STATE = RUN / "state"
if SIM:
    import fw_rules
if KIND == "nft":
    CONF, DATA, APPLY = W / "etc/config/lobbyfence", W / "data", "apply"
    LF, ENV, NS = os.environ["LF"].split(), dict(os.environ), ["nsenter", "-t", RTR, "-n", "-m"]
else:
    HOME = pathlib.Path(os.environ["LF_HOME"])
    CONF, DATA, APPLY = HOME / "lobbyfence.conf", HOME / "data", "reload"
    LF, ENV = [str(HOME / "lobbyfence")], dict(os.environ, PATH=os.environ["TPATH"] + ":/usr/sbin:/usr/bin")
    NS = ["nsenter", "-t", RTR, "-n", "-m", "env", "PATH=" + os.environ["TPATH"]]
    if SIM:
        ENV.update(LF_IPV6="1", LF_IP6T=str(W / "bin/fake-ip6tables"), LF_IP6T_RESTORE=str(W / "bin/fake-ip6tables-restore"), SIMOUT=str(W / "v6.loaded"))
        (W / "bin/fake-ip6tables-restore").write_text("""#!/bin/sh
t="$(cat)"
[ "$SIM" != noset ] || case "$t" in *"-j SET"*) echo "Warning: Extension SET (target) is not supported, missing kernel module?" >&2; exit 1;; esac
[ "$SIM" != noct ] || case "$t" in *"-m conntrack"*) echo "ip6tables-restore: line 99 failed" >&2; exit 1;; esac
echo "$t" > "$SIMOUT"; exit 0
""")
        (W / "bin/fake-ip6tables").write_text('#!/bin/sh\ncase "$*" in *"-t filter"*|*"-n -L FORWARD"*) exit 0;; esac\nexit 1\n')
        for f in ("fake-ip6tables", "fake-ip6tables-restore"):
            (W / "bin" / f).chmod(0o755)
ENV["LF_LEASES"] = str(W / "leases")


def sh(*cmd, timeout=120):
    return subprocess.run(NS + list(cmd), capture_output=True, text=True, timeout=timeout, env=ENV)


def lf(*a):
    return sh(*LF, *a)


def ip(*a, ns=RTR):
    r = subprocess.run(["nsenter", "-t", ns, "-n", IP] + list(a), capture_output=True, text=True)
    if r.returncode:
        sys.exit("ip %s: %s" % (" ".join(a), r.stderr.strip()))
    return r.stdout


# ------------------------------------------------------------------ the world
# device: address, MAC, IPv6 address
DEVS = [("192.168.1.101", "aa:bb:cc:dd:ee:01", "fd00:1::101"), ("192.168.1.102", "aa:bb:cc:dd:ee:02", "fd00:1::102"),
        ("192.168.1.103", "aa:bb:cc:dd:ee:03", "fd00:1::103"), ("192.168.1.110", "aa:bb:cc:dd:ee:10", "fd00:1::110")]
PLACES = {"fra": (50.1109, 8.6821, "DE"), "nyc": (40.7128, -74.006, "US"), "tok": (35.6895, 139.6917, "JP"), "syd": (-33.8688, 151.209, "AU")}
# servers a zone can know already ("-": nobody can tell where it is) ...
SERVERS = {"45.10.0.1": "fra", "45.10.0.2": "fra", "45.10.7.9": "fra", "80.20.0.1": "nyc", "80.20.0.2": "nyc", "80.20.9.9": "nyc", "61.0.0.1": "tok", "61.0.0.2": "tok",
           "62.0.0.1": "syd", "99.30.0.1": "-", "99.30.0.2": "-"}
SERVERS6 = {"2a00:1450::1": "fra", "2a00:1450::2": "fra", "2600:1::1": "nyc", "2600:1::2": "nyc", "2404:6800::1": "tok", "2a09::1": "-"}
# ... and ones it doesn't (in no data centre's network)
UNKNOWN, UNKNOWN6 = ["77.40.0.1", "77.40.1.200", "185.60.112.9"], ["2a03:5::7", "2a05:9::1"]
PRIVATE, PRIVATE6 = ["10.8.0.5", "172.16.3.3", "192.168.77.7", "100.64.0.9", "169.254.8.8"], ["fd12:3456::9"]
RELAY_IPS = ["139.95.24.98", "139.95.0.1", "139.95.63.254", "139.95.64.1", "166.117.157.69", "99.83.216.233", "75.2.60.5", "13.248.128.9"]
NOT_PUBLIC = [ipaddress.ip_network(x) for x in ("0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.0.2.0/24 192.168.0.0/16 198.18.0.0/15 "
              "198.51.100.0/24 203.0.113.0/24 224.0.0.0/3 ::/127 ::ffff:0:0/96 2001:db8::/32 fc00::/7 fe80::/10 ff00::/8").split()]
SPECS = ["3074", "3000-3100", "7700-7799", "9900-9999", "5000-30000", "40000-65535", "10000", "9999-10001", "19999-20001", "65535", "53", "1-1023", "8800-8899", "20000-20010", "50000", "21116", "21100-21199"]
PORTS = [1, 53, 54, 1023, 1024, 2999, 3000, 3074, 3100, 3101, 5000, 7699, 7700, 7750, 7799, 7800, 8800, 8899, 8900, 9900, 9999, 10000, 10001, 10200, 12101, 19999, 20000, 20001, 20010, 20011,
         30000, 30001, 39999, 40000, 50000, 60000, 65534, 65535]
CIRCLES = [["50.1109,8.6821,800"], ["40.71,-74.0,900"], ["35.7,139.7,500"], ["50.1109,8.6821,800", "40.71,-74.0,900"], ["0,-150,300"]]


def setting(name):
    v = re.search(r'^%s="(.*?)"' % name, MAIN, re.M | re.S).group(1).replace("\\\n", " ")
    return re.sub(r"\$(\w+)", lambda m: setting(m.group(1)), v)


RELAYS = [ipaddress.ip_network(x) for x in setting("LF_RELAYS").split()]


def is_in(a, nets):
    a = ipaddress.ip_address(a)
    return any(a in n for n in nets if n.version == a.version)


def dist(a, b):
    p1, p2, dl = math.radians(a[0]), math.radians(b[0]), math.radians(b[1] - a[1])
    x = math.sin((p2 - p1) / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 6371 * 2 * math.asin(math.sqrt(min(1, x)))


class Centres:
    """networks.txt: the data centres' networks and where they are"""

    def __init__(self):
        at, self.nets = {}, []
        for line in (REPO / "files/usr/share/lobbyfence/networks.txt").read_text().splitlines():
            f = line.split()
            if line.startswith("@"):
                at[f[0][1:]] = (float(f[1]), float(f[2]), f[3])
            elif re.match(r"\d", line):
                for x in f[1:]:
                    third, bits, place = re.match(r"(\d+)/(\d+):(\d+)$", x).groups()
                    self.nets.append((ipaddress.ip_network("%s.%s.0/%s" % (f[0], third, bits)), at[place]))
        self.nets.sort(key=lambda x: int(x[0].network_address))
        self.starts = [int(n.network_address) for n, _ in self.nets]
        self.near = {}
        for p in ("fra", "nyc", "tok"):
            ok = {q for q in at.values() if dist(q, PLACES[p]) < 100}
            self.near[p] = [n for n, q in self.nets if q in ok]

    def places_of(self, a):
        i = int(ipaddress.ip_address(a))
        k = bisect.bisect_right(self.starts, i)
        return [q for n, q in self.nets[max(0, k - 40):k] if i <= int(n.broadcast_address)]

    def some(self, rnd):
        out = []
        for _ in range(12):     # the first and the last address of a network, and the ones just outside of it
            n, _ = rnd.choice(self.nets)
            out += [str(n[0]), str(n[-1]), str(n[0] - 1), str(n[-1] + 1)]
        for p in self.near:
            out += [str(rnd.choice(self.near[p])[rnd.randint(1, 200)]) for _ in range(4)]
        return [x for x in out if not is_in(x, NOT_PUBLIC)]


# ------------------------------------------------------------------ random settings
def new_zone(rnd, name):
    z = {".type": "zone", ".name": name, "enabled": "1" if rnd.random() < 0.93 else "0", "label": name.title(), "mode": rnd.choice(["enforce", "enforce", "enforce", "monitor"]),
         "strict": rnd.choice(["0", "1"]), "proto": rnd.choice(["udp", "udp", "udp", "both", "tcp"])}
    dv = []
    for d in rnd.sample(DEVS, rnd.randint(1, 3)):
        k = rnd.random()
        dv.append(d[0] if k < 0.4 else d[1] if k < 0.75 else d[1].upper() if k < 0.85 else d[2] if V6 else d[0])
    if rnd.random() < 0.15:
        dv.append("192.168.1.100/30")
    if rnd.random() < 0.05:
        dv.append("192.168.1.300")
    z["device"] = dv

    def ports(lo=1, hi=3):
        if rnd.random() < 0.06:         # more than the 15 one iptables rule can hold
            return [str(x) for x in rnd.sample(PORTS, 20)]
        r = rnd.sample(SPECS, rnd.randint(lo, hi))
        k = rnd.random()
        return [" ".join(r)] if k < 0.1 else [",".join(r)] if k < 0.2 else r

    k = rnd.random()
    if k < 0.70:
        z["remote_port"] = ports()
    if 0.62 < k < 0.92:
        z["port"] = ports()
    if rnd.random() < 0.15:
        z["local_port"] = ports(1, 2)
    if rnd.random() < 0.4:
        z["tcp_port"] = ports()
    if rnd.random() < 0.55:
        z["block_relays"] = "1"
    if rnd.random() < 0.35:             # devices of another type, with ports of their own
        z["platform"] = rnd.choice(["pc", "ps"])
        t = [x for x in ("pc", "ps", "xbox", "switch") if x != z["platform"]]
        types = ["%s=%s" % (d, rnd.choice(t)) for d in dv if rnd.random() < 0.6 and "/" not in d]
        if types:
            z["device_type"] = types
        for x in rnd.sample(t, rnd.randint(1, 2)):
            z[rnd.choice(["remote_port_", "remote_port_", "port_", "local_port_"]) + x] = ports()
    k = rnd.random()
    if k < 0.85:
        z["circle"] = rnd.choice(CIRCLES)
    if 0.75 < k < 0.95:
        z["country"] = rnd.choice([["DE"], ["US", "JP"], ["AU"], ["us,de"]])
    pool = list(SERVERS) + UNKNOWN + RELAY_IPS + ["45.10.0.0/16", "80.20.0.0/24", "61.0.0.0/8", "99.0.0.0/8", "139.95.0.0/16", "77.40.1.200/25", "0.0.0.0/0", "128.0.0.0/1"]
    if V6:
        pool += list(SERVERS6) + UNKNOWN6 + ["2600::/16", "2a00:1450::/32", "::/0"]
    for o in ("allow_ip", "block_ip"):
        if rnd.random() < 0.4:
            z[o] = rnd.sample(pool, rnd.randint(1, 5)) + (["999.1.1.1"] if rnd.random() < 0.1 else [])
    return z


def write_settings(zones):
    g = {".type": "globals", ".name": "globals"}
    on = False
    for l in CONF.read_text().splitlines():
        m = re.match(r"\s*(config|option|list)\s+(\S+)(?:\s+'(.*)')?\s*$", l)
        if m and m.group(1) == "config":
            on = m.group(2).strip("'\"") == "globals"
        elif m and on and m.group(1) == "option":
            g[m.group(2)] = m.group(3)
    g.update({"enabled": "1", "geo_url": "http://127.0.0.1:8080/batch"})
    if KIND == "nft":
        g["data_dir"] = str(DATA)
    out = ""
    for s in [g] + zones:
        out += "\nconfig %s '%s'\n" % (s[".type"], s[".name"])
        for k, v in s.items():
            if k[0] != ".":
                for x in v if isinstance(v, list) else [v]:
                    out += "\t%s %s '%s'\n" % ("list" if isinstance(v, list) else "option", k, x)
    CONF.write_text(out)


# ------------------------------------------------------------------ the model
def port_list(v):
    out = []
    for t in re.split(r"[ ,]+", " ".join(v or [])):
        if t:
            a, _, b = t.partition("-")
            out.append((int(a), int(b or a)))
    return out


def has(l, p):
    return any(a <= p <= b for a, b in l)


class Zone:
    def __init__(self, z, centres):
        self.id, self.z, self.centres, self.memo = z[".name"], z, centres, {}
        self.on, self.enforce, self.strict = z["enabled"] == "1", z["mode"] == "enforce", z["strict"] == "1"
        self.proto, self.relays = z["proto"], z.get("block_relays") == "1"
        # each device on the zone's ports - or on its type's own ones, where the zone has some for it
        types, self.groups = dict(e.split("=") for e in z.get("device_type", [])), {}
        for d in z["device"]:
            t = types.get(d, z.get("platform"))
            own = t and t != z.get("platform") and any(z.get(o + t) for o in ("remote_port_", "port_", "local_port_"))
            self.groups.setdefault("_" + t if own else "", []).append(d)
        self.allow, self.block = self.addresses("allow_ip"), self.addresses("block_ip")
        self.circles = [[float(x) for x in c.split(",")] for c in z.get("circle", [])]
        self.countries = re.split(r"[ ,]+", " ".join(z.get("country", [])).upper().strip()) if z.get("country") else []

    def addresses(self, o):
        out = []
        for x in self.z.get(o, []):
            try:
                if not x.endswith("/0"):        # (everything: refused, and said in the log)
                    out.append(ipaddress.ip_network(x, strict=False))
            except ValueError:
                pass
        return out

    def inside(self, place):
        if place not in self.memo:
            self.memo[place] = any(dist((c[0], c[1]), place) <= c[2] for c in self.circles) or place[2] in self.countries
        return self.memo[place]

    def is_device(self, g, p):
        for d in self.groups[g]:
            if re.match(r"(?i)([0-9a-f]{2}:){5}[0-9a-f]{2}$", d):
                who = next(x for x in DEVS if x[1] == d.lower())
                if (p["mac"] == d.lower()) if p["out"] else (p["dev"] in (who[0], who[2])):
                    return True
            else:
                try:
                    if ipaddress.ip_address(p["dev"]) in ipaddress.ip_network(d, strict=False):
                        return True
                except ValueError:
                    pass
        return False

    def looks_at(self, p, known):
        """0: not one of the zone's packets, 1: it is, on the zone's own ports, 2: on another port, looked at against relays"""
        found = 0
        for g in self.groups:
            if not self.is_device(g, p):
                continue
            lp, rp, pp = (port_list(self.z.get(o + g)) for o in ("local_port", "remote_port", "port"))
            tp = port_list(self.z.get("tcp_port"))
            if self.proto != "udp" and tp:      # (a zone that looks at TCP anyway: more ports of its own)
                if lp or rp or pp:
                    pp = pp + tp
                tp = []
            if self.proto in (p["proto"], "both"):
                if (lp or rp) and (not lp or has(lp, p["dport"])) and (not rp or has(rp, p["sport"])):
                    return 1
                if has(pp, p["sport"]) or has(pp, p["dport"]) or not (lp or rp or pp):
                    return 1
            if p["proto"] == "tcp" and has(tp, p["sport"]):
                return 1
            if self.relays and not 21115 <= p["sport"] <= 21119 and (p["proto"] == "udp" and p["sport"] >= 10000 or
                                p["proto"] == "tcp" and p["sport"] >= 20000 and (is_in(p["server"], RELAYS) or known.get(p["server"]) == "out")):
                found = 2
        return found

    def blocks(self, s, known):
        """would it block this server? None: a server there is none of its business"""
        if is_in(s, NOT_PUBLIC):
            return None
        if is_in(s, self.allow):
            return False
        if is_in(s, self.block) or self.relays and is_in(s, RELAYS):
            return True
        if known.get(s):
            return known[s] == "out"
        if not self.strict:
            return False
        return ":" in s or not any(self.inside(q) for q in self.centres.places_of(s))

    def overlaps(self):
        """a device entered twice (by its MAC and its address): each of its packets counts twice"""
        for d in DEVS:
            n = 0
            for x in self.z["device"]:
                try:
                    n += x.lower() in d or ("/" in x and ipaddress.ip_address(d[0]) in ipaddress.ip_network(x))
                except ValueError:
                    pass
            if n > 1:
                return True
        return False


# ------------------------------------------------------------------ packets
def socket_in(ns, dev):
    libc = ctypes.CDLL(None, use_errno=True)
    here, there = (os.open(p, os.O_RDONLY) for p in ("/proc/self/ns/net", "/proc/%s/ns/net" % ns))
    if libc.setns(there, 0x40000000):
        raise OSError(ctypes.get_errno(), "setns")
    s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3))
    s.setsockopt(socket.SOL_SOCKET, 33, 64 << 20)       # SO_RCVBUFFORCE
    s.bind((dev, 0))
    s.setblocking(False)
    libc.setns(here, 0x40000000)
    os.close(here)
    os.close(there)
    return s


def mac_of(ns, dev):
    return bytes.fromhex(re.search(r"link/ether (\S+)", ip("link", "show", "dev", dev, ns=ns)).group(1).replace(":", ""))


def csum(b):
    s = sum(struct.unpack("!%dH" % ((len(b) + 1) // 2), b + b"\0" * (len(b) % 2)))
    s = (s >> 16) + (s & 0xffff)
    return ~(s + (s >> 16)) & 0xffff


def frame(to, frm, src, dst, proto, sport, dport, ident):
    pay, a, b = b"LFMT" + struct.pack("!I", ident), socket.inet_aton(src), socket.inet_aton(dst)
    if proto == "udp":
        l4, at, n = struct.pack("!HHHH", sport, dport, 8 + len(pay), 0) + pay, 6, 17
    else:                               # (a connection's first packet)
        l4, at, n = struct.pack("!HHIIBBHHH", sport, dport, ident, 0, 0x50, 2, 64240, 0, 0) + pay, 16, 6
    c = csum(a + b + struct.pack("!BBH", 0, n, len(l4)) + l4) or 0xffff
    h = struct.pack("!BBHHHBBH", 0x45, 0, 20 + len(l4), ident & 0xffff, 0, 64, n, 0) + a + b
    return to + frm + b"\x08\x00" + h[:10] + struct.pack("!H", csum(h)) + h[12:] + l4[:at] + struct.pack("!H", c) + l4[at + 2:]


def arrived(s, got):
    while True:
        try:
            d = s.recv(2048)
        except BlockingIOError:
            return
        if d[-8:-4] == b"LFMT":
            got.add(struct.unpack("!I", d[-4:])[0])


def send(packets, lan, wan, macs):
    rl, rw, gw = macs
    q = [(lan, frame(rl, bytes.fromhex(p["mac"].replace(":", "")), p["dev"], p["server"], p["proto"], p["dport"], p["sport"], p["id"])) if p["out"] else
         (wan, frame(rw, gw, p["server"], p["dev"], p["proto"], p["sport"], p["dport"], p["id"])) for p in packets]
    got = set()
    for s in (lan, wan):
        arrived(s, set())
    for i in range(0, len(q), 40):
        for s, f in q[i:i + 40]:
            s.send(f)
        arrived(lan, got)
        arrived(wan, got)
    for _ in range(6):
        time.sleep(0.03)
        arrived(lan, got)
        arrived(wan, got)
    return got


def follow(packets):
    """SIM: what the rules would do -> the packets let through, the rules read (one for IPv4, one for IPv6)"""
    if KIND == "nft":
        r4 = r6 = fw_rules.Nft((RUN / "ruleset.nft").read_text())
    else:
        sets = sh("ipset", "save").stdout
        r4, r6 = fw_rules.Ipt((RUN / "rules.4").read_text(), sets), fw_rules.Ipt((W / "v6.loaded").read_text(), sets)
    got = set()
    for p in packets:
        q = {"proto": p["proto"], "new": True}
        if p["out"]:
            q.update(mac=p["mac"], src=p["dev"], dst=p["server"], sport=p["dport"], dport=p["sport"])
        else:
            q.update(mac="02:00:00:00:00:99", src=p["server"], dst=p["dev"], sport=p["sport"], dport=p["dport"])
        if (r6 if ":" in p["dev"] else r4).run(q):
            got.add(p["id"])
    return got, (r4, r6)


# ------------------------------------------------------------------ one round
def stop_loop():
    try:
        os.kill(int((RUN / "daemon.pid").read_text()), signal.SIGKILL)
        time.sleep(0.05)
    except (OSError, ValueError):
        pass


def start_over(rnd, zones):
    """as after a restart: each zone knows some of the servers, some of them marked as not seen on its own ports"""
    stop_loop()
    STATE.mkdir(parents=True, exist_ok=True)
    for f in list(STATE.glob("*")) + list(DATA.glob("zones/*")) + list(DATA.glob("*.cache")):
        f.unlink(missing_ok=True)
    t, first = int(time.time()) - 500, {}
    (STATE / "geo.cache").write_text("".join("%s %s %d\n" % (s, "- - --" if p == "-" else "%.4f %.4f %s" % PLACES[p], t) for s, p in {**SERVERS, **SERVERS6}.items()))
    (STATE / ".restored").write_text("")
    for z in zones:
        for f in RUN.glob(z.id + ".*"):
            f.unlink(missing_ok=True)
        first[z.id] = {s: z.relays and rnd.random() < 0.3 for s in list(SERVERS) + (list(SERVERS6) if V6 else []) if rnd.random() < 0.6}
        (STATE / (z.id + ".ips")).write_text("".join("%s %d%s\n" % (s, t, " any" if m else "") for s, m in first[z.id].items()))
    return first


def one_round(seed, centres, socks):
    rnd = random.Random(seed)
    settings = [new_zone(rnd, n) for n in rnd.sample(["game", "two", "marvel_rivals_3"], rnd.choice([1, 1, 2, 3]))]
    zones, said = [Zone(z, centres) for z in settings], []
    first = start_over(rnd, zones)
    write_settings(settings)
    r = lf(APPLY)
    if r.returncode:
        said.append("%s ended with %d: %s" % (APPLY, r.returncode, r.stderr[-300:]))
    stop_loop()
    if KIND == "ipt":           # (what the last round's packets left there is kept when settings are applied)
        for z in zones:
            for s in ("seen4", "own4", "now4", "nw4"):
                sh("ipset", "flush", "lf_%s_%s" % (z.id, s))
    known = {z.id: {s: "in" if z.inside(PLACES[p]) else "out" for s, p in {**SERVERS, **SERVERS6}.items() if s in first[z.id] and p != "-"} for z in zones}
    # ---- the packets: to and from every kind of server, on ports next to every border there is
    peers = list(SERVERS) * 2 + UNKNOWN * 2 + PRIVATE + RELAY_IPS * 2 + centres.some(rnd)
    peers6 = list(SERVERS6) * 2 + UNKNOWN6 * 2 + PRIVATE6
    edges = {x for z in settings for o, v in z.items() if "port" in o for a, b in port_list(v) for x in (a, b, max(1, a - 1), min(65535, b + 1))}
    ports, packets = PORTS + sorted(edges) * 2, []
    for i in range(PACKETS):
        d, six = rnd.choice(DEVS), V6 and rnd.random() < 0.4
        packets.append({"id": seed * 100000 + i, "out": rnd.random() < 0.6, "dev": d[2] if six else d[0], "mac": d[1], "server": rnd.choice(peers6 if six else peers),
                        "proto": rnd.choice(["udp", "udp", "tcp"]), "sport": rnd.choice(ports), "dport": rnd.choice(ports)})     # (sport: the server's)
    got, rules = follow(packets) if SIM else (send(packets, *socks), None)
    # ---- what should have happened to them
    wrong, counts = [], {z.id: [0, 0] for z in zones}
    seen, sent, own = ({z.id: set() for z in zones} for _ in range(3))
    for p in packets:
        let, by = True, []
        for z in zones:
            m = z.looks_at(p, known[z.id]) if z.on else 0
            if not m:
                continue
            if m == 1 and p["out"]:
                own[z.id].add(p["server"])
            b = z.blocks(p["server"], known[z.id])
            if b is None:
                continue
            counts[z.id][0] += 1
            seen[z.id].add(p["server"])
            if p["out"]:
                sent[z.id].add(p["server"])
            if b:
                counts[z.id][1] += 1
                by.append(z.id)
                if z.enforce:
                    let = False
                    break
        if (p["id"] in got) != let:
            wrong.append("  %s %s:%d %s %s/%s:%d - should be %s; known as %s" % ("to" if p["out"] else "from", p["server"], p["sport"], p["proto"], p["dev"], p["mac"], p["dport"],
                         "let through" if let else "blocked by " + by[-1], {z.id: known[z.id].get(p["server"]) for z in zones}))
    if wrong:
        said.append("%d of %d packets went the wrong way:" % (len(wrong), len(packets)))
        said += wrong[:8]
    alone = len([z for z in zones if z.on]) == 1
    if SIM:
        said += noted(zones, rules, seen, sent, own, counts, alone)
    else:
        said += learned(zones, first, seen, sent, own, counts, alone and not wrong)
    if said:
        print("SEED", seed, "\n  ".join([""] + said))
        for z in settings:
            print("   ", {k: v for k, v in z.items() if k not in (".type", "label")})
        sys.stdout.flush()
    return not said


def learned(zones, first, seen, sent, own, counts, count):
    """a learning pass: do the zones know the servers of these packets now, with the right marks, and the counts?"""
    said = []
    r = lf("cycle")
    if r.returncode or r.stderr.strip():
        said.append("cycle ended with %d: %s" % (r.returncode, r.stderr[-300:]))
    status = {x["id"]: x for x in json.loads((RUN / "status.json").read_text())["zones"]}
    for z in zones:
        have = {x[0]: x[2:] == ["any"] for x in (l.split() for l in (STATE / (z.id + ".ips")).read_text().splitlines())}
        want = dict(first[z.id])
        for s in seen[z.id]:
            want.setdefault(s, z.relays)
        if z.on:
            want.update({s: False for s in own[z.id] if s in want})
        # (one that sends first is noted when its connection is new: it isn't when a round before had the same)
        miss = [s for s in want if s not in have and (s in first[z.id] or s in sent[z.id])]
        more = [s for s in have if s not in want]
        mark = [(s, have[s]) for s in have if s in want and have[s] != want[s] and not z.overlaps()]
        if miss or more or mark:
            said.append("zone %s: missing %s, too many %s, wrongly marked %s" % (z.id, miss[:5], more[:5], mark[:5]))
        if count and z.on and not z.overlaps():
            c = [status[z.id]["packets"], status[z.id]["blocked"]]
            if c != counts[z.id]:
                said.append("zone %s counted %s, should be %s" % (z.id, c, counts[z.id]))
    return said


def noted(zones, rules, seen, sent, own, counts, alone):
    """SIM: the same as far as the rules go"""
    said, nft = [], KIND == "nft"
    for z in zones:
        if not z.on:
            continue
        for f, r in zip((4, 6), rules):
            fam = lambda x: {a for a in x if (":" in a) == (f == 6) and not is_in(a, NOT_PUBLIC)}
            less = not nft and f == 6 and SIM       # (what this ip6tables can't do)
            for name, want in (("seen", set() if less == "noset" else sent[z.id] if less == "noct" else seen[z.id]), ("own", own[z.id] if z.relays and less != "noset" else set())):
                have = fam(r.noted.get(("z_%s_%s%d" if nft else "lf_%s_%s%d") % (z.id, name, f), set()))
                if have != fam(want) and not (name == "own" and z.overlaps()):
                    said.append("zone %s, set %s%d: missing %s, too many %s" % (z.id, name, f, sorted(fam(want) - have)[:5], sorted(have - fam(want))[:5]))
        if alone and not z.overlaps():
            c = [sum(r.count.get(("z_%s_%s" if nft else "LF_%s_%s") % (z.id, x), 0) for r in set(rules)) for x in ("cm", "x")]
            if c != counts[z.id]:
                said.append("zone %s counted %s, should be %s" % (z.id, c, counts[z.id]))
    return said


def main():
    centres = Centres()
    for a in UNKNOWN:
        assert not centres.places_of(a), a
    gw = mac_of(WAN, "veth1")
    ip("neigh", "replace", "10.99.0.2", "lladdr", ":".join("%02x" % x for x in gw), "dev", "rw", "nud", "permanent")
    for a, m, _ in DEVS:
        ip("neigh", "replace", a, "lladdr", m, "dev", "rl", "nud", "permanent")
    (W / "leases").write_text("".join("1900000000 %s %s dev%d *\n" % (m, x, i) for i, (a, m, a6) in enumerate(DEVS) for x in ((a, a6) if V6 else (a,))))
    socks = (socket_in(LAN, "veth0"), socket_in(WAN, "veth1"), (mac_of(RTR, "rl"), mac_of(RTR, "rw"), gw))
    a, b = map(int, SEEDS.split("-"))
    bad = [s for s in range(a, b + 1) if not one_round(s, centres, socks)]
    n = "%d random setups, %d packets (%s%s)" % (b + 1 - a, (b + 1 - a) * PACKETS, KIND, ", rules read, with IPv6, " + SIM if SIM else "")
    if bad:
        sys.exit("FAIL: %s: %d of them went wrong: %s" % (n, len(bad), bad[:20]))
    print("PASS: %s: each packet blocked or let through as the settings say, counted once, its server learned" % n)


if __name__ == "__main__":
    main()
