"""Settings on the other firmwares' pages (UniFi OS, FreshTomato, DD-WRT: lf-shim.js) with a router
that takes its time: each request half a second and more, several of them at once. What the page
shows has to be what the router ends up with -
  - two settings changed one after the other, the second while the first is still being saved
  - Save & Apply pressed in that moment; the tab changed in that moment
  - Reset pressed right after a change, and while it is being saved: nothing is left waiting
  - a save the router refused goes along with the next change, and so does one whose request got lost
  - two windows: settings applied in one of them show in the other as well
In headless Chromium, UniFi's page, the Settings tab and the map.
    usage: python3 browser_shim_save_test.py
"""
import json
import pathlib
import re
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from playwright.sync_api import sync_playwright

import browser_map_test as bmt
from browser_shim_i18n_test import CONFIG, STATUS, SERVERS, WEB

ROOT = pathlib.Path(__file__).resolve().parent.parent
CORS = {"Access-Control-Allow-Origin": "*"}
results = []


def check(name, cond, detail=""):
    results.append(bool(cond))
    print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else " (%s)" % str(detail)[:700]), flush=True)


class Router:
    """the settings as the CGI keeps them: a file, and next to it the changes waiting for Save & Apply"""
    slow = {"config": 0.7, "stage": 0.8, "apply": 0.6, "revert": 0.6}

    def __init__(self):
        self.lock = threading.Lock()
        self.fresh()

    def fresh(self):
        self.applied, self.waiting, self.refuse, self.lose, self.log = CONFIG, None, 0, 0, []
        self.no = 1     # (the settings' number in the status: one more with every change - lobbyfence, conf_number)

    def ask(self, cmd, data):
        name = cmd.split(" ")[0]
        t = self.slow.get(name, 0.02)
        if name == "stage" and self.lose:
            self.lose -= 1
            self.log.append("lost")
            time.sleep(25)      # (nobody ever hears of it)
            return b""
        time.sleep(t / 2)
        with self.lock:
            self.log.append(cmd[:40])
            if name == "config":
                a = {"text": self.waiting or self.applied, "staged": bool(self.waiting)}
            elif name == "stage":
                if self.refuse:
                    self.refuse -= 1
                    a = {"error": "the router's flash is full"}
                elif int(cmd.split(" ")[1]) != len(data.encode()):
                    a = {"error": "incomplete"}
                else:
                    self.waiting = data if data.strip() != self.applied.strip() else None
                    a = {"staged": bool(self.waiting)}
            elif name == "apply":
                self.no += bool(self.waiting)
                self.applied, self.waiting = self.waiting or self.applied, None
                a = {"code": 0, "stdout": "", "stderr": ""}
            elif name == "revert":
                self.waiting = None
                a = {"code": 0, "stdout": "", "stderr": ""}
            else:
                a = {"read status": dict(STATUS, conf=self.no), "running": {"running": True}, "read servers z1": {"text": SERVERS}}.get(cmd, {"code": 0, "stdout": "[]", "stderr": ""})
        time.sleep(t / 2)
        return json.dumps(a).encode()

    def quiet(self, sec=1.2):
        """nothing asked for a while (the page's own polling left out)"""
        n = -1
        while True:
            k = len([c for c in self.log if c.split(" ")[0] in self.slow])
            if k == n:
                return
            n = k
            time.sleep(sec)


router = Router()


class Web(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def answer(self, ctype, body, code=200):
        try:
            self.send_response(code)
            for k, v in (("Content-Type", ctype), ("Content-Length", str(len(body))), ("Cache-Control", "no-store")):
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self):
        rel = self.path.split("?")[0]
        if rel == "/":
            return self.answer("text/html", (ROOT / "unifi/www/index.html").read_text().replace("@LFVER@", "1").encode())
        f = WEB.get(rel[len("/lobbyfence/"):]) if rel.startswith("/lobbyfence/") else None
        self.answer("text/javascript", (ROOT / f).read_bytes()) if f else self.answer("text/plain", b"", 404)

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()
        _, cmd, data = (body.split("\n", 2) + ["", ""])[:3]
        self.answer("application/json", router.ask(cmd, data))


def value(text, opt):
    m = re.search(r"option %s '(.*)'" % opt, (text or "").split("config zone")[0])
    return m[1] if m else None


def main():
    srv = ThreadingHTTPServer(("127.0.0.1", 0), Web)
    srv.daemon_threads = True
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    base = "http://127.0.0.1:%d/" % srv.server_address[1]
    with sync_playwright() as p:
        browser = p.chromium.launch()
        ctx = browser.new_context(viewport={"width": 1300, "height": 900})
        ctx.add_init_script("window.LF_TEST_MAPLIBRE_SHA256 = { 'maplibre-gl.mjs': '*', 'maplibre-gl-worker.mjs': '*', 'maplibre-gl.css': '*' };")
        ctx.add_init_script("""Object.defineProperty(window, 'LF', { configurable: true, get: function() { return undefined; },
            set: function(v) { var b = v.boot; v.boot = function() { return b.apply(this, arguments).then(function(x) { window.__lfview = x; return x; }); };
                Object.defineProperty(window, 'LF', { value: v, writable: true, configurable: true }); } });""")
        ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl.mjs", lambda r: r.fulfill(content_type="text/javascript", body=bmt.FAKE_MAPLIBRE, headers=CORS))
        ctx.route("https://unpkg.com/maplibre-gl@*/dist/*.css", lambda r: r.fulfill(content_type="text/css", body="", headers=CORS))
        ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl-worker.mjs", lambda r: r.fulfill(content_type="text/javascript", body="", headers=CORS))
        ctx.route("https://tiles.openfreemap.org/**", lambda r: r.fulfill(content_type="application/json", body=json.dumps(bmt.FAKE_STYLE), headers=CORS))
        ctx.route("https://api.github.com/**", lambda r: r.fulfill(content_type="application/json", body="[]", headers=CORS))
        errors, pages = [], []

        def fresh(tab, ready):
            """a router with the settings as they were, and the page opened anew"""
            for old in pages:
                old.close()
            pages.clear()
            router.quiet(0.5)
            router.fresh()
            page = ctx.new_page()
            pages.append(page)
            page.on("pageerror", lambda e: errors.append(str(e)))
            page.goto(base + "#t=" + "a" * 32)
            page.wait_for_selector("a.lft-tab.active", timeout=20000)
            if tab != "map":
                page.click("a.lft-tab[data-tab=%s]" % tab)
            page.wait_for_selector(ready, timeout=20000)
            page.wait_for_timeout(400)
            router.quiet(0.8)
            router.log.clear()
            return page

        def settings():
            return fresh("settings", ".lfs [data-section=globals]")

        interval = "[data-section=globals] input[data-opt=interval]"
        logged = "[data-section=globals] input[data-opt=log_blocked]"

        # (the page saves 0.6 s after a change: with the settings as the router has them - 'config' - and then 'stage')
        page = settings()
        page.fill(interval, "31")
        page.wait_for_timeout(640)
        page.click(logged)
        page.wait_for_timeout(700)
        router.quiet()
        check("a second setting changed while the first is being saved: the router has both",
              (value(router.waiting, "interval"), value(router.waiting, "log_blocked")) == ("31", "1"), (router.waiting, router.log))
        page.wait_for_timeout(200)
        check("...and the page shows both", page.input_value(interval) == "31" and page.is_checked(logged))

        page = settings()
        page.fill(interval, "32")
        page.wait_for_timeout(750)
        page.click("#lf-apply")
        try:
            page.wait_for_function("document.body.innerText.includes('Configuration changes applied')", timeout=15000)
            ok = True
        except Exception:
            ok = page.evaluate("document.body.innerText").replace("\n", " ")[-300:]
        router.quiet()
        check("Save & Apply pressed while a change is being saved: it is applied", ok is True and value(router.applied, "interval") == "32" and not router.waiting,
              (ok, value(router.applied, "interval"), router.waiting and value(router.waiting, "interval"), router.log))

        for pause, when in ((80, "right after a change"), (750, "while a change is being saved"), (1500, "while a change is on its way to the router")):
            page = settings()
            page.fill(interval, "33")
            page.wait_for_timeout(pause)
            page.click("#lf-reset")
            page.wait_for_timeout(2500)
            router.quiet()
            page.wait_for_selector(".lfs [data-section=globals]", timeout=15000)
            page.wait_for_timeout(300)
            check("Reset %s: nothing is left waiting, and the page shows the old value" % when,
                  router.waiting is None and value(router.applied, "interval") is None and page.input_value(interval) == "", (router.waiting, page.input_value(interval), router.log))

        page = settings()
        page.fill(interval, "34")
        page.wait_for_timeout(750)
        page.click("a.lft-tab[data-tab=map]")
        page.wait_for_selector(".lf-app", timeout=20000)
        router.quiet()
        check("the tab changed while a change is being saved: the change is kept", value(router.waiting, "interval") == "34", (router.waiting, router.log))

        page = settings()
        router.refuse = 1
        page.fill(interval, "36")
        try:
            page.wait_for_function("document.body.innerText.includes('flash is full')", timeout=8000)
            said = True
        except Exception:
            said = False
        page.click(logged)
        page.wait_for_timeout(700)
        router.quiet()
        check("a change the router refused: the page says why, and it goes along with the next one",
              said and (value(router.waiting, "interval"), value(router.waiting, "log_blocked")) == ("36", "1"), (said, router.waiting))

        page = settings()
        page.clock.install()
        router.lose = 1
        page.fill(interval, "37")
        for _ in range(100):
            if "lost" in router.log:
                break
            page.wait_for_timeout(50)
        page.click(logged)
        page.wait_for_timeout(1500)
        held = value(router.waiting, "log_blocked")
        page.clock.fast_forward(31000)
        page.wait_for_timeout(300)
        page.clock.fast_forward(1000)
        page.wait_for_timeout(500)
        router.quiet()
        check("a request that got lost: given up after half a minute, and its change goes along with the next one",
              held is None and (value(router.waiting, "interval"), value(router.waiting, "log_blocked")) == ("37", "1"), (held, router.waiting, router.log))

        # the map page: the same, with its own controls
        page = fresh("map", ".lf-app .lf-panel")
        page.wait_for_timeout(800)
        edit = "(mode) => { window.LF.uci.set('lobbyfence', 'z1', 'mode', mode); window.__lfview.stage(); }"      # (what its controls do)
        page.evaluate(edit, "monitor")
        page.wait_for_timeout(450)
        page.click("#lf-apply")
        page.wait_for_timeout(3000)
        router.quiet()
        check("the map: Save & Apply while a change is being saved: it is applied", "option mode 'monitor'" in router.applied and not router.waiting, (router.applied, router.waiting, router.log))
        page = fresh("map", ".lf-app .lf-panel")
        page.wait_for_timeout(800)
        page.evaluate(edit, "monitor")
        page.wait_for_timeout(450)
        page.click("#lf-reset")
        page.wait_for_timeout(2500)
        router.quiet()
        check("the map: Reset while a change is being saved: nothing is left waiting", "option mode 'monitor'" not in router.applied and router.waiting is None, (router.waiting, router.log))
        # two windows with LobbyFence open: what is applied in one of them shows in the other (it said "Monitor" for good)
        def second(tab, ready):
            page = ctx.new_page()
            pages.append(page)
            page.on("pageerror", lambda e: errors.append(str(e)))
            page.goto(base + "#t=" + "a" * 32)
            page.wait_for_selector("a.lft-tab.active", timeout=20000)
            if tab != "map":
                page.click("a.lft-tab[data-tab=%s]" % tab)
            page.wait_for_selector(ready, timeout=20000)
            page.wait_for_timeout(1500)
            page.evaluate("window.__mark = 1")
            return page

        def shows(page, mode, sec=20):
            """the page was loaded anew and has this mode"""
            for _ in range(sec * 5):
                try:
                    if page.evaluate("(m) => !window.__mark && !!window.LF && window.LF.uci.get('lobbyfence', 'z1', 'mode') === m", mode):
                        return True
                except Exception:       # (just loading)
                    pass
                page.wait_for_timeout(200)
            return False

        one = fresh("map", ".lf-app .lf-panel")
        two = second("map", ".lf-app .lf-panel")
        was = two.evaluate("window.LF.uci.get('lobbyfence', 'z1', 'mode')")
        two.evaluate("window.__lfview.drawMode = 'polygon'")
        one.evaluate(edit, "monitor")
        one.wait_for_timeout(1500)
        one.click("#lf-apply")
        two.wait_for_timeout(9000)
        check("two windows: while a shape is being drawn in the second one it stays as it is", was != "monitor" and two.evaluate("window.__mark") == 1, was)
        two.evaluate("window.__lfview.drawMode = null")
        check("...and after that it shows what was applied in the first one", shows(two, "monitor"), router.log[-12:])
        one.wait_for_timeout(500)
        one.evaluate("window.__mark = 1")
        two.evaluate("window.__mark = 1")
        one.wait_for_timeout(12000)
        check("...once: neither of them goes on loading itself", one.evaluate("window.__mark") == 1 and two.evaluate("window.__mark") == 1, router.log[-12:])

        one = fresh("map", ".lf-app .lf-panel")
        two = second("settings", ".lfs [data-section=globals]")
        one.evaluate(edit, "monitor")
        one.wait_for_timeout(1500)
        one.click("#lf-apply")
        one.wait_for_timeout(3000)
        back = "document.dispatchEvent(new Event('visibilitychange'))"
        two.evaluate("window.LF.uci.dirty = true; " + back)
        two.wait_for_timeout(2500)
        check("two windows: the Settings tab with a change of its own stays as it is", two.evaluate("window.__mark") == 1)
        two.evaluate("window.LF.uci.dirty = false; " + back)
        check("...without one it shows what was applied in the other window, when it is looked at again", shows(two, "monitor"), router.log[-12:])
        two.evaluate("window.__mark = 1; " + back)
        two.wait_for_timeout(2500)
        check("...and does nothing when nothing has changed", two.evaluate("window.__mark") == 1)
        check("no JavaScript errors", not errors, errors)
        browser.close()
    print("ALL SLOW-ROUTER SAVE TESTS PASSED" if all(results) else "SOME SLOW-ROUTER SAVE TESTS FAILED")
    return 0 if all(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
