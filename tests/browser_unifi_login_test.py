"""UniFi OS's page behind UniFi's sign-in, in headless Chromium: a stand-in for
UniFi's web server (https://unifi.test) passes /proxy/network/lobbyfence/ on to
LobbyFence only with UniFi's sign-in cookie, and answers /api/users/self with
UniFi's CSRF token as UniFi does. The page opens there without LobbyFence's
token or its sign-in screen, loads everything from /proxy/network/lobbyfence/ (nothing
from UniFi's own folders), sends UniFi's CSRF token with every request and
takes the new one UniFi gives back; without UniFi's sign-in - or when it ends -
it says to sign in to UniFi again, with a link to UniFi. LobbyFence's own
address with its token works as before.
    usage: python3 browser_unifi_login_test.py
"""
import json
import pathlib

from playwright.sync_api import sync_playwright

import browser_map_test as bmt
from browser_shim_i18n_test import CONFIG, STATUS, SERVERS, WEB

ROOT = pathlib.Path(__file__).resolve().parent.parent
results = []
SEEN = []            # (path, csrf header, first line of the body) of the router link's requests
OTHER = []           # paths asked for outside /proxy/network/lobbyfence/ and /api/users/self
STATE = {"session": True, "csrf": "c1", "expire_after": None, "cgi_calls": 0}
PREFIX = "/proxy/network/lobbyfence/"


def check(name, cond, detail=""):
    results.append(bool(cond))
    print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else " (%s)" % detail))


def signed_in(route):
    return STATE["session"] and "TOKEN=jwt" in (route.request.headers.get("cookie") or "")


def unifi(route):
    url = route.request.url.split("#")[0]
    path = url.split("unifi.test", 1)[1].split("?")[0]
    if path == "/api/users/self":
        if not signed_in(route):
            return route.fulfill(status=401, content_type="application/json", body='{"error":{"code":401}}')
        return route.fulfill(content_type="application/json", body='{"_id":"u1","username":"me"}',
                             headers={"X-Csrf-Token": STATE["csrf"]})
    if not path.startswith(PREFIX):
        OTHER.append(path)
        return route.fulfill(status=404, body="")
    # UniFi's web server: auth.conf first (401 without the sign-in), then LobbyFence's server
    if not signed_in(route):
        return route.fulfill(status=401, content_type="application/json", body='{"error":{"code":401}}')
    rel = "/" + path[len(PREFIX):]
    if rel == "/":
        return route.fulfill(content_type="text/html", body=(ROOT / "unifi/www/index.html").read_text().replace("@LFVER@", "1"))
    if rel.startswith("/lobbyfence/") and rel[len("/lobbyfence/"):] in WEB:
        return route.fulfill(content_type="text/javascript", body=(ROOT / WEB[rel[len("/lobbyfence/"):]]).read_text())
    if rel == "/cgi-bin/lobbyfence.cgi":
        body = route.request.post_data or ""
        first, cmd = (body.split("\n") + ["", ""])[:2]
        SEEN.append((rel, route.request.headers.get("x-csrf-token"), first))
        STATE["cgi_calls"] += 1
        if STATE["expire_after"] is not None and STATE["cgi_calls"] > STATE["expire_after"]:
            return route.fulfill(status=401, content_type="application/json", body='{"error":{"code":401}}')
        # (LobbyFence's CGI: the tokens must match - here as UniFi's web server passes them on)
        if route.request.headers.get("x-csrf-token") != STATE["csrf"]:
            return route.fulfill(content_type="application/json",
                                 body=json.dumps({"error": "UniFi's sign-in check failed - reload the page", "signin": True}))
        ans = {"config": {"text": CONFIG, "staged": False}, "read status": STATUS, "running": {"running": True},
               "read servers z1": {"text": SERVERS}}.get(cmd, {"code": 0, "stdout": "[]", "stderr": ""})
        hdr = {}
        if STATE["cgi_calls"] == 3:
            STATE["csrf"] = "c2"            # UniFi gives a new token: the page must use it from now on
            hdr["X-Updated-Csrf-Token"] = "c2"
        return route.fulfill(content_type="application/json", body=json.dumps(ans), headers=hdr)
    return route.fulfill(status=404, body="")


def own(route):
    url = route.request.url.split("?")[0].split("#")[0]
    rel = url.split("router.test", 1)[1]
    if rel == "/":
        return route.fulfill(content_type="text/html", body=(ROOT / "unifi/www/index.html").read_text().replace("@LFVER@", "1"))
    if rel.startswith("/lobbyfence/") and rel[len("/lobbyfence/"):] in WEB:
        return route.fulfill(content_type="text/javascript", body=(ROOT / WEB[rel[len("/lobbyfence/"):]]).read_text())
    if rel == "/cgi-bin/lobbyfence.cgi":
        first, cmd = ((route.request.post_data or "").split("\n") + ["", ""])[:2]
        if first != "a" * 32:
            return route.fulfill(content_type="application/json", body='{"error":"not signed in","signin":true}')
        ans = {"config": {"text": CONFIG, "staged": False}, "read status": STATUS, "running": {"running": True}}.get(
            cmd, {"code": 0, "stdout": "[]", "stderr": ""})
        return route.fulfill(content_type="application/json", body=json.dumps(ans))
    return route.fulfill(status=404, body="")


def context(p):
    browser = p.chromium.launch()
    ctx = browser.new_context(viewport={"width": 1400, "height": 900}, ignore_https_errors=True)
    ctx.add_init_script("window.LF_TEST_MAPLIBRE_SHA256 = { 'maplibre-gl.mjs': '*', 'maplibre-gl-worker.mjs': '*', 'maplibre-gl.css': '*' };")
    ctx.route("https://unifi.test/**", unifi)
    ctx.route("http://router.test/**", own)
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
    return browser, ctx


def main():
    with sync_playwright() as p:
        browser, ctx = context(p)
        ctx.add_cookies([{"name": "TOKEN", "value": "jwt", "domain": "unifi.test", "path": "/", "secure": True, "httpOnly": True}])
        page = ctx.new_page()
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.goto("https://unifi.test/proxy/network/lobbyfence/")
        page.wait_for_selector(".lf-mapwrap", timeout=20000)
        page.wait_for_timeout(1500)
        check("signed in to UniFi: LobbyFence opens at /proxy/network/lobbyfence/ - no token, no sign-in screen",
              page.locator("#lf-signin").count() == 0 and page.locator(".lf-mapwrap").count() == 1)
        check("everything from /proxy/network/lobbyfence/ (nothing from UniFi's own folders)", not OTHER, OTHER)
        first = SEEN[:3]
        check("UniFi's CSRF token on every request, no LobbyFence token",
              first and all(h == "c1" and f == "unifi" for _, h, f in first), SEEN[:4])
        later = SEEN[3:]
        check("the new CSRF token UniFi gives back is used from then on",
              later and all(h == "c2" for _, h, _ in later), [h for _, h, _ in SEEN])
        router = page.evaluate("window.LF_ROUTER_URL")
        check("Router ↗ goes to UniFi itself", router == "https://unifi.test/", router)
        # UniFi's sign-in ends while the page is open: back to UniFi
        STATE["expire_after"] = STATE["cgi_calls"]
        page.evaluate("""() => window.fetch('cgi-bin/lobbyfence.cgi').catch(() => 0)""")
        # (the page's next status poll gets UniFi's 401)
        page.wait_for_selector("#lf-signin", timeout=30000)
        txt = page.locator("#lf-signin").inner_text()
        href = page.locator("#lf-signin a").get_attribute("href")
        check("UniFi's sign-in ended: 'sign in to UniFi again', with a link to UniFi",
              "Sign in to UniFi again" in txt and href == "https://unifi.test/", (txt, href))
        check("no JavaScript errors", not errors, errors)
        ctx.close()

        # not signed in to UniFi at all (another browser): UniFi's web server turns LobbyFence away
        STATE.update({"session": True, "csrf": "c1", "expire_after": None, "cgi_calls": 0})
        ctx = browser.new_context(ignore_https_errors=True)
        ctx.route("https://unifi.test/**", unifi)
        page = ctx.new_page()
        r = page.goto("https://unifi.test/proxy/network/lobbyfence/")
        check("not signed in to UniFi: /proxy/network/lobbyfence/ answers 401 (UniFi's web server), nothing of LobbyFence's",
              r.status == 401 and "Game servers" not in page.content(), r.status)
        ctx.close()
        browser.close()

        # LobbyFence's own address with its token: as before
        browser, ctx = context(p)
        page = ctx.new_page()
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.goto("http://router.test/#t=" + "a" * 32)
        page.wait_for_selector(".lf-mapwrap", timeout=20000)
        check("LobbyFence's own address with its token: opens as before (relative paths)",
              page.locator("#lf-signin").count() == 0 and page.evaluate("window.LF_CSRF === undefined && !window.LF_UNIFI_LOGIN"))
        # Settings, then the browser's Back: the Map tab again (only the address's #settings -> #map changed)
        page.click("#lf-top a.lft-tab[data-tab=settings]")
        page.wait_for_function("location.hash === '#settings' && !document.querySelector('.lf-mapwrap')", timeout=15000)
        page.wait_for_timeout(800)
        page.go_back()
        page.wait_for_selector(".lf-mapwrap", timeout=15000)
        check("the browser's Back from Settings: the Map tab again",
              page.evaluate("location.hash") in ("#map", "") and page.locator(".lf-mapwrap").count() == 1)
        ctx.clear_cookies()
        page2 = ctx.new_page()
        page2.add_init_script("try { localStorage.clear(); } catch (e) {}")
        page2.goto("http://router.test/")
        page2.wait_for_selector("#lf-signin", timeout=15000)
        check("LobbyFence's own address without the token: the sign-in screen with 'lobbyfence url', as before",
              "lobbyfence url" in page2.locator("#lf-signin").inner_text())
        check("no JavaScript errors", not errors, errors)
        browser.close()
    print("ALL UNIFI LOGIN TESTS PASSED" if all(results) else "SOME UNIFI LOGIN TESTS FAILED")
    return 0 if all(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
