#!/usr/bin/env python3
"""Merge shared servers files into the list LobbyFence comes with.

People send their routers' game servers with Servers file -> Send to LobbyFence
on the map page: the page copies them and opens LobbyFence's private Google Form,
where they paste them in. Download the form's answers (Responses -> Download
responses (.csv)) and give that file to this tool; it checks every line and adds
the new servers to files/usr/share/lobbyfence/servers.txt. Then delete the
answers in the form (Responses -> More -> Delete all responses) and the .csv, so
nothing that was sent is kept anywhere.

  tools/sync-servers.py responses.csv   the form's answers (every answer in it)
  tools/sync-servers.py FILE...         servers files too (.txt), "-" = stdin
  tools/sync-servers.py --dry-run ...   only report what would be added
  tools/sync-servers.py --game cod ...  only this game's servers (several: --game cod --game apex)

Only servers for listed games ("Any game", Custom and Minecraft never; for a
peer-to-peer game only its own servers - login, matchmaking), inside the data-centre networks of files/usr/share/lobbyfence/server-networks.txt, with a
sane location, are taken - so no player's own address gets into the list. An
address already listed for that game is left as it is, and one listed for another
game is left out when this game has no server in that network: games share ports,
and the zone was set to one while the device played the other. Run
python3 tests/safety_static.py afterwards, then commit.
"""
import csv
import io
import ipaddress
import pathlib
import re
import sys
import time

REPO = pathlib.Path(__file__).resolve().parent.parent
LIST = REPO / "files/usr/share/lobbyfence/servers.txt"
MAPJS = REPO / "luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/map.js"
NETS = REPO / "files/usr/share/lobbyfence/server-networks.txt"


def networks():
    text = " ".join(l.split("#")[0] for l in NETS.read_text().splitlines())
    return [ipaddress.ip_network(c) for c in text.split()]


def games():
    """{id: label} for the games whose servers may be shared, read from map.js"""
    js = MAPJS.read_text()
    # games never shared: Minecraft (players' own servers) - without that list
    # nothing is safe to take. (Peer-to-peer games: the players are home addresses,
    # outside the networks below; what is left are the game's own servers.)
    m = re.search(r"var NOT_SHARED_GAMES = \[([^\]]*)\]", js)
    if not m:
        sys.exit("map.js has no NOT_SHARED_GAMES list - not importing anything")
    p2p = set(re.findall(r"'([a-z0-9_]+)'", m.group(1)))
    out = {}
    for line in js.splitlines():
        # (labels are in English, marked N_('...') for the catalogs)
        m = re.search(r"\{ id: '([a-z0-9_]+)', group: '([a-z]+)', label: (?:N?_\()?'((?:[^'\\]|\\.)*)'", line)
        if not m:
            continue
        gid, group, label = m.group(1), m.group(2), m.group(3).replace("\\'", "'")
        if group in ("pc", "mobile", "fighting") and gid not in p2p:
            out[gid] = label
    return out


def read_list():
    """the built-in list as [lines], {(game, address)}, {game: index of its last line}"""
    lines = LIST.read_text().split("\n")
    have, end, g = set(), {}, None
    for i, l in enumerate(lines):
        t = l.split()
        if t[:1] == ["game"] and len(t) > 1:
            g = t[1]
            end[g] = i
        elif t and not t[0].startswith("#") and t[0] != "lobbyfence-servers" and g:
            have.add((g, t[0]))
            end[g] = i
    return lines, have, end


def elsewhere(have):
    """address -> the games that list it, and game -> the networks (first two numbers) its servers are in"""
    listed, near = {}, {}
    for g, ip in have:
        listed.setdefault(ip, set()).add(g)
        near.setdefault(g, set()).add(tuple(ip.split(".")[:2]))
    return listed, near


def parse(text, ok_games, nets, now):
    """[(game, line)] that pass every check, and a list of reasons for what didn't"""
    rows, skipped, g = [], [], None
    if not re.search(r"^lobbyfence-servers 1\r?$", text, re.M):
        return rows, ["not a LobbyFence servers file"]
    for l in text.splitlines():
        t = l.strip().split()
        if not t or t[0].startswith("#") or t[0] == "lobbyfence-servers":
            continue
        if t[0] == "game":
            g = t[1] if len(t) > 1 and t[1] in ok_games else False
            if g is False:
                skipped.append(f"game {t[1] if len(t) > 1 else '?'}: not a listed game")
            continue
        if not g:
            continue
        why = None
        try:
            a = ipaddress.ip_address(t[0])
            if not any(a in n for n in nets):
                why = "not in a known game-server network"
        except ValueError:
            why = "not an address"
        if not why:
            try:
                lat, lon, cc, seen = float(t[1]), float(t[2]), t[3], int(t[4])
                if abs(lat) > 90 or abs(lon) > 180 or not re.fullmatch(r"[A-Z]{2}|--", cc):
                    why = "bad location"
                elif seen > now + 86400 or seen < 1_500_000_000:
                    why = "bad time"
            except (IndexError, ValueError):
                why = "bad line"
        if why:
            skipped.append(f"{t[0]} ({g}): {why}")
            continue
        # (last seen: the day, not the second - when somebody played is nobody's business)
        rows.append((g, f"{t[0]} {float(t[1]):g} {float(t[2]):g} {t[3]} {seen // 86400 * 86400}"))
    return rows, skipped


def answers(name, text):
    """[(label, text)]: a form's answers file gives one entry per answer that holds a
    servers file; anything else is one servers file"""
    if "lobbyfence-servers 1" not in text.split("\n", 1)[0] and name.lower().endswith(".csv"):
        out = []
        for n, row in enumerate(csv.reader(io.StringIO(text)), 1):
            for cell in row:
                if re.search(r"^lobbyfence-servers 1\r?$", cell, re.M):
                    out.append((f"{name} answer {n - 1}", cell))
        return out
    return [(name, text)]


def main(argv):
    argv, only = list(argv), []
    while "--game" in argv:
        i = argv.index("--game")
        only += argv[i + 1:i + 2]
        del argv[i:i + 2]
    dry = "--dry-run" in argv
    files = [a for a in argv if not a.startswith("--")]
    if not files:
        print(__doc__.strip())
        return 2
    ok_games, nets, now = games(), networks(), int(time.time())
    wrong = [g for g in only if g not in ok_games]
    if wrong:
        sys.exit("not a listed game: " + ", ".join(wrong) + " - one of: " + " ".join(sorted(ok_games)))
    sources = []
    for f in files:
        sources += answers(f, sys.stdin.read() if f == "-" else pathlib.Path(f).read_text(encoding="utf-8-sig", errors="replace"))
    if not sources:
        print("no servers files in " + ", ".join(files))
        return 0

    lines, have, end = read_list()
    listed, near = elsewhere(have)
    new = {}            # game -> [lines]
    others = {}         # (--game) game -> how many of the others' lines
    for name, text in sources:
        rows, skipped = parse(text, ok_games, nets, now)
        added = 0
        for g, row in rows:
            if only and g not in only:
                others[g] = others.get(g, 0) + 1
                continue
            ip = row.split()[0]
            key = (g, ip)
            if key in have:
                continue
            if ip in listed and g in near and tuple(ip.split(".")[:2]) not in near[g]:
                skipped.append(f"{ip} ({g}): listed for {', '.join(sorted(listed[ip]))}, and {g} has no server in that network")
                continue
            have.add(key)
            new.setdefault(g, []).append(row)
            added += 1
        print(f"{name}: {len(rows)} server(s) checked, {added} new, {len(skipped)} left out")
        for s in skipped[:20]:
            print(f"   left out: {s}")
        if len(skipped) > 20:
            print(f"   ... and {len(skipped) - 20} more")

    if others:
        print("  other games, not added (--game): " + ", ".join(f"{g} {n}" for g, n in sorted(others.items())))
    total = sum(len(v) for v in new.values())
    for g, rows in sorted(new.items()):
        print(f"  {g}: +{len(rows)}")
    if dry or not total:
        print(f"{total} new server(s)" + (" - nothing written (--dry-run)" if dry and total else ""))
    else:
        # each game's new servers after its last line; a game not in the list yet goes at the end
        for g in sorted(new, key=lambda g: -end.get(g, len(lines))):
            if g in end:
                i = end[g] + 1
                lines[i:i] = new[g]
            else:
                while lines and lines[-1] == "":
                    lines.pop()
                lines += [f"game {g} {ok_games[g]}"] + new[g] + [""]
        LIST.write_text("\n".join(lines))
        print(f"{total} new server(s) written to {LIST.relative_to(REPO)} - now run python3 tests/safety_static.py and commit")
    if not dry:
        print("then delete the answers in the form (Responses -> More -> Delete all responses) and the file(s) given here")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
