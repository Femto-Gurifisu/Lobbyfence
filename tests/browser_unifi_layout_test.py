"""UniFi OS's page in headless Chromium (as installed, with a stand-in gateway
answering its requests): the map and its panel reach down to the buttons at
the bottom of the window (UniFi's page is LobbyFence alone), they follow the
window's size, and Borderless / Full screen in and out - many times - leave
the map exactly as tall as before (test26 grew it on every switch, so the
map ended up taller than the window and looked zoomed in).
    usage: python3 browser_unifi_layout_test.py
"""
import json
import pathlib

from playwright.sync_api import sync_playwright

import browser_map_test as bmt
from browser_shim_i18n_test import CONFIG, STATUS, SERVERS, WEB

ROOT = pathlib.Path(__file__).resolve().parent.parent
results = []


def check(name, cond, detail=""):
    results.append(bool(cond))
    print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else " (%s)" % detail))


def site(route):
    url = route.request.url.split("?")[0].split("#")[0]
    rel = url.split("router.test", 1)[1]
    if rel == "/":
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
        ctx = browser.new_context(viewport={"width": 1500, "height": 1000})
        ctx.add_init_script("window.LF_TEST_MAPLIBRE_SHA256 = { 'maplibre-gl.mjs': '*', 'maplibre-gl-worker.mjs': '*', 'maplibre-gl.css': '*' };")
        ctx.add_init_script("""Object.defineProperty(window, 'LF', { configurable: true, get: function() { return undefined; },
            set: function(v) { var b = v.boot; v.boot = function() { return b.apply(this, arguments).then(function(x) { window.__lfview = x; return x; }); };
                Object.defineProperty(window, 'LF', { value: v, writable: true, configurable: true }); } });""")
        ctx.route("http://router.test/**", site)
        ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl.mjs", lambda r: r.fulfill(content_type="text/javascript",
                  body=bmt.FAKE_MAPLIBRE, headers={"Access-Control-Allow-Origin": "*"}))
        ctx.route("https://unpkg.com/maplibre-gl@*/dist/*.css", lambda r: r.fulfill(content_type="text/css", body="",
                  headers={"Access-Control-Allow-Origin": "*"}))
        ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl-worker.mjs", lambda r: r.fulfill(content_type="text/javascript",
                  body="", headers={"Access-Control-Allow-Origin": "*"}))
        ctx.route("https://tiles.openfreemap.org/**", lambda r: r.fulfill(content_type="application/json",
                  body=json.dumps(bmt.FAKE_STYLE), headers={"Access-Control-Allow-Origin": "*"}))
        ctx.route("https://api.github.com/**", lambda r: r.fulfill(content_type="application/json", body='{"tag_name": "v1.5.2"}',
                  headers={"Access-Control-Allow-Origin": "*"}))
        page = ctx.new_page()
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.goto("http://router.test/#t=" + "a" * 32)
        page.wait_for_function("window.__lfview && document.querySelector('.lf-mapwrap')", timeout=15000)
        page.wait_for_timeout(600)

        def geo():
            return page.evaluate("""() => { const w = document.querySelector('.lf-mapwrap').getBoundingClientRect(),
                p = document.querySelector('.lf-panel').getBoundingClientRect(), f = document.getElementById('lf-footer').getBoundingClientRect();
                return { map: Math.round(w.height), panel: Math.round(p.height), gap: Math.round(innerHeight - f.bottom),
                         scroll: document.documentElement.scrollHeight - innerHeight }; }""")

        g0 = geo()
        check("the map reaches down to the buttons: no gap under Save & Apply, nothing to scroll",
              0 <= g0["gap"] <= 12 and g0["scroll"] <= 0 and g0["map"] > 0.72 * 1000, g0)
        # (the panel floats over the map's right side, 10 px in from its top and bottom)
        check("the panel follows the map's height", g0["map"] - 24 <= g0["panel"] <= g0["map"], g0)

        heights, inside = [], []
        for mode in ("setBorderless", "setFull") * 3:
            page.evaluate("(m) => window.__lfview[m](true)", mode)
            page.wait_for_timeout(250)
            # (Borderless / Full screen size the map themselves: down to the window's bottom)
            inside.append(page.evaluate("Math.round(innerHeight - document.querySelector('.lf-mapwrap').getBoundingClientRect().bottom)"))
            page.evaluate("(m) => window.__lfview[m](false)", mode)
            page.wait_for_timeout(350)
            heights.append(geo())
        check("in Borderless and Full screen the map reaches down to the window's bottom (its own height doesn't get in the way)", all(0 <= v <= 12 for v in inside), inside)
        check("Borderless and Full screen in and out (3 times each): the map exactly as tall as before, every time",
              all(abs(h["map"] - g0["map"]) <= 2 and h["scroll"] <= 0 for h in heights), [g0] + heights)

        page.set_viewport_size({"width": 1500, "height": 800})
        page.wait_for_timeout(400)
        g1 = geo()
        check("a smaller window: the map shrinks with it, still down to the buttons", 0 <= g1["gap"] <= 12 and g1["scroll"] <= 0 and g1["map"] < g0["map"], g1)
        page.set_viewport_size({"width": 900, "height": 800})
        page.wait_for_timeout(400)
        check("a narrow window (panel under the map): left to the map page's own sizes",
              page.evaluate("document.querySelector('.lf-app').style.getPropertyValue('--lf-maph')") == "", page.evaluate("document.querySelector('.lf-app').style.cssText"))

        # the Debug report's text box: in the page's colours, dark on a dark computer (it was a white box)
        look = '''() => { const t = [...document.querySelectorAll('.lf-debug-text')].find(e => e.offsetParent), c = t && getComputedStyle(t);
            const lum = (v) => { const [r, g, b] = v.match(/[\\d.]+/g).map(Number).slice(0, 3).map(x => (x /= 255) <= .03928 ? x / 12.92 : ((x + .055) / 1.055) ** 2.4); return .2126 * r + .7152 * g + .0722 * b; };
            if (!t) return null; const b = lum(c.backgroundColor), f = lum(c.color); return { back: b, contrast: (Math.max(b, f) + .05) / (Math.min(b, f) + .05) }; }'''
        page.set_viewport_size({"width": 1500, "height": 1000})
        page.evaluate("[...document.querySelectorAll('.lf-tools .lf-btn')].find(b => /Debug/.test(b.textContent)).click()")
        page.wait_for_function("[...document.querySelectorAll('.lf-debug-text')].some(e => e.offsetParent)", timeout=15000)
        seen = {}
        for scheme in ("dark", "light"):
            page.emulate_media(color_scheme=scheme)
            page.wait_for_timeout(100)
            seen[scheme] = page.evaluate(look)
        check("the Debug report's text box follows the page: dark on a dark computer, light on a light one, easy to read",
              seen["dark"]["back"] < 0.05 and seen["light"]["back"] > 0.8 and all(v["contrast"] >= 7 for v in seen.values()), seen)
        pages = ("unifi/www/index.html", "ddwrt/www/index.html", "asuswrt-merlin/www/lobbyfence/app.asp", "freshtomato/www/lobbyfence/app.asp")
        rules = {f: [l for l in (ROOT / f).read_text().splitlines() if l.startswith("textarea.lf-debug-text {")] for f in pages}
        check("...on every router's page", all(len(r) == 1 for r in rules.values()) and len({r[0] for r in rules.values()}) == 1, rules)
        check("no JavaScript errors", not errors, errors)
        browser.close()
    print("ALL UNIFI LAYOUT TESTS PASSED" if all(results) else "SOME UNIFI LAYOUT TESTS FAILED")
    return 0 if all(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
