"""Every text in the windows of the other firmwares' pages can be read (UniFi OS,
FreshTomato, DD-WRT, Asuswrt-Merlin: LobbyFence's own page, lf-shim.js), on a dark
and on a light computer, in headless Chromium: its colour against what is behind it
(WCAG's contrast ratio, at least 4.5) - every window the panel opens, with its links
and tabs, the update window with an offer, messages, the bar and the Settings tab.
UniFi's page is opened; the other three must have the same rules for windows.
    usage: python3 browser_shim_text_test.py
"""
import json
import pathlib

from playwright.sync_api import sync_playwright

import browser_map_test as bmt
from browser_shim_i18n_test import CONFIG, STATUS, SERVERS, WEB
from browser_text_test import AUDIT

ROOT = pathlib.Path(__file__).resolve().parent.parent
CORS = {"Access-Control-Allow-Origin": "*"}
results = []
RELEASES = [{"tag_name": "v9.9.9", "draft": False, "prerelease": False, "body": "## What's new\n\n* A **new** thing, see [the page](https://github.com/x/y)\n* `code` too"}]
EXEC = {
    "update check": "offer 1.5.3 9.9.9 lobbyfence-unifi.tar.gz " + "a" * 64 + " 1234567 " + "b" * 32,
    "reports status": json.dumps({"auto": 1, "last": 1770000000, "last_ok": 1, "next": 1770600000, "id": "3f9a1c2e"}),
    "reports preview": "lobbyfence-report 1\nsome text",
    "debug": "LobbyFence debug report\n==== System\nline",
    "ports z1": json.dumps({"zone": "z1", "ports": [{"p": "udp", "port": 9010, "pk": 1200, "srv": 1, "n": 4, "t": 1770000000}]}),
}


def check(name, cond, detail=""):
    results.append(bool(cond))
    print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else " (%s)" % (detail,)))


def site(route):
    rel = route.request.url.split("?")[0].split("#")[0].split("router.test", 1)[1]
    if rel == "/":
        return route.fulfill(content_type="text/html", body=(ROOT / "unifi/www/index.html").read_text().replace("@LFVER@", "1"))
    if rel.startswith("/lobbyfence/") and rel[len("/lobbyfence/"):] in WEB:
        return route.fulfill(content_type="text/javascript", body=(ROOT / WEB[rel[len("/lobbyfence/"):]]).read_text())
    if rel.endswith("lobbyfence.cgi"):
        cmd = (route.request.post_data or "").split("\n")[1]
        ans = {"config": {"text": CONFIG, "staged": False}, "read status": STATUS, "running": {"running": True}, "read servers z1": {"text": SERVERS}}.get(cmd)
        if ans is None:
            ans = {"code": 0, "stdout": EXEC.get(cmd[5:] if cmd.startswith("exec ") else cmd, "[]"), "stderr": ""}
        return route.fulfill(content_type="application/json", body=json.dumps(ans))
    return route.fulfill(status=404, body="")


def github(route):
    return route.fulfill(content_type="application/json", headers=CORS, body=json.dumps(RELEASES[0] if route.request.url.endswith("latest") else RELEASES))


def main():
    pages = {f: (ROOT / f).read_text().splitlines() for f in ("unifi/www/index.html", "ddwrt/www/index.html", "asuswrt-merlin/www/lobbyfence/app.asp", "freshtomato/www/lobbyfence/app.asp")}
    rules = {f: [l for l in t if l.startswith((".cbi-tabmenu", "#modal_overlay", ".alert-message", "textarea.lf-debug-text"))] for f, t in pages.items()}
    check("the four pages have the same rules for windows, tabs, links and messages", len(set(map(tuple, rules.values()))) == 1 and len(rules["unifi/www/index.html"]) > 8,
          {f: len(r) for f, r in rules.items()})
    with sync_playwright() as p:
        browser = p.chromium.launch()
        for scheme in ("dark", "light"):
            ctx = browser.new_context(viewport={"width": 1300, "height": 900}, color_scheme=scheme)
            ctx.add_init_script("window.LF_TEST_MAPLIBRE_SHA256 = { 'maplibre-gl.mjs': '*', 'maplibre-gl-worker.mjs': '*', 'maplibre-gl.css': '*' };")
            ctx.add_init_script("""Object.defineProperty(window, 'LF', { configurable: true, get: function() { return undefined; },
                set: function(v) { var b = v.boot; v.boot = function() { return b.apply(this, arguments).then(function(x) { window.__lfview = x; return x; }); };
                    Object.defineProperty(window, 'LF', { value: v, writable: true, configurable: true }); } });""")
            ctx.route("http://router.test/**", site)
            ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl.mjs", lambda r: r.fulfill(content_type="text/javascript", body=bmt.FAKE_MAPLIBRE, headers=CORS))
            ctx.route("https://unpkg.com/maplibre-gl@*/dist/*.css", lambda r: r.fulfill(content_type="text/css", body="", headers=CORS))
            ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl-worker.mjs", lambda r: r.fulfill(content_type="text/javascript", body="", headers=CORS))
            ctx.route("https://tiles.openfreemap.org/**", lambda r: r.fulfill(content_type="application/json", body=json.dumps(bmt.FAKE_STYLE), headers=CORS))
            ctx.route("https://api.github.com/**", github)
            page = ctx.new_page()
            errors = []
            page.on("pageerror", lambda e: errors.append(str(e)))
            page.goto("http://router.test/#t=" + "a" * 32)
            page.wait_for_function("window.__lfview && document.querySelector('.lf-mapwrap')", timeout=15000)
            page.wait_for_timeout(600)
            for name in ("Ports…", "Change…", "Devices…", "Servers file…", "Share ports…", "Manage lists…", "New zone…", "Check for updates", "Debug…"):
                page.evaluate("(n) => [...document.querySelectorAll('.lf-app button')].find(b => b.textContent.trim() === n && b.getClientRects().length).click()", name)
                try:
                    page.wait_for_function("document.body.classList.contains('modal-overlay-active') && document.querySelector('#modal_overlay .modal').innerText.trim().length > 30", timeout=8000)
                except Exception:
                    check("%s: %s opens" % (scheme, name), False)
                    continue
                page.wait_for_timeout(700)
                if name == "Debug…":
                    page.locator("#modal_overlay .lf-reports-preview").click()
                    page.wait_for_timeout(400)
                r = page.evaluate(AUDIT, "#modal_overlay .modal")
                extra = page.locator("#modal_overlay .modal a").count()
                check("%s: %s - every text stands out (%d checked, %d links)" % (scheme, name, r["seen"], extra), r["seen"] > 3 and not r["low"], r["low"][:8])
                if name == "Check for updates":
                    check("%s: the offer with its links was there" % scheme, extra >= 1 and "9.9.9" in page.locator("#modal_overlay .modal").inner_text())
                if name == "Manage lists…":
                    check("%s: both lists' tabs were there" % scheme, extra == 2)
                page.evaluate("window.LF.ui.hideModal()")
                page.wait_for_timeout(150)
            page.evaluate("""() => ['error', 'warning', 'info'].forEach(k => { const q = document.createElement('p'); q.innerHTML = 'a message with <a href="#x">a link</a>'; window.LF.ui.addNotification(null, q, k); })""")
            r = page.evaluate(AUDIT, "#lf-notices")
            check("%s: messages and their links stand out" % scheme, r["seen"] >= 6 and not r["low"], r["low"][:6] or r["seen"])
            r = page.evaluate(AUDIT, "#lf-top, #lf-footer")
            check("%s: the bar and the buttons stand out" % scheme, r["seen"] >= 5 and not r["low"], r["low"][:6])
            # (GitHub not reached yet: the panel's version line has a link)
            page.evaluate("() => { const v = window.__lfview; v.latestVersion = null; v.askLatest = () => {}; v.renderStatus(); }")
            r = page.evaluate(AUDIT, ".lf-version")
            check("%s: the version line's link stands out" % scheme, page.locator(".lf-version a").count() == 1 and not r["low"], r["low"][:4])
            page.goto("http://router.test/#settings")
            page.reload()
            page.wait_for_function("document.querySelector('#view') && !document.querySelector('#view .spinning') && document.querySelector('#view').innerText.length > 50", timeout=10000)
            r = page.evaluate(AUDIT, "#view")
            check("%s: the Settings tab stands out (%d checked)" % (scheme, r["seen"]), r["seen"] > 20 and not r["low"], r["low"][:8])
            check("%s: no JavaScript errors" % scheme, not errors, errors)
            ctx.close()
        browser.close()
    print("ALL WINDOW TEXT TESTS PASSED" if all(results) else "SOME WINDOW TEXT TESTS FAILED")
    return 0 if all(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
