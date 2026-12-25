"""LobbyFence's firewall rules, read and followed in Python (for fw_model.py, SIM=1): what they do with a packet, without
sending it - so IPv6 can be looked at on a kernel that has none. Nft(text of ruleset.nft); Ipt(text of rules.4 or rules.6,
text of "ipset save"). What it doesn't know stops it: no rule is passed over in silence."""
import ipaddress
import re


class Sets(dict):
    def __missing__(self, k):
        raise KeyError("no set " + k)


def members(items):
    """addresses, networks, ranges, MACs -> something to look an address up in"""
    out = {"nets": [], "ranges": [], "words": set()}
    for x in items:
        x = x.strip()
        if not x:
            continue
        if re.match(r"(?i)([0-9a-f]{2}:){5}[0-9a-f]{2}$", x):
            out["words"].add(x.lower())
        elif re.match(r"\d+-\d+$", x) or x.isdigit():
            a, _, b = x.partition("-")
            out["ranges"].append((int(a), int(b or a)))
        elif "-" in x:
            a, b = (ipaddress.ip_address(y) for y in x.split("-"))
            out["ranges"].append((int(a), int(b), a.version))
        else:
            out["nets"].append(ipaddress.ip_network(x, strict=False))
    byl = {}
    for n in out["nets"]:
        byl.setdefault((n.version, n.prefixlen), set()).add(int(n.network_address))
    out["byl"] = byl
    return out


def inside(m, v):
    if isinstance(v, str) and re.match(r"(?i)([0-9a-f]{2}:){5}[0-9a-f]{2}$", v):
        return v.lower() in m["words"]
    if isinstance(v, int):
        return any(r[0] <= v <= r[1] for r in m["ranges"] if len(r) == 2)
    a = ipaddress.ip_address(v)
    i, bits = int(a), 32 if a.version == 4 else 128
    for (ver, l), s in m["byl"].items():
        if ver == a.version and (i >> (bits - l) << (bits - l)) in s:
            return True
    return any(len(r) == 3 and r[2] == a.version and r[0] <= i <= r[1] for r in m["ranges"])


# ------------------------------------------------------------------ nftables
class Nft:
    def __init__(self, text):
        self.items, self.chains, self.timed = {}, {}, set()
        body = text
        # (the block of the table, then what is added to its sets)
        pos = body.index("{", body.rindex("\ntable inet")) + 1
        depth, i = 1, pos
        while depth:
            c = body[i]
            depth += (c == "{") - (c == "}")
            i += 1
        table, after = body[pos:i - 1], body[i:]
        for m in re.finditer(r"\bset (\S+) \{((?:[^{}]|\{[^{}]*\})*)\}", table):
            e = re.search(r"elements = \{([^{}]*)\}", m.group(2))
            self.items[m.group(1)] = [x for x in (e.group(1).split(",") if e else [])]
            if "timeout" in m.group(2):
                self.timed.add(m.group(1))
        rest = re.sub(r"\bset (\S+) \{((?:[^{}]|\{[^{}]*\})*)\}", "", table)
        for m in re.finditer(r"\bchain (\S+) \{((?:[^{}]|\{[^{}]*\})*)\}", rest):
            self.chains[m.group(1)] = [l.strip() for l in m.group(2).splitlines() if l.strip() and not l.strip().startswith("type filter")]
        for l in re.split(r"\n(?=(?:add|flush) )", "\n" + after):
            l = " ".join(l.split())
            m = re.match(r"add element inet \S+ (\S+) \{(.*)\}$", l)
            if m:
                assert m.group(1) in self.items, l[:200]
                self.items[m.group(1)] += m.group(2).split(",")
            elif l.startswith("flush set"):
                assert l.split()[-1] in self.items, l
                self.items[l.split()[-1]] = []
            elif l:
                raise ValueError("what is this: " + l[:200])
        self.sets = Sets({k: members(v) for k, v in self.items.items()})
        self.noted = {k: set() for k in self.timed}
        self.memo = {}
        self.count = {k: 0 for k in self.chains}

    def rule(self, l):
        if l not in self.memo:
            toks = re.findall(r'\{[^{}]*\}|"[^"]*"|\S+', l)
            self.memo[l] = toks
        return self.memo[l]

    def match(self, op, right, v):
        if right.startswith("@"):
            r = inside(self.sets[right[1:]], v)
        elif right.startswith("{"):
            r = inside(members(right[1:-1].split(",")), v)
        else:
            r = inside(members([right]), v)
        return r != (op == "!=")

    def run(self, p):
        """p: src, dst, mac, proto, sport, dport, new -> True: let through"""
        v = self.chain("forward", p, 0)
        return v != "drop"

    def chain(self, name, p, depth):
        assert depth < 16
        self.count[name] += 1
        six = ":" in p["src"]
        for l in self.chains[name]:
            t = self.rule(l)
            i, ok = 0, True
            while i < len(t) and ok:
                w = t[i]
                op = "=="
                if w in ("ip", "ip6"):
                    fld = t[i + 1]
                    i += 2
                    if t[i] == "!=":
                        op = "!="
                        i += 1
                    ok = (w == "ip6") == six and self.match(op, t[i], p["src"] if fld == "saddr" else p["dst"])
                    i += 1
                elif w == "ether":
                    ok = self.match("==", t[i + 2], p["mac"])
                    i += 3
                elif w == "meta" and t[i + 1] == "nfproto":
                    ok = (t[i + 2] == "ipv6") == six
                    i += 3
                elif w == "meta" and t[i + 1] == "l4proto":
                    ok = p["proto"] in re.findall(r"\w+", t[i + 2])
                    i += 3
                elif w == "th":
                    fld = t[i + 1]
                    i += 2
                    if t[i] == "!=":
                        op = "!="
                        i += 1
                    ok = self.match(op, t[i], p[fld])
                    i += 1
                elif w == "ct" and t[i + 1] == "state":
                    ok = p["new"]
                    i += 3
                elif w in ("update", "add") and t[i + 1].startswith("@"):
                    v = t[i + 2].strip("{} ").split()
                    self.noted[t[i + 1][1:]].add(p["src"] if v[1] == "saddr" else p["dst"])
                    i += 3
                elif w == "counter":
                    i += 1
                elif w == "drop":
                    return "drop"
                elif w == "return":
                    return "return"
                elif w == "jump":
                    if self.chain(t[i + 1], p, depth + 1) == "drop":
                        return "drop"
                    i += 2
                elif w == "goto":
                    return self.chain(t[i + 1], p, depth + 1)
                else:
                    raise ValueError("what is this: " + l)
        return "return"


# ------------------------------------------------------------------ iptables + ipset
class Ipt:
    def __init__(self, rules, *ipsets):
        self.items, self.timed, self.chains, self.memo = {}, set(), {}, {}
        for t in ipsets:
            for l in t.splitlines():
                a = l.split()
                if not a:
                    continue
                if a[0] == "create":
                    self.items.setdefault(a[1], [])
                    if "timeout" in a:
                        self.timed.add(a[1])
                elif a[0] == "add":
                    self.items[a[1]].append(a[2])
                elif a[0] == "flush":
                    self.items[a[1]] = []
                elif a[0] == "swap":
                    self.items[a[1]], self.items[a[2]] = self.items[a[2]], self.items[a[1]]
                elif a[0] == "destroy":
                    self.items.pop(a[1], None)
                else:
                    raise ValueError("what is this: " + l)
        self.sets = Sets({k: members(v) for k, v in self.items.items()})
        self.noted = {k: set() for k in self.timed}
        table = ""
        for l in rules.splitlines():
            if l.startswith("*"):
                table = l[1:]
            elif table != "filter" or not l or l[0] == "#" or l == "COMMIT":
                continue
            elif l[0] == ":":
                self.chains.setdefault(l[1:].split()[0], [])
            elif l.startswith("-A "):
                self.chains.setdefault(l.split()[1], []).append(l)
            elif l.startswith("-F ") or l.startswith("-N "):
                self.chains[l.split()[1]] = []
        self.count = {k: 0 for k in self.chains}

    def run(self, p):
        return self.chain("LF_FWD", p, 0) != "drop"

    def chain(self, name, p, depth):
        assert depth < 16
        self.count[name] += 1
        for l in self.chains[name]:
            t = l.split()
            i, ok = 2, True
            while i < len(t) and ok:
                w = t[i]
                if w == "-p":
                    ok = p["proto"] == t[i + 1]
                    i += 2
                elif w == "-m" and t[i + 1] in ("multiport", "conntrack", "mac", "set", "limit"):
                    i += 2
                elif w in ("--sports", "--dports"):
                    ok = inside(members([x.replace(":", "-") for x in t[i + 1].split(",")]), p["sport" if w == "--sports" else "dport"])
                    i += 2
                elif w == "--match-set":
                    ok = inside(self.sets[t[i + 1]], p[t[i + 2]])
                    i += 3
                elif w == "--mac-source":
                    ok = p["mac"].lower() == t[i + 1].lower()
                    i += 2
                elif w == "--ctstate":
                    ok = p["new"]
                    i += 2
                elif w in ("-j", "-g"):
                    x = t[i + 1]
                    if x == "RETURN":
                        return "return"
                    if x == "DROP":
                        return "drop"
                    if x == "SET":
                        assert t[i + 2] == "--add-set"
                        assert t[i + 3] in self.items, l
                        self.noted[t[i + 3]].add(p[t[i + 4]])
                        break
                    if x in ("MARK", "LOG", "CT", "SKIPLOG"):       # (they do nothing to the packet's way)
                        break
                    if w == "-g":
                        return self.chain(x, p, depth + 1)
                    if self.chain(x, p, depth + 1) == "drop":
                        return "drop"
                    break
                else:
                    raise ValueError("what is this: " + l)
        return "return"
