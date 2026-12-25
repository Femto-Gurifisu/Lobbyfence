"""The Map page in the REAL LuCI framework against a small web server that treats settings as the router's rpcd
does (a removal of something that is not there answers "not found", every answer takes a while) and sends the
page's files as its web server does (Last-Modified and ETag, nothing about keeping them):
- settings changed in quick succession, also while a save is on its way: no failed save, and the router has what
  the page shows;
- the home pin: hidden, it says where to find it again, and "Show home" and a new home location show it;
- after an update of LobbyFence the page loads itself again, and a normal reload runs the new page even though
  the browser still has the old file (install.sh gives the page a new address).
    usage: python3 browser_luci_save_test.py <luci resources dir> <maplibre dist dir>
"""
import copy
import email.utils
import http.server
import json
import pathlib
import random
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time

from playwright.sync_api import sync_playwright

import browser_real_luci_map as real      # (the page around the view, the pretend status and settings)

LUCI, DIST = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
REPO = pathlib.Path(__file__).resolve().parent.parent
VIEW = "luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence"
CORS = {"Access-Control-Allow-Origin": "*"}
results = []


def check(name, cond, detail=""):
    results.append(bool(cond))
    print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else f" ({detail})"), flush=True)


class Router:
    """answers like rpcd's uci.c, `latency` ms late; `www` (a folder) holds the page's files as installed"""

    CONTEXT = {"viewport": {"width": 1400, "height": 950}}

    def __init__(self, latency=100, www=None):
        # (with `www`, the browser keeps files as it normally does: answering for other sites - the map
        # library - would switch its cache off, so there is no map then)
        self.latency, self.www, self.viewpath = latency / 1000.0, www, "lobbyfence/map"
        self.cfg = copy.deepcopy(real.CONFIG)
        self.applied = copy.deepcopy(self.cfg)
        self.status = copy.deepcopy(real.STATUS)
        self.errs, self.asked, self.lock, self.menus = [], [], threading.Lock(), []

    def ubus(self, obj, meth, a):
        c = self.cfg
        if (obj, meth) == ("session", "access"):
            return 0, {"access": True}
        if obj == "uci":
            if a.get("config") not in (None, "lobbyfence"):
                return 0, {"values": {}}
            if meth == "get":
                return 0, {"values": copy.deepcopy(c)}
            if meth == "revert":
                self.cfg = copy.deepcopy(self.applied)
                return 0, {}
            if meth == "changes":
                return 0, {"changes": {"lobbyfence": [["set", "x"]]} if c != self.applied else {}}
            if meth == "set":
                # (nothing to set: "not found" as well - it only looks for the section when it has a value for it)
                if a["section"] not in c or not a.get("values"):
                    return 4, None
                c[a["section"]].update({k: v for k, v in a["values"].items() if v != []})
                return (2, None) if [] in a["values"].values() else (0, {})
            elif meth == "add":
                n = a.get("name") or "cfg%04x" % (len(c) + 1)
                s = c.setdefault(n, {".name": n, ".anonymous": not a.get("name"), ".index": len(c)})
                s[".type"] = a["type"]
                for k, v in (a.get("values") or {}).items():
                    s[k] = (s[k] if isinstance(s.get(k), list) else []) + v if isinstance(v, list) else v      # (lists of a section already there grow)
                return 0, {"section": n}
            elif meth == "delete":
                s = c.get(a.get("section"))
                if s is None:
                    return 4, None
                if a.get("options") is None:
                    del c[a["section"]]
                    return 0, {}
                there = [o for o in a["options"] if o in s]
                for o in there:
                    del s[o]
                return (0, {}) if there else (4, None)
            return 0, {}
        if (obj, meth) == ("file", "exec"):
            cmd = (a.get("params") or [""])[0]
            out = {"live": {"time": 1700000500, "zones": {}}, "devices": [{"mac": "aa:bb:cc:dd:ee:01", "name": "Phone", "ipv4": ["192.168.1.23"], "ipv6": []}]}.get(cmd, {})
            return 0, {"code": 0, "stdout": json.dumps(out)}
        if (obj, meth) == ("file", "read"):
            p = a.get("path", "")
            if p.endswith("status.json"):
                return 0, {"data": json.dumps(self.status)}
            return (0, {"data": "45.10.0.1 in 50.11 8.68 DE 1700000000\n"}) if p.endswith(".servers") else (4, None)
        if obj == "service":
            return 0, {"lobbyfence": {"instances": {"i": {"running": True}}}}
        return 0, {"entries": []} if obj == "file" else {}

    def file(self, path):
        if path.startswith("/luci-static/resources/view/lobbyfence/"):
            rel = path[len("/luci-static/resources/view/lobbyfence/"):]
            return (self.www or REPO / VIEW) / rel
        if path.startswith("/luci-static/resources/"):
            return LUCI / path[len("/luci-static/resources/"):]
        if path.startswith("/luci-static/lobbyfence/"):
            n = path.rsplit("/", 1)[1]
            return next((f for f in (REPO / "freshtomato/www/lobbyfence" / n, REPO / "app-icon" / n, REPO / "luci-app-lobbyfence/htdocs/luci-static/lobbyfence" / n) if f.is_file()), pathlib.Path("/none"))
        return None

    def __enter__(self):
        router = self

        class Web(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *a):
                pass

            def send(self, body, ct="text/plain", code=200, headers=()):
                self.send_response(code)
                for k, v in (("Content-Type", ct), ("Content-Length", str(len(body))), *headers):
                    self.send_header(k, v)
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                path = self.path.split("?")[0]
                f = router.file(path)
                if f is not None:
                    if not f.is_file():
                        return self.send(b"", code=404)
                    st = f.stat()
                    tag, when = '"%x-%x"' % (st.st_size, int(st.st_mtime)), email.utils.formatdate(st.st_mtime, usegmt=True)
                    if "/view/lobbyfence/" in path:
                        router.asked.append(path)
                    if self.headers.get("If-None-Match") == tag:
                        return self.send(b"", code=304, headers=(("ETag", tag), ("Last-Modified", when)))
                    return self.send(f.read_bytes(), "text/javascript" if f.suffix == ".js" else "application/octet-stream", headers=(("ETag", tag), ("Last-Modified", when)))
                if path.endswith("/admin/menu") and router.menus:
                    router.asked.append("menu")
                    return self.send(json.dumps(router.menus.pop(0) if len(router.menus) > 1 else router.menus[0]).encode(), "application/json")
                if "/admin/services/lobbyfence" in path:      # LuCI's page: made anew each time, with the menu entry's view in it
                    router.asked.append("page")
                    return self.send(real.PAGE.replace("lobbyfence/map');", router.viewpath + "');").encode(), "text/html", headers=(("Cache-Control", "no-cache"),))
                return self.send(b"", "text/javascript")

            def do_POST(self):
                m = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"null") if self.path.startswith("/ubus") else self.rfile.read(int(self.headers.get("Content-Length") or 0))
                if not self.path.startswith("/ubus"):
                    return self.send(b'{"token":"t"}', "application/json")
                time.sleep(router.latency)
                out = []
                with router.lock:
                    for q in m if isinstance(m, list) else [m]:
                        if q.get("method") == "list":
                            out.append({"jsonrpc": "2.0", "id": q.get("id"), "result": {}})
                            continue
                        code, res = router.ubus(*q["params"][1:])
                        out.append({"jsonrpc": "2.0", "id": q.get("id"), "result": [code] if res is None else [code, res]})
                self.send(json.dumps(out if isinstance(m, list) else out[0]).encode(), "application/json")

        class Server(http.server.ThreadingHTTPServer):
            daemon_threads = True

            def handle_error(self, *a):      # (a page left while an answer was on its way)
                pass

        self.srv = Server(("127.0.0.1", 0), Web)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.browser = PW.chromium.launch()
        self.page = self.browser.new_context(**self.CONTEXT).new_page()
        self.page.on("pageerror", lambda e: self.errs.append(str(e)))

        def dist(route):
            f = DIST / route.request.url.split("/dist/")[1].split("?")[0]
            route.fulfill(status=200 if f.exists() else 404, body=f.read_bytes() if f.exists() else b"", content_type="text/css" if f.suffix == ".css" else "text/javascript", headers=CORS)
        if not self.www:
            self.page.route("https://**", lambda r: r.abort())
            self.page.route("https://unpkg.com/maplibre-gl@*/dist/*", dist)
            self.page.route("https://tiles.openfreemap.org/styles/positron", lambda r: r.fulfill(content_type="application/json", headers=CORS,
                            body=json.dumps({"version": 8, "sources": {}, "layers": [{"id": "background", "type": "background"}]})))
        self.page.goto("http://127.0.0.1:%d/cgi-bin/luci/admin/services/lobbyfence/map" % self.srv.server_port)
        self.ready()
        return self

    def __exit__(self, *a):
        self.browser.close()
        self.srv.shutdown()
        self.srv.server_close()

    def ready(self):
        if self.www:
            return self.page.wait_for_function("window.pageVersion && document.querySelector('.lf-app')", timeout=30000)
        self.page.wait_for_function("document.querySelector('.lf-app') && document.querySelector('.maplibregl-canvas') && document.querySelector('.lf-panel').innerText.includes('Running')", timeout=30000)

    def v(self, js):
        return self.page.evaluate("() => L.require('view.%s').then(v => L.require('uci').then(u => { %s }))" % (self.viewpath.replace("/", "."), js))

    def red(self):
        return [t.strip().replace("\n", " ")[:160] for t in self.page.locator(".alert-message").all_inner_texts()]

    def settled(self, extra=0):
        self.page.wait_for_timeout(2400 + int(self.latency * 5000) + extra)

    def pin(self):
        return self.v("return [ !!v.home(), v.homePin(), v.map.getLayer('lf-home') ? v.map.querySourceFeatures('lf-home').length > 0 : false ]")

    def agree(self):
        """page and router have the same settings, the zone list is right and nothing is left unsaved"""
        page = self.v("""const o = {}; u.sections('lobbyfence').forEach(s => { const c = Object.assign({}, u.get('lobbyfence', s['.name'])); for (const k in c) if (k[0] === '.') delete c[k]; o[s['.name']] = c; });
            return { cfg: o, zones: [ ...v.zoneSelect.options ].map(x => x.value).filter(Boolean).sort(), left: [ u.state.changes, u.state.deletes, u.state.creates ].map(x => JSON.stringify(x.lobbyfence || {})).filter(x => x !== '{}') }""")
        router = {k: {a: b for a, b in s.items() if a[0] != "."} for k, s in self.cfg.items()}
        zones = sorted(k for k, s in self.cfg.items() if s[".type"] == "zone")
        return [] if page["cfg"] == router and page["zones"] == zones and not page["left"] and not self.red() and not self.errs else [page, router, zones, self.red(), self.errs]


class ZonesPage(Router):
    def __init__(self, latency):
        Router.__init__(self, latency)
        self.viewpath = "lobbyfence/zones"

    def ready(self):
        self.page.wait_for_selector(".cbi-button-edit", timeout=30000)
        self.page.wait_for_timeout(500)


SET = "u.set('lobbyfence', v.zone, %s); v.stage()"
CHANGES = [
    "v.setHomePin(true)", "v.setHomePin(false)", "v.setHome(50.11, 8.68, 'A')", "v.setHome(40.4, -3.7, 'B')", "v.setHome(null)",
    "if (v.zone) { v.placeCircle({ lat: 40 + Math.random() * 10, lon: 5 + Math.random() * 10 }, 300); v.stage(); }",
    "if (v.zone && (v.circles[v.zone] || []).length) { v.select('circle', 0); v.deleteSelected(); }",
    "if (v.zone) { " + SET % "'lag', '1'" + " }", "if (v.zone) { u.unset('lobbyfence', v.zone, 'lag'); v.stage(); }",
    "if (v.zone) { " + SET % "'mode', 'monitor'" + " }", "if (v.zone) { " + SET % "'mode', 'enforce'" + " }",
    "v.renderStatus(); v.renderRegions(); v.updateNotice()", "v.handleSave()", "v.handleSaveApply = null; if (v.zone) v.deleteZone(v.zone)",
    """v.openNewZone(); const m = document.querySelector('.modal'), pick = (re, vals) => { const s = [ ...m.querySelectorAll('select') ].find(x => [ ...x.options ].some(o => re.test(o.value)));
        if (s) { s.value = [ ...s.options ].find(o => re.test(o.value)).value; s.dispatchEvent(new Event('change', { bubbles: true })); } };
        const go = n => { if (n && ![ ...m.querySelectorAll('option') ].some(o => /aa:bb/i.test(o.value))) return setTimeout(() => go(n - 1), 50);
            pick(/^fortnite$/); pick(/^pc$/); pick(/192\\.168|aa:bb/i); const d = m.querySelector('.lf-nz-draw'); d.checked = true; d.dispatchEvent(new Event('change', { bubbles: true }));
            [ ...m.querySelectorAll('button') ].find(b => /Create zone/.test(b.textContent)).click(); window.__zonesmade = (window.__zonesmade || 0) + !document.body.classList.contains('modal-overlay-active');
            if (document.body.classList.contains('modal-overlay-active')) L.ui.hideModal(); }; go(40)""",
]


def main():
    # ---- the pin switched on and off again while the change before is being saved
    bad = []
    for latency in (60, 300):
        with Router(latency) as r:
            r.v("v.setHome(50.11, 8.68, 'Home town')")
            r.settled()
            for gap in (100, 450, 700):
                for clicks in (("false", "true"), ("false", "true", "false"), ("true", "false", "true")):      # (shown, hidden, shown at the end)
                    for on in clicks:
                        r.v("v.setHomePin(%s)" % on)
                        r.page.wait_for_timeout(gap)
                    r.settled()
                    want = clicks[-1] == "true"
                    if r.agree() or r.pin() != [True, want, want] or (r.cfg["globals"].get("home_pin") != "0") != want:
                        bad.append([latency, gap, clicks, r.pin(), r.agree()])
    check("the home pin switched on and off quickly: every save works, and home is still there", not bad, bad[:1])

    # ---- the Zones page saves every change by itself; LuCI then forgets the settings and reads them again. "Edit"
    # pressed at that moment: "Cannot read properties of null (reading '.name')"
    bad = []
    for after in (50, 200, 350):
        with ZonesPage(400) as r:
            r.page.locator("[data-name=log_blocked] input[type=checkbox]").first.click()
            for _ in range(200):
                if r.cfg["globals"].get("log_blocked") == "1":
                    break
                r.page.wait_for_timeout(20)
            r.page.wait_for_timeout(after)      # (the settings are being read again)
            r.page.locator(".cbi-button-edit").first.click()
            r.page.wait_for_timeout(1500)
            shown = r.page.evaluate("document.body.classList.contains('modal-overlay-active') && document.querySelector('.modal').innerText.length")
            if r.errs or r.red() or not shown or r.cfg["globals"].get("log_blocked") != "1":
                bad.append([after, r.errs[:1], r.red()[:1], shown])
    check("Zones page: Edit pressed right after a change opens the zone", not bad, bad)

    # ---- everything else, at random, in quick succession
    bad, made = [], 0
    for seed in range(1, 7):
        rnd = random.Random(seed)
        with Router(rnd.choice([40, 200, 500])) as r:
            for _ in range(24):
                r.v(rnd.choice(CHANGES))
                r.page.wait_for_timeout(rnd.choice([20, 90, 200, 420, 460, 640, 900]))
            r.settled(800)
            made += r.page.evaluate("window.__zonesmade || 0")
            if r.agree():
                bad.append([seed, r.agree()])
    check("settings, zones and shapes changed in quick succession: the router ends up with what the page shows", not bad and made, [made, json.dumps(bad[:1])[:900]])

    with Router(100) as r:
        # ---- a hidden pin is easy to get back
        p = r.page
        r.v("v.setHome(50.11, 8.68, 'Home town')")
        r.settled()
        r.v("v.openHomePopup()")
        p.locator(".lf-homepop button", has_text="Hide pin").click()
        said = p.locator(".lf-flash").all_inner_texts()
        r.settled()
        check("Hide pin: hidden, and the page says where to show it again", r.pin() == [True, False, False] and said and "View shows the pin again" in said[0], [r.pin(), said])
        p.get_by_role("button", name="View").first.click()
        p.locator(".lf-menu .lf-mitem", has_text="Home pin").locator("input").check()
        r.v("v.toggleViewMenu(false)")
        r.settled()
        check("View > Home pin shows it again, also on the router", r.pin() == [True, True, True] and "home_pin" not in r.cfg["globals"], [r.pin(), r.cfg["globals"]])
        r.v("v.setHomePin(false)")
        r.settled()
        r.v("v.openHome()")
        p.get_by_role("button", name="Show home").click()
        r.settled()
        shown = r.pin()
        r.v("v.setHomePin(false)")
        r.settled()
        r.v("v.setHome(48.1, 11.6, 'Other town')")
        r.settled()
        check("Show home and a new home location show a hidden pin", shown == [True, True, True] and r.pin() == [True, True, True] and not r.agree(), [shown, r.pin(), r.agree()])

        # ---- updated while the page is open
        p.evaluate("window.oldPage = true")
        r.v("return v.refresh()")
        r.v("v.openHome()")
        r.status["version"] = "1.0.1"
        r.v("return v.refresh()")
        p.wait_for_timeout(500)
        said = p.locator(".lf-flash").all_inner_texts()
        check("LobbyFence updated while a window is open: the page waits, and says so", p.evaluate("window.oldPage") and any("1.0.1 installed" in s for s in said), said)
        p.evaluate("L.ui.hideModal()")
        with p.expect_navigation():
            r.v("v.refresh()")
        r.ready()
        p.evaluate("window.newPage = true")
        r.v("return v.refresh()")
        r.v("return v.refresh()")
        p.wait_for_timeout(600)
        check("...then it loads itself again, once", p.evaluate("!window.oldPage && window.newPage") and not p.locator(".lf-flash").count() and not r.errs, r.errs)

    with Router(100) as r:
        # ---- LuCI's "Save": the changes are on the router, not applied
        p = r.page
        note = lambda: p.locator(".lf-notice").first.inner_text()
        r.v("v.setHome(50.11, 8.68, 'Home town')")
        r.v("return v.handleSave()")
        r.settled()
        r.v("return v.refresh()")
        said, held = note(), r.v("return v.unapplied()")
        r.v("v.openUpdate()")
        p.wait_for_timeout(300)
        upd = p.locator(".modal").inner_text()
        p.evaluate("L.ui.hideModal()")
        check("Save alone: the page still says Save & Apply is needed, and does not update before",
              "press Save & Apply" in said and held and "Save & Apply your changes before updating" in upd, [said, held, upd[:200]])
        r.applied = copy.deepcopy(r.cfg)
        r.v("return v.handleSave()")
        r.settled()
        check("...and no more once the router has nothing waiting", "Save & Apply" not in note() and not r.v("return v.unapplied()"), note())

        # ---- a save the router refuses
        ubus = r.ubus
        r.ubus = lambda obj, meth, a: (6, None) if obj == "uci" and meth in ("set", "add", "delete") else ubus(obj, meth, a)
        r.v("v.setHome(48.1, 11.6, 'Other town')")
        failed = r.v("return v.handleSave().then(() => 'saved', () => 'refused')")
        p.wait_for_timeout(300)
        said = note()
        r.ubus = ubus
        r.v("return v.handleSave()")
        r.settled()
        check("a refused save: not \"Saving...\" for ever, and the next one brings the change along",
              failed == "refused" and "Saving" not in said and r.cfg["globals"].get("home_label") == "Other town" and not r.v("return v.saving"), [failed, said, r.cfg["globals"]])

    with Router(300) as r:
        # ---- "Reset" while a change is still on its way
        r.v("window.oldPage = true; v.setHome(48.1, 11.6, 'Other town'); return 1")
        r.page.wait_for_timeout(500)
        r.v("v.handleReset(); return 1")
        r.page.wait_for_function("!window.oldPage", timeout=15000)
        r.ready()
        r.page.wait_for_timeout(1000)
        check("Reset while a change is being saved: thrown away, on the router too, and the page loads anew",
              r.cfg == r.applied and "home" not in r.cfg["globals"] and not r.v("return !!v.home()") and not r.errs, [r.cfg["globals"], r.errs])

    # ---- LuCI was open before LobbyFence was installed: it goes on with the menu it has
    without = {"title": "", "children": {"admin": {"title": "", "children": {"status": {"title": "Status", "children": {}}, "services": {"title": "Services", "order": 40}}}}}
    with_it = copy.deepcopy(without)
    with_it["children"]["admin"]["children"]["services"]["children"] = {"lobbyfence": {"title": "LobbyFence", "children": {"map": {"title": "Map"}, "zones": {"title": "Zones"}}}}
    for menus, what in (([without, with_it], "a menu from before the install is fetched anew: the page loads once more"),
                        ([without], "a menu that stays without LobbyFence: one try, and the page works"),
                        ([with_it], "a menu with LobbyFence in it: nothing of that")):
        with Router(50) as r:
            r.page.wait_for_timeout(300)
            r.menus = list(menus)
            r.asked.clear()
            r.page.evaluate("sessionStorage.clear()")
            r.page.reload()
            r.page.wait_for_timeout(1500)
            r.ready()
            r.page.wait_for_timeout(1500)
            pages, asked = r.asked.count("page"), r.asked.count("menu")
            has = r.v("return L.ui.menu.load().then(t => !!((t.children.admin.children.services.children || {}).lobbyfence))")
            check(what, (pages, has) == ((1, True) if menus == [with_it] else (2, len(menus) > 1)) and not r.errs, [pages, asked, has, r.errs])

    # ---- the browser's old copy of the page after an update, with the installer's own page_address()
    tmp = pathlib.Path(tempfile.mkdtemp())
    www, menu = tmp / "www", tmp / "menu.json"
    www.mkdir()
    fn = re.search(r"\npage_address\(\) \{\n.*?\n\}\n", (REPO / "install.sh").read_text(), re.S).group(0)
    fn = fn.replace("/www/luci-static/resources/view/lobbyfence", str(www)).replace("/usr/share/luci/menu.d/luci-app-lobbyfence.json", str(menu))

    def put(which, days, address):
        """a version's files as the installer leaves them, `days` old; the view LuCI's menu opens"""
        shutil.copy(REPO / "luci-app-lobbyfence/root/usr/share/luci/menu.d/luci-app-lobbyfence.json", menu)
        for n in ("map.js", "zones.js"):
            (www / n).write_text((REPO / VIEW / n).read_text().replace("return view.extend({", "window.pageVersion = '%s';\nreturn view.extend({" % which, 1))
            subprocess.run(["touch", "-d", "%d days ago" % days, str(www / n)], check=True)
        if address:
            subprocess.run(["sh", "-e", "-c", fn + "page_address"], check=True)
        return json.loads(menu.read_text())["admin/services/lobbyfence/map"]["action"]["path"]

    for address in (False, True):
        r = Router(20, www)
        r.viewpath = first = put("old", 14, address)
        with r:
            before = r.page.evaluate("window.pageVersion")
            r.viewpath = second = put("new", 0, address)
            r.page.reload()
            r.ready()
            after = r.page.evaluate("window.pageVersion")
        if not address:
            check("(as LuCI does it by itself, a normal reload after an update still runs the old page)", [before, after] == ["old", "old"], [before, after])
        else:
            check("after an update a normal reload runs the new page: the installer gave it a new address",
                  [before, after] == ["old", "new"] and first != second and re.fullmatch(r"lobbyfence/v[0-9a-f]{8}/map", second), [before, after, first, second])
    shutil.rmtree(tmp)


if __name__ == "__main__":
    with sync_playwright() as PW:
        main()
    print("ALL LUCI SAVE TESTS PASSED" if all(results) else "%d FAILED" % results.count(False))
    sys.exit(0 if all(results) else 1)
