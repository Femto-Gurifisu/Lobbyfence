"""The map page in another language: headless Chromium with the LuCI and
MapLibre stand-ins of browser_map_test.py, lf-i18n.js and a catalog
(i18n/<language>.json), the way LuCI's pages get them (load() fetches
lf-i18n.js). The page is drawn with a zone, servers and status, its windows
opened one by one, and every text a person sees is looked through for English
left over: words the English text uses that the language's catalog never does
(names - games, brands, LobbyFence's own terms such as UDP or MAC - aside), so
a German "Server" passes and an English "Allow" or "the" does not.
    usage: python3 browser_i18n_test.py [language]     (default: every catalog)
    LF_I18N_SHOTS=<dir>: a screenshot of each language's page there
"""
import json
import os
import pathlib
import re
import sys

from playwright.sync_api import sync_playwright

import browser_map_test as bmt

ROOT = pathlib.Path(__file__).resolve().parent.parent
I18N_JS = (ROOT / "freshtomato/www/lobbyfence/lf-i18n.js").read_text()
LANGS = sys.argv[1:] or sorted(p.stem for p in (ROOT / "i18n").glob("*.json"))

# Latin words that stay as they are in every language: names (games, platforms,
# programs, services), units and LobbyFence's technical terms
KEEP = set("""
LobbyFence LuCI OpenWrt FreshTomato DD-WRT Asuswrt Merlin GitHub MapLibre OpenStreetMap OpenFreeMap Nominatim Photon komoot
Esri Maxar Earthstar Geographics EOX EOxCloudless Copernicus Sentinel Discord Steam Epic Games Riot Rockstar Activision Roblox
Apex Legends Fortnite Call Duty Counter-Strike Dota Battlefield Dead Daylight SPORTS ARC Raiders League Legends Marvel Rivals
Overwatch PUBG BATTLEGROUNDS Rainbow Six Siege Rocket THE FINALS Dragon Ball Xenoverse Sparking ZERO Guilty Gear Strive Mortal
Kombat Street Fighter Super Smash Bros Ultimate Arena Valor Mobile Clash Royale Clans Free Fire Legends Bang GTA Online Red Dead
Minecraft Java Bedrock Windows PlayStation Xbox Nintendo Switch Safari Chrome Brave Firefox Edge Samsung Internet iPhone Android Mac
UDP TCP IPv4 IPv6 MAC API DNS VPN QoS SFE CTF NAT SSH HTTP HTTPS WebGL2 JFFS KB MB ms km netem lf-lagd tc ifb ctinfo NFQUEUE CLASSIFY
kmod-netem kmod-ifb kmod-sched-core kmod-sched-ctinfo tc-full conntrack opkg apk Backspace Esc Enter Delete Ctrl Cmd awk ping
ip-api.com lobbyfence-servers Wi-Fi
""".split())


WORD = re.compile(r"[^\W\d_]+(?:['’-][^\W\d_]+)*")


# the basemap's labels as OpenFreeMap's positron has them (its text-field, its layers)
POSITRON_TF = ["case", ["has", "name:nonlatin"], ["concat", ["get", "name:latin"], "\n", ["get", "name:nonlatin"]],
               ["coalesce", ["get", "name_en"], ["get", "name"]]]
LABEL_STYLE = dict(bmt.FAKE_STYLE, glyphs="https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf", layers=bmt.FAKE_STYLE["layers"] + [
    {"id": "water_name_point_label", "type": "symbol", "source": "openmaptiles", "source-layer": "water_name",
     "layout": {"text-field": POSITRON_TF, "text-font": ["Noto Sans Italic"]}},
    {"id": "highway-shield-non-us", "type": "symbol", "source": "openmaptiles", "source-layer": "transportation_name",
     "layout": {"text-field": ["to-string", ["get", "ref"]], "text-font": ["Noto Sans Regular"]}},
    {"id": "label_city", "type": "symbol", "source": "openmaptiles", "source-layer": "place",
     "layout": {"text-field": POSITRON_TF, "text-font": ["Noto Sans Regular"]}},
    {"id": "label_country_1", "type": "symbol", "source": "openmaptiles", "source-layer": "place",
     "layout": {"text-field": POSITRON_TF, "text-font": ["Noto Sans Bold"]}, "paint": {"text-color": "#334"}}])
LABEL_STYLE["sources"] = {"openmaptiles": {"type": "vector", "url": "https://tiles.openfreemap.org/planet"}}


def words(text):
    """the words of a text, whole (Unicode letters: "Abstürze" is one word)"""
    return WORD.findall(re.sub(r"\S*[/\\]\S*", " ", text))   # (addresses, paths: http://..., /jffs/...)


# the English the pages are written in: every word of every text in the catalogs
EN_WORDS = set(w.lower() for k in json.loads((ROOT / "i18n" / "zh-cn.json").read_text()) for w in words(k))


def english_words(text, lang_words):
    """English left over: Latin words of 3+ letters the English uses and the language never does"""
    out = []
    for w in words(text):
        if len(w) < 3 or not re.fullmatch(r"[A-Za-z'’-]+", w) or w in KEEP or w.upper() == w:   # (codes: DE, NSW, ...)
            continue
        if w.lower() in EN_WORDS and w.lower() not in lang_words:
            out.append(w)
    return out


def main():
    results = []

    def check(name, cond, detail=""):
        results.append(cond)
        print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else " (%s)" % detail))

    with sync_playwright() as p:
        browser = p.chromium.launch()
        for lang in LANGS:
            catalog = (ROOT / "i18n" / ("%s.json" % lang)).read_text()
            lang_words = set(w.lower() for v in json.loads(catalog).values() for w in words(v)) | set(w.lower() for w in KEEP)
            page = browser.new_page(viewport={"width": 1400, "height": 900})
            errors = []
            page.on("pageerror", lambda e: errors.append(str(e)))
            page.route("http://router.test/", lambda r: r.fulfill(content_type="text/html", body=bmt.HARNESS))
            def serve(body, ct):
                return lambda r: r.fulfill(content_type=ct, body=body, headers={"Access-Control-Allow-Origin": "*"})
            for f, body, ct in (("maplibre-gl.mjs", bmt.FAKE_MAPLIBRE, "text/javascript"), ("maplibre-gl.css", "", "text/css"),
                                ("maplibre-gl-worker.mjs", "", "text/javascript")):
                page.route("https://unpkg.com/maplibre-gl@*/dist/" + f, serve(body, ct))
            page.route("https://tiles.openfreemap.org/styles/positron",
                       lambda r: r.fulfill(content_type="application/json", body=json.dumps(LABEL_STYLE), headers={"Access-Control-Allow-Origin": "*"}))
            page.route("https://api.github.com/**", lambda r: r.fulfill(content_type="application/json", body='{"tag_name": "v1.0.0"}',
                                                                         headers={"Access-Control-Allow-Origin": "*"}))
            # what LuCI serves: lf-i18n.js and the catalog next to it
            asked = []
            page.route("http://router.test/luci-static/lobbyfence/lf-i18n.js",
                       lambda r: (asked.append("js"), r.fulfill(content_type="text/javascript", body=I18N_JS)))
            page.route("http://router.test/luci-static/lobbyfence/i18n-%s.json" % lang,
                       lambda r: (asked.append("json"), r.fulfill(content_type="application/json", body=catalog)))
            page.goto("http://router.test/")
            # LuCI's page: its language on <html lang>, the resources' address in L.env
            page.evaluate("""(lang) => { document.documentElement.setAttribute('lang', lang);
                window.L.env = { resource: '/luci-static/resources' }; localStorage.clear(); }""", lang)

            cfg = {"globals": {".name": "globals", ".type": "globals", "enabled": "1"},
                   "game": {".name": "game", ".type": "zone", "label": "Z1", "enabled": "1", "mode": "enforce",
                            "circle": ["50.1109,8.6821,800"], "device": ["192.168.1.23"], "remote_port": ["1024-65535"], "proto": "udp",
                            "lag": "1", "lag_delay": "50", "lag_loss": "0.5"},
                   # made on an English page: named after its game in English
                   "fn": {".name": "fn", ".type": "zone", "label": "Fortnite", "game": "fortnite", "enabled": "1", "mode": "enforce",
                          "circle": ["50.1109,8.6821,800"], "device": ["192.168.1.30"], "remote_port": ["9000-9100"], "proto": "udp"}}
            servers = ("45.10.0.1 in 50.11 8.68 DE 1700000000\n80.20.0.1 out 40.71 -74.0 US 1700000100\n80.20.0.2 out 40.71 -74.0 US 1700000100\n"
                       "9.9.9.9 pending - - -- 1700000300\n")
            status = {"version": "1.0.0", "enabled": True, "active": True, "updated": 1, "interval": 20, "reports": 1,
                      "geo": {"last_ok": 0, "pending": 1, "error": "request failed (network error or rate limited)"},
                      "lag_supported": True, "tc": True,
                      "zones": [{"id": "game", "label": "Z1", "enabled": True, "mode": "enforce", "strict": False,
                                 "region": True, "servers": 3, "inside": 1, "outside": 1, "pending": 1, "unlocatable": 0,
                                 "packets": 14613, "blocked": 1234567, "devices": ["192.168.1.23"], "macs": 0,
                                 "lag": {"on": True, "dir": "both", "delay": 50, "jitter": 0, "loss": 0.5, "active": True, "error": ""}}]}
            page.evaluate("""([cfg, files]) => { window.__files = files; window.__services = { lobbyfence: { instances: { i: { running: true } } } };
                window.__rep = { auto: 1, id: '3f9a1c2e', last: 1700000000, last_ok: 1, last_why: 'weekly', next: 1700600000, due: '', now: 1700001000 };
                window.uciState = JSON.parse(JSON.stringify(cfg)); window.__markers = []; }""",
                          [cfg, {"/tmp/lobbyfence/game.servers": servers, "/tmp/lobbyfence/status.json": json.dumps(status)}])
            page.evaluate("""(src) => {
                const v = new Function('view', 'uci', 'fs', 'ui', 'rpc', 'poll', 'network', src)(viewApi, uci, fs, ui, rpc, poll, network);
                window.view = v; v.watchdogMs = 0; v.serversFollowMs = 0;
                return v.load().then(() => { document.getElementById('root').appendChild(v.render()); });
            }""", bmt.MAP_JS)
            try:
                page.wait_for_function("window.__map && window.__map.layers['lf-servers']", timeout=8000)
            except Exception:
                print("map did not start:", errors[:5], page.evaluate("document.getElementById('root').innerText.slice(0, 300)"))
                raise
            page.wait_for_timeout(600)
            check("%s: LuCI's page fetched lf-i18n.js and the catalog before drawing" % lang, asked[:2] == ["js", "json"], asked)
            check("%s: the language the page took is LuCI's (<html lang>)" % lang,
                  page.evaluate("window.LFI18N && window.LFI18N.lang") == lang, page.evaluate("window.LFI18N && window.LFI18N.lang"))

            # numbers the language's way (LuCI's format() alone: "14613" everywhere)
            nums = page.evaluate("""() => { const loc = window.LFI18N.locale, nf = (n, o) => new Intl.NumberFormat(loc, o).format(n);
                return { loc, packets: nf(14613), blocked: nf(1234567), loss: nf(0.005, { style: 'percent', maximumFractionDigits: 2 }),
                         text: document.getElementById('root').innerText }; }""")
            cat_ = json.loads(catalog)
            check("%s: numbers written the language's way (%s: %s, %s, %s)" % (lang, nums["loc"], nums["packets"], nums["blocked"], nums["loss"]),
                  cat_["Game packets: %s"].replace("%s", nums["packets"]) in nums["text"]
                  and cat_["Blocked: %s"].replace("%s", nums["blocked"]) in nums["text"]
                  and nums["loss"] in nums["text"] and "14613" not in nums["text"],
                  [l for l in nums["text"].split("\n") if "14" in l or "%" in l][:4])
            # the boxes (a circle's middle and size, the lag's loss) the language's way - and read the same way, also as
            # Chinese and Japanese input types them (wide digits, 。); the browser's own number box went by the browser
            boxes = page.evaluate("""() => { const loc = window.LFI18N.locale, row = () => document.querySelector('.lf-crow[data-ci="0"]');
                const nf = (n, d) => new Intl.NumberFormat(loc, { useGrouping: false, minimumFractionDigits: d, maximumFractionDigits: d }).format(n);
                const loss = () => document.querySelector('.lf-lag-lag_loss');
                const got = { lat: row().querySelector('.lf-lat').value, lon: row().querySelector('.lf-lon').value,
                              rad: row().querySelector('.lf-rad').value, loss: loss() && loss().value };
                const want = { lat: nf(50.1109, 4), lon: nf(8.6821, 4), rad: nf(800, 0), loss: nf(0.5, 1) };
                const put = (el, v) => { el.value = v; el.dispatchEvent(new Event('change')); };
                put(row().querySelector('.lf-lat'), nf(51.25, 2));
                put(row().querySelector('.lf-rad'), new Intl.NumberFormat(loc).format(1200));
                const c = window.view.circles[window.view.zone][0], typed = [ c.lat, Math.round(c.r) ];
                put(row().querySelector('.lf-lon'), '\uFF19\u3002\uFF12\uFF15');
                typed.push(c.lon, row().querySelector('.lf-lon').value);
                if (loss()) { put(loss(), nf(1.5, 1)); typed.push(window.uciState.game.lag_loss); }
                return { got, want, typed, back: nf(9.25, 4) }; }""")
            check("%s: the region's and the lag's boxes in the language (%s %s %s km, %s %%), typed that way too"
                  % (lang, boxes["got"]["lat"], boxes["got"]["lon"], boxes["got"]["rad"], boxes["got"]["loss"]),
                  boxes["got"] == boxes["want"] and boxes["typed"] == [51.25, 1200, 9.25, boxes["back"], "1.5"], boxes)

            # the map's names: countries by the browser's names for them, the rest the map's own in the language
            names = page.evaluate("""() => { const st = window.__map.getStyle(), tf = (id) => (st.layers.find(l => l.id === id) || {}).layout['text-field'];
                const c = tf('label_country_1'), loc = window.LFI18N.locale, dn = new Intl.DisplayNames([ loc ], { type: 'region' });
                return { de: Array.isArray(c) && c[0] === 'match' ? c[c.indexOf('DE') + 1] : null, want: dn.of('DE'),
                         city: JSON.stringify(tf('label_city')), water: JSON.stringify(tf('water_name_point_label')),
                         shield: JSON.stringify(tf('highway-shield-non-us')),
                         aq: ((st.sources['lf-labels'] || {}).data || { features: [ { properties: {} } ] }).features[0].properties.name, wantAq: dn.of('AQ') }; }""")
            key = {"zh-cn": "name:zh", "zh-tw": "name:zh", "pt-br": "name:pt"}.get(lang, "name:" + lang)
            check("%s: the map's names in the language (Germany: %s, Antarctica: %s)" % (lang, names["de"], names["aq"]),
                  names["de"] == names["want"] and names["aq"] == names["wantAq"]
                  and ('["get","%s"]' % key) in names["city"] and ('["get","%s"]' % key) in names["water"]
                  and names["shield"] == '["to-string",["get","ref"]]', names)

            seen = {}

            def look(where):
                text = page.evaluate("document.getElementById('root').innerText + '\\n' + (document.getElementById('modal') ? document.getElementById('modal').innerText : '')")
                titles = page.evaluate("""Array.from(document.querySelectorAll('#root [title], #root [placeholder], #modal [title], #modal [placeholder]'))
                    .map(e => (e.getAttribute('title') || '') + ' ' + (e.getAttribute('placeholder') || '')).join('\\n')""")
                for w in english_words(text + "\n" + titles, lang_words):
                    seen.setdefault(w, where)

            look("the map page")
            if os.environ.get("LF_I18N_SHOTS"):
                page.screenshot(path=os.path.join(os.environ["LF_I18N_SHOTS"], "map-%s.png" % lang))
            # a map dot with two servers: each with its own Allow / Block
            page.evaluate("""() => { const v = window.view; v.range = 'all'; v.drawServers();
                const f = window.__map.getSource('lf-servers').data.features.find(f => f.properties.count === 2);
                if (f) window.__map.fire('click', { features: [ f ] }, 'lf-servers'); }""")
            page.wait_for_timeout(200)
            check("%s: a dot's popup with several servers, a row each" % lang, page.locator("#fake-popup .lf-pop-row").count() == 2,
                  page.locator("#fake-popup").count())
            look("a map dot's popup with several servers")
            page.evaluate("window.view.popup && window.view.popup.remove()")
            for tab in page.locator(".lf-tab").all():
                tab.click()
                look("a server list tab")
            # the windows: each opened, looked at, closed
            for selector in [".lf-devsbtn", "button.lf-changegame", "button.lf-portsseen", "button.lf-debugbtn", "button.lf-serversbtn"]:
                if page.locator(selector).count():
                    page.locator(selector).first.click()
                    page.wait_for_timeout(300)
                    if selector == "button.lf-debugbtn":
                        # (its automatic reports part comes once the report is made)
                        page.wait_for_function("document.querySelector('#modal .lf-reports') && document.querySelector('#modal .lf-reports').style.display !== 'none'")
                        page.locator("#modal .lf-reports-preview").click()
                        page.wait_for_function("document.querySelector('#modal .lf-reports-text').style.display !== 'none'")
                        cat0 = json.loads(catalog)
                        check("%s: the Debug window's automatic reports are in the language" % lang,
                              cat0["Send reports to LobbyFence by itself"] in page.locator("#modal .lf-reports").inner_text()
                              and cat0["This router's reports are marked %s."].replace("%s", "3f9a1c2e") in page.locator("#modal .lf-reports").inner_text(),
                              page.locator("#modal .lf-reports").inner_text()[:200])
                    look("the window of " + selector)
                    if selector == "button.lf-portsseen":
                        page.locator("#modal .lf-ports-shareopen").click()
                        look("Share these ports")
                        # (all it can warn about: a relay's port, Steam's relays, players' towns, more ports than used)
                        page.evaluate("""() => { const v = window.view, s = uciState[v.zone]; window.__was = [ v.servers, JSON.stringify(s), v.dirty, v.pendingApply ]; ui.hideModal();
                            v.dirty = {}; v.pendingApply = false;
                            Object.assign(s, { game: 'any_udp', remote_port: [ '3400-3499', '7000-12000' ] }); delete s.port; delete s.local_port;
                            window.__execWas = window.__execResult;
                            window.__execResult = { code: 0, stdout: 'udp/7777 1 9000 1700000000 1700000600 30 1 9000\\nudp/3478 1 60 1700000000 1700000600 30 1 90\\n' };
                            v.servers = [ 0, 1, 2, 3, 4, 5, 6, 7 ].map(i => ({ ip: '93.184.' + i + '.7', state: 'in', lat: 44 + i, lon: 5 + i, cc: 'FR', ts: 1700000600 }))
                                .concat({ ip: '155.133.248.4', state: 'in', lat: 50.11, lon: 8.68, cc: 'DE', ts: 1700000600 });
                            v.openPortsSeen(); }""")
                        page.wait_for_function("document.querySelectorAll('#modal .lf-ports-pick').length === 2")
                        page.locator("#modal .lf-ports-shareopen").click()
                        check("%s: Share these ports: every warning" % lang, page.locator("#modal .lf-ports-sharewarn p").count() == 5, page.locator("#modal .lf-ports-sharewarn").inner_text())
                        look("Share these ports, with every warning")
                        page.evaluate("() => { const v = window.view; v.servers = window.__was[0]; Object.assign(uciState[v.zone], JSON.parse(window.__was[1])); v.dirty = window.__was[2]; v.pendingApply = window.__was[3]; window.__execResult = window.__execWas; }")
                        # (the form's own text stays English: it is what is sent)
                        page.evaluate("document.querySelector('#modal .lf-ports-share').querySelectorAll('div[style*=\"display\"], p').forEach(e => { e.style.display = ''; })")
                        look("Share these ports, with everything shown")
                        if os.environ.get("LF_I18N_SHOTS"):
                            page.locator("#modal").screenshot(path=os.path.join(os.environ["LF_I18N_SHOTS"], "share-%s.png" % lang))
                    page.evaluate("ui.hideModal()")
            # and windows opened by buttons found by their text (in the page's language)
            cat = json.loads(catalog)
            opened = []
            for en in ["New zone…", "Manage lists…", "What does this do?", "Ports…", "Change…", "Devices…"]:
                t = cat.get(en, en)
                found = page.evaluate("""(t) => { const b = Array.from(document.querySelectorAll('#root button'))
                    .find(b => b.innerText.trim() === t || b.getAttribute('title') === t); if (b) b.click(); return !!b; }""", t)
                opened.append(en if found else "(" + en + ": no such button)")
                if found:
                    page.wait_for_timeout(300)
                    look("the window of " + en)
                    page.evaluate("ui.hideModal(); document.querySelectorAll('.lf-overlay, .lf-dialog').forEach(e => e.remove())")
            for how in ("view.openHome()", "view.openCircleAt()", "view.setDrawMode('circle')", "view.toggleViewMenu(true)"):
                page.evaluate(how)
                page.wait_for_timeout(200)
                look(how)
                page.evaluate("ui.hideModal(); view.setDrawMode(null); view.toggleViewMenu(false)")
            buttons = page.evaluate("Array.from(document.querySelectorAll('#root button')).map(b => b.innerText.trim()).filter(Boolean)")
            check("%s: the page's buttons are in the language (%d)" % (lang, len(buttons)),
                  not [b for b in buttons if english_words(b, lang_words)], [b for b in buttons if english_words(b, lang_words)])
            left = sorted(seen.items())
            print("    windows looked at: " + ", ".join(opened))
            check("%s: no English left on the page or in its windows" % lang,
                  not left, ", ".join("%s (%s)" % kv for kv in left[:40]))
            # the zone named after its game on an English page: the game's name in the language; the device types
            # in the language's names for them
            cat = json.loads(catalog)
            fn = page.evaluate("""() => { const o = [ ...window.view.zoneSelect.options ].find(o => o.value === 'fn');
                window.view.showZone('fn'); return o ? o.text : null; }""")
            page.wait_for_timeout(400)
            page.locator("button.lf-devsbtn").first.click()
            page.wait_for_selector("#modal .lf-devs-addtype", timeout=5000)
            types = page.evaluate("[ ...document.querySelectorAll('#modal .lf-devs-addtype option') ].map(o => o.textContent).filter(t => t && !/…/.test(t))")
            title = page.evaluate("(document.querySelector('#modal h4') || {}).textContent || ''")
            page.evaluate("ui.hideModal()")
            want = [cat.get(k, k) for k in ("PC", "PlayStation", "Xbox", "Nintendo Switch")]
            check("%s: a zone named \"Fortnite\" on an English page shows %s; device types %s" % (lang, fn, " / ".join(types)),
                  fn == cat.get("Fortnite", "Fortnite") and types == want and fn in title, [fn, types, want, title])
            check("%s: no script errors" % lang, not errors, errors)
            page.close()
        browser.close()
    print("ALL I18N BROWSER TESTS PASSED" if all(results) else "%d FAILED" % results.count(False))
    sys.exit(0 if all(results) else 1)


if __name__ == "__main__":
    main()
