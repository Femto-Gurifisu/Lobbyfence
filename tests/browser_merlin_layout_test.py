"""Asuswrt-Merlin's add-on page (asuswrt-merlin/www/lobbyfence.asp) in headless
Chromium, with a stand-in for the router's menu (as tall as the real one, about
25 entries) and the map page in its frame: the frame reaches down to the end of
the menu (no empty grey space beside the menu, as in a 1366x641 window before),
the map in it is no taller than the window, the rest of the frame goes to the
panel and the server list, and a resized window follows.
    usage: python3 browser_merlin_layout_test.py
"""
import json
import pathlib
import re

from playwright.sync_api import sync_playwright

import browser_map_test as bmt
from browser_shim_i18n_test import CONFIG, STATUS, SERVERS, WEB

ROOT = pathlib.Path(__file__).resolve().parent.parent
results = []
LOADS = []

MENU_STUB = """<script>
function show_menu() {
  var h = '<div style="height:96px">Quick Internet Setup</div>';
  for (var i = 0; i < 25; i++) h += '<div style="height:47px;border-bottom:1px solid #000;background:#333;color:#fff">entry ' + i + '</div>';
  document.getElementById('mainMenu').innerHTML = h;
  document.getElementById('TopBanner').innerHTML = '<div style="height:120px;background:#245">banner</div>';
  // (Merlin's browser_compatibility(): every child of #tabMenu's parent moved into a new box)
  var c = document.getElementById('tabMenu').parentNode, box = document.createElement('div');
  while (c.firstChild) box.appendChild(c.firstChild);
  c.appendChild(box);
  window.__menuAt = performance.now();
}
</script>"""


def check(name, cond, detail=""):
    results.append(bool(cond))
    print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else " (%s)" % detail))


def outer():
    s = (ROOT / "asuswrt-merlin/www/lobbyfence.asp").read_text()
    s = re.sub(r"<% .*? %>", "", s)
    # (the router's own scripts: a stand-in menu instead)
    s = re.sub(r'<script language="JavaScript" type="text/javascript" src="[^"]*"></script>\n', "", s)
    s = re.sub(r'<script src="/user/lobbyfence/lf-i18n.js[^"]*"></script>', MENU_STUB, s)
    # (the map page: the same map.js, served the way UniFi's page loads it)
    return s.replace("/user/lobbyfence/app.asp?v=@LFVER@", "/app.html#t=" + "a" * 32)


def site(route):
    url = route.request.url.split("?")[0].split("#")[0]
    rel = url.split("router.test", 1)[1]
    if rel == "/user1.asp":
        return route.fulfill(content_type="text/html", body=outer())
    if rel == "/app.html":
        LOADS.append(1)
        return route.fulfill(content_type="text/html", body=(ROOT / "unifi/www/index.html").read_text().replace("@LFVER@", "1"))
    if rel.startswith("/lobbyfence/") and rel[len("/lobbyfence/"):] in WEB:
        return route.fulfill(content_type="text/javascript", body=(ROOT / WEB[rel[len("/lobbyfence/"):]]).read_text())
    if rel.endswith("lobbyfence.cgi"):
        cmd = (route.request.post_data or "").split("\n")[1]
        ans = {"config": {"text": CONFIG, "staged": False}, "read status": STATUS, "running": {"running": True},
               "read servers z1": {"text": SERVERS}}.get(cmd, {"code": 0, "stdout": "[]", "stderr": ""})
        return route.fulfill(content_type="application/json", body=json.dumps(ans))
    return route.fulfill(status=404, body="")


def main():
    with sync_playwright() as p:
        browser = p.chromium.launch()
        ctx = browser.new_context(viewport={"width": 1366, "height": 641})
        ctx.add_init_script("window.LF_TEST_MAPLIBRE_SHA256 = { 'maplibre-gl.mjs': '*', 'maplibre-gl-worker.mjs': '*', 'maplibre-gl.css': '*' };")
        ctx.route("http://router.test/**", site)
        ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl.mjs", lambda r: r.fulfill(content_type="text/javascript",
                  body=bmt.FAKE_MAPLIBRE, headers={"Access-Control-Allow-Origin": "*"}))
        ctx.route("https://unpkg.com/maplibre-gl@*/dist/*.css", lambda r: r.fulfill(content_type="text/css", body="",
                  headers={"Access-Control-Allow-Origin": "*"}))
        ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl-worker.mjs", lambda r: r.fulfill(content_type="text/javascript",
                  body="", headers={"Access-Control-Allow-Origin": "*"}))
        ctx.route("https://tiles.openfreemap.org/**", lambda r: r.fulfill(content_type="application/json",
                  body=json.dumps(bmt.FAKE_STYLE), headers={"Access-Control-Allow-Origin": "*"}))
        ctx.route("https://api.github.com/**", lambda r: r.fulfill(content_type="application/json", body='{"tag_name": "v1.5.3"}',
                  headers={"Access-Control-Allow-Origin": "*"}))
        page = ctx.new_page()
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.goto("http://router.test/user1.asp")
        frame = page.frame_locator("#lf-frame")
        frame.locator(".lf-mapwrap").wait_for(timeout=20000)
        page.wait_for_timeout(800)

        def geo():
            return page.evaluate("""() => { const f = document.getElementById('lf-frame'), r = f.getBoundingClientRect(),
                m = document.getElementById('mainMenu').getBoundingClientRect(), d = f.contentDocument,
                w = d.querySelector('.lf-mapwrap').getBoundingClientRect();
                return { frameBottom: Math.round(r.bottom), menuBottom: Math.round(m.bottom), frame: Math.round(r.height),
                         map: Math.round(w.height), mapw: Math.round(w.width), win: innerHeight, inner: d.documentElement.scrollHeight - d.documentElement.clientHeight }; }""")

        check("the map page loads once (Merlin moves the page's content while drawing its menu)", len(LOADS) == 1, len(LOADS))
        check("the router's menu is drawn before the map page starts (no black box where the menu goes)",
              page.evaluate("window.__menuAt > 0 && document.getElementById('mainMenu').children.length > 0"))
        g = geo()
        page.screenshot(path="/tmp/merlin_layout_641.png", full_page=True)
        check("1366x641 window: the frame reaches down to the end of the menu (no grey space beside it)",
              abs(g["frameBottom"] - g["menuBottom"]) <= 12, g)
        check("the map no taller than the window, so it is seen whole", 440 <= g["map"] <= g["win"] - 20, g)
        check("the rest of the frame goes to the panel and the server list (less scrolling inside the frame)",
              g["frame"] - g["map"] > 300, g)

        page.set_viewport_size({"width": 1920, "height": 1800})
        page.wait_for_timeout(600)
        g2 = geo()
        check("a tall window: the frame down to the window's bottom, the map bigger",
              g2["frameBottom"] >= g2["menuBottom"] - 12 and g2["frame"] > g["frame"] and g2["map"] > g["map"], g2)
        check("... but no taller than it is wide (the whole world is a square: no empty sea above it)", abs(g2["map"] - g2["mapw"]) <= 3, g2)
        page.set_viewport_size({"width": 1366, "height": 641})
        page.wait_for_timeout(600)
        g3 = geo()
        check("back to the small window: as before", abs(g3["frame"] - g["frame"]) <= 2 and abs(g3["map"] - g["map"]) <= 2, [g, g3])

        # the way to the map's own window: a button nobody misses, flashing for a moment, until it is pointed at
        LOOK = """() => { const a = document.getElementById('lf-open'), r = a.getBoundingClientRect(), c = getComputedStyle(a),
            t = document.querySelector('.formfonttitle').getBoundingClientRect(), n = document.querySelector('.formfontdesc').getBoundingClientRect();
            return { text: a.textContent.trim(), size: [r.width, r.height], font: parseFloat(c.fontSize), bold: +c.fontWeight >= 700, color: c.color,
                     back: c.backgroundColor, shadow: c.textShadow, cls: a.className,
                     flash: a.getAnimations().map(x => { const t = x.effect.getTiming(); return [t.duration, t.iterations]; }),
                     clear: r.right <= t.right + 1 && r.left > t.left + 100 && r.bottom <= n.top + 1 }; }"""
        page.evaluate("lfFlash()")
        k = page.evaluate(LOOK)
        check("'Open full window': a bright button at the title, flashing slowly for a moment (not on and on)",
              k["text"] == "Open full window \u2197" and k["size"][1] >= 28 and k["size"][0] >= 120 and k["font"] >= 13 and k["bold"] and k["clear"]
              and k["color"] == "rgb(29, 22, 0)" and k["shadow"] == "none" and len(k["flash"]) == 1 and k["flash"][0][0] >= 1000
              and k["flash"][0][0] * k["flash"][0][1] <= 20000, k)
        page.locator("#lf-open").hover()
        k = page.evaluate(LOOK)
        check("... pointed at, it stops", k["flash"] == [] and k["back"] == "rgb(255, 217, 104)", k)
        page.mouse.move(5, 5)
        k = page.evaluate(LOOK)
        check("... and stays bright", k["flash"] == [] and k["back"] == "rgb(255, 194, 26)", k)
        # a tab opened in the background: it flashes when the page is looked at, not before
        page.evaluate("() => { Object.defineProperty(document, 'hidden', { configurable: true, get: () => true }); lfFlash(); }")
        k0 = page.evaluate(LOOK)["cls"]
        page.evaluate("() => { Object.defineProperty(document, 'hidden', { configurable: true, get: () => false }); document.dispatchEvent(new Event('visibilitychange')); }")
        k1 = page.evaluate(LOOK)["cls"]
        page.evaluate("() => { delete document.hidden; document.getElementById('lf-open').className = ''; document.dispatchEvent(new Event('visibilitychange')); }")
        check("a tab in the background: the button flashes once the page is seen", k0 == "" and k1 == "lf-flash" and page.evaluate(LOOK)["cls"] == "", [k0, k1])

        # Full screen inside the frame sizes the map itself: the page's height does not get in the way
        page.evaluate("""() => { const d = document.getElementById('lf-frame').contentDocument; d.querySelector('.lf-app').classList.add('lf-full'); }""")
        page.wait_for_timeout(300)
        full = page.evaluate("getComputedStyle(document.getElementById('lf-frame').contentDocument.querySelector('.lf-mapwrap')).height")
        page.evaluate("""() => { const d = document.getElementById('lf-frame').contentDocument; d.querySelector('.lf-app').classList.remove('lf-full'); }""")
        page.wait_for_timeout(300)
        g4 = geo()
        check("Full screen and back: the map as tall as before", abs(g4["map"] - g["map"]) <= 2, [full, g, g4])
        check("no JavaScript errors", not errors, errors)
        browser.close()
    print("ALL MERLIN LAYOUT TESTS PASSED" if all(results) else "SOME MERLIN LAYOUT TESTS FAILED")
    return 0 if all(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
