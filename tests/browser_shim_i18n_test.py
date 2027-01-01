"""The other firmwares' pages in another language, in headless Chromium: the
pages as installed (FreshTomato's and Merlin's app.asp, DD-WRT's index.html)
with lf-shim.js, lf-i18n.js and the catalog, and a stand-in router answering
the page's requests (config, status, servers). Which language each takes:
  FreshTomato - the browser's (it has no language setting)
  Merlin      - the router's (preferred_lang, put into the page by the router)
  DD-WRT      - the router's (nvram language, in the link from My Page)
and that the page around the map (tabs, buttons, their titles) and the map
and settings tabs show no English left over.
    usage: python3 browser_shim_i18n_test.py [language]   (default: every catalog)
"""
import json
import pathlib
import re
import sys

from playwright.sync_api import sync_playwright

from browser_i18n_test import english_words, words, KEEP
import browser_map_test as bmt

ROOT = pathlib.Path(__file__).resolve().parent.parent
LANGS = sys.argv[1:] or sorted(p.stem for p in (ROOT / "i18n").glob("*.json")) + ["en"]   # (en: the router's language is English - it stays English)
# what each firmware calls the language, by catalog
MERLIN_CODE = {"en": "EN", "zh-cn": "CN", "zh-tw": "TW", "de": "DE", "es": "ES", "fr": "FR", "ja": "JP", "ko": "KR", "pt-br": "BR", "ru": "RU", "it": "IT",
               "tr": "TR"}
DDWRT_CODE = {"en": "english", "zh-cn": "chinese_simplified", "zh-tw": "chinese_traditional", "de": "german", "es": "spanish", "fr": "french",
              "ja": "japanese", "ko": "korean", "pt-br": "portuguese_braz", "ru": "russian", "it": "italian", "tr": "turkish"}
BROWSER_CODE = {"en": "en-US", "zh-cn": "zh-CN", "zh-tw": "zh-TW", "pt-br": "pt-BR"}

CONFIG = """config globals 'globals'
	option enabled '1'

config zone 'z1'
	option enabled '1'
	option label 'Z1'
	option mode 'enforce'
	list device '192.168.1.23'
	list remote_port '1024-65535'
	list circle '50.11,8.68,800'

config zone 'fn'
	option enabled '0'
	option label 'Fortnite'
	option game 'fortnite'
	option mode 'enforce'
	list device '192.168.1.30'
"""
STATUS = {"version": "1.5.4", "enabled": True, "active": True, "updated": 1, "interval": 20, "daemon": True,
          "geo": {"last_ok": 1, "pending": 0, "error": ""},
          "zones": [{"id": "z1", "label": "Z1", "enabled": True, "mode": "enforce", "strict": False, "region": True, "servers": 1,
                     "inside": 1, "outside": 0, "pending": 0, "unlocatable": 0, "packets": 10, "blocked": 0, "devices": ["192.168.1.23"], "macs": 0}]}
SERVERS = "45.10.0.1 in 50.11 8.68 DE 1700000000\n"

FIRMWARES = {
    # name: (page path on the router, file in the repo, web folder in the repo -> URL folder)
    "freshtomato": ("/ext/lobbyfence/app.asp", "freshtomato/www/lobbyfence/app.asp", "/ext/lobbyfence/"),
    "ddwrt": ("/", "ddwrt/www/index.html", "/lobbyfence/"),
    "merlin": ("/user/lobbyfence/app.asp", "asuswrt-merlin/www/lobbyfence/app.asp", "/user/lobbyfence/"),
}
WEB = {
    "lf-shim.js": "freshtomato/www/lobbyfence/lf-shim.js", "lf-i18n.js": "freshtomato/www/lobbyfence/lf-i18n.js",
    "lf-app.js": "freshtomato/www/lobbyfence/lf-app.js", "settings.js": "freshtomato/www/lobbyfence/settings.js",
    "lf-merlin.js": "asuswrt-merlin/www/lobbyfence/lf-merlin.js",
    "map.js": "luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/map.js",
}


def main():
    results = []

    def check(name, cond, detail=""):
        results.append(bool(cond))
        print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else " (%s)" % detail))

    with sync_playwright() as p:
        browser = p.chromium.launch()
        for lang in LANGS:
            cat = json.loads((ROOT / "i18n" / ("%s.json" % lang)).read_text()) if lang != "en" else \
                {k: k for k in ("Map", "Settings", "Save & Apply", "Save the changes and put them into effect")}
            for fw, (path, page_file, web) in FIRMWARES.items():
                ctx = browser.new_context(locale=BROWSER_CODE.get(lang, lang) if fw == "freshtomato" else "en-US",
                                          viewport={"width": 1300, "height": 900})
                # (the stand-in map library is not the published release: any hash - see browser_map_test.py)
                ctx.add_init_script("window.LF_TEST_MAPLIBRE_SHA256 = { 'maplibre-gl.mjs': '*', 'maplibre-gl-worker.mjs': '*', 'maplibre-gl.css': '*' };")
                # (the page keeps the view it booted to itself: kept for the test as window.__lfview)
                ctx.add_init_script("""Object.defineProperty(window, 'LF', { configurable: true, get: function() { return undefined; },
                    set: function(v) { var b = v.boot; v.boot = function() { return b.apply(this, arguments).then(function(x) { window.__lfview = x; return x; }); };
                        Object.defineProperty(window, 'LF', { value: v, writable: true, configurable: true }); } });""")
                page = ctx.new_page()
                errors = []
                page.on("pageerror", lambda e: errors.append(str(e)))
                page.on("requestfailed", lambda r: print("    (request failed: %s %s)" % (r.url, r.failure)))
                html = (ROOT / page_file).read_text().replace("@LFVER@", "1")
                if fw == "merlin":   # (what the router's web server puts in)
                    html = html.replace('<% nvram_get("preferred_lang"); %>', MERLIN_CODE.get(lang, lang))

                def make_site(html, web, path):
                    return lambda route: site(route, html, web, path)

                def site(route, html, web, path):
                    url = route.request.url.split("?")[0].split("#")[0]
                    rel = url.split("router.test", 1)[1]
                    if rel == path:
                        return route.fulfill(content_type="text/html", body=html)
                    if rel.startswith(web) and rel[len(web):] in WEB:
                        return route.fulfill(content_type="text/javascript", body=(ROOT / WEB[rel[len(web):]]).read_text())
                    # (FreshTomato's web server serves no .json: its catalogs are .txt)
                    m = re.fullmatch(re.escape(web) + r"i18n-([a-z-]+)\." + ("txt" if fw == "freshtomato" else "json"), rel)
                    if m and (ROOT / "i18n" / (m.group(1) + ".json")).exists():
                        return route.fulfill(content_type="application/json", body=(ROOT / "i18n" / (m.group(1) + ".json")).read_text())
                    if rel.endswith("lobbyfence.cgi"):      # FreshTomato's and DD-WRT's CGI
                        cmd = (route.request.post_data or "").split("\n")[1]
                        ans = {"config": {"text": CONFIG, "staged": False}, "read status": STATUS, "running": {"running": True},
                               "read servers z1": {"text": SERVERS}}.get(cmd, {"code": 0, "stdout": "[]", "stderr": ""})
                        return route.fulfill(content_type="application/json", body=json.dumps(ans))
                    if rel.startswith("/user/lobbyfence/d/"):   # Merlin: the files the router keeps for the page
                        name = rel.rsplit("/", 1)[1]
                        body = {"config.json": json.dumps({"text": CONFIG}), "status.json": json.dumps(STATUS),
                                "z1.servers.json": SERVERS, "addons.json": "{}"}.get(name)
                        return route.fulfill(status=200 if body is not None else 404, content_type="application/json", body=body or "")
                    return route.fulfill(status=404, body="")
                ctx.route("http://router.test/**", make_site(html, web, path))
                ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl.mjs", lambda r: r.fulfill(content_type="text/javascript",
                          body=bmt.FAKE_MAPLIBRE, headers={"Access-Control-Allow-Origin": "*"}))
                ctx.route("https://unpkg.com/maplibre-gl@*/dist/*.css", lambda r: r.fulfill(content_type="text/css", body="",
                          headers={"Access-Control-Allow-Origin": "*"}))
                ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl-worker.mjs", lambda r: r.fulfill(content_type="text/javascript",
                          body="", headers={"Access-Control-Allow-Origin": "*"}))
                ctx.route("https://tiles.openfreemap.org/**", lambda r: r.fulfill(content_type="application/json",
                          body=json.dumps(bmt.FAKE_STYLE), headers={"Access-Control-Allow-Origin": "*"}))
                ctx.route("https://api.github.com/**", lambda r: r.fulfill(content_type="application/json", body='{"tag_name": "v1.5.4"}',
                          headers={"Access-Control-Allow-Origin": "*"}))

                url = "http://router.test" + path
                if fw == "ddwrt":
                    url += "#t=" + "a" * 32 + "&l=" + DDWRT_CODE.get(lang, lang)
                for tab in ("map", "settings"):
                    if tab == "settings":
                        page.goto("about:blank")
                    page.goto(url if tab == "map" else url.split("#")[0] + "#settings")
                    try:
                        page.wait_for_function("document.querySelector('#view') && !document.querySelector('#view .spinning') && "
                                               "document.querySelector('#view').innerText.length > 50", timeout=10000)
                    except Exception:
                        pass
                    page.wait_for_timeout(800)
                    got = page.evaluate("window.LFI18N && window.LFI18N.lang")
                    check("%s %s, %s: the page's language is %s" % (fw, tab, lang, lang), got == lang, got)
                    tabs = page.evaluate("Array.from(document.querySelectorAll('#lf-top a.lft-tab')).map(a => a.innerText)")
                    check("%s %s, %s: the page's own tabs and buttons %s" % (fw, tab, lang, "in English" if lang == "en" else "translated"),
                          tabs == [cat["Map"], cat["Settings"]] and
                          page.evaluate("document.getElementById('lf-apply').innerText") == cat["Save & Apply"] and
                          page.evaluate("document.getElementById('lf-apply').title") == cat["Save the changes and put them into effect"],
                          [tabs, page.evaluate("document.getElementById('lf-apply').innerText")])
                    text = page.evaluate("document.body.innerText")
                    titles = page.evaluate("Array.from(document.querySelectorAll('[title],[placeholder]')).map(e => (e.title || '') + ' ' + (e.getAttribute('placeholder') || '')).join('\\n')")
                    lang_words = set(w.lower() for v in json.loads((ROOT / "i18n" / ("%s.json" % lang)).read_text()).values()
                                     for w in words(v)) | set(w.lower() for w in KEEP) if lang != "en" else set()
                    left = sorted(set(english_words(text + "\n" + titles, lang_words)) - {"Z1"}) if lang != "en" else []
                    check("%s %s, %s: %s" % (fw, tab, lang, "the page drawn" if lang == "en" else "no English left on the page"),
                          not left and len(text) > 200, left[:30] or text[:200])
                    if tab == "map":
                        # the lag simulator couldn't start: the firmware's own reason, and what the system said (as it said it)
                        lagt = page.evaluate("""(err) => { const v = window.__lfview, u = window.LF.uci;
                            u.set('lobbyfence', 'z1', 'lag', '1'); u.set('lobbyfence', 'z1', 'lag_delay', '40');
                            v.status.kernel = '4.4.302-rt232-st80';
                            v.status.zones[0].lag = { on: true, dir: 'both', delay: 40, jitter: 0, loss: 0, active: false,
                                error: err, detail: 'RTNETLINK answers: No such file or directory' };
                            v.pendingApply = false; v.saving = false;
                            v.renderLag();
                            const sec = document.querySelector('.lf-lag');
                            const r = { text: sec.innerText, code: (sec.querySelector('.lf-lag-detail code') || {}).textContent || '' };
                            u.set('lobbyfence', 'z1', 'lag', '0'); v.status.zones[0].lag = undefined; v.renderLag();
                            return r; }""", "nonetem")
                        want = (cat.get("This DD-WRT build has no netem in its kernel, which the lag simulator needs - other DD-WRT builds have it. Nothing was changed.")
                                if fw == "ddwrt" else cat.get("LobbyFence has no netem module for this firmware's kernel (%s).", "").replace("%s", "4.4.302-rt232-st80"))
                        if lang == "en":
                            want = ("This DD-WRT build has no netem in its kernel, which the lag simulator needs - other DD-WRT builds have it. Nothing was changed."
                                    if fw == "ddwrt" else "LobbyFence has no netem module for this firmware's kernel (4.4.302-rt232-st80).")
                        check("%s map, %s: no netem - the firmware's own reason and the system's words" % (fw, lang),
                              want and want in lagt["text"] and lagt["code"] == "RTNETLINK answers: No such file or directory", [want, lagt])

                        def tr(k):
                            return k if lang == "en" else cat.get(k)

                        # tc failed / crashed setting up netem (DD-WRT r66951): said so, with how tc ended
                        def lag_error(err, detail):
                            return page.evaluate("""([err, detail]) => { const v = window.__lfview, u = window.LF.uci;
                                u.set('lobbyfence', 'z1', 'lag', '1'); u.set('lobbyfence', 'z1', 'lag_delay', '40');
                                v.status.zones[0].lag = { on: true, dir: 'both', delay: 40, jitter: 0, loss: 0, active: false, error: err, detail: detail };
                                v.pendingApply = false; v.saving = false; v.renderLag();
                                const sec = document.querySelector('.lf-lag');
                                const r = { text: sec.innerText, code: (sec.querySelector('.lf-lag-detail code') || {}).textContent || '' };
                                u.set('lobbyfence', 'z1', 'lag', '0'); v.status.zones[0].lag = undefined; v.renderLag();
                                return r; }""", [err, detail])
                        silent = "tc failed without a message (exit code 2)"
                        got = lag_error("tcfail", silent)
                        want = tr("This DD-WRT build's tc program failed to set up netem, which the lag simulator needs. Nothing was changed."
                                  if fw == "ddwrt" else "The router's tc program failed to set up netem, which the lag simulator needs. Nothing was changed.")
                        check("%s map, %s: tc failed without a word - said so, with its exit code" % (fw, lang),
                              want and want in got["text"] and got["code"] == silent, [want, got])
                        if fw == "ddwrt":
                            crash = "tc crashed without a message (signal 11: segmentation fault)"
                            got = lag_error("tccrash", crash)
                            want = tr("netem crashed on this DD-WRT build, so LobbyFence doesn't try it there again. Nothing was changed.")
                            check("ddwrt map, %s: netem crashed - not tried again, the crash shown" % lang,
                                  want and want in got["text"] and got["code"] == crash, [want, got])

                        # QoS (or the bandwidth limiter) has one side's place for a queue: "both ways" is on the other one alone and
                        # the page says so; with both taken, or the zone's own side, it says where the router switches them off
                        def lag_state(direction, state):
                            return page.evaluate("""([dir, st]) => { const v = window.__lfview, u = window.LF.uci;
                                u.set('lobbyfence', 'z1', 'lag', '1'); u.set('lobbyfence', 'z1', 'lag_delay', '100'); u.set('lobbyfence', 'z1', 'lag_direction', dir);
                                v.status.zones[0].lag = Object.assign({ on: true, dir: dir, delay: 100, jitter: 0, loss: 0, active: false, error: '', detail: '', side: '' }, st);
                                v.pendingApply = false; v.saving = false; v.renderLag();
                                const sec = document.querySelector('.lf-lag');
                                const r = { text: sec.innerText, side: (sec.querySelector('.lf-lag-side') || {}).textContent || '', line: (sec.querySelector('strong') || {}).textContent || '',
                                            help: sec.querySelector('.lf-laghelp').textContent };
                                u.unset('lobbyfence', 'z1', 'lag_direction');
                                u.set('lobbyfence', 'z1', 'lag', '0'); v.status.zones[0].lag = undefined; v.renderLag();
                                return r; }""", [direction, state])
                        for side, only, key in (("down", "download only", "QoS is using the upload, so all of the lag is on the download. Your ping goes up by the same amount."),
                                                ("up", "upload only", "QoS or the bandwidth limiter is using the download, so all of the lag is on the upload. Your ping goes up by the same amount.")):
                            got = lag_state("both", {"active": True, "side": side})
                            check("%s map, %s: both ways on one side alone (%s) - said so, and why" % (fw, lang, side),
                                  tr(key) and got["side"] == tr(key) and tr(only) in got["line"] and "100" in got["line"], [tr(key), got])
                        got = lag_state("both", {"active": True})
                        check("%s map, %s: both ways on both sides - no word of QoS" % (fw, lang), not got["side"] and tr("both ways") in got["line"], got)
                        # (Tomato: QoS has the upload, the bandwidth limiter the download - and the upload too, without QoS)
                        place = {"freshtomato": {"": "Misc → Bandwidth Limiter", "down": "QoS → Basic Settings", "up": "Misc → Bandwidth Limiter"},
                                 "ddwrt": dict.fromkeys(("", "down", "up"), "NAT / QoS → QoS"), "merlin": dict.fromkeys(("", "down", "up"), "Adaptive QoS → QoS")}[fw]
                        one = 'QoS or the bandwidth limiter is using this side of the connection. Choose "Both ways" above - all of the lag then goes on the other side - or turn it off (%s), then press Save & Apply.'
                        for direction, free, key in (("both", "", "The bandwidth limiter or QoS is using both sides of the connection, so there is no room for the lag. Turn it off (%s), then press Save & Apply."),
                                                     ("up", "down", one), ("down", "up", one)):
                            got = lag_state(direction, {"error": "busy", "side": free})
                            want = (tr(key) or "").replace("%s", place[free])
                            check("%s map, %s: no place for the lag (%s, free: %s) - why, and where this router switches that off" % (fw, lang, direction, free or "none"),
                                  want and want in got["text"] and "Advanced" not in got["text"] and not got["side"], [want, got])
                        if fw == "freshtomato":
                            check("freshtomato map, %s: the ? says what QoS means for it" % lang,
                                  (tr("It doesn't work while the bandwidth limiter is on. With QoS on, all of the lag goes on the download.") or "-") in got["help"], got["help"])

                        # lf-lagd carries the lag (ASUS, and now DD-WRT): the line says so, and why netem isn't used
                        def lag_active(why):
                            return page.evaluate("""(why) => { const v = window.__lfview, u = window.LF.uci;
                                u.set('lobbyfence', 'z1', 'lag', '1'); u.set('lobbyfence', 'z1', 'lag_delay', '40');
                                v.status.lag_kind = 'nfqueue'; v.status.lag_why = why;
                                v.status.zones[0].lag = { on: true, dir: 'both', delay: 40, jitter: 0, loss: 0, active: true, error: '' };
                                v.pendingApply = false; v.saving = false; v.renderLag();
                                const sec = document.querySelector('.lf-lag'), r = sec.innerText;
                                u.set('lobbyfence', 'z1', 'lag', '0'); v.status.zones[0].lag = undefined;
                                delete v.status.lag_kind; delete v.status.lag_why; v.renderLag();
                                return r; }""", why)
                        if fw == "ddwrt":
                            for why, key in (("tccrash", "netem crashed on this DD-WRT build, so LobbyFence doesn't use it there - its own helper (lf-lagd) adds the lag instead."),
                                             ("nonetem", "netem doesn't work on this DD-WRT build, so LobbyFence's own helper (lf-lagd) adds the lag instead. The Debug… report says why.")):
                                got = lag_active(why)
                                want = tr(key)
                                check("ddwrt map, %s: lf-lagd adds the lag (netem: %s) - shown with why" % (lang, why),
                                      want and want in got and "lf-lagd" in got, [want, got])
                            got = lag_active("netemcrash")
                            want = (tr("The router restarted while netem was in use, so LobbyFence doesn't use netem any more - its own helper (lf-lagd) adds the lag instead. If the restart had another cause (a power cut, say), delete %s over SSH and press Save & Apply.") or "").replace("%s", "/jffs/lobbyfence/.netem-loading")
                            check("ddwrt map, %s: lf-lagd after a restart while netem was in use - how to try netem again" % lang,
                                  want and want in got, [want, got])
                        elif fw == "freshtomato":
                            got = lag_active("nonetem")
                            check("freshtomato map, %s: no lf-lagd line (FreshTomato has none)" % lang, "lf-lagd" not in got, got)
                    if tab == "settings":
                        # numbers in its messages the language's way; a decimal comma taken as the point it means
                        got = page.evaluate("""() => { const put = (opt, v) => { const i = document.querySelector('input[data-opt=' + opt + ']');
                                if (!i) return null; i.value = v; i.dispatchEvent(new Event('input')); const e = i.parentNode.querySelector('.lfs-err');
                                return { err: e && e.style.display !== 'none' ? e.textContent : '', invalid: i.classList.contains('cbi-input-invalid') }; };
                            const half = new Intl.NumberFormat(window.LFI18N.locale).format(0.5), help = document.querySelector('[data-row=lag_loss] .lfs-help');
                            const r = { days: put('expire_days', '99999'), loss: put('lag_loss', '0,5'), loss2: put('lag_loss', '0;5'),
                                        wide: put('lag_loss', '\uFF10\u3002\uFF15'), bad: put('lag_loss', 'x').err,
                                        help: help ? help.textContent : '', half: half,
                                        want: new Intl.NumberFormat(window.LFI18N.locale).format(36500) };
                            put('expire_days', ''); put('lag_loss', ''); return r; }""")
                        want = cat.get("Between %d and %d", "Between %d and %d").replace("%d", "0", 1).replace("%d", got["want"], 1) if got else None
                        check("%s settings, %s: a limit written the language's way (%s); \"0,5\" taken for 0.5" % (fw, lang, got and got["want"]),
                              got and got["days"] and got["days"]["err"] == want and got["loss"] == {"err": "", "invalid": False}
                              and got["loss2"]["invalid"] and got["wide"] == {"err": "", "invalid": False}, [got, want])
                        titles = page.evaluate("Array.from(document.querySelectorAll('.lfs-zone b, .lfs-card b, b')).map(b => b.textContent.trim())")
                        check("%s settings, %s: a zone named \"Fortnite\" on an English page shows %s" % (fw, lang, cat.get("Fortnite", "Fortnite")),
                              cat.get("Fortnite", "Fortnite") in titles, titles[:12])
                        check("%s settings, %s: the loss example (%s) in the language's way, in its help and its message" % (fw, lang, got and got["half"]),
                              got and got["half"] in got["help"] and got["half"] in got["bad"] and "%s" not in got["help"] + got["bad"], got)
                check("%s, %s: no script errors" % (fw, lang), not errors, errors[:3])
                ctx.close()
        browser.close()
    print("ALL SHIM I18N BROWSER TESTS PASSED" if all(results) else "%d FAILED" % results.count(False))
    sys.exit(0 if all(results) else 1)


if __name__ == "__main__":
    main()
