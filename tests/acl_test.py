"""LuCI permission (rpcd ACL) check: every command the pages run is allowed, and
nothing else is. Matching works like rpcd (file.c / session.c): the bare
executable first, then "executable arg arg ..." against fnmatch patterns.
    usage: python3 acl_test.py
"""
import fnmatch
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
ACL = json.loads((ROOT / "luci-app-lobbyfence/root/usr/share/rpcd/acl.d/luci-app-lobbyfence.json").read_text())["luci-app-lobbyfence"]
VIEWS = ROOT / "luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence"
results = []


def check(name, cond, detail=""):
    results.append(bool(cond))
    print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else f" ({detail})"))


def allowed(argv, perm="exec"):
    pats = [p for p, perms in ACL["write"]["file"].items() if perm in perms]
    if any(fnmatch.fnmatchcase(argv[0], p) for p in pats):
        return True
    line = " ".join(argv)
    return any(fnmatch.fnmatchcase(line, p) for p in pats)


# every fs.exec('<path>', [ '<literal>', ... ]) in the views, with sample arguments for the rest
calls = []
for f in ("map.js", "zones.js"):
    for m in re.finditer(r"fs\.exec\('([^']+)',\s*\[\s*('([a-z-]*)'|[A-Za-z_]+)", (VIEWS / f).read_text()):
        if m.group(3) is None:
            continue   # a variable (allow / block / unlist) - checked separately below
        calls.append((f, m.group(1), m.group(3)))
check("found the commands the pages run", len(calls) >= 7, calls)
samples = {"forget": ["game", "80.20.0.1"], "allow": ["game", "80.20.0.1", "2a00::/32"], "block": ["game", "1.2.3.4"],
           "unlist": ["game", "1.2.3.4"], "ports": ["game"], "remove-servers": ["apex", "1.2.3.4"],
           "import-servers": ["/tmp/lobbyfence/servers-import.txt"], "share-servers": ["status"], "reports": ["status"], "update": ["check"]}
for f, path, first in calls:
    argv = [path] + ([first] if first else [])
    argv_full = argv + samples.get(first, [])
    check("%s may run: %s" % (f, " ".join(argv_full)), allowed(argv_full), argv_full)
check("map page may run: allow/block with a dynamic action word",
      all(allowed(["/usr/sbin/lobbyfence", a, "game", "1.2.3.4"]) for a in ("allow", "block", "unlist")))
check("forget everything in a zone (no addresses)", allowed(["/usr/sbin/lobbyfence", "forget", "game"]))
check("map page may switch sending found servers once a day on and off",
      all(allowed(["/usr/sbin/lobbyfence", "share-servers"] + x) for x in (["status"], ["auto", "on"], ["auto", "off"])))
check("map page may show, switch, preview and send the automatic reports",
      all(allowed(["/usr/sbin/lobbyfence", "reports"] + x) for x in (["status"], ["preview"], ["now"], ["auto", "on"], ["auto", "off"])))
check("map page may make the debug report and clear the crash records",
      allowed(["/usr/sbin/lobbyfence", "debug"]) and allowed(["/usr/sbin/lobbyfence", "debug", "clear"]))

check("map page may check for updates, poll and confirm a one-use offer",
      all(allowed(["/usr/sbin/lobbyfence", "update"] + x) for x in (["check"], ["status"], ["install", "01ab" * 8])))
for bad in (["/usr/sbin/lobbyfence", "update", "worker"], ["/usr/sbin/lobbyfence", "update", "install"],
            ["/usr/sbin/lobbyfence", "update", "install", "0" * 32, "extra"], ["/usr/sbin/lobbyfence", "update", "install", "https://other.test/"],
            ["/usr/sbin/lobbyfence", "import", "game", "/etc/shadow"], ["/usr/sbin/lobbyfence", "teardown"],
            ["/usr/sbin/lobbyfence"], ["/etc/init.d/lobbyfence", "stop"], ["/etc/init.d/lobbyfence", "disable"],
            ["/bin/sh", "-c", "id"], ["/usr/sbin/lobbyfence", "persist"],
            ["/usr/sbin/lobbyfence", "debug", "/etc/shadow"], ["/usr/sbin/lobbyfence", "debug", "clear", "x"],
            ["/usr/sbin/lobbyfence", "share-servers", "now"], ["/usr/sbin/lobbyfence", "share-servers", "preview"],
            ["/usr/sbin/lobbyfence", "share-servers", "auto", "on", "x"], ["/usr/sbin/lobbyfence", "reports"],
            ["/usr/sbin/lobbyfence", "reports", "auto", "off", "x"], ["/usr/sbin/lobbyfence", "reports", "now", "x"]):
    check("not allowed: " + " ".join(bad), not allowed(bad))
# the other routers' pages go through their own gateway (the shared CGI, the Merlin
# add-on API): the same reports arguments as here, and no bare "reports"
for gw in ("freshtomato/www/lobbyfence.cgi", "asuswrt-merlin/lobbyfence"):
    m = re.search(r"\breports\)\n(?:\s*#[^\n]*\n)*\s*case \"\$#:\$1 \$2\" in ([^)]*)\)", (ROOT / gw).read_text())
    pats = set(re.findall(r"'([^']*)'", m.group(1))) if m else set()
    check(gw + ": reports - status, preview, now, auto on/off and nothing else",
          pats == {"1:status ", "1:preview ", "1:now ", "2:auto on", "2:auto off"}, pats)
check("status files readable", any(fnmatch.fnmatchcase("/tmp/lobbyfence/status.json", p) for p in ACL["read"]["file"]))
check("nothing outside /tmp/lobbyfence is readable", all(p.startswith("/tmp/lobbyfence/") for p in ACL["read"]["file"]))

print("ALL ACL TESTS PASSED" if all(results) else "%d FAILED" % results.count(False))
sys.exit(0 if all(results) else 1)
