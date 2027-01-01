"""Every router's map page in headless Chromium: it ends where the window does - no gap under
Save & Apply in a tall window, nothing to scroll in a usual one (at least 440 pixels of map: a low
window scrolls) - and is as wide as it. The pages as installed (UniFi OS, DD-WRT, FreshTomato - on its own and in
FreshTomato's frame -, the ASUS full window), all with the same map, and LuCI's, in the real LuCI
framework with stand-ins for three kinds of theme: the window scrolls and the footer is pushed to
its bottom (OpenWrt's Bootstrap), a box of the theme's scrolls next to a menu (Material, Argon), a
content box that could scroll sideways. A message above the map, a second line in the toolbar and a
window open while the size changes are taken into account; Borderless and Full screen in and out
change nothing.
    usage: python3 browser_window_fill_test.py <luci resources dir> <maplibre dist dir>
"""
import json
import pathlib
import re

from playwright.sync_api import sync_playwright

import browser_luci_save_test as luci      # (the real LuCI framework against a stand-in router)
import browser_map_test as bmt
from browser_shim_i18n_test import CONFIG, STATUS, SERVERS, WEB

ROOT = pathlib.Path(__file__).resolve().parent.parent
CORS = {"Access-Control-Allow-Origin": "*"}
SIZES = ((1500, 1000), (1920, 950), (2560, 1300), (3440, 1300), (1280, 1300), (1366, 650))
results = []

# the page's address on the router, its file, the web folder
PAGES = {
    "UniFi OS": ("/", "unifi/www/index.html", "/lobbyfence/"),
    "DD-WRT": ("/", "ddwrt/www/index.html", "/lobbyfence/"),
    "FreshTomato": ("/ext/lobbyfence/app.asp", "freshtomato/www/lobbyfence/app.asp", "/ext/lobbyfence/"),
    "ASUS": ("/user/lobbyfence/app.asp", "asuswrt-merlin/www/lobbyfence/app.asp", "/user/lobbyfence/"),
}
THEMES = {
    "the window scrolls, footer at its bottom": ("""html{height:100%}body{margin:0;padding:5px;box-sizing:border-box;min-height:100%;display:flex;flex-direction:column;overflow-y:scroll}
        header{position:sticky;top:0;height:40px;margin:-5px -5px 15px;background:#111}.container{width:100%;max-width:1180px;margin:0 auto}
        .cbi-page-actions{padding:17px 20px 18px;margin-bottom:18px;border-top:1px solid #888}footer{margin-top:auto;padding:17px 0 13px}""",
        '<header>OpenWrt</header><div id="maincontent" class="container">%s</div><footer>Powered by LuCI</footer>', None),
    "a box of the theme's scrolls, menu at the side": ("""html,body{margin:0;height:100%;overflow:hidden}.main{display:flex;height:100%}nav{width:240px;height:3000px;background:#222}
        .right-side{flex:1;min-width:0;height:100%;overflow-y:auto}header{height:56px;background:#07c}#maincontent{padding:20px}.cbi-page-actions{padding:20px}footer{padding:12px}""",
        '<div class="main"><nav></nav><div class="right-side"><header>OpenWrt</header><div id="maincontent">%s</div><footer>Powered by LuCI</footer></div></div>', ".right-side"),
    "a content box that could scroll sideways": ("""body{margin:0}header{height:48px;background:#333}#maincontent{overflow-x:auto;padding:12px}.cbi-page-actions{padding:16px}footer{padding:10px 0 16px}""",
        '<header>OpenWrt</header><div id="maincontent" class="container">%s</div><footer>Powered by LuCI</footer>', None),
}

# (what every theme says about LuCI's windows)
MODAL = "#modal_overlay{position:fixed;inset:0;visibility:hidden;overflow:auto}body.modal-overlay-active{overflow:hidden;height:100vh}body.modal-overlay-active #modal_overlay{visibility:visible}"

GEO = """(sel) => { const box = sel ? document.querySelector(sel) : document.scrollingElement, w = document.querySelector('.lf-mapwrap').getBoundingClientRect(),
    p = document.querySelector('.lf-panel').getBoundingClientRect(), last = document.querySelector('footer') || document.getElementById('lf-footer'), l = last.getBoundingClientRect(),
    b = document.querySelector('.cbi-page-actions').getBoundingClientRect(), h = sel ? box.getBoundingClientRect().bottom : innerHeight;
    return { map: Math.round(w.height), panel: Math.round(p.height), gap: Math.round(h - l.bottom), between: Math.round(l === b || last.id ? 0 : l.top - b.bottom), scroll: box.scrollHeight - box.clientHeight,
        left: Math.round(w.left), right: Math.round(document.documentElement.clientWidth - w.right) }; }"""


def check(name, cond, detail=""):
    results.append(bool(cond))
    print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else " (%s)" % (detail,)), flush=True)


def fills(g, between=25):
    """the page ends with the window (the last thing on it a few pixels above its bottom at most), nothing to scroll"""
    return 0 <= g["gap"] <= 6 and g["scroll"] <= 0 and g["between"] <= between and g["map"] - 24 <= g["panel"] <= g["map"]


def open_page(browser, name, framed=False):
    path, page_file, web = PAGES[name]
    ctx = browser.new_context(viewport={"width": 1500, "height": 1000})
    ctx.add_init_script("window.LF_TEST_MAPLIBRE_SHA256 = { 'maplibre-gl.mjs': '*', 'maplibre-gl-worker.mjs': '*', 'maplibre-gl.css': '*' };")
    ctx.add_init_script("""Object.defineProperty(window, 'LF', { configurable: true, get: function() { return undefined; },
        set: function(v) { var b = v.boot; v.boot = function() { return b.apply(this, arguments).then(function(x) { window.__lfview = x; return x; }); };
            Object.defineProperty(window, 'LF', { value: v, writable: true, configurable: true }); } });""")

    def site(route):
        rel = route.request.url.split("?")[0].split("#")[0].split("router.test", 1)[1]
        if rel == path:
            return route.fulfill(content_type="text/html", body=re.sub(r"<% .*? %>", "", (ROOT / page_file).read_text().replace("@LFVER@", "1")))
        if rel == "/ext/lobbyfence.asp":      # FreshTomato's own frame: header, menu at the side
            s = re.sub(r"<%.*?%>", "", (ROOT / "freshtomato/www/lobbyfence.asp").read_text().replace("@LFVER@", "1"))
            s = s.replace("<script>navi()</script>", "").replace("</head>", """<style>body{margin:0}#container{width:100%;border-spacing:0}#header{height:70px}
                #navi{width:200px;height:700px;vertical-align:top;background:#444}#content{vertical-align:top;padding:8px 12px}</style></head>""")
            return route.fulfill(content_type="text/html", body=s)
        if rel.startswith(web) and rel[len(web):] in WEB:
            return route.fulfill(content_type="text/javascript", body=(ROOT / WEB[rel[len(web):]]).read_text())
        if rel.endswith("lobbyfence.cgi"):
            cmd = (route.request.post_data or "").split("\n")[1]
            ans = {"config": {"text": CONFIG, "staged": False}, "read status": STATUS, "running": {"running": True},
                   "read servers z1": {"text": SERVERS}}.get(cmd, {"code": 0, "stdout": "[]", "stderr": ""})
            return route.fulfill(content_type="application/json", body=json.dumps(ans))
        if rel.startswith("/user/lobbyfence/d/"):      # ASUS: the files the router keeps for the page
            body = {"config.json": json.dumps({"text": CONFIG}), "status.json": json.dumps(STATUS), "z1.servers.json": SERVERS, "addons.json": "{}"}.get(rel.rsplit("/", 1)[1])
            return route.fulfill(status=200 if body is not None else 404, content_type="application/json", body=body or "")
        return route.fulfill(status=404, body="")
    ctx.route("http://router.test/**", site)
    ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl.mjs", lambda r: r.fulfill(content_type="text/javascript", body=bmt.FAKE_MAPLIBRE, headers=CORS))
    ctx.route("https://unpkg.com/maplibre-gl@*/dist/*.css", lambda r: r.fulfill(content_type="text/css", body="", headers=CORS))
    ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl-worker.mjs", lambda r: r.fulfill(content_type="text/javascript", body="", headers=CORS))
    ctx.route("https://tiles.openfreemap.org/**", lambda r: r.fulfill(content_type="application/json", body=json.dumps(bmt.FAKE_STYLE), headers=CORS))
    ctx.route("https://api.github.com/**", lambda r: r.fulfill(content_type="application/json", body='{"tag_name": "v1.5.4"}', headers=CORS))
    page = ctx.new_page()
    errors = []
    page.on("pageerror", lambda e: errors.append(str(e)))
    page.goto("http://router.test" + ("/ext/lobbyfence.asp" if framed else path + ("#t=" + "a" * 32 if path == "/" else "")))
    where = page if not framed else next(f for f in page.frames if "app.asp" in f.url)
    where.wait_for_function("window.__lfview && document.querySelector('.lf-mapwrap')", timeout=20000)
    page.wait_for_timeout(700)
    return page, where, errors


def sizes(page, where, sel=None):
    out = []
    for w, h in SIZES:
        page.set_viewport_size({"width": w, "height": h})
        page.wait_for_timeout(350)
        out.append(where.evaluate(GEO, sel))
    return out


def main():
    alike = {}
    with sync_playwright() as p:
        browser = p.chromium.launch()
        for name in PAGES:
            page, where, errors = open_page(browser, name)
            got = alike[name] = sizes(page, where)
            check(name + ": no gap and nothing to scroll in any window from 1280 to 3440 wide; in a low one the map stops at 440",
                  all(fills(g) for g in got[:-1]) and got[-1]["map"] == 440, got)
            page.set_viewport_size({"width": 1500, "height": 1000})
            page.wait_for_timeout(350)
            for mode in ("setBorderless", "setFull") * 2:
                where.evaluate("(m) => window.__lfview[m](true)", mode)
                page.wait_for_timeout(200)
                where.evaluate("(m) => window.__lfview[m](false)", mode)
                page.wait_for_timeout(350)
            check(name + ": Borderless and Full screen in and out leave it as it was", where.evaluate(GEO, None) == got[0] and not errors, [got[0], where.evaluate(GEO, None), errors])
            page.context.close()
        check("the four pages are laid out the same in every window", all(v == alike["UniFi OS"] for v in alike.values()), alike)

        page, where, errors = open_page(browser, "FreshTomato", framed=True)
        got = []
        for w, h in SIZES:
            page.set_viewport_size({"width": w, "height": h})
            page.wait_for_timeout(400)
            got.append(dict(where.evaluate(GEO, None), outer=page.evaluate("Math.round(innerHeight - document.getElementById('lf-frame').getBoundingClientRect().bottom)")))
        check("FreshTomato's own frame: the map fills it, and the frame the window", all(fills(g) and 0 <= g["outer"] <= 24 for g in got[:-1]) and got[-1]["map"] == 440 and not errors, [got, errors])
        page.context.close()
        browser.close()

        luci.PW = p
        inner = '<div id="tabmenu"></div><div id="view"><div class="spinning">Loading view…</div></div>'
        head, script = luci.real.PAGE.split("</style></head>")[0], luci.real.PAGE[luci.real.PAGE.index('<script src="/luci-static/resources/cbi.js">'):]
        for theme, (css, body, sel) in THEMES.items():
            luci.real.PAGE = head + MODAL + css + "</style></head><body>" + body % inner + script
            with luci.Router(5) as r:
                page = r.page
                page.wait_for_timeout(600)
                got = sizes(page, page, sel)
                check("OpenWrt, " + theme + ": the page ends with the window in every size", all(fills(g) for g in got[:-1]) and got[-1]["map"] == 440, got)
                if not sel:
                    check("...and is as wide as the window, not as the theme's column", all(g["left"] <= 30 and g["right"] <= 30 for g in got), got)
                page.set_viewport_size({"width": 1500, "height": 1000})
                page.wait_for_timeout(400)
                a = page.evaluate(GEO, sel)
                # a message above the map: it takes its room from the map, and gives it back
                page.evaluate("() => L.require('ui').then(ui => { window.__n = ui.addNotification(null, E('p', { 'style': 'height:60px' }, 'a message'), 'info'); })")
                page.wait_for_timeout(400)
                b = page.evaluate(GEO, sel)
                page.evaluate("() => { document.querySelectorAll('.alert-message').forEach(e => e.remove()); }")
                page.wait_for_timeout(400)
                c = page.evaluate(GEO, sel)
                check("...a message above it takes its room from the map, and gives it back", fills(b) and b["map"] < a["map"] - 50 and c == a, [a, b, c])
                # the toolbar's second line
                page.evaluate("() => { const b = document.querySelector('.lf-bar'); b.style.paddingBottom = '45px'; }")
                page.wait_for_timeout(400)
                b = page.evaluate(GEO, sel)
                page.evaluate("() => { document.querySelector('.lf-bar').style.paddingBottom = ''; }")
                page.wait_for_timeout(400)
                check("...a second line in the toolbar too", fills(b) and b["map"] < a["map"] - 30 and page.evaluate(GEO, sel) == a, [a, b])
                # resized while a window of the page's is open: once it is closed
                page.evaluate("() => L.require('ui').then(ui => ui.showModal('x', [ E('p', {}, 'x') ]))")
                page.wait_for_timeout(200)
                page.set_viewport_size({"width": 1500, "height": 1200})
                page.wait_for_timeout(300)
                page.evaluate("() => L.require('ui').then(ui => ui.hideModal())")
                page.wait_for_timeout(1700)
                b = page.evaluate(GEO, sel)
                check("...and a size that changed while a window was open", fills(b) and b["map"] > a["map"] + 150, [a, b])
                page.set_viewport_size({"width": 800, "height": 1000})
                page.wait_for_timeout(300)
                narrow = page.evaluate("(() => { const m = document.querySelector('.lf-mapwrap'); return [m.offsetHeight, m.offsetWidth, Math.round(innerHeight * 0.72)]; })()")
                check("...a narrow window (the panel under the map) is left to the page's own sizes, the map no taller than wide; no JavaScript errors",
                      abs(narrow[0] - max(440, min(narrow[1], narrow[2]))) <= 1 and not r.errs, [narrow, r.errs])
    print("ALL WINDOW FILL TESTS PASSED" if all(results) else "SOME WINDOW FILL TESTS FAILED")
    return 0 if all(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
