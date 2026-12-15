#!/usr/bin/env python3
"""LobbyFence's pages in the router's language: the catalogs and how they get
onto the routers.

  * every text the pages show (_('...') in the scripts, data-lf-i18n in the
    HTML pages) is in every catalog (i18n/<language>.json), translated, with
    the same placeholders (%s, %d, ...) in the same order and the same markup
  * lf-i18n.js knows exactly the languages there are catalogs for
  * every installer puts lf-i18n.js and every catalog next to the pages
    (i18n-<language>.json), and every page with fixed text loads lf-i18n.js
  usage: i18n_test.py [repo]
"""
import importlib.util
import json
import re
import sys
from pathlib import Path

REPO = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent)
spec = importlib.util.spec_from_file_location("i18n", REPO / "tools/i18n.py")
i18n = importlib.util.module_from_spec(spec)
spec.loader.exec_module(i18n)

FAIL = 0


def check(name, problems):
    global FAIL
    if problems:
        FAIL = 1
        print("FAIL: %s" % name)
        for p in problems[:30]:
            print("    " + p)
        if len(problems) > 30:
            print("    ... and %d more" % (len(problems) - 30))
    else:
        print("PASS: %s" % name)


want = i18n.texts()
cats = i18n.catalogs()
langs = sorted(cats)

check("there is at least one catalog (%s)" % ", ".join(langs), [] if langs else ["no i18n/*.json"])

bad = []
for lang, cat in cats.items():
    bad += i18n.problems(lang, cat, want)
check("every catalog has every text (%d), translated, placeholders in the same order" % len(want), bad)

bad = []
for lang, cat in cats.items():
    for k, v in cat.items():
        tags = lambda s: sorted(re.findall(r"</?[a-z]+>", s))
        if isinstance(v, str) and v and tags(k) != tags(v):
            bad.append("%s: markup differs: %r -> %r" % (lang, k, v))
check("translations keep the English's markup (<em>, <strong>) and add none", bad)

js = (REPO / "freshtomato/www/lobbyfence/lf-i18n.js").read_text(encoding="utf-8")
m = re.search(r"var LANGS = \[([^\]]*)\];", js)
listed = sorted(re.findall(r"'([a-z-]+)'", m.group(1))) if m else []
check("lf-i18n.js lists exactly the languages with a catalog (%s)" % ", ".join(listed),
      [] if listed == langs else ["lf-i18n.js: %s, i18n/: %s" % (listed, langs)])

# installer: (web folder, the catalogs' extension there - FreshTomato's web server serves no .json)
INSTALLERS = {
    "install.sh": ("/www/luci-static/lobbyfence/", ".json"),
    "asuswrt-merlin/install.sh": ("www/lobbyfence/", ".json"),
    "freshtomato/install.sh": ("www/lobbyfence/", ".txt"),
    "ddwrt/install.sh": ("www/lobbyfence/", ".json"),
}
bad = []
for inst, (web, ext) in INSTALLERS.items():
    text = (REPO / inst).read_text(encoding="utf-8")
    files = re.search(r'^FILES="\n(.*?)^"', text, re.S | re.M).group(1).splitlines()
    have = {l.split(":")[0]: l.split(":")[1] for l in files if l.strip()}
    if have.get("freshtomato/www/lobbyfence/lf-i18n.js") != web + "lf-i18n.js":
        bad.append("%s: lf-i18n.js not installed to %s" % (inst, web))
    for lang in langs:
        if have.get("i18n/%s.json" % lang) != web + "i18n-%s%s" % (lang, ext):
            bad.append("%s: i18n/%s.json not installed as %si18n-%s%s" % (inst, lang, web, lang, ext))
    for src in have:
        if src.startswith("i18n/") and Path(src).stem not in langs:
            bad.append("%s: installs %s, which does not exist" % (inst, src))
check("every installer puts lf-i18n.js and every catalog next to the pages", bad)

bad = []
for page in i18n.PAGES:
    text = (REPO / page).read_text(encoding="utf-8")
    if "data-lf-i18n" in text and not re.search(r'<script src="[^"]*/lf-i18n\.js\?v=@LFVER@"></script>', text):
        bad.append("%s: has text to translate but does not load lf-i18n.js" % page)
for view in ("luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/map.js",
             "luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/zones.js"):
    text = (REPO / view).read_text(encoding="utf-8")
    if "i18nReady()" not in text or "/lobbyfence/lf-i18n.js'" not in text:
        bad.append("%s: does not load lf-i18n.js before it draws the page" % view)
check("every page with text loads lf-i18n.js (LuCI's views: before they draw)", bad)

# DD-WRT's My Page box (ddwrt/mypage.sh) looks its text up in the same catalogs
mp = (REPO / "ddwrt/mypage.sh").read_text(encoding="utf-8")
dd = dict(re.findall(r"(\w+): '([a-z-]+)'", re.search(r"var DDWRT = \{(.*?)\};", js, re.S).group(1)))
bad = []
for lang in langs:
    for name in sorted(n for n, c in dd.items() if c == lang):
        if not re.search(r"(^|[\t|])%s(\|[\w|]+)?\) CATALOG=\"\$LF_HOME/www/lobbyfence/i18n-%s\.json\";;" % (name, lang), mp, re.M):
            bad.append("ddwrt/mypage.sh: DD-WRT's %s has no line for i18n-%s.json" % (name, lang))
check("DD-WRT's My Page finds the catalog for every DD-WRT language there is one for", bad)

bad = []
for lang, cat in cats.items():
    raw = (REPO / "i18n" / ("%s.json" % lang)).read_text(encoding="utf-8")
    if not raw.endswith("\n"):
        bad.append("%s: no line break at the end" % lang)
    order = [i18n.norm(k) for k in cat]
    if order != [k for k in want if k in set(order)]:
        bad.append("%s: not in the pages' order (python3 tools/i18n.py update %s)" % (lang, lang))
check("catalogs are in the pages' order (as tools/i18n.py update writes them)", bad)

print("ALL I18N TESTS PASSED" if not FAIL else "SOME I18N TESTS FAILED")
sys.exit(FAIL)
