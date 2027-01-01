"""Runs the LuCI map page in headless Chromium with LuCI and MapLibre stand-ins.

The unpkg URL of MapLibre is intercepted and answered with a small fake ES
module, so the page's real dynamic import() path is exercised. The basemap
style request is answered with a tiny style to check theme recolouring.
    usage: python3 browser_map_test.py [screenshot-dir]
"""
import json
import pathlib
import re
import sys

from playwright.sync_api import sync_playwright

ROOT = pathlib.Path(__file__).resolve().parent.parent
MAP_JS = (ROOT / "luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/map.js").read_text()
SHOTS = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else None

FAKE_MAPLIBRE = r"""
export class GPUInitializationError extends Error {}
class Evented {
  constructor() { this.h = {}; }
  on(t, a, b) { const k = b ? t + ':' + a : t; (this.h[k] = this.h[k] || []).push(b || a); return this; }
  fire(t, ev, layer) { (this.h[layer ? t + ':' + layer : t] || []).slice().forEach((f) => f(ev || {})); }
  off(t, f) { this.h[t] = (this.h[t] || []).filter((x) => x !== f); return this; }
  once(t, f) { const w = (e) => { this.off(t, w); f(e); }; return this.on(t, w); }
}
export class Map extends Evented {
  constructor(o) {
    super();
    if (window.__failGL) throw new GPUInitializationError('no webgl2');
    this.o = o; this.style = o.style; this.sources = {}; this.layers = {}; this.projection = null;
    this.center = { lng: o.center[0], lat: o.center[1] }; this.zoom = o.zoom;
    this.calls = []; this.styles = [o.style];
    this.canvas = document.createElement('canvas'); o.container.appendChild(this.canvas);
    this.touchZoomRotate = { disableRotation() {} };
    window.__map = this;
    /* (a page changing size while the map still loads, as in a tab in the background) */
    const early = localStorage.getItem('test.early');
    if (early === 'resize') setTimeout(() => this.fire('moveend', {}), 1);
    /* (the user, quicker than the map) */
    if (early === 'fit') setTimeout(() => [...document.querySelectorAll('.lf-bar button')].find(b => b.textContent === 'Fit').click(), 1);
    if (early === 'pan') setTimeout(() => this.userPan(10, 50, 5), 1);
    setTimeout(() => this.fire('style.load'), 10);
  }
  addControl() {} isStyleLoaded() { return true; } getCanvas() { return this.canvas; }
  addSource(id, s) { this.sources[id] = { data: s.data, setData(d) { this.data = d; } }; }
  getSource(id) { return this.sources[id]; }
  addLayer(l) { this.layers[l.id] = l; } getLayer(id) { return this.layers[id]; }
  setProjection(p) { this.projection = p; }
  setRenderWorldCopies(on) { this.worldCopies = on; }
  getContainer() { return this.o.container; }
  hasImage(n) { return !!(this.images || {})[n]; }
  addImage(n, img, o) { (this.images = this.images || {})[n] = { w: img.naturalWidth, o }; }
  getStyle() { return this.style; }
  setLayoutProperty(id, k, v) { (this.layout = this.layout || {})[id + '.' + k] = v; }
  setPaintProperty(id, k, v) { (this.paints = this.paints || []).push([id, k, v]); }
  queryRenderedFeatures(pt, o) { return (window.__qrf || []).filter((f) => !o || !o.layers || o.layers.includes(f.layer)); }
  getCenter() { return this.center; } getZoom() { return this.zoom; }
  _move(kind, args, c, z) { this.calls.push([kind, args]); if (c) this.center = c; if (z != null) this.zoom = z; this.fire('moveend', {}); }
  fitBounds(b, o) { this._move('fitBounds', b, { lng: (b[0][0] + b[1][0]) / 2, lat: (b[0][1] + b[1][1]) / 2 }, 1.1); }
  jumpTo(o) { this._move('jumpTo', o, { lng: o.center[0], lat: o.center[1] }, o.zoom); }
  flyTo(o) { this._move('flyTo', o, { lng: o.center[0], lat: o.center[1] }, o.zoom); }
  userPan(lng, lat, z) { this.center = { lng, lat }; this.zoom = z; this.fire('move', {}); this.fire('moveend', { originalEvent: {} }); }
  setStyle(s) { this.style = s; this.styles.push(s); this.sources = {}; this.layers = {}; setTimeout(() => this.fire('style.load'), 10); }
  resize() { this.resized = (this.resized || 0) + 1; }
  project(p) { return { x: p[0] * 10, y: -p[1] * 10 }; }
  get doubleClickZoom() { const m = this; return { disable() { m.dblZoom = false; }, enable() { m.dblZoom = true; } }; }
  userClick(lng, lat) { this.fire('click', { lngLat: { lng, lat }, point: this.project([lng, lat]) }); }
}
export class Marker extends Evented {
  constructor(o) { super(); this.o = o; (window.__markers = window.__markers || []).push(this); }
  setLngLat(p) { this.p = Array.isArray(p) ? { lng: p[0], lat: p[1] } : p; return this; }
  getLngLat() { return this.p; } addTo() { return this; } remove() { this.removed = true; }
}
export class Popup extends Evented {
  constructor(o) { super(); this.o = o; }
  setLngLat(c) { this.c = c; return this; }
  setHTML(h) { this.html = h; return this; }
  setDOMContent(n) { if (this.node && this.node.parentNode) this.node.replaceWith(n); this.node = n; n.id = 'fake-popup'; this.html = n.outerHTML; return this; }
  addTo(m) { window.__popup = this; if (this.node) m.o.container.appendChild(this.node); return this; }
  remove() { if (this.node && this.node.parentNode) this.node.remove(); this.fire('close'); return this; }
}
export class NavigationControl {}
"""

FAKE_STYLE = {
    "version": 8, "center": [5, 5], "zoom": 4, "sources": {},
    "layers": [{"id": "background", "type": "background", "paint": {"background-color": "#f8f8f8"}}],
}

# Just enough LuCI for the view
HARNESS = r"""
<!doctype html><html><head><meta charset="utf-8"></head><body style="margin:0;padding:16px;background:#e9ecef;font-family:sans-serif"><div id="root"></div>
<script>
/* (the stand-in map library is not the published release: accept any hash - the real one is checked by browser_real_maplibre.py) */
window.LF_TEST_MAPLIBRE_SHA256 = { 'maplibre-gl.mjs': '*', 'maplibre-gl-worker.mjs': '*', 'maplibre-gl.css': '*' };
window.L = { toArray: v => v == null ? [] : Array.isArray(v) ? v : String(v).split(/\s+/).filter(Boolean),
             resource: p => '/luci-static/resources/' + p,
             resolveDefault: (p, d) => Promise.resolve(p).catch(() => d) };
window._ = s => s;
String.prototype.format = function () { let i = 0; const a = arguments; return this.replace(/%[sd]/g, () => a[i++]); };
window.E = function (tag, attrs, children) {
  if (Array.isArray(tag)) { const f = document.createDocumentFragment(); tag.forEach(c => f.appendChild(c)); return f; }
  const el = document.createElement(tag);
  if (attrs && (typeof attrs !== 'object' || Array.isArray(attrs) || attrs instanceof Node)) { children = attrs; attrs = {}; }
  Object.keys(attrs || {}).forEach(k => {
    if (typeof attrs[k] === 'function') el.addEventListener(k, attrs[k]);
    else if (k === 'value') el.value = attrs[k]; else el.setAttribute(k, attrs[k]);
  });
  /* exactly LuCI's dom.append: strings in an array are text, a lone string is HTML */
  if (Array.isArray(children)) children.forEach(c => { if (c instanceof Node) el.appendChild(c); else if (c != null) el.appendChild(document.createTextNode(String(c))); });
  else if (children instanceof Node) el.appendChild(children);
  else if (children != null) el.innerHTML = String(children);
  return el;
};
window.uciState = {};
window.uci = {
  load: () => Promise.resolve(),
  sections: (c, t) => Object.values(uciState).filter(s => !t || s['.type'] === t),
  get: (c, s, o) => uciState[s] ? (o ? uciState[s][o] : uciState[s]) : null,
  set: (c, s, o, v) => { uciState[s][o] = v; },
  unset: (c, s, o) => { delete uciState[s][o]; },
  add: (c, t, n) => { uciState[n] = { '.name': n, '.type': t }; return n; },
  remove: (c, s) => { delete uciState[s]; },
  save: () => { window.__saved = JSON.parse(JSON.stringify(uciState)); window.__saves = (window.__saves || 0) + 1; return Promise.resolve(); },
  changes: () => Promise.resolve(window.__changes || {})
};
window.fs = {
  write: (p, d) => { (window.__writes = window.__writes || []).push([p, d]); return Promise.resolve(); },
  read: p => window.__files && window.__files[p] != null ? Promise.resolve(window.__files[p]) : Promise.reject(new Error('ENOENT')),
  exec: (cmd, args) => {
    if (args && args[0] === 'devices') return Promise.resolve({ code: 0, stdout: JSON.stringify(window.__devices || []) });
    if (args && args[0] === 'live') return Promise.resolve(window.__live ? { code: 0, stdout: JSON.stringify(window.__live) } : { code: 1, stdout: '' });
    if (args && args[0] === 'share-servers') {
      (window.__shareCalls = window.__shareCalls || []).push(args.join(' '));
      const s = window.__share;
      if (!s) return Promise.resolve({ code: 1, stdout: '', stderr: 'unknown command' });
      if (args[1] === 'auto') { s.auto = args[2] === 'on' ? 1 : 0; s.next = s.auto ? s.now + 1800 : 0; return Promise.resolve({ code: 0, stdout: args[2] + '\n' }); }
      return Promise.resolve({ code: 0, stdout: JSON.stringify(s) });
    }
    if (args && args[0] === 'update') {
      (window.__updates = window.__updates || []).push(args.join(' '));
      return Promise.resolve({ code: 0, stdout: args[1] === 'check' ? window.__offer : args[1] === 'install' ? 'working' : 'done 1.10.0' });
    }
    if (args && args[0] === 'reports') {
      (window.__repCalls = window.__repCalls || []).push(args.join(' '));
      const s = window.__rep;
      if (!s) return Promise.resolve({ code: 1, stdout: '', stderr: 'unknown command' });
      if (args[1] === 'auto') { s.auto = args[2] === 'on' ? 1 : 0; return Promise.resolve({ code: 0, stdout: args[2] + '\n' }); }
      if (args[1] === 'preview') return Promise.resolve({ code: 0, stdout: 'lobbyfence-report 1\nreason: preview\nrouter: ' + s.id + '\n' });
      if (args[1] === 'now') {
        s.last = s.now; s.last_why = 'manual'; s.last_ok = window.__lostReceipt ? 0 : 1; s.last_unconfirmed = 1 - s.last_ok;
        return Promise.resolve(window.__lostReceipt ? { code: 2, stdout: 'unconfirmed\n' } : { code: 0, stdout: 'sent\n' });
      }
      return Promise.resolve({ code: 0, stdout: JSON.stringify(s) });
    }
    if (args && args[0] === 'builtin-servers') return Promise.resolve(window.__builtin != null ? { code: 0, stdout: window.__builtin } : { code: 1, stdout: '', stderr: 'unknown command' });
    (window.__execs = window.__execs || []).push([cmd].concat(args));
    const r = window.__execResult || { code: 0, stdout: '' };
    // (__execDelay: a router that takes a while to answer, as an Asus does)
    return window.__execDelay ? new Promise(res => setTimeout(() => res(r), window.__execDelay)) : Promise.resolve(r); }
};
window.ui = {
  showModal: (title, content) => { const m = E('div', { id: 'modal' }, [ E('h4', {}, title) ].concat(content)); document.body.appendChild(m); },
  hideModal: () => { const m = document.getElementById('modal'); if (m) m.remove(); },
  changes: { init: () => { window.__changesInit = (window.__changesInit || 0) + 1; } },
  createHandlerFn: (ctx, fn, ...args) => function (ev) { return (typeof fn === 'string' ? ctx[fn] : fn).apply(ctx, args.concat([ev])); },
  addNotification: (t, node) => { (window.__notes = window.__notes || []).push(node.textContent); }
};
window.rpc = { declare: () => () => Promise.resolve(window.__services || {}) };
window.poll = { add: fn => { window.__poll = fn; } };
window.network = { getHostHints: () => Promise.resolve(window.__hints ? {
  getMACHints: () => window.__hints.map(h => [h.mac, h.name || h.ip]),
  getIPAddrByMACAddr: m => (window.__hints.find(h => h.mac === m) || {}).ip,
  getHostnameByMACAddr: m => (window.__hints.find(h => h.mac === m) || {}).name
} : null) };
window.viewApi = { extend: o => o };
</script></body></html>
"""

errors = []
results = []


def check(name, cond, detail=""):
    results.append((name, bool(cond), detail))
    print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else f" ({detail})"))


def boot(page, config, files=None, services=None, fail_gl=False, storage=None, clear_storage=True, hints=None, changes=None, live=None):
    page.goto("http://router.test/")
    if clear_storage:
        page.evaluate("localStorage.clear()")
    for k, v in (storage or {}).items():
        page.evaluate("([k, v]) => localStorage.setItem(k, v)", [k, v])
    page.evaluate("""([cfg, files, services, failGL, hints, changes, live]) => {
        window.__files = files; window.__services = services; window.__failGL = failGL; window.__hints = hints;
        window.__changes = changes; window.__live = live;
        window.uciState = JSON.parse(JSON.stringify(cfg)); window.__markers = [];
    }""", [config, files or {}, services or {}, fail_gl, hints, changes, live])
    page.evaluate("""(src) => {
        const v = new Function('view', 'uci', 'fs', 'ui', 'rpc', 'poll', 'network', src)(viewApi, uci, fs, ui, rpc, poll, network);
        window.view = v;
        // these tests drive every refresh themselves (__poll): the page's own timers stay off
        // unless a test turns them on
        v.watchdogMs = 0; v.serversFollowMs = 0;
        return v.load().then(() => { document.getElementById('root').appendChild(v.render()); });
    }""", MAP_JS)
    if not fail_gl:
        page.wait_for_function("window.__map && window.__map.layers['lf-servers']", timeout=5000)


def calls(page, kind):
    return page.evaluate(f"window.__map.calls.filter(c => c[0] === '{kind}').map(c => c[1])")


def main():
    with sync_playwright() as p:
        browser = p.chromium.launch()
        page = browser.new_page(viewport={"width": 1400, "height": 900})
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.on("console", lambda m: m.type == "error" and errors.append(m.text))
        page.route("http://router.test/", lambda r: r.fulfill(content_type="text/html", body=HARNESS))
        page.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl.mjs",
                   lambda r: r.fulfill(content_type="text/javascript", body=FAKE_MAPLIBRE,
                                       headers={"Access-Control-Allow-Origin": "*"}))
        page.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl.css",
                   lambda r: r.fulfill(content_type="text/css", body="", headers={"Access-Control-Allow-Origin": "*"}))
        page.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl-worker.mjs",
                   lambda r: r.fulfill(content_type="text/javascript", body="", headers={"Access-Control-Allow-Origin": "*"}))
        geo_urls = []
        def nominatim(route):
            geo_urls.append(route.request.url)
            body = {"type": "FeatureCollection", "features": [
                {"geometry": {"coordinates": [-73.9971, 40.7506]}, "properties": {"postcode": "10001", "name": "Manhattan", "city": "New York", "state": "New York", "country": "United States"}},
                {"geometry": {"coordinates": [2.34, 48.86]}, "properties": {"name": "Paris", "city": "Paris", "country": "France"}}]}
            route.fulfill(content_type="application/json", body=json.dumps(body), headers={"Access-Control-Allow-Origin": "*"})
        page.route("https://photon.komoot.io/api/*", nominatim)
        full_urls = []
        def nominatim_full(route):
            full_urls.append(route.request.url)
            body = [{"lat": "41.8789", "lon": "-87.6359", "display_name": "233, South Wacker Drive, Chicago, Illinois, 60606, United States"}]
            route.fulfill(content_type="application/json", body=json.dumps(body), headers={"Access-Control-Allow-Origin": "*"})
        page.route("https://nominatim.openstreetmap.org/search*", nominatim_full)
        page.route("https://tiles.openfreemap.org/styles/positron",
                   lambda r: r.fulfill(content_type="application/json", body=json.dumps(FAKE_STYLE),
                                       headers={"Access-Control-Allow-Origin": "*"}))
        # the page asks GitHub (from the browser) for the newest LobbyFence
        latest = {"tag": "v1.1.0", "asked": 0}
        def github(route):
            latest["asked"] += 1
            route.fulfill(content_type="application/json", body=json.dumps({"tag_name": latest["tag"], "name": "LobbyFence"}),
                          headers={"Access-Control-Allow-Origin": "*"})
        page.route("https://api.github.com/repos/Femto-Gurifisu/Lobbyfence/releases/latest", github)

        fresh = {"globals": {".name": "globals", ".type": "globals", "enabled": "0"}}
        world = [[-180, -78], [180, 84]]

        # ---- 0. LobbyFence's version in the Status section (also before the first zone), with the newest one on GitHub
        vst = {"version": "1.1.0", "enabled": True, "active": True, "updated": 1, "interval": 20, "zones": []}
        boot(page, fresh, {"/tmp/lobbyfence/status.json": json.dumps(vst)})
        wv = page.locator(".lf-sechead .lf-panel-version")
        page.wait_for_function("document.querySelector('.lf-panel-version') && document.querySelector('.lf-panel-version').innerText.includes('up to date')", timeout=5000)
        check("Status section: LobbyFence's version next to the heading, up to date", wv.is_visible() and wv.inner_text() == "LobbyFence 1.1.0 · up to date"
              and latest["asked"] == 1, [wv.inner_text(), latest["asked"]])
        check("...not on the welcome screen any more", page.locator(".lf-welcome .lf-version").count() == 0 and page.locator(".lf-welcome").count() == 1)
        check("regular releases have no test label", wv.locator(".lf-build").count() == 0)
        vst["test_build"] = 2
        latest["tag"] = "v1.2.0"
        boot(page, fresh, {"/tmp/lobbyfence/status.json": json.dumps(vst)}, clear_storage=False)
        page.wait_for_timeout(500)
        check("...GitHub is asked at most twice a day", latest["asked"] == 1 and "up to date" in wv.inner_text(), [latest["asked"], wv.inner_text()])
        check("the installed test number comes from the router even with a cached release",
              wv.locator(".lf-build").is_visible() and wv.inner_text() == "LobbyFence 1.1.0 Test 2 · up to date", wv.inner_text())
        boot(page, fresh, {"/tmp/lobbyfence/status.json": json.dumps(vst)})     # (another browser asks again)
        page.wait_for_function("document.querySelector('.lf-panel-version a.lf-newer')", timeout=5000)
        nl = wv.locator("a.lf-newer")
        check("a newer release does not replace the installed build label",
              wv.inner_text().startswith("LobbyFence 1.1.0 Test 2 · "), wv.inner_text())
        check("a newer version on GitHub: the Status section says so, with a link to it", "version 1.2.0 is out" in nl.inner_text()
              and nl.get_attribute("href") == "https://github.com/Femto-Gurifisu/Lobbyfence/releases/latest" and latest["asked"] == 2,
              [wv.inner_text(), latest["asked"]])
        latest["tag"] = "v1.1.0"

        # A release link or a cached version alone can never install anything.
        offered = "offer 1.1.0 1.10.0 lobbyfence-openwrt.tar.gz " + "a" * 64 + " 1234 " + "f" * 32
        ask = page.locator(".lf-update-check")
        go = page.locator("#modal .lf-update-install")
        close = page.locator("#modal .lf-update-close")
        check("no automatic install or router check", page.evaluate("!window.__updates") and go.count() == 0)
        for response in ("current", "failed", "requirements", "space", "busy", offered.replace("1.10.0", "1.1.0"),
                         offered.replace("openwrt", "ddwrt"), offered.replace("1.10.0", "1.10.0-beta")):
            page.evaluate("s => window.__offer = s", response)
            ask.click()
            check("no install option for " + response[:35], go.count() == 0 and page.locator("#modal .lf-update-status").inner_text() != "Asking the router…")
            close.click()
        page.evaluate("s => { window.__offer = s; window.view.pendingApply = true; }", offered)
        ask.click()
        check("unsaved settings block the update", "Save & Apply" in page.locator("#modal").inner_text() and go.count() == 0)
        close.click()
        page.evaluate("window.view.pendingApply = false")
        ask.click()
        check("explicit GitHub compromise warning and version, install disabled", go.is_disabled()
              and "1.1.0 Test 2 → 1.10.0" in page.locator("#modal").inner_text()
              and "Do not update if you suspect GitHub" in page.locator("#modal").inner_text())
        # What's new: the releases after the installed one up to the offered one, as text
        notes = {"list": [], "status": 200}

        def releases(route):
            route.fulfill(status=notes["status"], content_type="application/json", body=json.dumps(notes["list"]), headers={"Access-Control-Allow-Origin": "*"})
        page.route("https://api.github.com/repos/*/*/releases?per_page=10", releases)

        def rel(v, body, **more):
            return dict({"tag_name": "v" + v, "draft": False, "prerelease": False, "body": body}, **more)
        head = "What LobbyFence is.\\n\\n## Download\\n\\n| a | b |\\n|---|---|\\n\\n".replace("\\n", "\n")
        notes["list"] = [
            rel("1.11.0", "## What's new\n- not offered yet"), rel("1.9.0", head + "## What's new in 1.9.0\n\nOlder one."),
            rel("1.10.0", head + "## What's new in 1.10.0\n\n### Map\n\n- **Bold** and `co<b>de` and *slanted* 2 * 3\n  goes on\n- [a link](https://example.org/x) [bad](javascript:alert(1))\n"
                "\nA paragraph <img src=x onerror=window.__pwned=1> <script>window.__pwned=1</script>![pic](https://example.org/p.png)\n\n| t | u |\n\n```\n## not a heading\n```\n\n## Install\n\nssh line"),
            rel("1.10.0-rc1", "## What's new\nrc"), rel("1.9.5", "## What's new\nbeta", prerelease=True), rel("1.1.0", "## What's new\ninstalled"), None, {"tag_name": 5}]
        close.click()
        ask.click()
        nt = page.locator("#modal .lf-notes-text")
        page.wait_for_selector(".lf-notes-text h4")
        check("What's new: every release from the installed to the offered one, the newest first, nothing else",
              nt.locator("h4").all_inner_texts() == ["LobbyFence 1.10.0", "LobbyFence 1.9.0"], nt.inner_text())
        check("...only their What's new part", "Older one." in nt.inner_text() and not any(x in nt.inner_text() for x in ("Download", "ssh line", "What LobbyFence is", "installed", "beta")), nt.inner_text())
        check("...headings, lists, bold, code and links shown as such", page.evaluate("""(() => { const q = s => [...document.querySelectorAll('.lf-notes-text ' + s)].map(e => e.textContent);
            return [q('h5'), q('li').length, q('strong'), q('code'), q('em'), q('pre')]; })()""") == [["Map"], 2, ["Bold"], ["co<b>de"], ["slanted"], ["## not a heading\n"]], nt.inner_html())
        check("...a list item's next line belongs to it", "2 * 3 goes on" in nt.locator("li").first.inner_text())
        check("...no HTML, pictures or scripts from them, links only to https", page.evaluate("""(() => { const d = document.querySelector('.lf-notes-text');
            return [!window.__pwned, d.querySelectorAll('img,script,b,table').length, [...d.querySelectorAll('a')].map(a => a.href + a.rel)]; })()""")
              == [True, 0, ["https://example.org/xnoopener noreferrer"]], nt.inner_html())
        check("...the install button waits for the tick as before", go.is_disabled())
        for bad in ("status", "list", "body"):
            close.click()
            keep = notes["list"]
            notes.update({"status": {"status": 403}, "list": {"list": {"message": "rate limit"}}, "body": {"list": [rel("1.10.0", None)]}}[bad])
            ask.click()
            page.wait_for_function("document.querySelector('.lf-notes-text') && document.querySelector('.lf-notes-text').style.display === 'none'")
            page.locator(".lf-update-ack").check()
            check("no notes (%s): the link to the release page instead, updating works all the same" % bad,
                  page.locator("#modal .lf-notes a").get_attribute("href") == "https://github.com/Femto-Gurifisu/Lobbyfence/releases/latest" and go.is_enabled())
            notes.update({"status": 200, "list": keep})
        errors[:] = [e for e in errors if "status of 403" not in e]      # (GitHub's refusal above is the test's own)
        close.click()
        check("cancel without installation", page.evaluate("window.__updates.every(s => s === 'update check')"))
        ask.click()
        page.locator(".lf-update-ack").check()
        check("only acknowledging the warning enables installation", go.is_enabled())
        go.click()
        page.wait_for_function("document.querySelector('.lf-update-status').textContent.includes('1.10.0 installed')", timeout=8000)
        check("one confirmed install, then poll status", page.evaluate("window.__updates.filter(s => s !== 'update check')") ==
              ["update install " + "f" * 32, "update status"])
        close.click()

        # ---- 1. fresh install
        hints = [{"mac": "aa:bb:cc:dd:ee:01", "name": "Sams-iPhone", "ip": "192.168.1.23"},
                 {"mac": "aa:bb:cc:dd:ee:02", "name": "", "ip": "192.168.1.40"}]
        page.goto("http://router.test/")
        page.evaluate("""window.__devicesPreset = 1""")
        boot(page, fresh, hints=hints)
        page.evaluate("""window.__devices = [{ mac: 'aa:bb:cc:dd:ee:01', name: 'Sams-iPhone', ipv4: ['192.168.1.23'], ipv6: ['2601:1:2::23'] },
                                           { mac: 'aa:bb:cc:dd:ee:05', name: '', ipv4: ['192.168.1.77'], ipv6: [] }]""")
        check("no Overview: everything on one page (panel present)", page.locator(".lf-panel").count() == 1)
        check("Midnight is the default theme", page.locator(".lf-app.lf-dark").count() == 1 and
              page.evaluate("getComputedStyle(document.querySelector('.lf-app')).backgroundColor") == "rgb(14, 15, 17)")
        bg = page.evaluate("window.__map.style.layers[0].paint['background-color']")
        check("basemap recoloured for Midnight", bg == "#1b1c1f", bg)
        check("lower-detail tiles can finish while zooming in",
              page.evaluate("window.__map.o.cancelPendingTileRequestsWhileZooming") is False)
        check("style camera ignored", "center" not in page.evaluate("window.__map.style"))
        check("starts fitted to the whole world", calls(page, "fitBounds") == [world])
        check("Fit button shows it is active", "lf-on" in page.locator("button", has_text="Fit").get_attribute("class"))
        check("welcome card shown", page.get_by_text("Welcome to LobbyFence").is_visible())
        check("no zone yet: no ports to share either", page.locator(".lf-serversbtn").count() == 1 and page.locator(".lf-shareportsbtn").count() == 0)
        check("welcome: what it can and can't do", page.get_by_text("What it can do").is_visible() and page.get_by_text("What it can't do").is_visible()
              and page.locator(".lf-wyes li").count() >= 4 and page.locator(".lf-wno li").count() >= 4)
        check("welcome: created by Darkness", page.get_by_text("Created by Darkness").is_visible())
        if SHOTS:
            page.screenshot(path=str(SHOTS / "welcome.png"))
        check("panel: LobbyFence is off", page.locator(".lf-panel").get_by_text("LobbyFence is off").is_visible())
        check("panel: API not used yet", page.locator(".lf-panel").get_by_text("API not used yet").is_visible())
        check("panel: server list asks for a zone", page.get_by_text("Create a zone to start learning servers.").is_visible())

        # ---- 2. create a zone, add a circle: camera must not move
        page.get_by_role("button", name="Create your first zone").click()
        modal = page.locator("#modal")
        page.wait_for_function("document.querySelectorAll('#modal select')[2].options.length > 0")
        game, platform, picker, proto = modal.locator("select").nth(0), modal.locator(".lf-nz-platform"), modal.locator("select").nth(2), modal.locator("select").nth(3)
        check("Any game: no device type to choose", not platform.is_visible())
        ports = modal.locator("input").nth(2)
        groups = page.evaluate("[...document.querySelectorAll('#modal optgroup')].filter(g => !g.closest('.lf-nz-platform')).map(g => g.label)")
        check("presets grouped: any / PC & console / fighting games / mobile", groups == ["Any game", "PC & console", "Fighting games", "Mobile"], groups)
        check("default preset is Any game", game.input_value() == "any_udp" and ports.input_value() == "1024-65535")
        check("Any game fills in its name like the others", modal.locator("input").nth(1).input_value() == "Any game")
        check("Custom can be picked", "custom" in page.evaluate("[...document.querySelectorAll('#modal select')[0].options].map(o => o.value)"))
        zones_before = page.evaluate("Object.keys(uciState).length")
        # no device is picked for the person: a zone on the first device in
        # the list (whatever it is) would filter the wrong device
        check("no device picked until the person picks one", picker.input_value() == "" and not modal.locator("input").nth(0).is_visible()
              and modal.get_by_text("Pick the console, PC or phone the game runs on", exact=False).is_visible())
        if SHOTS:
            page.screenshot(path=str(SHOTS / "new-zone-no-device.png"))
        # The stand-in puts the dialog below the page. Let the dialog focus
        # the game and finish scrolling before clicking the device field.
        page.wait_for_function("document.activeElement === document.querySelector('#modal select')")
        picker.scroll_into_view_if_needed()
        page.evaluate("new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))")
        picker.click()
        listed = page.evaluate("[...document.querySelectorAll('.lf-pagelist .lf-pl-opt')].map(e => e.textContent)")
        page.keyboard.press("Escape")
        check("'Choose a device…' is only the empty state, not a choice in the list", listed and not any("Choose a device" in t for t in listed)
              and any(t.startswith("Sams-iPhone") for t in listed) and page.locator("#modal").count() == 1, listed)
        modal.get_by_role("button", name="Create zone").click()
        check("Create zone without a device: asks for one", modal.get_by_text("Pick a device, or enter", exact=False).is_visible()
              and page.locator("#modal").count() == 1 and page.evaluate("Object.keys(uciState).length") == zones_before)
        page.evaluate("[...document.querySelectorAll('#modal p')].filter(e => e.textContent.startsWith('Pick a device')).forEach(e => e.textContent = '')")
        picker.select_option("aa:bb:cc:dd:ee:01")
        burst_in = modal.locator("input[type=number]").first
        check("open for server tests: Any game starts at 0", burst_in.input_value() == "0")
        game.select_option("apex")
        check("Apex Legends: open for server tests set to 2", burst_in.input_value() == "2")
        check("Apex Legends: recommendation shown", modal.get_by_text("Recommended for Apex Legends: 2 or more").is_visible())
        game.select_option("cod")
        check("Call of Duty: open for server tests set to 0", burst_in.input_value() == "0"
              and modal.get_by_text("Recommended for Call of Duty", exact=False).is_visible())
        game.select_option("custom")
        check("Custom: empty ports and name to fill in", ports.input_value() == "" and modal.locator("input").nth(1).input_value() == "")
        modal.get_by_role("button", name="Create zone").click()
        check("Custom needs ports", modal.get_by_text("Custom: enter the game's server ports").is_visible())
        ports.fill("27015"); modal.get_by_role("button", name="Create zone").click()
        check("Custom needs a name", modal.get_by_text("Custom: give the zone a name").is_visible())
        game.select_option("cod")
        check("Call of Duty preset: either-side 3074-3079",
              ports.input_value() == "3074-3079" and modal.get_by_text("Game ports (either side)").is_visible())
        check("Call of Duty: device type to choose, same ports on each", platform.is_visible() and platform.input_value() == ""
              and modal.get_by_text("Same ports on every device type").is_visible())
        modal.get_by_role("button", name="Create zone").click()
        check("a PC & console game needs the device type", modal.get_by_text("Choose the device type", exact=False).last.is_visible() and page.locator("#modal").count() == 1)
        game.select_option("fortnite")
        platform.select_option("ps")
        check("Fortnite on PlayStation: its own ports", ports.input_value() == "9000-9199 10100-10199 15000-15199 22200-22299 36300-36399 37500-37599 39900-39999 41700-41799 42100-42199 48200-48299 51100-51199 53700-53799 56100-56199", ports.input_value())
        platform.select_option("pc")
        check("Fortnite on PC: its own ports", ports.input_value().startswith("9000-9199 10500-10599") and ports.input_value().endswith("45100-45199"), ports.input_value())
        game.select_option("apex")
        check("Apex Legends on PC: its own ports", ports.input_value() == "7700-7799 8100-8199 9000-9099 10000-10599 10700-10899 15000-15099 22200-22299 27000-27199 49000-49099", ports.input_value())
        platform.select_option("ps")
        check("Apex Legends on PlayStation: its own ports", ports.input_value() == "1000-1099 1900-1999 3000-3199 7700-7799 8100-8199 10000-10999 27000-27199 27500-27599 34100-34199", ports.input_value())
        platform.select_option("xbox")
        check("Apex Legends on Xbox (not measured): every port", ports.input_value() == "1024-65535", ports.input_value())
        groups = platform.evaluate("s => [...s.children].map(c => c.tagName === 'OPTGROUP' ? c.label + ': ' + [...c.children].map(o => o.textContent).join(', ') : c.textContent)")
        check("device type: PC, then the consoles in their own group - Nintendo Switch too",
              groups == ["Choose the device type…", "PC", "Consoles: PlayStation, Xbox, Nintendo Switch"], groups)
        platform.select_option("switch")
        check("Apex Legends on Nintendo Switch (not measured): every port", ports.input_value() == "1024-65535", ports.input_value())
        names = page.evaluate("[...[...document.querySelectorAll('#modal optgroup')].find(g => g.label === 'PC & console').children].map(o => o.textContent)")
        check("PC & console games A to Z - Marvel Rivals, Roblox, Rockstar Games, Battlefield, THE FINALS, Minecraft and more",
              names == sorted(names, key=str.lower) and all(n in names for n in ["Marvel Rivals", "Roblox", "Rockstar Games", "THE FINALS", "Minecraft",
                                                                              "Battlefield series", "Rainbow Six Siege X", "EA SPORTS FC 26"]), names)
        game.select_option("gta")
        check("Rockstar Games (GTA Online, Red Dead Online): Rockstar's ports on either side, open for server tests off, its name",
              ports.input_value() == "6672 61455-61458" and modal.get_by_text("Game ports (either side)").is_visible()
              and burst_in.input_value() == "0" and modal.locator("input").nth(1).input_value() == "Rockstar Games"
              and modal.get_by_text("GTA Online and Red Dead Online", exact=False).is_visible(), ports.input_value())
        game.select_option("minecraft")
        check("Minecraft: Java (TCP 25565) and Bedrock (UDP 19132-19133), both protocols",
              ports.input_value() == "19132-19133 25565" and proto.input_value() == "both", ports.input_value())
        game.select_option("arcraiders")
        check("ARC Raiders: every UDP port until its ports are known - and says so",
              ports.input_value() == "1024-65535" and modal.get_by_text("match ports not known yet", exact=False).is_visible())
        game.select_option("marvelrivals")
        check("Marvel Rivals on a device nobody has measured yet: every UDP port, over TCP its own - and says so",
              ports.input_value() == "1024-65535" and modal.get_by_text("over TCP too: 7700-7799, 8800-8899", exact=False).is_visible()
              and modal.get_by_text("not measured yet", exact=False).is_visible(), modal.inner_text()[:700])
        platform.select_option("ps")
        check("...on a PlayStation the ports seen in matches", ports.input_value() == "7700-7799 9900-9999"
              and modal.get_by_text("and relays are blocked", exact=False).is_visible(), ports.input_value())
        platform.select_option("pc")
        check("...and on a PC", ports.input_value() == "5500-5599 7700-7799 9900-9999"
              and modal.get_by_text("players' routers on PC", exact=False).is_visible(), ports.input_value())
        platform.select_option("switch")
        game.select_option("sf6")
        check("Street Fighter 6: Capcom's match ports on either side, open for server tests off",
              ports.input_value() == "30840-30859 30870-30879" and modal.get_by_text("Game ports (either side)").is_visible()
              and burst_in.input_value() == "0" and platform.is_visible() and modal.get_by_text("Peer-to-peer", exact=False).is_visible(), ports.input_value())
        game.select_option("dbx2")
        platform.select_option("ps")
        check("Dragon Ball Xenoverse 2 on PlayStation: the ports players' routers saw, open for server tests off, peer-to-peer",
              ports.input_value() == "1900-2099 3300-3499 3600-3699 8500-8599 8700-8799 9500-9599 22700-22799 23900-23999 31500-31599 32400-32499 "
              "40800-40899 43400-43499 45400-45499 47400-47499 52200-52499 54800-54899 56200-56299 57800-57899 59400-59499 60000-60099"
              and burst_in.input_value() == "0" and modal.get_by_text("Peer-to-peer", exact=False).first.is_visible(), (burst_in.input_value(), modal.get_by_text("Peer-to-peer", exact=False).count(), modal.locator(".lf-nz-note, .lf-note").all_inner_texts()[:3]))
        platform.select_option("pc")
        check("Dragon Ball Xenoverse 2 on PC: its own ports", ports.input_value() == "3400-3499 4100-4299 27000-27199", ports.input_value())
        platform.select_option("switch")
        check("Dragon Ball Xenoverse 2 on Nintendo Switch (not measured): every port", ports.input_value() == "1024-65535", ports.input_value())
        game.select_option("roblox")
        check("Roblox: UDP 49152-65535, published by Roblox",
              ports.input_value() == "49152-65535" and modal.get_by_text("published by Roblox", exact=False).is_visible())

        # the game list opens in the page, inside the window - the browser's own list is as tall as all
        # 31 entries and, on a Mac, runs over the side panel and the browser's tabs
        pl = page.locator(".lf-pagelist")
        def pl_box():
            return page.evaluate("""() => { const b = document.querySelector('.lf-pagelist'); if (!b) return null;
                const r = b.getBoundingClientRect(); return { top: r.top, bottom: r.bottom, left: r.left, right: r.right,
                vh: innerHeight, vw: innerWidth, scrolls: b.scrollHeight > b.clientHeight }; }""")
        game.select_option("any_udp")
        page.evaluate("""window.__pd = null; document.querySelectorAll('#modal select')[0]
            .addEventListener('mousedown', ev => { window.__pd = ev.defaultPrevented; }, { once: true })""")
        game.click()
        b = pl_box()
        check("game list: a click opens the page's list, not the browser's", pl.count() == 1 and page.evaluate("window.__pd") is True, b)
        check("game list: inside the window", b and b["top"] >= 0 and b["bottom"] <= b["vh"] and b["left"] >= 0 and b["right"] <= b["vw"], b)
        heads = pl.locator(".lf-pl-head").all_inner_texts()
        opts = pl.locator(".lf-pl-opt").all_inner_texts()
        check("game list: the groups and every game", heads == ["Any game", "PC & console", "Fighting games", "Mobile"] and len(opts) == page.evaluate("document.querySelectorAll('#modal select')[0].options.length"), (heads, len(opts)))
        check("game list: the current game is marked", pl.locator(".lf-pl-opt[aria-selected=true]").all_inner_texts() == ["Any game (all UDP traffic)"])
        if SHOTS:
            pl.locator(".lf-pl-opt").filter(has_text=re.compile(r"^Marvel Rivals$")).hover()
            page.screenshot(path=str(SHOTS / "game-list.png"))
        pl.locator(".lf-pl-opt").filter(has_text=re.compile(r"^Roblox$")).click()
        check("game list: a pick sets the game and fills in its ports - and the list closes",
              game.input_value() == "roblox" and ports.input_value() == "49152-65535" and pl.count() == 0
              and page.evaluate("document.activeElement === document.querySelectorAll('#modal select')[0]"))
        page.keyboard.press("ArrowDown")
        check("game list: the arrow keys open it too, on the current game", pl.count() == 1
              and pl.locator(".lf-pl-on").inner_text() == "Roblox")
        page.keyboard.press("End")
        end = pl.locator(".lf-pl-on").inner_text()
        page.keyboard.press("Home")
        home = pl.locator(".lf-pl-on").inner_text()
        page.keyboard.type("val")
        check("game list: Home / End and type-to-find", end == "Roblox (mobile)" and home == "Any game (all UDP traffic)"
              and pl.locator(".lf-pl-on").inner_text() == "VALORANT", (end, home))
        page.keyboard.press("Enter")
        check("game list: Enter picks", game.input_value() == "valorant" and pl.count() == 0 and ports.input_value() == "7000-8000 8180-8181")
        page.keyboard.press("ArrowDown")
        page.keyboard.press("Escape")
        check("game list: Escape closes the list, not the dialog", pl.count() == 0 and page.locator("#modal").count() == 1 and game.input_value() == "valorant")
        game.click()
        page.mouse.click(5, 5)
        check("game list: a click elsewhere closes it", pl.count() == 0 and game.input_value() == "valorant")
        # every list looks the same: the short ones (protocol, filtering, device type) open in the page too
        proto.click()
        check("protocol list: in the page too", pl.count() == 1 and pl.locator(".lf-pl-opt").all_inner_texts() == ["UDP", "TCP", "UDP and TCP"],
              pl.locator(".lf-pl-opt").all_inner_texts())
        pl.locator(".lf-pl-opt").filter(has_text=re.compile(r"^TCP$")).click()
        check("protocol list: a pick sets it", proto.input_value() == "tcp" and pl.count() == 0)
        proto.select_option("udp")
        platform.click()
        check("device type list: in the page, with the consoles' group",
              pl.locator(".lf-pl-head").all_inner_texts() == ["Consoles"] and "Nintendo Switch" in pl.locator(".lf-pl-opt").all_inner_texts())
        page.keyboard.press("Escape")
        modal.locator("select").last.click()
        check("filtering list: in the page", pl.count() == 1 and pl.locator(".lf-pl-opt").count() == 3)
        page.keyboard.press("Escape")
        vp = page.viewport_size
        page.set_viewport_size({"width": vp["width"], "height": 460})
        game.click()
        b = pl_box()
        check("game list: a short window - still inside it, and it scrolls", b and b["top"] >= 0 and b["bottom"] <= 460 and b["scrolls"], b)
        page.keyboard.press("Escape")
        page.set_viewport_size(vp)
        game.select_option("roblox")
        platform.select_option("xbox")
        game.select_option("codm")
        check("CoD Mobile preset: UDP 7500-8000, official",
              ports.input_value() == "7500-8000" and proto.input_value() == "udp" and modal.get_by_text("published by Activision", exact=False).is_visible())
        check("name follows the preset", modal.locator("input").nth(1).input_value() == "Call of Duty: Mobile")
        opts = picker.locator("option").all_inner_texts()
        check("device picker lists known devices", opts[0] == "Choose a device…" and opts[1].startswith("Sams-iPhone - 192.168.1.23") and opts[-1].startswith("Enter an address"), opts)
        check("device picker shows IPv4, IPv6 and MAC", "2601:1:2::23" in opts[1] and "AA:BB:CC:DD:EE:01" in opts[1], opts[1])
        check("devices only the router knows are listed too", any("192.168.1.77" in o for o in opts), opts)
        picker.select_option("aa:bb:cc:dd:ee:01")
        check("picked device shows all its addresses", modal.get_by_text("IPv6: 2601:1:2::23").is_visible())
        check("picked device hides the manual field", not modal.locator("input").nth(0).is_visible())
        check("MAC matching explained", modal.get_by_text("Matched by MAC address", exact=False).is_visible())
        picker.select_option("#manual")
        check("manual entry possible", modal.locator("input").nth(0).is_visible())
        modal.locator("input").nth(0).fill("not-a-device")
        modal.get_by_role("button", name="Create zone").click()
        check("bad device rejected", modal.get_by_text("Pick a device, or enter", exact=False).is_visible())
        picker.select_option("aa:bb:cc:dd:ee:01")
        modal.get_by_role("button", name="Create zone").click()
        check("zone created", page.locator("#modal").count() == 0 and page.locator(".lf-bar select").first.input_value() == "call_of_duty_mobile")
        z = page.evaluate("uciState.call_of_duty_mobile")
        check("new zones filter strictly by default", z.get("mode") == "enforce" and z.get("strict") == "1", z)
        check("new zone stores the game's value (CoD Mobile: 0) and the game", z.get("burst_servers") == "0" and z.get("burst_open") == "20" and z.get("game") == "codm", z)
        page.wait_for_timeout(100)
        check("new zone saved at once", "call_of_duty_mobile" in (page.evaluate("window.__saved") or {}))
        check("zone stores phone MAC + CoD Mobile ports",
              z["device"] == ["aa:bb:cc:dd:ee:01"] and z["remote_port"] == ["7500-8000"] and z["proto"] == "udp" and "port" not in z, z)
        before = len(page.evaluate("window.__map.calls"))
        page.evaluate("window.__map.fire('click', { lngLat: { lng: 8.6821, lat: 50.1109 } })")
        check("circle listed in the panel", page.locator(".lf-crow").count() == 1)
        check("adding a circle does not move the map", len(page.evaluate("window.__map.calls")) == before)
        page.evaluate("""() => { const live = window.__markers.filter(m => !m.removed);
            live[1].p = { lng: 8.6821 + 1000 / (111.32 * Math.cos(50.1109 * Math.PI / 180)), lat: 50.1109 };
            live[1].fire('drag'); live[1].fire('dragend'); }""")
        check("resizing does not move the map", len(page.evaluate("window.__map.calls")) == before)
        check("Fit still active after editing", "lf-on" in page.locator("button", has_text="Fit").get_attribute("class"))
        # resizing a circle (a user's recording): the panel's numbers follow the handle while it is dragged - they stayed
        # at the old size until it was let go, while the circle on the map had grown to thousands of km
        page.wait_for_timeout(50)
        live = page.evaluate("""() => { const live = window.__markers.filter(m => !m.removed);
            live[1].p = { lng: 8.6821 + 1500 / (111.32 * Math.cos(50.1109 * Math.PI / 180)), lat: 50.1109 }; live[1].fire('drag');
            return [document.querySelector('.lf-crow[data-ci="0"] .lf-rad').value, Math.round(window.view.circles[window.view.zone][0].r)]; }""")
        check("the radius in the panel follows the edge handle while it is dragged", live[0] == str(live[1]) and live[1] > 1300, live)
        # let go up and to the right of the middle: the handle stays there - it went back to the circle's east (a big
        # circle's east is low on its right side on a flat map: the handle jumped away from under the pointer)
        drop = page.evaluate("""() => { const live = window.__markers.filter(m => !m.removed), c = window.view.circles[window.view.zone][0];
            live[1].p = { lng: c.lon + 25, lat: c.lat + 15 }; live[1].fire('drag'); live[1].fire('dragend'); return [live[1].p.lng, live[1].p.lat]; }""")
        page.wait_for_timeout(50)
        pos = page.evaluate("() => { const m = window.__markers.filter(m => !m.removed)[1]; return [m.p.lng, m.p.lat]; }")
        check("the edge handle stays where it was let go", abs(pos[0] - drop[0]) < 1e-6 and abs(pos[1] - drop[1]) < 1e-6, [pos, drop])
        # dragged far out, a circle takes in the whole map (a user's recording: capped at 20 000 km, it never did)
        cover = page.evaluate("""() => { const live = window.__markers.filter(m => !m.removed), c = window.view.circles[window.view.zone][0];
            live[1].p = { lng: c.lon + 120, lat: 30 }; live[1].fire('drag');
            const part = c.r;
            live[1].p = { lng: c.lon + 200, lat: 40 }; live[1].fire('drag');   // (past the world's right side)
            if (part > 15000) return [0, 'not yet'];
            const r = c.r; live[1].fire('dragend'); return [r, document.querySelector('.lf-crow[data-ci="0"] .lf-rad').value]; }""")
        page.wait_for_timeout(50)
        whole = page.evaluate("""() => { const c = window.view.circles[window.view.zone][0], pts = [[-89, -179], [89, 179], [0, c.lon + 180], [-85, c.lon + 180]];
            return pts.every(p => window.view.classify({ lat: p[0], lon: p[1], cc: 'XX' }) === 'in'); }""")
        check("dragged far out, the circle takes in the whole map", cover[0] > 20000 and whole and cover[1] == str(round(cover[0])), cover)
        hpos = page.evaluate("() => { const m = window.__markers.filter(m => !m.removed)[1]; return [m.p.lng, m.p.lat]; }")
        check("...its handle stays on the map, to make it smaller again", abs(hpos[1]) <= 84.001, hpos)
        page.evaluate("""r => { const i = document.querySelector('.lf-crow[data-ci="0"] .lf-rad'); i.value = r; i.dispatchEvent(new Event('change')); }""", "99999")
        page.evaluate("""r => { const i = document.querySelector('.lf-crow[data-ci="0"] .lf-rad'); i.value = r; i.dispatchEvent(new Event('change')); }""", "40000")
        check("...typing more than that gives just the whole map", page.evaluate("window.view.circles[window.view.zone][0].r") == cover[0])
        # circles are round on the flat map now (a user's recording: one grew as an oval); on the globe a big one is
        # not, and the panel says why
        setr = """r => { const i = document.querySelector('.lf-crow[data-ci="0"] .lf-rad'); i.value = r; i.dispatchEvent(new Event('change')); }"""
        page.evaluate(setr, "5000")
        check("a big circle on the flat map: no note (it is round there)", page.locator(".lf-stretch").count() == 0)
        page.get_by_role("button", name="Globe").click()
        check("...on the globe the panel says it is round on the flat map, which the router goes by",
              page.locator(".lf-stretch").count() == 1 and "flat map" in page.locator(".lf-stretch").inner_text())
        page.evaluate(setr, "800")
        check("...not for a small one", page.locator(".lf-stretch").count() == 0)
        page.get_by_role("button", name="Globe").click()
        page.evaluate(setr, "1000")
        page.wait_for_timeout(50)
        check("the radius field says what the km means (east-west, at its middle)",
              "east-west" in (page.locator('.lf-crow[data-ci="0"] .lf-rad').get_attribute("title") or ""))

        # ---- 2b. polygons: draw, close on the first corner, double-click, Esc, edit
        page.get_by_role("button", name="Draw polygon").click()
        check("polygon mode explains itself", page.get_by_text("Click the map to place the corners", exact=False).is_visible())
        for lng, lat in [(10, 40), (20, 40), (20, 50)]:
            page.evaluate(f"window.__map.userClick({lng}, {lat})")
        check("button offers to finish after 3 corners", page.get_by_role("button", name="Finish polygon").is_visible())
        draft = page.evaluate("window.__map.getSource('lf-draft').data.features.length")
        check("draft corners drawn", draft >= 3, draft)
        page.evaluate("window.__map.userClick(10.2, 40.2)")   # within 10 px of the first corner
        check("clicking the first corner closes the polygon", page.locator(".lf-poly").count() == 1)
        regions = page.evaluate("window.__map.getSource('lf-circles').data.features.map(f => f.properties.kind)")
        check("circle and polygon both drawn", sorted(regions) == ["circle", "polygon"], regions)
        check("draft cleared", page.evaluate("window.__map.getSource('lf-draft').data.features.length") == 0)
        page.get_by_role("button", name="Draw polygon").click()
        check("double-click zoom off while drawing", page.evaluate("window.__map.dblZoom") is False)
        for lng, lat in [(-80, 30), (-70, 30), (-70, 45), (-80, 45)]:
            page.evaluate(f"window.__map.userClick({lng}, {lat})")
        page.evaluate("window.__map.userClick(-80, 45)")       # 2nd click of a double-click: ignored
        page.evaluate("window.__map.fire('dblclick', { preventDefault() {} })")
        check("double-click finishes", page.locator(".lf-poly").count() == 2 and page.get_by_text("Polygon, 4 corners").is_visible())
        check("double-click zoom back on", page.evaluate("window.__map.dblZoom") is True)
        page.get_by_role("button", name="Draw polygon").click()
        page.evaluate("window.__map.userClick(0, 0)")
        page.keyboard.press("Escape")
        check("Esc cancels a polygon", page.locator(".lf-poly").count() == 2 and page.get_by_role("button", name="Draw polygon").is_visible())
        page.evaluate("""() => { const v = window.__markers.filter(m => !m.removed && m.o.element.classList.contains('lf-vertex'));
            v[v.length - 1].o.element.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true })); }""")
        check("right-click removes a corner", page.get_by_text("Polygon, 3 corners").count() == 2)
        page.evaluate("window.view.handleSave()")
        polys = page.evaluate("uciState.call_of_duty_mobile.polygon")
        check("polygons saved as lat,lon lists", len(polys) == 2 and polys[0] == "40.0000,10.0000;40.0000,20.0000;50.0000,20.0000", polys)

        # ---- 2b+. straight edges: align prompt, Straighten, linked corner drag; clear shapes
        def polys_now():
            return page.evaluate("window.view.polygons.call_of_duty_mobile")
        def straight(pts):
            n = len(pts)
            return all(abs(pts[i][1] - pts[(i + 1) % n][1]) < 1e-9 or abs(pts[i][0] - pts[(i + 1) % n][0]) < 1e-9 for i in range(n))
        check("no Snap button any more", page.get_by_role("button", name="Snap").count() == 0)
        page.get_by_role("button", name="Draw polygon").click()
        for lng, lat in [(60, 10), (70.4, 10.5), (70.1, 19.6), (59.8, 20.3)]:
            page.evaluate(f"window.__map.userClick({lng}, {lat})")
        page.keyboard.press("Enter")
        check("corners land exactly where clicked", polys_now()[-1][1] == [70.4, 10.5], polys_now()[-1])
        check("prompt offers to make every edge straight", page.get_by_text("Make every edge straight? Your shape becomes a square / rectangle.").is_visible())
        page.evaluate("window.__map.userClick(70.4, 10.5)")   # the click that finished it also reaches the map
        page.wait_for_timeout(1500)
        check("align offer stays on screen while the polygon is selected", page.locator(".lf-prompt").is_visible())
        page.keyboard.press("Escape")
        check("deselecting hides it", page.locator(".lf-prompt").count() == 0)
        page.locator(".lf-poly .lf-num").last.click()
        check("selecting it again brings it back", page.get_by_text("Make every edge straight?", exact=False).is_visible())
        page.get_by_role("button", name="Keep as drawn").click()
        free = polys_now()[-1]
        check("'Keep as drawn' keeps it", not straight(free) and page.locator(".lf-prompt").count() == 0, free)
        page.keyboard.press("Escape"); page.locator(".lf-poly .lf-num").last.click()
        check("...and doesn't ask again for that shape", page.locator(".lf-prompt").count() == 0)
        page.locator(".lf-poly").last.get_by_role("button", name="Straighten").click()
        page.wait_for_timeout(100)
        check("panel Straighten lines it up", straight(polys_now()[-1]), polys_now()[-1])
        check("...and says so", page.get_by_text("Edges straightened.").is_visible())
        page.locator(".lf-poly").last.get_by_role("button", name="Straighten").click()
        check("Straighten on a straight shape explains why nothing changed", page.get_by_text("Already straight", exact=False).is_visible())
        page.keyboard.press("Escape")
        page.get_by_role("button", name="Draw polygon").click()
        for lng, lat in [(30, 10), (40.4, 10.5), (40.1, 19.6), (29.8, 20.3)]:
            page.evaluate(f"window.__map.userClick({lng}, {lat})")
        page.keyboard.press("Enter")
        page.get_by_role("button", name="Align").click()
        sq = polys_now()[-1]
        check("'Align' turns a hand-drawn square into an exact rectangle", straight(sq) and len(sq) == 4, sq)
        page.get_by_role("button", name="Draw polygon").click()
        for lng, lat in [(0, 50), (12, 56), (8, 66), (-4, 60)]:      # a badly tilted square (edges ~30 degrees off)
            page.evaluate(f"window.__map.userClick({lng}, {lat})")
        page.keyboard.press("Enter")
        page.get_by_role("button", name="Align").click()
        tilt = polys_now()[-1]
        check("'Align' squares up even a badly tilted shape", straight(tilt) and len(tilt) == 4, tilt)
        check("the offer goes away once it's straight", page.locator(".lf-prompt").count() == 0)
        page.keyboard.press("Escape")
        page.get_by_role("button", name="Draw polygon").click()
        for lng, lat in [(0, 60), (20, 75), (40, 60)]:
            page.evaluate(f"window.__map.userClick({lng}, {lat})")
        page.keyboard.press("Enter")
        page.get_by_role("button", name="Align").click()
        tri = polys_now()[-1]
        check("a triangle becomes the rectangle around it", straight(tri) and len(tri) == 4, tri)
        polys = polys_now()
        idx_free = len(polys) - 4
        page.locator(".lf-poly").nth(idx_free).get_by_role("button", name="Straighten").click()
        fixed = polys_now()[idx_free]
        check("Straighten makes the edges straight", straight(fixed), fixed)
        page.wait_for_timeout(600)
        saved_polys = page.evaluate("window.__saved.call_of_duty_mobile.polygon")
        check("edits are saved right away (no Save & Apply needed to keep them)", len(saved_polys) == len(polys_now()), saved_polys)
        check("saved note points to Save & Apply", page.get_by_text("Changes saved - press Save & Apply", exact=False).is_visible())
        check("LuCI's change counter refreshed", page.evaluate("window.__changesInit || 0") >= 1)
        # clear shapes: no fill unless selected; handles only on the selected shape
        fill = json.dumps(page.evaluate("window.__map.layers['lf-circle-fill'].paint['fill-opacity']"))
        check("saved shapes are see-through", fill.replace(" ", "").endswith(",0.22,0.1]"), fill)
        page.locator(".lf-poly").nth(idx_free + 1).click()
        nverts = page.evaluate("window.__markers.filter(m => !m.removed && m.o.element.classList.contains('lf-vertex')).length")
        check("only the selected shape shows handles", nverts == len(polys_now()[idx_free + 1]), nverts)
        check("no circle handles while a polygon is selected - only the polygon's own middle (move) handle",
              page.evaluate("window.__markers.filter(m => !m.removed && !m.o.element.classList.contains('lf-vertex')).length") == 1)
        # drag a corner of the rectangle: its neighbours follow, edges stay straight
        page.evaluate("""() => {
            const v = window.__markers.filter(m => !m.removed && m.o.element.classList.contains('lf-vertex'));
            v[0].fire('dragstart'); v[0].p = { lng: 25, lat: 5 }; v[0].fire('drag'); v[0].fire('dragend');
        }""")
        moved = polys_now()[idx_free + 1]
        check("dragging a corner keeps the rectangle straight", straight(moved) and moved[0] == [25, 5], moved)
        page.keyboard.press("Escape")
        check("deselecting hides all handles", page.evaluate("window.__markers.filter(m => !m.removed).length") == 0)

        # ---- 2b++. switching tabs and coming back keeps everything
        before_regions = page.locator(".lf-crow").count()
        boot(page, page.evaluate("window.__saved"), clear_storage=False, changes={"lobbyfence": [["set", "x"]]})
        check("after a tab switch the regions are still there", page.locator(".lf-crow").count() == before_regions)
        check("and the page says they still need Save & Apply", page.get_by_text("Changes saved - press Save & Apply", exact=False).is_visible())

        # ---- 2d. select a shape, Delete key, drag to move
        def shapes():
            return page.evaluate("[window.view.circles.call_of_duty_mobile.length, window.view.polygons.call_of_duty_mobile.length]")
        def press_shape(kind, idx, lng, lat):
            page.evaluate(f"""window.__map.fire('mousedown', {{ type: 'mousedown', features: [{{ properties: {{ kind: '{kind}', idx: {idx} }} }}],
                lngLat: {{ lng: {lng}, lat: {lat} }}, point: {{ x: 0, y: 0 }}, preventDefault() {{ window.__pd = 1; }} }}, 'lf-circle-fill')""")
        n_c, n_p = shapes()
        press_shape("polygon", 0, 15, 45)
        page.evaluate("window.__map.fire('mouseup', {})")
        check("clicking a shape selects it", page.evaluate("JSON.stringify(window.view.selected)") == '{"kind":"polygon","idx":0}'
              and page.locator(".lf-crow.lf-sel").count() == 1)
        sel_feats = page.evaluate("window.__map.getSource('lf-circles').data.features.filter(f => f.properties.sel).map(f => f.properties.kind)")
        check("selected shape is highlighted on the map", sel_feats == ["polygon"], sel_feats)
        check("map panning held back while pressing a shape", page.evaluate("window.__pd") == 1)
        page.locator(".lf-search input").focus()
        page.keyboard.press("Delete")
        check("Delete while typing does not remove shapes", shapes() == [n_c, n_p])
        page.locator(".lf-search input").blur()
        page.keyboard.press("Delete")
        check("Delete key removes the selected shape", shapes() == [n_c, n_p - 1] and page.evaluate("window.view.selected") is None)
        page.wait_for_timeout(600)
        check("deletion saved", len(page.evaluate("window.__saved.call_of_duty_mobile.polygon || []")) == n_p - 1)
        page.locator(".lf-crow").first.click(position={"x": 4, "y": 4})
        page.keyboard.press("Escape")
        check("Esc deselects", page.evaluate("window.view.selected") is None)
        page.keyboard.press("Backspace")
        check("Backspace with nothing selected does nothing", shapes() == [n_c, n_p - 1])
        # drag a circle by its body
        c0 = page.evaluate("JSON.parse(JSON.stringify(window.view.circles.call_of_duty_mobile[0]))")
        press_shape("circle", 0, c0["lon"], c0["lat"])
        page.evaluate(f"window.__map.fire('mousemove', {{ lngLat: {{ lng: {c0['lon'] + 10}, lat: {c0['lat']} }}, point: {{ x: 80, y: 0 }} }})")
        page.evaluate("window.__map.fire('mouseup', {})")
        c1 = page.evaluate("window.view.circles.call_of_duty_mobile[0]")
        check("dragging a circle moves it", abs(c1["lon"] - c0["lon"] - 10) < 1e-6 and abs(c1["lat"] - c0["lat"]) < 1e-6 and c1["r"] == c0["r"], [c0, c1])
        # drag a polygon: shape kept, just moved
        p0 = page.evaluate("JSON.parse(JSON.stringify(window.view.polygons.call_of_duty_mobile[0]))")
        press_shape("polygon", 0, p0[0][0], p0[0][1])
        page.evaluate(f"window.__map.fire('mousemove', {{ lngLat: {{ lng: {p0[0][0] - 20}, lat: {p0[0][1] + 5} }}, point: {{ x: -100, y: -40 }} }})")
        page.evaluate("window.__map.fire('mouseup', {})")
        p1 = page.evaluate("window.view.polygons.call_of_duty_mobile[0]")
        check("dragging a polygon moves all corners together",
              all(abs(b[0] - a[0] + 20) < 1e-6 for a, b in zip(p0, p1)) and abs(p1[0][1] - p0[0][1] - 5) < 1e-6, [p0, p1])
        check("a moved straight polygon stays straight", straight(p1) == straight(p0))
        page.wait_for_timeout(600)
        check("move saved", page.evaluate("window.__saved.call_of_duty_mobile.circle[0]").startswith(f"{c1['lat']:.4f},"))
        press_shape("circle", 0, 0, 0)
        page.evaluate("window.__map.fire('mousemove', { lngLat: { lng: 0.0001, lat: 0 }, point: { x: 1, y: 0 } })")
        page.evaluate("window.__map.fire('mouseup', {})")
        check("a tiny wobble is a click, not a move", page.evaluate("window.view.circles.call_of_duty_mobile[0].lon") == c1["lon"])
        page.keyboard.press("Escape")

        # ---- 2c. full screen and panel
        page.get_by_role("button", name="Full screen").click()
        check("full screen fills the window", page.locator(".lf-app.lf-full").count() == 1 and
              page.evaluate("document.querySelector('.lf-app').getBoundingClientRect().height") >= 890)
        page.get_by_role("button", name="Panel", exact=True).click()
        check("panel can be hidden for a map-only view", page.locator(".lf-app.lf-nopanel").count() == 1 and not page.locator(".lf-panel").is_visible())
        page.wait_for_timeout(150)
        check("map resized after layout changes", page.evaluate("window.__map.resized || 0") >= 1)
        if SHOTS:
            page.screenshot(path=str(SHOTS / "fullscreen-nopanel.png"))
        page.get_by_role("button", name="Panel", exact=True).click()
        if SHOTS:
            page.screenshot(path=str(SHOTS / "fullscreen.png"))
        page.get_by_role("button", name="Exit full screen").click()
        check("full screen can be left", page.locator(".lf-app.lf-full").count() == 0 and page.locator(".lf-panel").is_visible())

        # ---- 3. user pans -> fit off; Fit -> world again
        page.evaluate("window.__map.userPan(8, 50, 5)")
        check("panning turns Fit off", "lf-on" not in page.locator("button", has_text="Fit").get_attribute("class"))
        check("view remembered", json.loads(page.evaluate("localStorage.getItem('lobbyfence.view')"))["fit"] is False)
        page.locator("button", has_text="Fit").click()
        check("Fit returns to the whole world", calls(page, "fitBounds")[-1] == world)
        check("Fit state remembered", json.loads(page.evaluate("localStorage.getItem('lobbyfence.view')"))["fit"] is True)

        # ---- 3b. View menu: borderless, endless, borders, zoom out completely
        check("by default only country borders are on (not endless, not borderless)",
              page.evaluate("window.__map.o.renderWorldCopies") is False and page.locator(".lf-app.lf-borderless").count() == 0)
        page.locator("button", has_text="View").click()
        menu = page.locator(".lf-menu")
        check("View menu opens", menu.is_visible())
        checks = page.evaluate("[...document.querySelectorAll('.lf-menu .lf-mitem')].map(l => [l.innerText.trim(), l.querySelector('input').checked])")
        check("menu: Country borders and Place names ticked (no Map size: this stand-in for the map has no limits of its own to set)",
              checks == [["Borderless", False], ["Endless map", False], ["Country borders", True], ["Place names", True], ["States", False]], checks)
        # place names off: every basemap name layer hidden, LobbyFence's own layers untouched
        page.evaluate("""() => { const st = window.__map.getStyle(); st.layers.push({ id: 'place_city', type: 'symbol' }, { id: 'water_name', type: 'symbol' },
            { id: 'lf-label-continent', type: 'symbol' }, { id: 'lf-home', type: 'symbol' }); }""")
        menu.get_by_text("Place names").click()
        lay = page.evaluate("window.__map.layout || {}")
        check("Place names off: every name on the map hidden, the home pin stays",
              lay.get("place_city.visibility") == "none" and lay.get("water_name.visibility") == "none" and
              lay.get("lf-label-continent.visibility") == "none" and "lf-home.visibility" not in lay, lay)
        menu.get_by_text("Place names").click()
        lay = page.evaluate("window.__map.layout || {}")
        check("...and back on", lay.get("place_city.visibility") == "visible", lay)
        # States: our state lines and short names on, the basemap's long state names make way
        page.evaluate("""() => { const st = window.__map.getStyle(); st.layers.push({ id: 'place_state', type: 'symbol' },
            { id: 'lf-state-lines', type: 'line' }, { id: 'lf-state-labels', type: 'symbol' }); }""")
        menu.get_by_text("States").click()
        lay = page.evaluate("window.__map.layout || {}")
        check("States on: state lines and short names shown, the basemap's own state names hidden",
              lay.get("lf-state-lines.visibility") == "visible" and lay.get("lf-state-labels.visibility") == "visible"
              and lay.get("place_state.visibility") == "none" and lay.get("place_city.visibility") == "visible", lay)
        check("...remembered", json.loads(page.evaluate("localStorage.getItem('lobbyfence.viewopts')")).get("states") is True)
        menu.get_by_text("Place names").click()
        lay = page.evaluate("window.__map.layout || {}")
        check("...Place names off hides the short names too (they are names), the state lines stay",
              lay.get("lf-state-labels.visibility") == "none" and lay.get("lf-state-lines.visibility") == "visible" and
              lay.get("place_city.visibility") == "none" and lay.get("place_state.visibility") == "none", lay)
        menu.get_by_text("Place names").click()
        lay = page.evaluate("window.__map.layout || {}")
        check("...and back with Place names", lay.get("lf-state-labels.visibility") == "visible" and lay.get("place_state.visibility") == "none", lay)
        menu.get_by_text("States").click()
        lay = page.evaluate("window.__map.layout || {}")
        check("States off: ours hidden, the basemap's state names back",
              lay.get("lf-state-lines.visibility") == "none" and lay.get("lf-state-labels.visibility") == "none" and lay.get("place_state.visibility") == "visible", lay)
        menu.get_by_text("Place names").click()
        menu.get_by_text("Endless map").click()
        check("endless can be switched on", page.evaluate("window.__map.worldCopies") is True)
        menu.get_by_text("Borderless").click()
        check("borderless fills the window without a frame",
              page.evaluate("getComputedStyle(document.querySelector('.lf-app')).position") == "fixed" and
              page.evaluate("getComputedStyle(document.querySelector('.lf-app')).paddingTop") == "0px")
        page.keyboard.press("Escape")
        check("Esc closes the View menu first", not menu.is_visible())
        page.keyboard.press("Escape")
        check("Esc leaves borderless", page.locator(".lf-app.lf-borderless").count() == 0)
        opts = json.loads(page.evaluate("localStorage.getItem('lobbyfence.viewopts')"))
        check("view options remembered", opts == {"endless": True, "borders": True, "borderless": False, "labels": False, "states": False, "size": "whole"}, opts)
        page.evaluate("localStorage.removeItem('lobbyfence.viewopts')")
        page.locator("button", has_text="Fit").click()
        page.evaluate("window.view.handleSave()")

        # ---- 4. reload (what Save & Apply does): stays fitted, never zooms to the circle
        saved = page.evaluate("window.__saved")
        boot(page, saved, clear_storage=False)
        check("after reload: still the whole world", calls(page, "fitBounds") == [world], calls(page, "fitBounds"))
        check("after reload: no jump to the circle", calls(page, "jumpTo") == [] and calls(page, "flyTo") == [])
        # a reload after the user zoomed somewhere keeps that view
        page.evaluate("window.__map.userPan(-74, 40.7, 6)")
        boot(page, saved, clear_storage=False)
        jumps = calls(page, "jumpTo")
        check("after reload: keeps a view the user chose", len(jumps) == 1 and jumps[0]["zoom"] == 6 and calls(page, "fitBounds") == [], jumps)
        # ...also when the page changes size before the map has loaded (it saved the map's start view over it)
        page.evaluate("localStorage.setItem('test.early', 'resize')")
        boot(page, saved, clear_storage=False)
        jumps = calls(page, "jumpTo")
        check("...also when the page changes size while the map is still loading (a tab in the background)", len(jumps) == 1 and jumps[0]["zoom"] == 6
              and jumps[0]["center"] == [-74, 40.7] and calls(page, "fitBounds") == [], jumps)
        page.evaluate("localStorage.setItem('test.early', 'pan')")
        boot(page, saved, clear_storage=False)
        view = json.loads(page.evaluate("localStorage.getItem('lobbyfence.view')"))
        check("the map moved by the user while it is still loading: stays there", calls(page, "jumpTo") == [] and calls(page, "fitBounds") == []
              and view["center"] == [10, 50] and view["zoom"] == 5 and view["fit"] is False, (calls(page, "jumpTo"), view))
        page.evaluate("localStorage.setItem('test.early', 'fit')")
        boot(page, saved, clear_storage=False)
        view = json.loads(page.evaluate("localStorage.getItem('lobbyfence.view')"))
        check("Fit pressed while the map is still loading: stays so", calls(page, "jumpTo") == [] and calls(page, "fitBounds")[-1:] == [world] and view["fit"] is True, (calls(page, "jumpTo"), view))
        page.evaluate("localStorage.removeItem('test.early')")

        # ---- 5. servers panel + API status
        cfg = dict(fresh)
        cfg["globals"] = dict(fresh["globals"], enabled="1")
        cfg["game"] = {".name": "game", ".type": "zone", "label": "Game", "enabled": "1", "mode": "enforce",
                       "circle": ["50.1109,8.6821,800"]}
        servers = ("45.10.0.1 in 50.11 8.68 DE 1700000000\n80.20.0.1 out 40.71 -74.0 US 1700000100\n"
                   "99.1.1.1 out 35.68 139.7 JP 1700000200\n9.9.9.9 pending - - -- 1700000300\n")
        status = {"version": "1.0.0", "enabled": True, "active": True, "updated": 1, "interval": 60,
                  "geo": {"last_ok": 0, "pending": 1, "error": "no answer - check the router's internet connection"},
                  "zones": [{"id": "game", "label": "Game", "enabled": True, "mode": "enforce", "strict": False,
                             "region": True, "servers": 4, "inside": 1, "outside": 2, "pending": 1,
                             "unlocatable": 0, "packets": 12345, "blocked": 67,
                             "devices": ["192.168.1.23", "fd00::23"], "macs": 1}]}
        files = {"/tmp/lobbyfence/game.servers": servers, "/tmp/lobbyfence/status.json": json.dumps(status)}
        services = {"lobbyfence": {"instances": {"instance1": {"running": True}}}}
        boot(page, cfg, files, services)
        page.wait_for_function("document.querySelector('.lf-tabs') && document.querySelector('.lf-tabs').innerText.includes('Blocked')")
        panel = page.locator(".lf-panel")
        check("panel: running, rules loaded", panel.get_by_text("Running").is_visible() and panel.get_by_text("rules loaded").is_visible())
        check("panel: packet counters", panel.get_by_text("Game packets: 12,345").is_visible() and panel.get_by_text("Blocked: 67").is_visible())
        check("panel: API problem shown", panel.get_by_text("API problem:").is_visible())
        check("panel: device addresses", panel.get_by_text("Device at 192.168.1.23 + 1 IPv6").is_visible())
        page.wait_for_function("document.querySelector('.lf-panel-version') && document.querySelector('.lf-panel-version').innerText.includes('is out')", timeout=5000)
        check("panel: LobbyFence's version, and that a newer one is out", page.locator(".lf-panel-version").inner_text() == "LobbyFence 1.0.0 · version 1.1.0 is out - update",
              page.locator(".lf-panel-version").inner_text())
        check("panel: no 'no traffic' warning while packets flow", panel.get_by_text("No game traffic").count() == 0)
        page.evaluate("window.view.statusKnown = false; window.view.renderStatus()")
        check("before the router's first answer: \"Asking the router…\" - not \"Not running\" with a Start button, nor \"API not used yet\"",
              panel.get_by_text("Asking the router…").count() == 1 and panel.get_by_text("Not running").count() == 0
              and panel.get_by_role("button", name="Start LobbyFence").count() == 0 and panel.get_by_text("API not used yet").count() == 0)
        page.evaluate("window.view.statusKnown = true; window.view.renderStatus()")
        page.evaluate("window.__sv = window.view.servers; window.view.servers = []; window.view.serversOf = null; window.view.renderServers()")
        check("...and its server list: not \"No allowed servers learned yet\" while it is still being read",
              page.locator(".lf-empty").all_inner_texts() == ["Asking the router…"], page.locator(".lf-empty").all_inner_texts())
        page.evaluate("window.view.serversOf = window.view.zone; window.view.renderServers()")
        check("...once it is there and empty, that", "No allowed servers learned yet" in page.locator(".lf-empty").inner_text(), page.locator(".lf-empty").all_inner_texts())
        page.evaluate("window.view.servers = window.__sv; window.view.renderServers()")
        tabs = page.locator(".lf-tab").all_inner_texts()
        check("tabs count allowed / blocked / unknown", [t.split()[-1] for t in tabs] == ["1", "2", "1"], tabs)
        check("allowed list shows the inside server", page.locator(".lf-row .lf-ip").all_inner_texts() == ["45.10.0.1"])
        page.locator(".lf-tab", has_text="Blocked").click()
        rows = page.locator(".lf-row .lf-ip").all_inner_texts()
        check("blocked list, newest first", rows == ["99.1.1.1", "80.20.0.1"], rows)
        check("blocked rows say how far outside", "km outside" in page.locator(".lf-row").first.inner_text())
        page.locator(".lf-search input").fill("jp")
        check("search by country", page.locator(".lf-row .lf-ip").all_inner_texts() == ["99.1.1.1"])
        page.locator(".lf-row").first.click()
        fly = calls(page, "flyTo")
        check("clicking a server flies to it", fly and fly[-1]["center"] == [139.7, 35.68], fly)
        check("and opens its popup", "99.1.1.1" in page.evaluate("window.__popup.html"))
        check("popup offers allow / block", page.locator("#fake-popup").get_by_role("button", name="Always allow").is_visible()
              and page.locator("#fake-popup").get_by_role("button", name="Always block").is_visible())
        check("and leaves Fit mode", "lf-on" not in page.locator("button", has_text="Fit").get_attribute("class"))
        page.locator(".lf-search input").fill("")
        page.locator(".lf-tab", has_text="Unknown").click()
        check("unknown list shows waiting server", "waiting for location" in page.locator(".lf-row").first.inner_text())

        # ---- 5a. open for server tests: settings + live state in the panel
        bs = page.locator(".lf-burst-burst_servers")
        check("panel shows the server-test setting (default 0 = off)", bs.is_visible() and bs.input_value() == "0"
              and "(off)" in page.locator(".lf-panel").inner_text())
        ptxt = page.locator(".lf-panel").inner_text()
        check("panel: unknown game gets the per-game advice", "Apex Legends and Fortnite need 2 or more" in ptxt and "Call of Duty should stay at 0" in ptxt)
        page.evaluate("uciState.game.game = 'apex'; window.view.renderStatus()")
        check("panel: Apex Legends zone shows its recommendation", "Recommended for Apex Legends: 2 or more" in page.locator(".lf-panel").inner_text())
        page.evaluate("delete uciState.game.game; window.view.renderStatus()")
        bs.fill("6"); bs.dispatch_event("change")
        page.wait_for_timeout(600)
        check("changing it saves right away", page.evaluate("window.__saved.game.burst_servers") == "6")
        page.evaluate("window.__live = { zones: { game: { packets: 50, blocked: 3, open_left: 7, opened: 42 } } }")
        page.evaluate("window.__poll()")
        page.wait_for_function("document.querySelector('.lf-panel').innerText.includes('7 s left')")
        check("live: zone open for server tests", panel.get_by_text("Open for server tests - all servers allowed (7 s left)").is_visible())
        seq = []
        for _ in range(4):
            seq.append(int(page.evaluate("document.querySelector('.lf-open-left').textContent")))
            page.wait_for_timeout(1000)
        check("countdown ticks every second between router updates", seq[0] - seq[-1] >= 2 and all(a - b in (0, 1, 2) for a, b in zip(seq, seq[1:])), seq)
        print("    countdown seen:", seq)
        check("live counters used", panel.get_by_text("Game packets: 50").is_visible())
        page.evaluate("window.__live = { zones: { game: { packets: 60, blocked: 3, open_left: 0, opened: 42 } } }")
        page.evaluate("window.__poll()")
        page.wait_for_function("document.querySelector('.lf-panel').innerText.includes('42 packets let through')")
        check("live: closed again, shows what it let through", panel.get_by_text("42 packets let through during server tests").is_visible())
        page.evaluate("window.__live = null")
        page.wait_for_timeout(700)
        check("saving indicator clears", page.evaluate("window.view.saving") is False and page.get_by_text("Saving…").count() == 0,
              page.evaluate("[window.view.saving, window.__saves]"))

        # ---- 5a+. only servers in use now by default; time filter; clear
        page.evaluate("window.__live = { time: 1700000300 + 86400 * 2, zones: {} }")
        page.evaluate("window.__poll()")
        page.wait_for_timeout(200)
        check("old servers hidden in 'Active now'", page.get_by_text("No server is in use right now", exact=False).is_visible()
              and page.evaluate("window.__map.getSource('lf-servers').data.features.length") == 0)
        page.evaluate("window.__live = { time: 1700000300 + 86400 * 2, zones: { game: { active: ['80.20.0.1'] } } }")
        page.evaluate("window.__poll()")
        page.wait_for_timeout(200)
        feats = page.evaluate("window.__map.getSource('lf-servers').data.features.map(f => f.properties.ips)")
        check("'Active now' shows exactly the servers with live traffic", feats == ["80.20.0.1"], feats)
        pul = page.evaluate("(window.__markers || []).filter(m => m.o.element && m.o.element.className === 'lf-pulse').map(m => [m.p.lng, m.p.lat, m.o.element.style.getPropertyValue('--lf-pulse'), m.removed || false])")
        check("a server appearing on the map: its dot pulses (three rings, a second apart), in the dot's colour", len(pul) == 1 and pul[0][:2] == [-74.0, 40.71] and pul[0][2].startswith("#") and not pul[0][3], pul)
        rings = page.evaluate("""(() => { const m = (window.__markers || []).filter(x => x.o.element && x.o.element.className === 'lf-pulse')[0],
            c = m.o.element.cloneNode(true); document.body.appendChild(c);
            const d = [...c.querySelectorAll('i')].map(i => getComputedStyle(i).animationDelay); c.remove(); return d; })()""")
        check("...three pulses: at 0, 1 and 2 s", rings == ["0s", "1s", "2s"], rings)
        page.wait_for_timeout(2500)
        check("...still rippling 2.5 s on", page.evaluate("(window.__markers || []).filter(m => m.o.element && m.o.element.className === 'lf-pulse').every(m => !m.removed)"))
        page.wait_for_timeout(900)
        check("...and gone after 3 s", page.evaluate("(window.__markers || []).filter(m => m.o.element && m.o.element.className === 'lf-pulse').every(m => m.removed)"))
        page.evaluate("window.__poll()")
        page.wait_for_timeout(200)
        check("...not again while it stays", page.evaluate("(window.__markers || []).filter(m => m.o.element && m.o.element.className === 'lf-pulse').length") == 1)
        # several servers at one place: a number on the dot; allowed and blocked ones there: side by side
        grp = page.evaluate("""() => { const v = window.view, keep = [v.servers, v.effective, v.range], T = 1e10;
            v.servers = [ { ip: '1.1.1.1', lat: 10, lon: 10, cc: 'XX', ts: T }, { ip: '1.1.1.2', lat: 10, lon: 10, cc: 'XX', ts: T },
                          { ip: '1.1.1.3', lat: 10, lon: 10, cc: 'XX', ts: T }, { ip: '2.2.2.2', lat: 20, lon: 20, cc: 'XX', ts: T },
                          { ip: '2.2.2.3', lat: 20, lon: 20, cc: 'XX', ts: T }, { ip: '3.3.3.3', lat: 30, lon: 30, cc: 'XX', ts: T } ];
            v.effective = (x) => x.ip === '1.1.1.3' ? 'out' : 'in'; v.range = 'all';
            const f = v.serverFeatures().map(x => [ x.properties.ips, x.properties.count, x.properties.slot, x.properties.state ]).sort();
            v.servers = keep[0]; v.effective = keep[1]; v.range = keep[2]; return f; }""")
        check("several servers at one place: one dot with their number; allowed and blocked there: two dots side by side",
              grp == [["1.1.1.1 1.1.1.2", 2, 1, "in"], ["1.1.1.3", 1, 2, "out"], ["2.2.2.2 2.2.2.3", 2, 0, "in"], ["3.3.3.3", 1, 0, "in"]], grp)
        lay = page.evaluate("""() => { const L = window.__map.layers; return [ 'lf-servers', 'lf-servers-s1', 'lf-servers-s2', 'lf-servers-s3' ].map(id => L[id] && [ L[id].filter[2], L[id].paint['circle-translate'] ]).concat([ !!L['lf-servers-n'] ]); }""")
        check("...a dot layer for each place in a crowd (shifted left, right, up); no numbers on a map without its own type",
              lay == [[0, [0, 0]], [1, [-10, 0]], [2, [10, 0]], [3, [0, -15]], False], lay)
        num = page.evaluate("""() => { const st = window.__map.getStyle(); st.glyphs = 'https://example.test/{fontstack}/{range}.pbf';
            st.layers.push({ id: 'place_city', type: 'symbol', layout: { 'text-font': [ 'Noto Sans Regular' ] } }, { id: 'place_country', type: 'symbol', layout: { 'text-font': [ 'Noto Sans Bold' ] } });
            window.view.addLayers(); const l = window.__map.layers['lf-servers-n']; return l && [ l.layout['text-font'], l.filter ]; }""")
        check("...with the map's type: the number in its bold type, on dots of 2 or more", num == [["Noto Sans Bold"], [">", ["get", "count"], 1]], num)
        page.evaluate("window.__live = { time: 1700000300 + 86400 * 2, zones: { game: { active: { '80.20.0.1': 9 }, active_window: 15 } } }")
        page.evaluate("window.__poll()")
        page.wait_for_timeout(200)
        page.locator(".lf-tab", has_text="Blocked").click()
        check("list says how long ago the device last sent to it", panel.get_by_text("last traffic 9 s ago", exact=False).is_visible())
        fade = page.evaluate("window.__map.getSource('lf-servers').data.features[0].properties.fade")
        check("a quiet server's dot is fading", 0.3 < fade < 0.7, fade)
        page.evaluate("window.__live = { time: 1700000300 + 86400 * 2, zones: { game: { active: [] } } }")
        page.evaluate("window.__poll()")
        page.wait_for_timeout(200)
        check("traffic stops: the dot goes away", page.evaluate("window.__map.getSource('lf-servers').data.features.length") == 0)
        page.locator(".lf-search select").last.select_option("all")
        check("'All learned' shows them again", page.evaluate("window.__map.getSource('lf-servers').data.features.length") == 3)
        page.locator(".lf-search select").last.select_option("day")
        page.evaluate("window.__live = { time: 1700000300 + 3600 * 5, zones: {} }")
        page.evaluate("window.__poll()")
        page.wait_for_timeout(200)
        check("'Last 24 hours' filter", page.evaluate("window.__map.getSource('lf-servers').data.features.length") == 3)
        page.locator(".lf-search select").last.select_option("active")
        page.evaluate("window.__live = null")
        page.evaluate("window.__poll()")
        page.wait_for_timeout(200)
        page.get_by_role("button", name="Clear").click()
        page.locator("#modal").get_by_role("button", name="Clear").click()
        page.wait_for_timeout(100)
        check("Clear forgets the zone's learned servers", page.evaluate("window.__execs.slice(-1)[0]") == ["/usr/sbin/lobbyfence", "forget", "game"])

        # ---- 5a+++. country filter
        page.locator(".lf-search select").last.select_option("all")
        cc_opts = page.locator(".lf-search select").first.locator("option").all_inner_texts()
        check("country filter lists the servers' countries", cc_opts[0] == "All countries" and any("US (1)" in o for o in cc_opts) and any("JP (1)" in o for o in cc_opts), cc_opts)
        page.locator(".lf-search select").first.select_option("US")
        tabs = page.locator(".lf-tab").all_inner_texts()
        dots = page.evaluate("window.__map.getSource('lf-servers').data.features.map(f => f.properties.cc)")
        check("filtering by country: list and map", [t.split()[-1] for t in tabs] == ["0", "1", "0"] and dots == ["US"], [tabs, dots])
        page.locator(".lf-search select").first.select_option("")
        check("all countries again", page.evaluate("window.__map.getSource('lf-servers').data.features.length") == 3)

        # ---- 5a++++. home by ZIP code or place name (View > Home location)
        hm = page.locator("#modal")

        def home_window():
            page.evaluate("view.toggleViewMenu(true)")
            page.locator(".lf-menu .lf-mbtn").click()
        check("no Home button in the toolbar any more: it is in View", page.locator(".lf-bar > button", has_text="Home").count() == 0)
        home_window()
        hm.locator("input.cbi-input-text").press_sequentially("10", delay=30)
        page.wait_for_timeout(500)
        check("needs 3 characters before suggesting", hm.get_by_text("Keep typing").is_visible() and not geo_urls)
        hm.locator("input.cbi-input-text").press_sequentially("001", delay=30)
        page.wait_for_function("document.querySelector('#modal').innerText.includes('Manhattan')")
        check("suggestions appear while typing, one request after the pause", len(geo_urls) == 1 and "q=10001" in geo_urls[-1], geo_urls)
        hm.get_by_role("button", name="10001, Manhattan, New York, New York, United States").click()
        page.wait_for_timeout(600)
        check("home saved", page.evaluate("[window.__saved.globals.home, window.__saved.globals.home_label]") == ["40.75060,-73.99710", "10001, Manhattan, New York, New York, United States"])
        page.wait_for_function("!!window.__map.getLayer('lf-home')")
        home = page.evaluate("""(() => { const m = window.__map, l = m.getLayer('lf-home'), d = m.getSource('lf-home').data;
            return { img: l.layout['icon-image'], anchor: l.layout['icon-anchor'], pt: d.features[0].geometry.coordinates,
                     loaded: m.hasImage(l.layout['icon-image']), html: (window.__markers || []).filter(x => !x.removed && !(x.o.element && x.o.element.className === 'lf-pulse')).length }; })()""")
        check("home pin is drawn inside the map (no HTML box around it)", home["img"] == "lf-pin-3b82f6" and home["loaded"]
              and home["anchor"] == "bottom" and home["pt"] == [-73.9971, 40.7506] and home["html"] == 0, home)
        check("map flies home", page.evaluate("window.__map.calls.slice(-1)[0][0]") == "flyTo")
        page.locator(".lf-tab", has_text="Blocked").click()
        check("servers show their distance from home", panel.get_by_text("km from home", exact=False).count() >= 1)
        home_window()
        hm.locator("input.cbi-input-text").fill("Madrid")
        page.wait_for_function("document.querySelector('#modal').innerText.includes('Pick your location')")
        check("place names are suggested too", "q=Madrid" in geo_urls[-1], geo_urls[-1])
        check("typing never uses the full address service", not full_urls, full_urls)
        hm.locator("input.cbi-input-text").fill("233 South Wacker Drive")
        hm.locator("input.cbi-input-text").press("Enter")
        page.wait_for_function("document.querySelector('#modal').innerText.includes('South Wacker Drive, Chicago')")
        check("Enter looks up the exact street address", len(full_urls) == 1 and "q=233%20South%20Wacker%20Drive" in full_urls[-1], full_urls)
        first = hm.locator(".lf-suggest").first.inner_text()
        check("the exact address is listed first", first.startswith("233, South Wacker Drive"), first)
        hm.locator(".lf-suggest").first.click()
        page.wait_for_timeout(600)
        check("street address saved as home", page.evaluate("window.__saved.globals.home") == "41.87890,-87.63590")
        home_window()
        hm.get_by_role("button", name="Remove home").click()
        page.wait_for_timeout(600)
        check("home can be removed", page.evaluate("window.__saved.globals.home") is None
              and page.evaluate("window.__map.getSource('lf-home').data.features.length") == 0)
        # the home pin clicked: Delete removes it (Escape only closes its popup; typing never removes it)
        def pin_popup():
            page.evaluate("window.view.setHome(41.8789, -87.6359, 'Chicago')")
            page.wait_for_timeout(300)
            page.evaluate("window.__map.fire('click', { originalEvent: {} }, 'lf-home')")
            page.wait_for_timeout(200)
        pin_popup()
        check("clicking the home pin: its popup offers Remove home", page.locator("#fake-popup").get_by_role("button", name="Remove home").count() == 1)
        page.keyboard.press("Escape")
        page.keyboard.press("Delete")
        page.wait_for_timeout(300)
        check("Escape closes the home popup; Delete afterwards does not remove home",
              page.evaluate("window.view.homePopup") is None and page.evaluate("window.__map.getSource('lf-home').data.features.length") == 1)
        pin_popup()
        page.keyboard.press("Delete")
        page.wait_for_timeout(600)
        check("home pin selected + Delete key: home removed (and saved)", page.evaluate("window.__map.getSource('lf-home').data.features.length") == 0
              and page.evaluate("window.__saved.globals.home") is None and page.locator("#fake-popup").count() == 0)
        pin_popup()
        page.keyboard.press("Backspace")
        page.wait_for_timeout(600)
        check("...Backspace too (Mac keyboards)", page.evaluate("window.__map.getSource('lf-home').data.features.length") == 0)
        # the pin hidden: the distances stay; View shows it again
        page.evaluate("window.view.setHome(41.8789, -87.6359, 'Chicago')")
        page.evaluate("window.__map.fire('click', { originalEvent: {} }, 'lf-home')")
        page.locator("#fake-popup").get_by_role("button", name="Hide pin").click()
        page.wait_for_timeout(600)
        check("Hide pin: no pin on the map, home and the distances stay",
              page.evaluate("[window.__map.getSource('lf-home').data.features.length, __saved.globals.home, __saved.globals.home_pin]") == [0, "41.87890,-87.63590", "0"]
              and panel.get_by_text("km from home", exact=False).count() >= 1 and page.locator("#fake-popup").count() == 0)
        page.evaluate("view.toggleViewMenu(true)")
        hp = page.locator(".lf-menu label", has_text="Home pin").locator("input")
        check("View > Home pin follows it", not hp.is_checked())
        hp.check()
        page.wait_for_timeout(600)
        check("...and shows the pin again", page.evaluate("window.__map.getSource('lf-home').data.features.length") == 1 and page.evaluate("__saved.globals.home_pin") is None)
        page.evaluate("view.toggleViewMenu(false); view.setHome(null)")
        page.wait_for_timeout(600)
        check("no home: no Home pin in View", page.evaluate("(view.toggleViewMenu(true), document.querySelector('.lf-menu').innerText.includes('Home pin'))") is False)
        page.evaluate("view.toggleViewMenu(false)")
        page.locator(".lf-search select").last.select_option("active")

        # ---- 5a++. whitelist / blacklist manager
        page.get_by_role("button", name="Manage lists…").click()
        lm = page.locator("#modal")
        check("lists dialog opens on the whitelist", lm.get_by_text("Always allowed, wherever they are located", exact=False).is_visible())
        page.evaluate("""window.__execResult = { code: 0, stdout: JSON.stringify({ ok: true, allow: ['1.2.3.4', '5.6.7.0/24'], block: ['99.1.1.1', '45.10.0.1'] }) }""")
        lm.locator("textarea").fill("1.2.3.4, junk\n5.6.7.0/24")
        lm.get_by_role("button", name="Add to whitelist").click()
        page.wait_for_function("document.querySelector('#modal').innerText.includes('5.6.7.0/24')")
        check("adding sends the addresses to the router", page.evaluate("window.__execs.slice(-1)[0]") == ["/usr/sbin/lobbyfence", "allow", "game", "1.2.3.4", "5.6.7.0/24"])
        check("junk is reported, not sent", lm.get_by_text("1 entries were not addresses", exact=False).is_visible())
        with page.expect_download() as dl:
            lm.get_by_role("button", name="Download").click()
        text = open(dl.value.path()).read()
        check("download is a shareable text list", dl.value.suggested_filename == "lobbyfence-game-whitelist.txt"
              and text.splitlines()[-2:] == ["1.2.3.4", "5.6.7.0/24"] and text.startswith("# LobbyFence whitelist"), text)
        lm.get_by_role("button", name="Copy").click()
        check("copy gives feedback", lm.locator("p").filter(has_text="Cop").count() >= 1)
        import tempfile, os
        up = os.path.join(tempfile.mkdtemp(), "friends-list.txt")
        open(up, "w").write("# from a friend\n80.20.0.1\n2a00:1450::/32\n")
        lm.locator("input[type=checkbox]").check()
        page.evaluate("""window.__execResult = { code: 0, stdout: JSON.stringify({ ok: true, allow: ['80.20.0.1', '2a00:1450::/32'], block: [] }) }""")
        lm.locator("input[type=file]").set_input_files(up)
        page.wait_for_function("document.querySelector('#modal').innerText.includes('2a00:1450::/32')")
        ex = page.evaluate("window.__execs.slice(-2)")
        check("upload with 'replace' removes old entries, then adds the file's",
              ex[0][:3] == ["/usr/sbin/lobbyfence", "unlist", "game"] and set(ex[0][3:]) == {"1.2.3.4", "5.6.7.0/24"}
              and ex[1] == ["/usr/sbin/lobbyfence", "allow", "game", "80.20.0.1", "2a00:1450::/32"], ex)
        # a router that takes a few seconds to answer (Asus): × clicked again meanwhile sends the change once
        page.evaluate("window.__execDelay = 600; window.__execResult = { code: 0, stdout: JSON.stringify({ ok: true, allow: ['80.20.0.1', '2a00:1450::/32'], block: [] }) }")
        n0 = page.evaluate("window.__execs.length")
        x = lm.locator("button[title=Remove]").first
        x.click()
        page.wait_for_timeout(150)
        x.click()
        page.wait_for_timeout(1000)
        ex = page.evaluate("window.__execs.slice(%d)" % n0)
        check("× clicked again while the router is still answering: the change goes to the router once",
              ex == [["/usr/sbin/lobbyfence", "unlist", "game", "80.20.0.1"]], ex)
        page.evaluate("window.__execDelay = 0")
        lm.locator(".tabmenu-item-block a").click()
        check("blacklist tab", lm.get_by_text("Always blocked, even inside your region.").is_visible())
        lm.get_by_role("button", name="Close").click()
        check("panel summary updated", panel.get_by_text("Whitelist: 2 · Blacklist: 0").is_visible())
        # Add circle: a spot on the map as always, or around a place found by name - only in the active zone.
        original = "50.1109,8.6821,800"
        centered = "40.7506,-73.9971,500"
        bar = page.locator(".lf-prompt")
        add = page.locator(".lf-b-draw").first

        def around():
            add.click()
            bar.get_by_role("button", name="Around a location…").click()

        def pick(q="10001"):
            hm.locator(".lf-place").fill(q)
            hm.locator(".lf-suggest").first.click()

        def put():
            hm.locator(".lf-loc-add").click()
            page.wait_for_function("!document.getElementById('modal') && !view.saving")
        second = {".name": "other", ".type": "zone", "label": "Other", "circle": ["10,20,123"]}
        boot(page, dict(cfg, other=second), files, services)
        add.click()
        check("Add circle: the map waits for a tap, a bar offers a location; no home, no Around home",
              page.evaluate("view.drawMode") == "circle" and bar.is_visible() and bar.get_by_role("button", name="Around home").count() == 0)
        page.evaluate("window.__map.userClick(5, 45)")
        check("a tap on the map still places the circle, the bar goes", page.evaluate("[view.circles.game.length, view.drawMode]") == [2, None] and bar.count() == 0)
        boot(page, dict(cfg, other=second), files, services)
        add.click()
        page.keyboard.press("Escape")
        check("Escape: placing stops and the bar goes", bar.count() == 0 and page.evaluate("view.drawMode") is None)
        add.click()
        page.locator(".lf-b-draw").last.click()
        check("Draw polygon instead: the bar goes", bar.count() == 0 and page.evaluate("view.drawMode") == "polygon")
        page.keyboard.press("Escape")
        around()
        check("Around a location: a window, the map no longer waits", hm.locator(".lf-place").is_visible() and page.evaluate("view.drawMode") is None and bar.count() == 0)
        hm.locator(".lf-loc-add").click()
        check("no place chosen: says so, adds nothing", "Pick a location first" in hm.inner_text() and page.evaluate("view.circles.game.length") == 1)
        pick()
        check("a place chosen: its name, 500 km, nothing saved as home unless ticked",
              "10001, Manhattan" in hm.locator(".lf-loc-place").inner_text() and hm.locator(".lf-loc-size").input_value() == "500"
              and not hm.locator(".lf-loc-save").is_checked() and not hm.locator(".lf-loc-pin").is_checked())
        hm.locator(".lf-loc-size").fill("0")
        hm.locator(".lf-loc-add").click()
        check("a circle needs a size", "Enter the size" in hm.inner_text())
        hm.locator(".lf-loc-size").fill("500")
        put()
        check("the circle around the place: selected, both existing zones intact, no home saved",
              page.evaluate("[__saved.game.circle, __saved.other.circle, view.selected, view.drawMode, __saved.globals.home || null]") ==
              [[original, centered], ["10,20,123"], {"kind": "circle", "idx": 1}, None, None])
        check("the map fits the circle and the change is staged", page.evaluate("view.pendingApply && __map.calls.slice(-1)[0][0] === 'fitBounds'"))
        around()
        pick()
        hm.locator(".lf-loc-pin").check()
        check("a pin needs the place saved: ticked along", hm.locator(".lf-loc-save").is_checked())
        hm.locator(".lf-loc-save").uncheck()
        check("...and not saved: no pin", not hm.locator(".lf-loc-pin").is_checked())
        hm.locator(".lf-loc-save").check()
        hm.locator(".lf-loc-size").fill("240")
        put()
        check("the same place again: its circle gets the new size, no second one; home saved, without a pin",
              page.evaluate("[__saved.game.circle, __saved.globals.home, __saved.globals.home_pin, __map.getSource('lf-home').data.features.length]")
              == [[original, "40.7506,-73.9971,240"], "40.75060,-73.99710", "0", 0])
        around()
        check("home known: offered as the place, no question about saving it", hm.locator(".lf-loc-place").inner_text().startswith("Home · 10001")
              and not hm.locator(".lf-loc-save").is_visible() and not hm.locator(".lf-loc-pin").is_checked())
        hm.locator(".lf-loc-change").click()
        hm.locator(".lf-place").fill("Chicago")
        hm.locator(".lf-place").press("Enter")
        hm.get_by_role("button", name="233, South Wacker Drive", exact=False).click()
        hm.locator(".lf-loc-size").fill("100")
        put()
        check("another place: its circle, home stays where it was", page.evaluate("[__saved.game.circle.length, __saved.globals.home]") == [3, "40.75060,-73.99710"])
        page.evaluate("view.circles.game = view.circles.game.slice(0, 1); view.select(null); view.regionsChanged()")
        add.click()
        bar.get_by_role("button", name="Around home").click()
        page.wait_for_function("!view.saving")
        check("Around home: a 500 km circle there in one click", page.evaluate("__saved.game.circle") == [original, centered] and bar.count() == 0)
        page.evaluate("view.circles.game[1].r = 240; view.regionsChanged()")
        add.click()
        bar.get_by_role("button", name="Around home").click()
        page.wait_for_function("!view.saving")
        check("...again: selects it and keeps its size", page.evaluate("[__saved.game.circle, view.selected]") == [[original, "40.7506,-73.9971,240"], {"kind": "circle", "idx": 1}])
        page.evaluate("view.setHome(null)")
        page.wait_for_function("!window.__saved.globals.home && !view.saving")
        check("removing home leaves the zone circles alone", page.evaluate("__saved.game.circle.length") == 2)
        # New zone: the region right there, or drawn afterwards
        boot(page, fresh)
        page.get_by_role("button", name="Create your first zone").click()
        check("first zone, no home: drawing it is preset", hm.locator(".lf-nz-draw").is_checked() and not hm.locator(".lf-loc").is_visible())
        hm.locator("input").first.fill("192.168.1.50")
        hm.locator(".lf-nz-place").check()
        hm.get_by_role("button", name="Create zone").click()
        check("a circle around a location, none chosen: says so, no zone yet", "Pick a location first" in hm.inner_text() and page.evaluate("!view.zone"))
        pick()
        hm.locator(".lf-loc-pin").check()
        hm.get_by_role("button", name="Create zone").click()
        page.wait_for_function("view.zone && window.__saved && window.__saved[view.zone]", timeout=5000)
        check("the zone starts with its circle, home and pin saved, nothing left to place",
              page.evaluate("[__saved[view.zone].circle, view.drawMode, __saved.globals.home, __saved.globals.home_pin || null]") == [[centered], None, "40.75060,-73.99710", None])
        page.get_by_role("button", name="New zone…").click()
        check("the next zone: around home preset", hm.locator(".lf-nz-place").is_checked() and hm.locator(".lf-loc-place").inner_text().startswith("Home · 10001"))
        hm.locator(".lf-nz-draw").check()
        hm.locator("input").first.fill("192.168.1.51")
        n_zones = page.evaluate("Object.keys(uciState).length")
        hm.get_by_role("button", name="Create zone").click()
        page.wait_for_timeout(300)
        check("drawing it instead: the map waits for the circle", page.evaluate("[Object.keys(uciState).length, view.drawMode, view.circles[view.zone].length]") == [n_zones + 1, "circle", 0])
        page.keyboard.press("Escape")

        # Display preferences never rewrite a radius. Number boxes edit the
        # existing shape in place while the field is still focused.
        dist_cfg = dict(cfg, **{"globals": dict(cfg["globals"], home="40.75060,-73.99710")})
        boot(page, dist_cfg, files, services)
        km = page.locator(".lf-units [data-unit=km]")
        mi = page.locator(".lf-units [data-unit=mi]")
        rad = page.locator(".lf-crow .lf-rad")
        lat = page.locator(".lf-crow .lf-lat")
        lon = page.locator(".lf-crow .lf-lon")
        check("Region defaults to km", km.get_attribute("aria-pressed") == "true" and rad.input_value() == "800")
        page.locator(".lf-tab", has_text="Blocked").click()
        page.locator(".lf-row").first.click()
        check("popup starts in km", "km from home" in page.locator("#fake-popup").inner_text())
        mi.click()
        check("switching to miles updates radius, outside distance, home and open popup",
              rad.input_value() == "497" and page.locator(".lf-radius-unit").inner_text() == "mi"
              and "mi outside" in page.locator(".lf-row").first.inner_text()
              and "mi from home" in page.locator(".lf-row").first.inner_text()
              and "mi from home" in page.locator("#fake-popup").inner_text())
        km.click()
        mi.click()
        check("unit changes preserve the exact region without staging anything",
              page.evaluate("view.circles.game[0].r === 800 && !window.__saves && !view.saving"))
        around()
        check("the radius offered follows the preference", hm.locator(".lf-loc-size").input_value() == "311" and "mi" in hm.locator(".lf-loc").inner_text())
        n0 = page.evaluate("view.circles.game.length")
        put()
        check("miles typed, kilometres stored", page.evaluate("[view.circles.game.length, Math.round(view.circles.game.slice(-1)[0].r)]") == [n0 + 1, 501])
        page.evaluate("view.circles.game.pop(); view.select(null)")
        boot(page, dist_cfg, files, services, clear_storage=False)
        check("miles remembered after reload", mi.get_attribute("aria-pressed") == "true" and rad.input_value() == "497")
        page.locator(".lf-crow .lf-num").click()
        page.evaluate("""() => {
            window.__box = document.querySelector('.lf-rad');
            window.__shape = JSON.stringify(__map.getSource('lf-circles').data);
            window.__edge = view.markers[1].p.lng;
        }""")
        rad.fill("")
        check("incomplete radius preserves the map", page.evaluate("view.circles.game[0].r === 800 && !view.saving"))
        rad.press_sequentially("10", delay=15)
        check("live radius, edge handle and geometry while typing", page.evaluate("""view.circles.game[0].r === 16 &&
              __box === document.activeElement && __box.value === '10' && __box.selectionStart === 2 &&
              view.markers[1].p.lng !== __edge && JSON.stringify(__map.getSource('lf-circles').data) !== __shape"""))
        rad.press("0")
        page.wait_for_function("window.__saved && window.__saved.game.circle[0] === '50.1109,8.6821,161'", timeout=3500)
        check("100 miles stages 161 km with no Enter and preserves focus",
              page.evaluate("document.activeElement === __box && __box.value === '100' && window.__saves === 1"))
        rad.press("ArrowUp")
        check("arrow key changes the map immediately", rad.input_value() == "101" and page.evaluate("view.circles.game[0].r") == 163)
        rad.press("ArrowDown")
        lat.fill("-")
        check("an unfinished minus sign keeps the previous latitude", page.evaluate("view.circles.game[0].lat") == 50.1109)
        lat.press_sequentially("33.85")
        check("live negative latitude keeps text and focus", page.evaluate("""view.circles.game[0].lat === -33.85 &&
              view.markers[0].p.lat === -33.85 && document.activeElement.value === '-33.85'"""))
        lon.fill("-122,42")
        check("live longitude accepts pasted decimal comma", page.evaluate("Math.abs(view.markers[0].p.lng + 122.42) < 1e-6"))
        lon.fill("999")
        check("out-of-range longitude ignored", page.evaluate("view.circles.game[0].lon") == -122.42)
        km.click()
        check("clicking km directly after typing works and restores accepted values",
              rad.input_value() == "161" and lat.input_value() == "-33.8500" and lon.input_value() == "-122.4200")
        rad.fill("500")
        check("live radius in km", page.evaluate("view.circles.game[0].r === 500 && document.activeElement.value === '500'"))
        mi.click()
        drag = page.evaluate("""() => { const m = view.markers[1], c = view.circles.game[0];
            m.p = { lng: c.lon + 5, lat: c.lat }; m.fire('drag');
            return [document.querySelector('.lf-rad').value, String(Math.round(c.r/1.609344))]; }""")
        check("dragged edge displays miles", drag[0] == drag[1], drag)

        # back to the state step 5b expects: fresh page, popup of the JP server open
        boot(page, cfg, files, services)
        page.wait_for_function("document.querySelector('.lf-tabs') && document.querySelector('.lf-tabs').innerText.includes('Blocked')")
        page.locator(".lf-tab", has_text="Blocked").click()
        page.locator(".lf-search input").fill("jp")
        page.locator(".lf-row").first.click()
        page.locator(".lf-search input").fill("")

        # ---- 5b. allow / block by clicking a server on the map
        page.evaluate("""window.__execResult = { code: 0, stdout: JSON.stringify({ ok: true, zone: 'game', action: 'allow', allow: ['99.1.1.1'], block: [] }) }""")
        page.locator("#fake-popup").get_by_role("button", name="Always allow").click()
        page.wait_for_function("document.querySelector('#fake-popup') && document.querySelector('#fake-popup').innerText.includes('allowed by you')")
        last = page.evaluate("window.__execs.slice(-1)[0]")
        check("allow runs on the router at once", last == ["/usr/sbin/lobbyfence", "allow", "game", "99.1.1.1"], last)
        check("popup now offers block / remove", page.locator("#fake-popup").get_by_role("button", name="Block instead").is_visible()
              and page.locator("#fake-popup").get_by_role("button", name="Remove rule").is_visible())
        feat = page.evaluate("window.__map.getSource('lf-servers').data.features.find(f => f.properties.ips === '99.1.1.1').properties")
        check("allowed server turns green with a ring", feat["state"] == "in" and feat["manual"] == "allow", feat)
        tabs = page.locator(".lf-tab").all_inner_texts()
        check("lists follow the rule", [t.split()[-1] for t in tabs] == ["2", "1", "1"], tabs)
        page.evaluate("""window.__execResult = { code: 0, stdout: JSON.stringify({ ok: true, zone: 'game', action: 'block', allow: [], block: ['99.1.1.1', '45.10.0.1'] }) }""")
        page.locator("#fake-popup").get_by_role("button", name="Block instead").click()
        page.wait_for_function("document.querySelector('#fake-popup').innerText.includes('blocked by you')")
        tabs = page.locator(".lf-tab").all_inner_texts()
        check("blocking an inside server moves it to Blocked", [t.split()[-1] for t in tabs] == ["0", "3", "1"], tabs)
        page.evaluate("window.__map.fire('click', {features:[{properties:{state:'out',cc:'US',ips:'80.20.0.1 80.20.0.2',manual:''},geometry:{coordinates:[-74,40.71]}}]}, 'lf-servers')")
        check("a dot with several servers offers allow-all", page.locator("#fake-popup").get_by_role("button", name="Allow all 2").is_visible())
        page.keyboard.press("Escape")
        check("Escape closes a server's card", page.locator("#fake-popup").count() == 0 and page.evaluate("window.view.popup") is None)
        page.evaluate("window.__map.fire('click', {features:[{properties:{state:'out',cc:'US',ips:'80.20.0.1 80.20.0.2',manual:''},geometry:{coordinates:[-74,40.71]}}]}, 'lf-servers')")
        if SHOTS:
            page.evaluate("Object.assign(document.getElementById('fake-popup').style, {position:'absolute', left:'260px', top:'220px', zIndex: 4})")
            page.locator("#fake-popup").evaluate("n => n.parentNode.classList.add('maplibregl-popup-content')")
            page.screenshot(path=str(SHOTS / "popup.png"))
        page.evaluate("""window.__execResult = { code: 1, stdout: '', stderr: 'lobbyfence: no such zone: game' }""")
        page.locator("#fake-popup").get_by_role("button", name="Allow all 2").click()
        page.wait_for_timeout(100)
        check("unsaved zone explained", any("Save & Apply first" in n for n in page.evaluate("window.__notes || []")))

        # ---- 5b2. several servers on one spot: each with its own allow / block, and all at once
        page.evaluate("""() => { const v = window.view, now = Math.floor(Date.now() / 1000);
            window.__was = { range: v.range, servers: v.servers.slice(), rules: v.rules };
            v.range = 'all';
            v.servers = v.servers.filter(s => !/^80[.]20[.]0[.]/.test(s.ip));
            for (let i = 1; i <= 40; i++) v.servers.push({ ip: '80.20.0.' + i, state: 'out', lat: 40.712, lon: -74.004, cc: 'US', ts: now - i });
            v.rules = { allow: ['80.20.0.3'], block: [] };
            v.drawServers(); }""")
        dots = page.evaluate("window.__map.getSource('lf-servers').data.features.filter(f => f.properties.spot === '40.71,-74.00').map(f => f.properties.count)")
        check("one spot, servers in two states: two dots on top of each other, each knowing its spot", sorted(dots) == [1, 39], dots)
        page.evaluate("""() => { const f = window.__map.getSource('lf-servers').data.features.find(f => f.properties.spot === '40.71,-74.00' && f.properties.count === 39);
            window.__map.fire('click', { features: [ f ] }, 'lf-servers'); }""")
        pop = page.locator("#fake-popup")
        rows = pop.locator(".lf-pop-row")
        check("clicking it lists every server of the spot on a row of its own, in address order - the one under the other dot too",
              rows.count() == 40 and rows.first.get_attribute("data-ip") == "80.20.0.1" and rows.nth(9).get_attribute("data-ip") == "80.20.0.10"
              and "allowed by you" in pop.locator(".lf-pop-row[data-ip='80.20.0.3']").inner_text(), [rows.count(), rows.first.get_attribute("data-ip")])
        check("each row has its own Allow / Block", pop.locator(".lf-pop-row[data-ip='80.20.0.7'] button").all_inner_texts() == ["Allow", "Block"],
              pop.locator(".lf-pop-row[data-ip='80.20.0.7'] button").all_inner_texts())
        check("the header counts both kinds, and the all-at-once buttons stay",
              "40 servers: 1 allowed, 39 blocked" in pop.inner_text() and pop.get_by_role("button", name="Allow all 40").count() == 1
              and pop.get_by_role("button", name="Block all 40").count() == 1, pop.inner_text()[:80])
        check("a wider popup for the list", page.evaluate("window.__popup.o.maxWidth") == "340px")
        # (the stand-in popup is not placed on the map, the panel lies over it: clicks go to the buttons themselves)
        page.evaluate("document.querySelector('#fake-popup .lf-pop-list').scrollTop = 400")
        top0 = page.evaluate("document.querySelector('#fake-popup .lf-pop-list').scrollTop")
        page.evaluate("""window.__execResult = { code: 0, stdout: JSON.stringify({ ok: true, zone: 'game', action: 'allow', allow: ['80.20.0.3', '80.20.0.25'], block: [] }) }""")
        pop.locator(".lf-pop-row[data-ip='80.20.0.25']").get_by_role("button", name="Allow").dispatch_event("click")
        page.wait_for_function("document.querySelector(\"#fake-popup .lf-pop-row[data-ip='80.20.0.25']\").innerText.includes('allowed by you')")
        last = page.evaluate("window.__execs.slice(-1)[0]")
        check("Allow on a row: that server alone, on the router at once", last == ["/usr/sbin/lobbyfence", "allow", "game", "80.20.0.25"], last)
        r25 = pop.locator(".lf-pop-row[data-ip='80.20.0.25']")
        check("its row then offers Block and Remove rule, the others still Allow / Block",
              r25.locator("button").all_inner_texts() == ["Block", "Remove rule"]
              and pop.locator(".lf-pop-row[data-ip='80.20.0.24'] button").all_inner_texts() == ["Allow", "Block"], r25.locator("button").all_inner_texts())
        top1 = page.evaluate("document.querySelector('#fake-popup .lf-pop-list').scrollTop")
        check("the list stays where it was scrolled to", top0 > 0 and abs(top1 - top0) < 2, [top0, top1])
        check("the header follows", "40 servers: 2 allowed, 38 blocked" in pop.inner_text(), pop.inner_text()[:80])
        page.evaluate("""window.__execResult = { code: 0, stdout: JSON.stringify({ ok: true, zone: 'game', action: 'block', allow: ['80.20.0.3'], block: ['80.20.0.25'] }) }""")
        r25.get_by_role("button", name="Block").dispatch_event("click")
        page.wait_for_function("document.querySelector(\"#fake-popup .lf-pop-row[data-ip='80.20.0.25']\").innerText.includes('blocked by you')")
        check("Block on an allowed row: blocked, for that server alone", page.evaluate("window.__execs.slice(-1)[0]") == ["/usr/sbin/lobbyfence", "block", "game", "80.20.0.25"]
              and pop.locator(".lf-pop-row[data-ip='80.20.0.25'] button").all_inner_texts() == ["Allow", "Remove rule"])
        page.evaluate("""window.__execResult = { code: 0, stdout: JSON.stringify({ ok: true, zone: 'game', action: 'unlist', allow: ['80.20.0.3'], block: [] }) }""")
        pop.locator(".lf-pop-row[data-ip='80.20.0.25']").get_by_role("button", name="Remove rule").dispatch_event("click")
        page.wait_for_function("!document.querySelector(\"#fake-popup .lf-pop-row[data-ip='80.20.0.25']\").innerText.includes('by you')")
        check("Remove rule on a row: unlisted, that server alone", page.evaluate("window.__execs.slice(-1)[0]") == ["/usr/sbin/lobbyfence", "unlist", "game", "80.20.0.25"])
        page.evaluate("window.view.rules = { allow: ['80.20.0.0/28'], block: [] }; window.view.refreshPopup()")
        r5 = pop.locator(".lf-pop-row[data-ip='80.20.0.5']")
        check("a server in a range you allow: the row says which, and offers nothing it could not do",
              "(80.20.0.0/28)" in r5.inner_text() and r5.locator("button").count() == 0 and pop.get_by_role("button", name="Remove rules").count() == 0, r5.inner_text())
        page.evaluate("window.view.rules = { allow: [], block: ['80.20.0.0/28'] }; window.view.refreshPopup()")
        check("in a range you block: Allow still works there (allow wins), Remove rule is not offered",
              pop.locator(".lf-pop-row[data-ip='80.20.0.5'] button").all_inner_texts() == ["Allow"])
        page.evaluate("""() => { const v = window.view, w = window.__was; v.range = w.range; v.servers = w.servers; v.rules = w.rules;
            if (v.popup) v.popup.remove(); v.drawServers(); v.renderServers(); }""")
        page.evaluate("""window.__execResult = { code: 0, stdout: JSON.stringify({ ok: true, allow: [], block: [] }) }""")
        page.evaluate("""window.__execResult = { code: 0, stdout: JSON.stringify({ ok: true, allow: [], block: [] }) }""")
        page.locator(".lf-tab", has_text="Unknown").click()
        page.locator(".lf-row").first.click()
        check("unlocated servers can be ruled from the list", page.locator("#modal").get_by_role("button", name="Always allow").is_visible())
        page.locator("#modal").get_by_role("button", name="Close").click()
        page.locator(".lf-tab", has_text="Allowed").click()

        # ---- 5c. filtering mode switch on the map page
        check("zone without explicit strict shows Strict", "lf-on" in page.locator(".lf-seg button[data-mode=strict]").get_attribute("class"))
        page.locator(".lf-seg button[data-mode=monitor]").click()
        check("mode switch stages monitor", page.evaluate("[uciState.game.mode, uciState.game.strict]") == ["monitor", "0"])
        page.wait_for_timeout(600)
        check("mode switch saved right away", page.evaluate("window.__saved.game.mode") == "monitor")
        check("monitor relabels the blocked tab", "Would block" in " ".join(page.locator(".lf-tab").all_inner_texts()))
        page.locator(".lf-seg button[data-mode=strict]").click()
        page.wait_for_timeout(600)
        check("back to strict", page.evaluate("[uciState.game.mode, uciState.game.strict]") == ["enforce", "1"])

        # ---- 6. Test API button
        page.evaluate("""window.__execResult = { code: 0, stdout: JSON.stringify({ ok: true, ip: '8.8.8.8', lat: 37.7, lon: -97.8, country: 'US', ms: 120, url: 'x' }) }""")
        page.get_by_role("button", name="Test API").click()
        page.wait_for_function("document.querySelector('.lf-panel').innerText.includes('Test passed')")
        check("Test API runs the router-side check", page.evaluate("window.__execs.slice(-1)[0]") == ["/usr/sbin/lobbyfence", "apitest"])
        check("Test API success message", panel.get_by_text("Test passed: 8.8.8.8").is_visible())
        page.evaluate("""window.__execResult = { code: 1, stdout: JSON.stringify({ ok: false, error: 'no answer - check DNS', ms: 0, url: 'x' }) }""")
        page.get_by_role("button", name="Test API").click()
        page.wait_for_function("document.querySelector('.lf-panel').innerText.includes('Test failed')")
        check("Test API failure message", panel.get_by_text("Test failed: no answer - check DNS").is_visible())
        page.get_by_role("button", name="Learn now").click()
        page.wait_for_timeout(100)
        check("Learn now runs a cycle", page.evaluate("window.__execs.slice(-1)[0]") == ["/usr/sbin/lobbyfence", "cycle"])

        # ---- 6a. Ports seen: narrow the zone to the ports its game really used
        zid = page.evaluate("document.querySelector('.lf-zonesel') ? document.querySelector('.lf-zonesel').value : null") or "game"
        page.evaluate("z => { uciState[z].remote_port = [ '1024-65535' ]; }", zid)   # (a wide range, like Any game)
        ports_out = "udp/10200 1 7922 100 200 5 1 25000\nudp/10600 1 4371 100 200 3 1\nudp/27019 2 8 100 200 2 1 400\nudp/27054 1 8 100 200 1 1\n"
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }", ports_out)
        page.locator(".lf-portsseen").click()
        pm = page.locator("#modal")
        page.wait_for_function("document.querySelectorAll('.lf-ports-pick').length === 4")
        check("Ports… asks the router for the zone's ports", page.evaluate("window.__execs.slice(-1)[0]")[:2] == ["/usr/sbin/lobbyfence", "ports"])
        ticked = page.evaluate("[...document.querySelectorAll('.lf-ports-pick')].map(c => c.checked)")
        check("busy ports ticked for you, the short ping ones not (by the most in one pass, not the total)", ticked == [True, True, False, False], ticked)
        cells = page.evaluate("[...document.querySelectorAll('.lf-ports-list tr')].slice(1).map(r => [r.cells[2].innerText, r.cells[2].title])")
        check("Packets shows the total sent, the busiest pass on hover (numbers written the page's way)", cells[0] == ["25,000", "Most in one pass: 7,922"] and cells[2] == ["400", "Most in one pass: 8"], cells)
        check("...a port from before totals were kept shows its peak", cells[1][0] == "4,371", cells)
        check("preview rounds to blocks of 100", "10200-10299, 10600-10699" in pm.locator(".lf-ports-preview").inner_text(), pm.locator(".lf-ports-preview").inner_text())
        pm.locator(".lf-ports-pick").nth(2).check(); pm.locator(".lf-ports-pick").nth(3).check()
        check("ping ports merge into one block", "10200-10299, 10600-10699, 27000-27099" in pm.locator(".lf-ports-preview").inner_text(), pm.locator(".lf-ports-preview").inner_text())
        pm.locator(".lf-ports-round").uncheck()
        check("exact ports without rounding", "10200, 10600, 27019, 27054" in pm.locator(".lf-ports-preview").inner_text(), pm.locator(".lf-ports-preview").inner_text())
        pm.locator(".lf-ports-round").check()
        # live: a new port seen while the window is open shows up by itself; the ticks set by hand stay
        pm.locator(".lf-ports-pick").nth(3).uncheck()
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }", ports_out + "udp/10900 1 9000 100 260 1 1\n")
        page.wait_for_function("document.querySelectorAll('.lf-ports-pick').length === 5", timeout=9000)
        ticked = page.evaluate("Object.fromEntries([...document.querySelectorAll('.lf-ports-pick')].map(c => [c.value, c.checked]))")
        check("Ports seen refreshes by itself while open", "10900" in ticked, ticked)
        check("...the new busy port ticked, the user's own ticks kept", ticked == {"10200": True, "10600": True, "10900": True, "27019": True, "27054": False}, ticked)
        check("...says it updates by itself", "Updates by itself" in pm.locator(".lf-ports-live").inner_text())
        # in a background tab it doesn't ask the router (on ASUS each ask writes the router's flash)
        page.evaluate("Object.defineProperty(document, 'hidden', { configurable: true, get: () => true })")
        n0 = page.evaluate("window.__execs.filter(e => e[1] === 'ports').length")
        page.wait_for_timeout(5600)
        n1 = page.evaluate("window.__execs.filter(e => e[1] === 'ports').length")
        page.evaluate("delete document.hidden")
        check("Ports seen doesn't ask the router while the browser tab is in the background", n1 == n0, [n0, n1])
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }", ports_out)
        page.wait_for_function("document.querySelectorAll('.lf-ports-pick').length === 4", timeout=9000)
        pm.locator(".lf-ports-pick[value='27054']").check()
        game_before = page.evaluate("z => (uciState[z] || {}).game || null", zid)
        pm.locator(".lf-ports-use").click()
        rp = page.evaluate("z => uciState[z].remote_port", zid)
        check("Use these ports sets the zone's server ports", rp == ["10200-10299", "10600-10699", "27000-27099"], rp)
        check("the zone's game stays", page.evaluate("z => (uciState[z] || {}).game || null", zid) == game_before or game_before is None)
        # opened again: the ports already in the zone's server ports show ticked - the short ping ones too
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }", ports_out + "udp/30500 1 900 100 200 3 1 900\n")
        page.locator(".lf-portsseen").click()
        page.wait_for_function("document.querySelectorAll('.lf-ports-pick').length === 5")
        ticked = page.evaluate("Object.fromEntries([...document.querySelectorAll('.lf-ports-pick')].map(c => [c.value, c.checked]))")
        check("ports already in the zone's own ports show ticked (a busy one outside them is not)",
              ticked == {"10200": True, "10600": True, "27019": True, "27054": True, "30500": False}, ticked)
        check("...the window says what the ticks mean", "inside the zone's server ports now" in pm.locator(".lf-ports-help").inner_text(),
              pm.locator(".lf-ports-help").inner_text())
        check("...and with nothing changed there is nothing to use: the zone's ports stay", pm.locator(".lf-ports-preview").inner_text() == "The zone's server ports stay as they are."
              and pm.locator(".lf-ports-use").is_disabled() and not pm.locator(".lf-ports-keep").is_visible(), pm.locator(".lf-ports-preview").inner_text())
        # "All": every port at once - or none
        allb = pm.locator(".lf-ports-all")
        check("the All box shows a part-ticked list as part-ticked", allb.evaluate("c => c.indeterminate") and not allb.is_checked())
        allb.click()
        check("All ticks every port seen, and the ports to use follow",
              page.evaluate("[...document.querySelectorAll('.lf-ports-pick')].every(c => c.checked)") and allb.is_checked()
              and "10200-10299, 10600-10699, 27000-27099, 30500-30599" in pm.locator(".lf-ports-preview").inner_text(), pm.locator(".lf-ports-preview").inner_text())
        pm.locator("th label", has_text="All").click()
        check("...clicked again (on the word too): none, and Use these ports is off",
              page.evaluate("[...document.querySelectorAll('.lf-ports-pick')].every(c => !c.checked)") and not allb.is_checked()
              and pm.locator(".lf-ports-use").is_disabled())
        page.locator(".lf-ports-pick[value='10200']").check()
        check("...one ticked by hand: the All box is part-ticked again", allb.evaluate("c => c.indeterminate"))
        page.locator("#modal").get_by_role("button", name="Cancel").click()

        # the zone's ports that were not seen yet stay, unless they are unticked: after one match only one
        # of a game's port ranges has been seen, and with that one alone the next match was not filtered
        page.evaluate("z => { window.__zone0 = JSON.stringify(uciState[z]); }", zid)
        def seen_with(zone, out):
            page.evaluate("""([z, s, t]) => { Object.keys(uciState[z]).forEach(k => { if (/port|^game$|^platform$|^device_type$/.test(k)) delete uciState[z][k]; });
                Object.assign(uciState[z], s); window.__execResult = { code: 0, stdout: t }; window.view.renderStatus(); }""", [zid, zone, out])
            page.locator(".lf-portsseen").click()
            page.wait_for_function("document.querySelector('.lf-ports-pick, .lf-ports-empty')")
        prev, use, keep, intro = (pm.locator(".lf-ports-" + x) for x in ("preview", "use", "keep", "intro"))
        seen_with({"remote_port": ["10200-10299", "10600-10699", "27000-27099"]}, "udp/10200 1 900 100 200 5 1 900\nudp/30500 1 900 100 200 3 1 900\n")
        check("a zone's ports not seen yet: kept, and named", keep.is_checked() and "not seen so far: 10600-10699, 27000-27099" in pm.locator(".lf-ports-keeprow").inner_text()
              and "stay as they are" in prev.inner_text() and use.is_disabled(), [pm.locator(".lf-ports-keeprow").inner_text(), prev.inner_text()])
        page.locator(".lf-ports-pick[value='30500']").check()
        check("...a port ticked is added to them", prev.inner_text().endswith("become: 10200-10299, 10600-10699, 27000-27099, 30500-30599") and use.is_enabled(), prev.inner_text())
        page.locator(".lf-ports-pick[value='10200']").uncheck()
        check("...one unticked is left out", prev.inner_text().endswith("become: 10600-10699, 27000-27099, 30500-30599"), prev.inner_text())
        keep.uncheck()
        check("...not kept: only the ticked ones", prev.inner_text().endswith("become: 30500-30599"), prev.inner_text())
        page.evaluate("window.ui.hideModal()")

        FN_PC = ["9000-9199", "10500-10599", "15000-15199", "22200-22299", "30300-30399", "32900-32999", "35000-35099", "36800-36899", "39200-39299", "45100-45199"]
        one_match = "udp/9048 1 7000 100 200 28 1 16280\nudp/15048 1 3000 100 200 28 1 7837\nudp/22222 89 60 100 200 31 1 337\nudp/42811 1 300 100 200 24 1 535\n"
        seen_with({"game": "fortnite", "platform": "pc", "remote_port": FN_PC}, one_match)
        check("a game preset after one match: nothing to set, it has the game's ports already", "nothing you need to set here" in intro.inner_text() and "all known ports of Fortnite" in intro.inner_text()
              and "stay as they are" in prev.inner_text() and use.is_disabled(), [intro.inner_text(), prev.inner_text()])
        page.locator(".lf-ports-pick[value='42811']").check()
        use.click()
        rp = page.evaluate("z => uciState[z].remote_port", zid)
        check("...a missing one ticked: added to all of them", rp == FN_PC[:9] + ["42800-42899", "45100-45199"], rp)
        seen_with({"game": "fortnite", "platform": "pc", "remote_port": rp}, one_match)
        check("...and next time they are still all there", "all known ports of Fortnite" in intro.inner_text() and use.is_disabled(), intro.inner_text())
        page.evaluate("window.ui.hideModal()")
        seen_with({"game": "valorant", "platform": "pc", "remote_port": ["7000-8000", "8180-8181"]}, "udp/7123 1 900 100 200 5 1 900\nudp/8181 1 900 100 200 5 1 900\n")
        check("...blocks of 100 don't widen what the zone has", "stay as they are" in prev.inner_text() and use.is_disabled(), prev.inner_text())
        page.evaluate("window.ui.hideModal()")
        seen_with({"game": "valorant", "platform": "pc", "remote_port": ["7000-8000", "8180-8181"]}, "udp/7123 1 900 100 200 5 1 900\nudp/8183 1 900 100 200 5 1 900\n")
        check("...and another port next to the zone's, not ticked, takes none away", "stay as they are" in prev.inner_text() and use.is_disabled(), prev.inner_text())
        page.evaluate("window.ui.hideModal()")

        seen_with({"game": "cod", "platform": "ps", "port": ["3074-3079"]}, "udp/44998 4 900 100 200 16 1 12751\nudp/3074 2 60 100 200 21 1 113\n")
        check("Call of Duty goes by the port on the device: said so, nothing ticked, nothing to use", "goes by the game's port on your device (3074-3079)" in intro.inner_text()
              and page.locator(".lf-ports-pick:checked").count() == 0 and use.is_disabled() and prev.inner_text() == "" and not keep.is_visible(), [intro.inner_text(), prev.inner_text()])
        page.evaluate("window.ui.hideModal()")
        lacks = pm.locator(".lf-ports-lacks")
        def known(zone):      # -> is it offered, and what the zone has after a press
            seen_with(zone, one_match)
            said = lacks.inner_text() if lacks.is_visible() else ""
            if said:
                pm.locator(".lf-ports-known").click()
            page.evaluate("window.ui.hideModal()")
            return said, page.evaluate("z => [uciState[z].port || null, uciState[z].remote_port || null]", zid)
        got = known({"game": "fortnite", "platform": "pc", "remote_port": ["9000-9099", "15000-15099", "22200-22299"]})
        check("Fortnite with the ports of one match only: said, and one press brings the known ones back",
              "leaves out some of the known ports of Fortnite" in got[0] and "Server ports: 9000-9199, 10500-10599" in got[0] and got[1] == [None, FN_PC], got)
        got = known({"game": "fortnite", "platform": "pc", "remote_port": ["9000-9099", "42800-42899"]})
        check("...a port added by hand stays", got[1] == [None, FN_PC[:9] + ["42800-42899", "45100-45199"]], got)
        got = known({"game": "cod", "platform": "ps", "remote_port": ["44900-44999"]})
        check("...Call of Duty on server ports goes back to the port on the device", "Ports (either side): 3074-3079" in got[0] and got[1] == [["3074-3079"], None], got)
        offered = [known(z)[0] for z in ({"game": "fortnite", "platform": "pc", "remote_port": FN_PC}, {"game": "cod", "platform": "ps", "port": ["3074-3079"]},
                                         {"game": "overwatch", "platform": "xbox", "remote_port": ["26500-26599"]}, {"remote_port": ["7777"]})]
        check("...not offered where nothing is missing, where the game's own range is a wide one, or for a zone's own ports", offered == ["", "", "", ""], offered)

        # a game that goes on over TCP with a server that is blocked over UDP (Marvel Rivals): the table says so
        around = pm.locator(".lf-ports-around")
        MR = {"game": "marvelrivals", "platform": "ps", "proto": "udp", "remote_port": ["7700-7799", "9900-9999"], "block_relays": "1"}
        MRROWS = "udp/7788 1 31612 100 200 20 1 31612\nudp/9991 7 35 100 200 7 1 45\ntcp/7791 1 61352 100 200 9 0 61352 190\n"
        setting = lambda: page.evaluate("z => [uciState[z].port || null, uciState[z].remote_port || null, uciState[z].tcp_port || null]", zid)
        seen_with({"game": "", "platform": "ps", "proto": "udp", "remote_port": ["7700-7799", "9900-9999"]}, MRROWS)
        check("a server the zone blocks is still reached over TCP: said, with the port", around.is_visible() and "doesn't filter: TCP 7791." in around.inner_text()
              and "Use these ports, then Save & Apply" in around.inner_text(), around.inner_text() if around.is_visible() else "not shown")
        check("...its row says it too, and starts ticked", page.locator(".lf-ports-gets").count() == 1 and page.locator(".lf-ports-pick[value='7791']").is_checked()
              and "gets around the zone" in page.locator(".lf-ports-list tr", has_text="tcp/7791").inner_text(), page.locator(".lf-ports-list").inner_text())
        check("...the zone's own ports stay, only TCP is added", prev.inner_text() == "The zone's server ports stay as they are. Over TCP it also filters: 7700-7799" and use.is_enabled(), prev.inner_text())
        page.locator(".lf-ports-pick[value='7791']").uncheck()
        check("...unticked: nothing to use", prev.inner_text() == "The zone's server ports stay as they are." and use.is_disabled(), prev.inner_text())
        page.locator(".lf-ports-pick[value='7791']").check()
        use.click()
        check("...used: filtered over TCP too", setting() == [None, ["7700-7799", "9900-9999"], ["7700-7799"]], setting())
        seen_with(dict(MR, tcp_port=["7700-7799", "8800-8899"]), MRROWS.replace(" 0 61352 190", " 1 61352"))
        check("...next time it is one of the zone's ports, nothing gets around", not around.is_visible() and page.locator(".lf-ports-pick[value='7791']").is_checked() and use.is_disabled()
              and prev.inner_text() == "The zone's server ports stay as they are. Over TCP it also filters: 7700-7799, 8800-8899" and "all known ports of Marvel Rivals" in intro.inner_text(), prev.inner_text())
        page.evaluate("window.ui.hideModal()")
        seen_with(dict(MR, tcp_port=["7700-7799"]), MRROWS.replace(" 0 61352 190", " 1 61352"))
        page.evaluate("window.ui.hideModal()")
        # against relays: a high port is checked whatever the zone's ports are - said, and never ticked by itself
        HIGH = "udp/40338 1 20341 100 200 20 1 20341\ntcp/33288 1 586 100 200 3 1 586\nudp/5502 1 900 100 200 3 0 900\n"
        seen_with(dict(MR, tcp_port=["7700-7799", "8800-8899"]), MRROWS.replace(" 0 61352 190", " 1 61352") + HIGH)
        said = page.locator(".lf-ports-high")
        check("a zone that blocks relays: the high ports are checked too - said, not ticked", said.count() == 2 and said.first.inner_text() == "a relay's port - checked too"
              and not page.locator(".lf-ports-pick[value='40338']").is_checked() and not page.locator(".lf-ports-pick[value='33288']").is_checked()
              and page.locator(".lf-ports-pick[value='7788']").is_checked() and use.is_disabled(), prev.inner_text())
        page.evaluate("window.ui.hideModal()")
        seen_with(dict(MR, platform="pc", remote_port=["1024-65535"], tcp_port=["7700-7799", "8800-8899"]), MRROWS.replace(" 0 61352 190", " 1 61352") + HIGH)
        check("...nor when the zone has every port: the ones to narrow it to are the game's own", said.count() == 2 and not page.locator(".lf-ports-pick[value='40338']").is_checked()
              and page.locator(".lf-ports-pick[value='7788']").is_checked() and "40300" not in prev.inner_text(), prev.inner_text())
        page.evaluate("window.ui.hideModal()")
        seen_with(dict(MR, block_relays=None, tcp_port=["7700-7799", "8800-8899"]), MRROWS.replace(" 0 61352 190", " 1 61352") + HIGH)
        check("...another zone: nothing of that", said.count() == 0)
        page.evaluate("window.ui.hideModal()")
        seen_with(dict(MR, tcp_port=["7700-7799"]), MRROWS.replace(" 0 61352 190", " 1 61352"))
        page.locator(".lf-ports-pick[value='7791']").uncheck()
        check("...and can be left out again", prev.inner_text() == "The zone's server ports stay as they are. Over TCP it also filters: none" and use.is_enabled(), prev.inner_text())
        use.click()
        check("...then it filters UDP only", setting() == [None, ["7700-7799", "9900-9999"], None], setting())
        seen_with({"game": "cod", "platform": "ps", "proto": "udp", "port": ["3074-3079"]}, "udp/44998 4 900 100 200 16 1 12751\ntcp/44998 1 900 100 200 16 0 12751 190\n")
        check("a zone that goes by the port on the device: the same", around.is_visible() and "stay as they are. Over TCP it also filters: 44900-44999" in prev.inner_text(), prev.inner_text())
        use.click()
        check("...and that port stays", setting() == [["3074-3079"], None, ["44900-44999"]], setting())
        seen_with(dict(MR, proto="both"), MRROWS.replace(" 0 61352 190", " 1 61352"))
        check("a zone for UDP and TCP has one list for both", prev.inner_text() == "The zone's server ports stay as they are." and page.locator(".lf-ports-pick[value='7791']").is_checked(), prev.inner_text())
        page.evaluate("window.ui.hideModal()")
        seen_with(MR, "udp/7788 1 31612 100 200 20 1 31612\n")
        check("an older Marvel Rivals zone without the TCP ports: said, and one press adds them", "leaves out some of the known ports of Marvel Rivals" in lacks.inner_text() and "TCP: 7700-7799, 8800-8899" in lacks.inner_text()
              and "Server ports" not in lacks.inner_text(), lacks.inner_text())
        pm.locator(".lf-ports-known").click()
        page.evaluate("window.ui.hideModal()")
        check("...added", setting() == [None, ["7700-7799", "9900-9999"], ["7700-7799", "8800-8899"]], setting())

        # the same in the status panel, as the router saw it
        st0 = page.evaluate("JSON.stringify(window.view.status)")
        hint = page.locator(".lf-panel .lf-around")
        page.evaluate("""z => { const v = window.view, s = v.status; v.dirty = {}; v.pendingApply = false; window.__un = v.unapplied; v.unapplied = () => false;
            let e = s.zones.find(x => x.id === z); if (!e) s.zones.push(e = { id: z, enabled: true, mode: 'enforce' });
            Object.assign(e, { enabled: true, around: { time: v.routerNow() - 40, ports: 'tcp/7791 udp/9999' } }); v.renderStatus(); }""", zid)
        check("the status panel says when a game gets around the zone", hint.count() == 1 and "still reaches a blocked server on a port this zone doesn't filter: TCP 7791, UDP 9999." in hint.inner_text(), page.locator(".lf-panel").inner_text()[:600])
        page.evaluate("window.__execResult = { code: 0, stdout: 'tcp/7791 1 61352 100 200 9 0 61352 190\\n' }")
        hint.locator("a").click()
        page.wait_for_function("document.querySelector('.lf-ports-pick')")
        check("...with a way to block it: Ports…", around.is_visible())
        page.evaluate("window.ui.hideModal()")
        page.evaluate("z => { const v = window.view; v.status.zones.find(x => x.id === z).around.time = v.routerNow() - 3700; v.renderStatus(); }", zid)
        check("...no longer once it is an hour ago", hint.count() == 0)
        page.evaluate("z => { const v = window.view; v.status.zones.find(x => x.id === z).around.time = v.routerNow(); v.unapplied = () => true; v.renderStatus(); }", zid)
        check("...nor while changes wait to be applied", hint.count() == 0)
        page.evaluate("s => { const v = window.view; v.unapplied = window.__un; v.status = JSON.parse(s); v.renderStatus(); }", st0)

        seen_with({"game": "cod", "platform": "ps", "port": ["3074-3079"]}, "")
        check("...nothing seen yet: no advice to start from Any game", page.locator(".lf-ports-empty").inner_text() == "Nothing seen yet. Play a match with this zone switched on, then open this again.",
              page.locator(".lf-ports-empty").inner_text())
        page.evaluate("window.ui.hideModal()")
        page.evaluate("z => { const s = uciState[z]; Object.keys(s).forEach(k => delete s[k]); Object.assign(s, JSON.parse(window.__zone0)); window.view.renderStatus(); }", zid)

        page.evaluate("window.__execResult = { code: 0, stdout: '' }")
        page.locator(".lf-portsseen").click()
        page.wait_for_function("document.querySelector('.lf-ports-empty')")
        check("nothing seen yet says how to collect them", "Play a few matches" in page.locator("#modal").inner_text())
        check("Use is off with nothing ticked", page.locator(".lf-ports-use").is_disabled())
        page.locator("#modal").get_by_role("button", name="Cancel").click()
        n = page.evaluate("window.__execs.filter(e => e[1] === 'ports').length")
        page.wait_for_timeout(6000)
        check("closed: no more reading", page.evaluate("window.__execs.filter(e => e[1] === 'ports').length") == n)
        # sorting: Sort by (or a click on a column), highest first; remembered for next time
        # (the router's clock here is far from this PC's - like a router that has not synced its time)
        page.evaluate("window.__live = { time: 1000, zones: {} }")
        page.evaluate("window.__poll()")
        page.wait_for_timeout(200)
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }",
                      "udp/30000 1 60 100 200 9 1 100\nudp/20000 3 500 100 300 2 1 900\nudp/10000 1 50 100 250 5 1 200\n")
        page.locator(".lf-portsseen").click()
        page.wait_for_function("document.querySelectorAll('.lf-ports-pick').length === 3")
        order = lambda: page.evaluate("[...document.querySelectorAll('.lf-ports-pick')].map(c => +c.value)")
        check("Ports seen: busiest first by default", order() == [20000, 10000, 30000], order())
        seen = page.evaluate("[...document.querySelectorAll('.lf-ports-pick')].map(c => c.closest('tr').lastChild.innerText)")
        check("Last seen is measured by the router's clock, not the PC's", seen == ["11 min ago", "12 min ago", "13 min ago"], seen)
        # (none of these is in the zone's own ports - 10200-10299, 10600-10699, 27000-27099 - so none starts ticked)
        page.locator(".lf-ports-pick[value='30000']").check()
        page.locator(".lf-ports-sort").select_option("passes")
        check("Sort by Seen in: most passes first", order() == [30000, 10000, 20000], order())
        ticks = page.evaluate("Object.fromEntries([...document.querySelectorAll('.lf-ports-pick')].map(c => [c.value, c.checked]))")
        check("...the ticks stay with their ports", ticks == {"30000": True, "10000": False, "20000": False}, ticks)
        page.locator("th.lf-ports-head", has_text="Servers").click()
        check("a click on a column sorts by it (and the Sort by box follows)", order() == [20000, 10000, 30000]
              and page.locator(".lf-ports-sort").input_value() == "servers", order())
        page.locator("th.lf-ports-head", has_text="Last seen").click()
        check("Last seen: newest first", order() == [20000, 10000, 30000], order())
        page.locator("th.lf-ports-head", has_text="Server port").click()
        check("Server port: lowest first, marked on its column", order() == [10000, 20000, 30000]
              and "▲" in page.locator("th.lf-ports-head.lf-on").inner_text(), order())
        page.locator(".lf-ports-sort").select_option("passes")
        if SHOTS:
            page.screenshot(path=str(SHOTS / "ports-sorted.png"))
        page.wait_for_timeout(5600)   # (a live refresh in between keeps the order)
        check("...kept through the live refresh", order() == [30000, 10000, 20000], order())
        page.locator("#modal").get_by_role("button", name="Cancel").click()
        page.locator(".lf-portsseen").click()
        page.wait_for_function("document.querySelectorAll('.lf-ports-pick').length === 3")
        check("the order chosen is remembered next time", order() == [30000, 10000, 20000]
              and page.locator(".lf-ports-sort").input_value() == "passes", order())
        page.locator(".lf-ports-sort").select_option("total")
        page.locator("#modal").get_by_role("button", name="Cancel").click()
        page.evaluate("window.__execResult = null; window.__live = null")
        page.evaluate("window.__poll()")
        page.wait_for_timeout(200)

        # ---- 6a2. Share these ports…: anonymous, and only ports that are in use and tested
        SHARE_ROWS = ("udp/26523 1 11804 657 949 13 1 28039\nudp/26512 1 9664 279 591 13 1 19328\nudp/26507 1 15287 21 1759 20 1 15359\n"
                      "udp/26574 1 11059 1173 1530 17 1 11059\nudp/26592 1 2106 466 657 8 1 2941\nudp/40192 1 388 1405 1759 17 0 776\n")
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; window.view.openWindow = (u) => { window.__opened = u; }; window.view.copyText = (t) => { window.__copied = t; return Promise.resolve(true); }; }", SHARE_ROWS)

        # (what the map has: two data centres' servers, all seen within the last day of play)
        SRV = [{"ip": "3.120.%d.9" % i, "state": "in", "lat": 50.11, "lon": 8.68, "cc": "DE", "ts": 1798012000 + i} for i in range(30)] + \
              [{"ip": "35.192.%d.9" % i, "state": "out", "lat": 41.26, "lon": -95.86, "cc": "US", "ts": 1798012000 + i} for i in range(9)]
        servers0 = page.evaluate("window.view.servers")

        def share(servers=SRV, **opts):
            """the zone as given, Ports… -> Share these ports…; -> what the page says and whether it can be sent"""
            page.evaluate("s => { window.view.servers = s; }", servers)
            page.evaluate("""([z, o]) => { const s = uciState[z]; window.__zone0 = window.__zone0 || JSON.stringify(s); Object.assign(s, JSON.parse(window.__zone0));
                [ 'port', 'local_port', 'device_type', 'game', 'platform', 'remote_port_ps' ].forEach(k => delete s[k]); Object.assign(s, { label: "Sam's PS5" }, o);
                window.view.dirty = {}; window.view.pendingApply = false; window.__opened = window.__copied = null; }""", [zid, opts])
            page.evaluate("window.view.openPortsSeen()")
            page.wait_for_function("document.querySelectorAll('.lf-ports-pick').length > 0")
            page.locator(".lf-ports-shareopen").click()
            return page.locator(".lf-ports-sharewarn").inner_text(), page.locator(".lf-ports-sharego").is_enabled(), page.locator(".lf-ports-sharetested").is_visible()

        def close():
            page.locator(".lf-ports-shareback").click()
            page.locator("#modal").get_by_role("button", name="Cancel").click()

        got = share(remote_port=["1024-65535"], game="any_udp")
        first = page.locator(".lf-ports-share").inner_text().strip()
        check("Share these ports: 'test them well' comes first, with what to do", first.startswith("Test them well before you share them.") and "at least 10 full matches" in first
              and "wrong ports would break the filter for everyone" in first, first[:300])
        check("...and how to tell the game's servers from other players and relays", all(t in first for t in ("other players (peers)", "relay servers that only pass the traffic on",
              "Tick as few ports as possible", "Take your time", "Many single dots in different small towns", "near while the game shows a high ping", "leave out more ports and test again")), first)
        check("...a zone on a wide range has nothing to share yet", "wide range" in got[0] and not got[1] and not got[2], got)
        close()
        got = share(remote_port=["26500-26599"], game="overwatch", platform="ps")
        check("...nor one on the ports LobbyFence comes with", "already comes with these ports" in got[0] and not got[1] and not got[2], got)
        close()
        got = share(remote_port=["27000-27099"], game="overwatch", platform="ps")
        check("...nor ports no match was seen on", "No match seen on these ports yet" in got[0] and not got[1] and not got[2], got)
        close()
        got = share(remote_port=["30800-30899"], game="sf6", platform="ps")
        check("...nor a game played peer-to-peer: its ports show players", got[0].startswith("This game is played peer-to-peer") and not got[1] and not got[2], got)
        close()
        got = share(remote_port=["26500-26599", "40100-40199"], game="overwatch", platform="ps")
        check("...a listed game's better ports can be shared: game and device are known, too little play is said", "only about 2" in got[0] and not got[1] and got[2]
              and not page.locator(".lf-ports-sharegame").is_visible() and not page.locator(".lf-ports-sharetype").is_visible()
              and page.locator(".lf-ports-sharewhat").inner_text() == "Overwatch · PlayStation · Server ports: 26500-26599, 40100-40199", [got, page.locator(".lf-ports-sharewhat").inner_text()])
        check("...nothing else to say about ports with data-centre servers only", page.locator(".lf-ports-sharewarn p").count() == 1, got[0])
        page.locator(".lf-ports-sharetested").check()
        check("...only once it is ticked that they were tested", page.locator(".lf-ports-sharego").is_enabled())
        page.evaluate("window.view.dirty = { x: 1 }")
        page.wait_for_function("!document.querySelector('.lf-ports-sharetested').offsetParent", timeout=9000)   # (it looks again every 5 s)
        check("...and not while changes wait to be applied", "Save & Apply your changes first" in page.locator(".lf-ports-sharewarn").inner_text() and page.locator(".lf-ports-sharego").is_disabled())
        close()
        # what looks wrong is said: a relay's port, Steam's relays, dots all over the place, far more ports than used
        homes = [{"ip": "93.184.%d.7" % i, "state": "out", "lat": 44 + i, "lon": 5 + i, "cc": "FR", "ts": 1798012000 + i} for i in range(8)]
        steam = [{"ip": "155.133.248.%d" % i, "state": "in", "lat": 50.11, "lon": 8.68, "cc": "DE", "ts": 1798012000 + i} for i in range(3)]
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }", SHARE_ROWS + "udp/3478 1 60 657 949 13 1 280\n")
        got = share(servers=SRV + homes + steam, remote_port=["3400-3499", "26000-29999"], game="any_udp", platform="ps")
        said = page.locator(".lf-ports-sharewarn p").all_inner_texts()
        check("...what looks wrong is said: a relay's port, Steam's relays, players' towns, more ports than needed", len(said) == 5 and "only about 2" in said[0]
              and said[1].startswith("Used by relays and for direct connections between players") and "udp/3478" in said[1] and said[2].startswith("Steam relay servers on the map: 3.")
              and said[3].startswith("8 addresses in 8 different towns") and said[4].startswith("The zone has 4,100 server ports, but only 6 of them"), said)
        page.locator(".lf-ports-sharetested").check()
        page.locator(".lf-ports-sharegame").fill("Star Racers 3")
        check("...and the maintainer sees it too", "\nmap, last day of play: 50 addresses in 10 places - 42 in known data centres (3 Steam relays), 8 elsewhere in 8 places\n" in page.locator(".lf-ports-sharetext").input_value()
              and "(4100 in all, 6 seen in use)" in page.locator(".lf-ports-sharetext").input_value(), page.locator(".lf-ports-sharetext").input_value()[:500])
        close()
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }", SHARE_ROWS)
        page.evaluate("z => { Object.assign(uciState[z], { game: 'any_udp', remote_port: [ '26500-26599' ] }); window.view.openPortsSeen(); }", zid)
        helps = page.locator(".lf-ports-help").inner_text()
        page.locator("#modal").get_by_role("button", name="Cancel").click()
        page.evaluate("z => { Object.assign(uciState[z], { game: 'sf6' }); window.view.openPortsSeen(); }", zid)
        check("the Ports window says it as well - but for a peer-to-peer game", "other players (peers) or relay servers here" in helps and "other players (peers)" not in page.locator(".lf-ports-help").inner_text(), helps)
        page.locator("#modal").get_by_role("button", name="Cancel").click()
        got = share(remote_port=["26500-26599"], game="any_udp")
        check("...Any game: which game and device is asked", not got[1] and page.locator(".lf-ports-sharegame").is_visible() and page.locator(".lf-ports-sharetype").is_visible(), got)
        page.locator(".lf-ports-sharetested").check()
        page.locator(".lf-ports-sharegame").fill("Star   Racers 3")
        check("...both are needed", page.locator(".lf-ports-sharego").is_disabled())
        page.locator(".lf-ports-sharetype").select_option("ps")
        shown = page.locator(".lf-ports-sharetext").input_value()
        page.locator(".lf-ports-sharego").click()
        from urllib.parse import parse_qs, urlsplit
        url = page.evaluate("window.__opened") or ""
        form = {k: v[0] for k, v in parse_qs(urlsplit(url).query).items()}
        check("...the form opens filled in: the tick and the text shown", url.startswith("https://docs.google.com/forms/d/e/") and "/viewform?usp=pp_url&" in url
              and form.get("entry.2094726422") == "Yes, in at least 10 full matches: the filter worked and only game servers showed up - no other players, no relays" and form.get("entry.1433345048") == shown
              and shown.startswith("lobbyfence-ports 1\ngame: Star Racers 3\ndevice: PlayStation\nports: UDP 26500-26599 (100 in all, 5 seen in use)\ntested: in at least 10 full matches"), [url[:120], form])
        check("...and it is copied as well, in case the form is empty", page.evaluate("window.__copied") == shown and "press Submit there" in page.locator(".lf-ports-sharedone").inner_text())
        own = page.evaluate("z => [].concat(uciState[z].device || [], uciState[z].circle || []).join(',')", zid)
        text = form.get("entry.1433345048", "?")
        check("...with no name, address, region or time in it", own and not any(x in text for x in own.split(",") if len(x) > 3) and "Sam" not in url
              and not re.search(r"([0-9a-f]{2}:){5}|\d+\.\d+\.\d+\.\d+", text, re.I) and "1759" not in text, [own, text])
        page.locator(".lf-ports-shareback").click()
        check("...Back: the list again, its ticks as they were", page.locator(".lf-ports-pick").first.is_visible() and not page.locator(".lf-ports-share").is_visible()
              and page.locator(".lf-ports-pick:checked").count() == 5, page.locator(".lf-ports-pick:checked").count())
        page.locator("#modal").get_by_role("button", name="Cancel").click()
        # (a PlayStation on ports of its own in a zone set up for a PC: the ports of the type picked at the top)
        share(remote_port=["7700-7799"], remote_port_ps=["26500-26599"], game="apex", platform="pc", device=["192.168.1.10", "192.168.1.20"], device_type=["192.168.1.20=ps"])
        page.locator(".lf-ports-shareback").click()
        page.locator(".lf-ports-type").select_option("1")
        page.locator(".lf-ports-shareopen").click()
        check("...a device type with ports of its own: that type and its ports", page.locator(".lf-ports-sharewhat").inner_text() == "Apex Legends · PlayStation · Server ports: 26500-26599",
              page.locator(".lf-ports-sharewhat").inner_text())
        close()
        page.evaluate("z => { const s = uciState[z]; Object.keys(s).forEach(k => delete s[k]); Object.assign(s, JSON.parse(window.__zone0)); window.view.dirty = {}; window.__execResult = null; }", zid)
        page.evaluate("s => { window.view.servers = s; }", servers0)

        # ---- 6a3. a press lasts a moment: a part of the page drawn anew by itself meanwhile (the router's answer, every
        # 5 s) must not take the button away under the finger - the browser drops the click then
        MARK, SAME = "s => { window.__old = document.querySelector(s); }", "s => document.querySelector(s) === window.__old"
        PORTSBTN = ".lf-portsseen"

        def centre(loc):
            loc.scroll_into_view_if_needed()
            b = loc.bounding_box()
            return b["x"] + b["width"] / 2, b["y"] + b["height"] / 2

        def answer():
            """the router's next answer: the panel and the server list are drawn anew"""
            page.evaluate("async () => { window.view.drawnSig = null; await window.view.refresh(); }")

        def opened():
            n = page.locator("#modal .lf-ports-list").count()
            page.evaluate("window.ui.hideModal()")
            return n == 1

        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }", SHARE_ROWS)
        page.evaluate(MARK, PORTSBTN)
        answer()
        check("nothing pressed: the panel is drawn anew at once", not page.evaluate(SAME, PORTSBTN))
        x, y = centre(page.locator(PORTSBTN).first)
        page.evaluate(MARK, PORTSBTN)
        page.mouse.move(x, y)
        page.mouse.down()
        answer()
        page.wait_for_timeout(120)
        held = page.evaluate(SAME, PORTSBTN)
        page.mouse.up()
        page.wait_for_timeout(200)
        check("a button pressed while the panel is drawn anew: it stays, and the click counts", held and opened(), held)
        check("...the panel catches up right after", not page.evaluate(SAME, PORTSBTN))
        x, y = centre(page.locator(PORTSBTN).first)
        page.evaluate(MARK, PORTSBTN)
        page.mouse.move(x, y)
        page.mouse.down()
        answer()
        page.wait_for_timeout(3200)
        late = not page.evaluate(SAME, PORTSBTN)
        page.mouse.up()
        page.wait_for_timeout(120)
        page.evaluate("window.ui.hideModal()")
        check("...held down for longer than 3 s: drawn all the same", late)
        x, y = centre(page.locator(".lf-notice").first)
        page.evaluate(MARK, PORTSBTN)
        page.mouse.move(x, y)
        page.mouse.down()
        answer()
        elsewhere = not page.evaluate(SAME, PORTSBTN)
        page.mouse.up()
        check("...a press elsewhere on the page holds nothing up", elsewhere)
        # with a finger: the click comes a little after the release
        cdp = page.context.new_cdp_session(page)
        cdp.send("Emulation.setTouchEmulationEnabled", {"enabled": True, "maxTouchPoints": 1})
        for when in ("while it is down", "between its release and the click"):
            x, y = centre(page.locator(PORTSBTN).first)
            page.evaluate(MARK, PORTSBTN)
            cdp.send("Input.dispatchTouchEvent", {"type": "touchStart", "touchPoints": [{"x": x, "y": y}]})
            if when == "while it is down":
                answer()
            else:
                page.evaluate("""() => document.addEventListener('pointerup', () => { window.__held = null; window.view.drawnSig = null;
                    window.view.redrawPanel(); window.__held = document.querySelector('.lf-portsseen') === window.__old; }, { once: true })""")
            cdp.send("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})
            page.wait_for_timeout(600)
            held = when == "while it is down" or page.evaluate("window.__held")
            check("...the same with a finger, the answer coming %s" % when, held and opened() and not page.evaluate(SAME, PORTSBTN), held)
        cdp.send("Emulation.setTouchEmulationEnabled", {"enabled": False})
        cdp.detach()
        # the server list, and the ticks in the Ports window (read again every 5 s)
        ROW = ".lf-list .lf-row"
        page.evaluate("""z => { const v = window.view, f = '/tmp/lobbyfence/' + z + '.servers'; window.__was = [ v.range, v.tab, v.filter, v.ccFilter, window.__files[f] ];
            window.__files[f] = '3.120.0.9 in 50.11 8.68 DE 1798012000\\n3.120.1.9 out 51.5 7.4 DE 1798012001\\n'; v.range = 'all'; v.filter = v.ccFilter = ''; v.serversRev = null; }""", zid)
        answer()
        for tab in ("in", "out", "unknown"):
            page.evaluate("t => { window.view.tab = t; window.view.renderServers(); }", tab)
            if page.locator(ROW).count():
                break
        if page.locator(ROW).count():
            x, y = centre(page.locator(ROW).first)
            page.evaluate(MARK, ROW)
            page.mouse.move(x, y)
            page.mouse.down()
            answer()
            held = page.evaluate(SAME, ROW)
            page.mouse.up()
            page.wait_for_timeout(200)
            check("...a server in the list as well", held and page.locator("#fake-popup").count() == 1 and not page.evaluate(SAME, ROW), [held, page.locator("#fake-popup").count()])
            page.evaluate("window.view.popup && window.view.popup.remove()")
        else:
            check("...a server in the list as well", False, "no server in the list to press")
        page.evaluate("""z => { const v = window.view, w = window.__was, f = '/tmp/lobbyfence/' + z + '.servers'; v.range = w[0]; v.tab = w[1]; v.filter = w[2]; v.ccFilter = w[3];
            if (w[4] == null) delete window.__files[f]; else window.__files[f] = w[4]; v.serversRev = null; }""", zid)
        answer()
        page.evaluate("window.view.openPortsSeen()")
        page.wait_for_function("document.querySelectorAll('.lf-ports-pick').length > 0")
        PICK = ".lf-ports-pick"
        x, y = centre(page.locator(PICK).first)
        was = page.locator(PICK).first.is_checked()
        page.mouse.move(x, y)
        n = page.evaluate("window.__execDelay = 700, window.__execs.filter(e => e[1] === 'ports').length")
        page.wait_for_function("n => window.__execs.filter(e => e[1] === 'ports').length > n", arg=n, timeout=9000)
        page.evaluate(MARK, PICK)
        page.mouse.down()
        page.wait_for_timeout(1000)
        held = page.evaluate(SAME, PICK)
        page.mouse.up()
        page.wait_for_timeout(200)
        check("...and a tick in the Ports window: it counts, and the list follows", held and not page.evaluate(SAME, PICK) and page.locator(PICK).first.is_checked() != was,
              [held, was, page.locator(PICK).first.is_checked()])
        page.evaluate("window.ui.hideModal()")

        # ---- 6a4. Share ports… in the side panel: the window opens on that page - reading first
        page.evaluate("""([z, t]) => { window.__zone1 = JSON.stringify(uciState[z]); const s = uciState[z]; [ 'port', 'local_port', 'device_type', 'platform' ].forEach(k => delete s[k]);
            Object.assign(s, { game: 'any_udp', remote_port: [ '26500-26599' ] }); window.view.dirty = {}; window.view.pendingApply = false; window.__execDelay = 700;
            window.__execResult = { code: 0, stdout: t }; window.view.renderStatus(); }""", [zid, SHARE_ROWS])
        btn = page.locator(".lf-shareportsbtn")
        check("Share ports… is in the side panel, next to Servers file…", btn.count() == 1 and btn.inner_text() == "Share ports…"
              and page.evaluate("document.querySelector('.lf-shareportsbtn').previousElementSibling.classList.contains('lf-serversbtn')"))
        boxes = page.evaluate("[...document.querySelectorAll('.lf-tools .lf-btn')].map(b => { const r = b.getBoundingClientRect(); return [ r.left, r.right, r.top, r.bottom ].map(Math.round); })")
        row, own = page.evaluate("(() => { const r = document.querySelector('.lf-tools').getBoundingClientRect(); return [ r.left, r.right ].map(Math.round); })()"), boxes[-1]
        last = [b for b in boxes[:-1] if b[2] == boxes[-2][2]]
        check("...on a row of its own, as wide as the panel; the other tools fill theirs", abs(own[0] - row[0]) <= 1 and abs(own[1] - row[1]) <= 1 and own[2] >= max(b[3] for b in boxes[:-1])
              and abs(last[0][0] - row[0]) <= 1 and abs(last[-1][1] - row[1]) <= 1, [row, boxes])
        check("...with its icon", page.evaluate("(() => { const i = document.querySelector('.lf-shareportsbtn .lf-shareicon svg'), r = i && i.getBoundingClientRect(); return !!i && i.namespaceURI === 'http://www.w3.org/2000/svg' && r.width >= 11 && r.width <= 22; })()"))
        btn.click()
        page.wait_for_timeout(150)
        warn = page.locator(".lf-ports-sharewarn")
        check("...it opens the window on that page, the router's list still being read", page.locator(".lf-ports-share").is_visible() and not page.locator(".lf-ports-list").is_visible()
              and warn.inner_text() == "Reading the ports the router has seen…" and "lf-bad" not in warn.get_attribute("class"), [warn.inner_text(), warn.get_attribute("class")])
        page.wait_for_function("document.querySelector('.lf-ports-sharewarn').innerText.includes('min of play')", timeout=5000)
        check("...then what there is to say about these ports", "lf-bad" in warn.get_attribute("class") and page.locator(".lf-ports-sharetested").is_visible(), warn.inner_text())
        page.locator(".lf-ports-shareback").click()
        check("...Back: the ports themselves", page.locator(".lf-ports-list").is_visible() and page.locator(PICK).count() == 6, page.locator(PICK).count())
        page.evaluate("window.ui.hideModal()")
        # a zone the router does not have yet (made, not applied)
        page.evaluate("() => { window.__execDelay = 0; window.__execResult = { code: 1, stdout: '', stderr: 'lobbyfence: no such zone: overwatch\\n' }; window.view.openPortsSeen(); }")
        page.wait_for_function("document.querySelector('.lf-ports-state').innerText !== ''")
        NOTYET = "Press Save & Apply first - the router does not know this zone yet."
        check("a zone the router does not have yet: what to do, not an error", page.locator(".lf-ports-state").inner_text() == NOTYET, page.locator(".lf-ports-state").inner_text())
        page.locator(".lf-ports-shareopen").click()
        check("...on the share page too", warn.inner_text() == NOTYET and page.locator(".lf-ports-sharego").is_disabled(), warn.inner_text())
        page.evaluate("window.ui.hideModal()")
        page.evaluate("() => { window.__execResult = { code: 1, stdout: '', stderr: 'lobbyfence: out of memory\\n' }; window.view.openPortsSeen(true); }")
        page.wait_for_function("!document.querySelector('.lf-ports-sharewarn').innerText.includes('Reading')")
        check("...another problem is said as it is", warn.inner_text() == "Could not read them: out of memory", warn.inner_text())
        page.evaluate("window.ui.hideModal()")
        page.evaluate("z => { const s = uciState[z]; Object.keys(s).forEach(k => delete s[k]); Object.assign(s, JSON.parse(window.__zone1)); window.view.dirty = {}; window.__execResult = null; window.view.renderStatus(); }", zid)

        # ---- 6b. Devices…: a PC and a PlayStation in one zone, each on its own type's ports
        APEX_PC = ["7700-7799", "8100-8199", "9000-9099", "10000-10599", "10700-10899", "15000-15099", "22200-22299", "27000-27199", "49000-49099"]
        APEX_PS = ["1000-1099", "1900-1999", "3000-3199", "7700-7799", "8100-8199", "10000-10999", "27000-27199", "27500-27599", "34100-34199"]
        # (LuCI's host hints are kept under the MAC address in capitals; the zone's device is given in small letters)
        page.evaluate("""([z, pc]) => {
            const s = uciState[z];
            ['device_type', 'port', 'remote_port_ps', 'remote_port_xbox', 'port_ps'].forEach(o => delete s[o]);
            Object.assign(s, { game: 'apex', platform: 'pc', device: [ 'aa:bb:cc:dd:ee:01' ], remote_port: pc.slice(), proto: 'udp' });
            window.__devices = [ { mac: 'aa:bb:cc:dd:ee:01', name: 'Gaming PC', ipv4: [ '192.168.1.10' ], ipv6: [] },
                                 { mac: 'aa:bb:cc:dd:ee:02', name: 'PS5', ipv4: [ '192.168.1.20' ], ipv6: [] },
                                 { mac: 'aa:bb:cc:dd:ee:03', name: 'Living room console with a rather long name', ipv4: [ '192.168.1.30' ], ipv6: [] } ];
            window.__hints = [ { mac: 'AA:BB:CC:DD:EE:01', name: 'Gaming PC', ip: '192.168.1.10' } ];
            if (!fs.__counted) { const ex = fs.exec; fs.exec = (c, a) => { if (a && a[0] === 'devices') window.__devAsked = (window.__devAsked || 0) + 1; return ex(c, a); }; fs.__counted = true; }
            window.__devAsked = 0;
            window.view.devList = null; window.view.devLoading = null; window.view.renderStatus();
        }""", [zid, APEX_PC])
        page.wait_for_function("document.querySelector('.lf-zonedevs-list') && document.querySelector('.lf-zonedevs-list').innerText.includes('Gaming PC')")
        check("the status names the zone's device and its type (LuCI's host hints, kept in capitals: no request to the router)",
              page.locator(".lf-zonedevs").inner_text().startswith("Device:") and page.locator(".lf-zonedev").all_inner_texts() == ["Gaming PC (PC)"]
              and page.evaluate("window.__devAsked") == 0, [page.locator(".lf-zonedevs").inner_text(), page.evaluate("window.__devAsked")])
        page.evaluate("window.__dl = window.view.devList; window.view.devList = []; window.view.renderStatus()")
        check("...also when the page does not have the list (outside LuCI it comes only when a window needs it): the browser keeps the name",
              page.locator(".lf-zonedev").all_inner_texts() == ["Gaming PC (PC)"], page.locator(".lf-zonedev").all_inner_texts())
        page.evaluate("window.view.devList = window.__dl; window.view.renderStatus()")
        check("...and, pointed at, the ports it is filtered on",
              page.locator(".lf-zonedev").get_attribute("title") == "Server ports: " + ", ".join(APEX_PC), page.locator(".lf-zonedev").get_attribute("title"))
        page.evaluate("z => { uciState[z].device = [ '192.168.1.10' ]; window.view.renderStatus(); }", zid)
        check("a device given by its IP address is named too", page.locator(".lf-zonedev").all_inner_texts() == ["Gaming PC (PC)"],
              page.locator(".lf-zonedev").all_inner_texts())
        # LuCI's list has more than devices: the router itself, its internet side, the ISP's gateway (GL.iNet offered them all)
        page.evaluate("""() => { window.__devices[0].notlan = [ 'aa:bb:cc:dd:ee:f1', 'aa:bb:cc:dd:ee:f2', 'aa:bb:cc:dd:ee:f3' ];
            window.__hints.push({ mac: 'AA:BB:CC:DD:EE:F1', name: 'console.gl-inet.com', ip: '192.168.8.1' }, { mac: 'AA:BB:CC:DD:EE:F2', ip: '198.51.100.7' },
                { mac: 'AA:BB:CC:DD:EE:F3', ip: '198.51.100.1' }, { mac: 'AA:BB:CC:DD:EE:04', name: 'Switch with a fixed address', ip: '192.168.1.40' }); }""")
        page.locator(".lf-devsbtn").click()
        dm = page.locator("#modal")
        page.wait_for_function("document.querySelectorAll('#modal .lf-devs-pick option').length > 2")
        offered = page.evaluate("[...document.querySelectorAll('#modal .lf-devs-pick option')].map(o => o.textContent)")
        check("the devices offered: not the router itself nor its internet side; one that only LuCI knows stays",
              not [o for o in offered if "gl-inet" in o or "198.51.100" in o or "192.168.8.1" in o] and any("PS5" in o for o in offered) and any("Switch with a fixed address" in o for o in offered), offered)
        page.locator("#modal button", has_text="Cancel").click()
        page.evaluate("window.__hints.length = 1; delete window.__devices[0].notlan; window.__devAsked = 0")
        page.locator(".lf-devsbtn").click()
        page.wait_for_function("document.querySelectorAll('#modal .lf-devs-pick option').length > 2")
        check("Devices… asks the router for its device list", page.evaluate("window.__devAsked") == 1)
        check("Devices… lists the zone's device with its type", dm.locator(".lf-devs-row").count() == 1
              and dm.locator(".lf-devs-type").input_value() == "pc" and "Gaming PC (192.168.1.10)" in dm.locator(".lf-devs-name").inner_text())
        check("...and says the game uses other ports on each type", "uses other ports on each device type" in dm.inner_text())
        check("...with the ports it is filtered on under it", dm.locator(".lf-devs-ports").all_inner_texts() == ["Server ports: " + ", ".join(APEX_PC)],
              dm.locator(".lf-devs-ports").all_inner_texts())
        picks = page.evaluate("[...document.querySelectorAll('#modal .lf-devs-pick option')].map(o => o.value)")
        check("the devices to add: those on the network that are not in the zone yet", picks == ["", "aa:bb:cc:dd:ee:03", "aa:bb:cc:dd:ee:02", "#manual"], picks)
        # the type list next to a device: a narrow field - its list is as wide as its longest line
        def cut_lines():
            return page.evaluate("""() => { const b = document.querySelector('.lf-pagelist'); if (!b) return null;
                const r = b.getBoundingClientRect();
                return { cut: [...b.querySelectorAll('.lf-pl-opt, .lf-pl-head')].filter(e => e.scrollWidth > e.clientWidth).map(e => e.textContent),
                         inside: r.left >= 0 && r.right <= innerWidth, width: Math.round(r.width) }; }""")
        tsel = dm.locator(".lf-devs-type")
        # (this stand-in page has its windows under the page: scrolled to first - a page that scrolls closes an open list)
        dm.locator(".lf-devs-save").scroll_into_view_if_needed()
        page.wait_for_timeout(150)
        tsel.click()
        cl = cut_lines()
        check("the device type list: no line cut off, inside the window", cl and cl["cut"] == [] and cl["inside"]
              and "Choose the device type…" in page.locator(".lf-pagelist .lf-pl-opt").all_inner_texts(), cl)
        if SHOTS:
            page.screenshot(path=str(SHOTS / "devices-type-list.png"))
        page.keyboard.press("Escape")
        # (as narrow as in a small dialog: the list is still as wide as its lines need - wider than the field)
        tsel.evaluate("e => e.style.setProperty('width', '90px', 'important')")
        tsel.click()
        cl = cut_lines()
        check("...also under a field narrower than its lines", cl and cl["cut"] == [] and cl["inside"] and cl["width"] > 90, cl)
        page.keyboard.press("Escape")
        tsel.evaluate("e => e.style.removeProperty('width')")
        pick = dm.locator(".lf-devs-pick")
        pick.click()
        cl = cut_lines()
        check("the list of devices: no line cut off either", cl and cl["cut"] == [] and cl["inside"]
              and "Living room console with a rather long name - 192.168.1.30 - AA:BB:CC:DD:EE:03" in page.locator(".lf-pagelist .lf-pl-opt").all_inner_texts(), cl)
        page.keyboard.press("Escape")
        pick.select_option("aa:bb:cc:dd:ee:02")
        dm.locator(".lf-devs-add").click()
        check("a device needs its type before it is added", "Choose the device type" in dm.inner_text() and dm.locator(".lf-devs-row").count() == 1)
        dm.locator(".lf-devs-addtype").select_option("ps")
        dm.locator(".lf-devs-add").click()
        check("...then it is added, with that type", dm.locator(".lf-devs-row").count() == 2
              and dm.locator(".lf-devs-type").nth(1).input_value() == "ps" and "PS5 (aa:bb:cc:dd:ee:02)" in dm.locator(".lf-devs-name").nth(1).inner_text())
        check("...each device with its own type's ports under it: the PC's, and the game's PlayStation ports",
              dm.locator(".lf-devs-ports").all_inner_texts() == ["Server ports: " + ", ".join(APEX_PC), "Server ports: " + ", ".join(APEX_PS)],
              dm.locator(".lf-devs-ports").all_inner_texts())
        picks = page.evaluate("[...document.querySelectorAll('#modal .lf-devs-pick option')].map(o => o.value)")
        check("...and it is no longer among the devices to add", picks == ["", "aa:bb:cc:dd:ee:03", "#manual"], picks)
        pick.select_option("#manual")
        dm.locator(".lf-devs-manual").fill("AA-BB-CC-DD-EE-02")
        dm.locator(".lf-devs-addtype").select_option("ps")
        dm.locator(".lf-devs-add").click()
        check("the same device is not added twice (typed in another way)", "in this zone already" in dm.inner_text() and dm.locator(".lf-devs-row").count() == 2)
        # (the PC is in the zone by its IP address: not again by its MAC address - a device is filtered once)
        dm.locator(".lf-devs-manual").fill("aa:bb:cc:dd:ee:01")
        dm.locator(".lf-devs-addtype").select_option("ps")
        dm.locator(".lf-devs-add").click()
        check("...nor under another of its addresses", "in this zone already" in dm.inner_text() and dm.locator(".lf-devs-row").count() == 2)
        dm.locator(".lf-devs-manual").fill("192.168.1.77")
        dm.locator(".lf-devs-add").click()
        check("an address the router doesn't know can be added by hand", dm.locator(".lf-devs-row").count() == 3
              and dm.locator(".lf-devs-name").nth(2).inner_text() == "192.168.1.77", dm.locator(".lf-devs-name").all_inner_texts())
        dm.locator(".lf-devs-remove").nth(2).click()
        # another type for a device: its ports line follows
        dm.locator(".lf-devs-type").nth(1).select_option("xbox")
        check("another type for a device: the ports under it are that type's",
              dm.locator(".lf-devs-ports").nth(1).inner_text() == "Server ports: 1024-65535", dm.locator(".lf-devs-ports").nth(1).inner_text())
        dm.locator(".lf-devs-type").nth(1).select_option("ps")
        if SHOTS:
            page.screenshot(path=str(SHOTS / "devices.png"))
        over = page.evaluate("""() => [...document.querySelectorAll('#modal .lf-devs-row, #modal .lf-devs-ports, #modal .lf-devs-addrow')]
            .filter(e => e.scrollWidth > e.clientWidth + 1).map(e => e.className)""")
        check("Devices…: nothing in the window is cut off", over == [], over)
        dm.locator(".lf-devs-save").click()
        z = page.evaluate("z => uciState[z]", zid)
        check("Save: both devices, the PlayStation with its type and the game's PlayStation ports",
              z.get("device") == ["192.168.1.10", "aa:bb:cc:dd:ee:02"] and z.get("platform") == "pc" and z.get("device_type") == ["aa:bb:cc:dd:ee:02=ps"]
              and z.get("remote_port_ps") == APEX_PS and z.get("remote_port") == APEX_PC, z)
        check("the status shows both types, a device a line", "Apex Legends · PC + PlayStation" in page.locator(".lf-zonegame").inner_text()
              and page.locator(".lf-zonedevs").inner_text().startswith("Devices:")
              and page.locator(".lf-zonedev").all_inner_texts() == ["Gaming PC (PC)", "PS5 (PlayStation)"], page.locator(".lf-zonedevs").inner_text())
        titles = page.evaluate("[...document.querySelectorAll('.lf-zonedev')].map(e => e.title)")
        check("...each with its own ports when pointed at", titles == ["Server ports: " + ", ".join(APEX_PC), "Server ports: " + ", ".join(APEX_PS)], titles)
        # Ports…: each type's ports apart
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }", "udp/1050 1 900 100 200 3 1 900\nudp/34150 1 700 100 200 2 1 700\n")
        page.locator(".lf-portsseen").click()
        page.wait_for_function("document.querySelectorAll('.lf-ports-pick').length === 2")
        opts = page.evaluate("[...document.querySelectorAll('.lf-ports-type option')].map(o => o.textContent)")
        check("Ports… with a type on its own ports: pick whose ports", opts == ["PC", "PlayStation"]
              and page.evaluate("window.__execs.filter(e => e[1] === 'ports').slice(-1)[0]") == ["/usr/sbin/lobbyfence", "ports", zid], opts)
        page.locator(".lf-ports-type").select_option("1")
        page.wait_for_function("(z) => { const e = window.__execs.filter(e => e[1] === 'ports').slice(-1)[0]; return e.length === 4 && e[3] === 'ps'; }", arg=zid)
        page.wait_for_function("document.querySelectorAll('.lf-ports-pick').length === 2")
        ticked = page.evaluate("[...document.querySelectorAll('.lf-ports-pick')].map(c => c.checked)")
        check("...the PlayStation's own list, its own ports ticked", ticked == [True, True], ticked)
        page.locator(".lf-ports-pick[value='34150']").uncheck()
        check("...and the preview says whose ports change", "server ports for PlayStation in this zone become: " + ", ".join(APEX_PS[:-1]) == page.locator(".lf-ports-preview").inner_text()[4:],
              page.locator(".lf-ports-preview").inner_text())
        page.locator(".lf-ports-keep").uncheck()
        check("...without the ones not seen so far", page.locator(".lf-ports-preview").inner_text() == "The server ports for PlayStation in this zone become: 1000-1099", page.locator(".lf-ports-preview").inner_text())
        page.locator(".lf-ports-use").click()
        z = page.evaluate("z => uciState[z]", zid)
        check("Use these ports: the PlayStation's ports, the PC's stay", z.get("remote_port_ps") == ["1000-1099"] and z.get("remote_port") == APEX_PC, z)
        page.evaluate("window.__execResult = null")
        check("the status and Devices… show the PlayStation's narrowed ports",
              page.evaluate("[...document.querySelectorAll('.lf-zonedev')].map(e => e.title)")[1] == "Server ports: 1000-1099")
        # Change game: one type for each device, and a ports field for each type
        page.locator(".lf-changegame").click()
        cg = page.locator("#modal")
        check("Change game with two devices: a type for each", cg.locator(".lf-cg-devrow").count() == 2
              and cg.locator(".lf-cg-platform").nth(1).input_value() == "ps" and "PS5" in cg.locator(".lf-cg-devrow").nth(1).inner_text())
        areas = page.evaluate("[...document.querySelectorAll('#modal .lf-cg-ports')].map(a => [a.dataset.type, a.value])")
        labels = cg.locator(".lf-cg-portsrow label").all_inner_texts()
        check("...and a ports field for each type, with the zone's ports for it (not only the first device's)",
              areas == [["pc", " ".join(APEX_PC)], ["ps", "1000-1099"]] and labels == ["Game server ports · PC", "Game server ports · PlayStation"], [areas, labels])
        info = cg.locator(".lf-cg-info").inner_text()
        check("...what the game uses on each type is said for both", "PC: UDP 7700-7799" in info and "PlayStation: UDP 1000-1099, 1900-1999" in info, info)
        grown = page.evaluate("[...document.querySelectorAll('#modal .lf-cg-ports')].map(a => a.scrollHeight <= a.clientHeight + 2)")
        check("...every port in a field can be read (the fields grow with their lines)", grown == [True, True], grown)
        if SHOTS:
            page.screenshot(path=str(SHOTS / "change-game-two-types.png"))
        cg.locator(".lf-cg-ports[data-type='ps']").fill("1000-1099 3000-3199")
        cg.locator(".lf-cg-apply").click()
        z = page.evaluate("z => uciState[z]", zid)
        check("ports typed for the PlayStation change the PlayStation's only", z.get("remote_port_ps") == ["1000-1099", "3000-3199"]
              and z.get("remote_port") == APEX_PC and z.get("game") == "apex" and z.get("device_type") == ["aa:bb:cc:dd:ee:02=ps"], z)
        page.locator(".lf-changegame").click()
        # a third type takes a field of its own; a type no device has any more loses its field
        cg.locator(".lf-cg-platform").nth(1).select_option("xbox")
        areas = page.evaluate("[...document.querySelectorAll('#modal .lf-cg-ports')].map(a => [a.dataset.type, a.value])")
        check("another type for a device: a field for that type, with the game's ports on it", areas == [["pc", " ".join(APEX_PC)], ["xbox", "1024-65535"]], areas)
        cg.locator(".lf-cg-platform").nth(1).select_option("pc")
        areas = page.evaluate("[...document.querySelectorAll('#modal .lf-cg-ports')].map(a => [a.dataset.type, a.value])")
        check("both devices of one type: one field", areas == [["pc", " ".join(APEX_PC)]] and cg.locator(".lf-cg-portsrow label").all_inner_texts() == ["Game server ports"], areas)
        cg.locator(".lf-cg-platform").nth(1).select_option("ps")
        cg.locator(".lf-cg-game").select_option("cod")
        areas = page.evaluate("[...document.querySelectorAll('#modal .lf-cg-ports')].map(a => [a.dataset.type, a.value])")
        check("a game with the same ports on every type: one field for all, named for both types", areas == [["", "3074-3079"]]
              and cg.locator(".lf-cg-portsrow label").all_inner_texts() == ["Game ports (either side) · PC + PlayStation"],
              [areas, cg.locator(".lf-cg-portsrow label").all_inner_texts()])
        cg.locator(".lf-cg-apply").click()
        z = page.evaluate("z => uciState[z]", zid)
        check("...the types stay, no ports of a type's own",
              z.get("game") == "cod" and z.get("port") == ["3074-3079"] and z.get("device_type") == ["aa:bb:cc:dd:ee:02=ps"]
              and "remote_port_ps" not in z and "port_ps" not in z and z.get("platform") == "pc", z)
        page.locator(".lf-devsbtn").click()
        page.wait_for_function("document.querySelectorAll('#modal .lf-devs-row').length === 2")
        dtxt = page.locator("#modal").inner_text()
        check("Devices… for such a game: one line of ports for all", page.locator("#modal .lf-devs-ports").count() == 0
              and "Every device type uses the same ports here. Ports (either side): 3074-3079" in page.locator("#modal .lf-devs-allports").inner_text(), dtxt)
        page.locator("#modal").get_by_role("button", name="Cancel").click()
        page.locator(".lf-changegame").click()
        page.locator("#modal .lf-cg-game").select_option("apex")
        areas = page.evaluate("[...document.querySelectorAll('#modal .lf-cg-ports')].map(a => [a.dataset.type, a.value])")
        check("back to Apex Legends: a field for each type again, with the game's ports on it", areas == [["pc", " ".join(APEX_PC)], ["ps", " ".join(APEX_PS)]], areas)
        page.locator("#modal .lf-cg-apply").click()
        z = page.evaluate("z => uciState[z]", zid)
        check("...and each type gets them", z.get("remote_port") == APEX_PC and z.get("remote_port_ps") == APEX_PS, z)
        # a type without ports of its own is filtered on the zone's ports (the router does that): shown so, and kept so
        page.evaluate("""z => { const s = uciState[z]; window.__keepPs = s.remote_port_ps; window.__keepPc = s.remote_port;
            delete s.remote_port_ps; s.remote_port = [ '7700-7799' ]; window.view.renderStatus(); }""", zid)
        titles = page.evaluate("[...document.querySelectorAll('.lf-zonedev')].map(e => e.title)")
        check("a type that shares the zone's ports: the status shows the zone's ports for it (not the game's for that type)",
              titles == ["Server ports: 7700-7799", "Server ports: 7700-7799"], titles)
        page.locator(".lf-changegame").click()
        areas = page.evaluate("[...document.querySelectorAll('#modal .lf-cg-ports')].map(a => [a.dataset.type, a.value])")
        check("...Change game too", areas == [["pc", "7700-7799"], ["ps", "7700-7799"]], areas)
        page.locator("#modal").get_by_role("button", name="Cancel").click()
        page.locator(".lf-devsbtn").click()
        page.wait_for_function("document.querySelectorAll('#modal .lf-devs-row').length === 2")
        check("...and Devices…", page.locator("#modal .lf-devs-ports").all_inner_texts() == ["Server ports: 7700-7799", "Server ports: 7700-7799"],
              page.locator("#modal .lf-devs-ports").all_inner_texts())
        page.locator("#modal .lf-devs-save").click()
        z = page.evaluate("z => uciState[z]", zid)
        check("...Save leaves its ports as they are", z.get("remote_port") == ["7700-7799"] and "remote_port_ps" not in z
              and z.get("device_type") == ["aa:bb:cc:dd:ee:02=ps"], z)
        page.evaluate("z => { const s = uciState[z]; s.remote_port_ps = window.__keepPs; s.remote_port = window.__keepPc; window.view.renderStatus(); }", zid)
        # the PC out: the PlayStation is the zone's only device, on its ports
        page.locator(".lf-devsbtn").click()
        page.wait_for_function("document.querySelectorAll('#modal .lf-devs-row').length === 2")
        page.locator("#modal .lf-devs-remove").nth(0).click()
        check("a device taken out: the other keeps its ports", page.locator("#modal .lf-devs-ports").all_inner_texts() == ["Server ports: " + ", ".join(APEX_PS)],
              page.locator("#modal .lf-devs-ports").all_inner_texts())
        page.locator("#modal .lf-devs-save").click()
        z = page.evaluate("z => uciState[z]", zid)
        check("one device left: its type is the zone's, with its ports", z.get("device") == ["aa:bb:cc:dd:ee:02"] and z.get("platform") == "ps"
              and z.get("remote_port") == APEX_PS and "device_type" not in z and "remote_port_ps" not in z, z)
        page.locator(".lf-devsbtn").click()
        page.wait_for_function("document.querySelectorAll('#modal .lf-devs-row').length === 1")
        page.locator("#modal .lf-devs-remove").click()
        page.locator("#modal .lf-devs-save").click()
        check("a zone keeps at least one device", "A zone needs a device" in page.locator("#modal").inner_text())
        page.locator("#modal").get_by_role("button", name="Cancel").click()
        page.evaluate("""([z, pc]) => { Object.assign(uciState[z], { device: [ '192.168.1.10' ], platform: 'pc', remote_port: pc.slice() });
            window.view.renderStatus(); }""", [zid, APEX_PC])

        # ---- 6c. a wide window: LuCI keeps its pages in a narrow column - the map page takes the free room next to it
        def wide():
            return page.evaluate("""() => { const a = document.querySelector('.lf-app').getBoundingClientRect(), pn = document.querySelector('.lf-panel'), p = pn.getBoundingClientRect(),
                    m = document.querySelector('.lf-mapwrap').getBoundingClientRect(), b = document.querySelector('.lf-body').getBoundingClientRect(),
                    t = document.querySelector('.lf-ptab'), tr = t.getBoundingClientRect();
                return { left: Math.round(a.left), right: Math.round(a.right), width: Math.round(a.width), panel: Math.round(p.width), mapw: Math.round(m.width), maph: Math.round(m.height),
                         body: Math.round(b.width), pos: getComputedStyle(pn).position, over: p.top >= m.top + 8 && p.right <= m.right - 8 && p.bottom <= m.bottom - 8,
                         tab: getComputedStyle(t).display !== 'none' ? [Math.round(tr.right), Math.round(tr.top), t.textContent] : null, pl: Math.round(p.left), mr: Math.round(m.right),
                         padr: getComputedStyle(document.querySelector('.lf-app')).getPropertyValue('--lf-padr').trim(),
                         vw: document.documentElement.clientWidth, scroll: document.documentElement.scrollWidth }; }""")
        narrow = wide()
        page.evaluate("() => { const r = document.getElementById('root'); r.style.maxWidth = '1000px'; r.style.margin = '0 auto'; }")
        page.set_viewport_size({"width": 2100, "height": 900})
        page.wait_for_timeout(150)
        w = wide()
        check("a wide window, the page in a 1000 pixel column: the page grows (1340 pixels at most - the map about as wide as before)",
              w["width"] == 1340 and w["left"] >= 24 and w["right"] <= w["vw"] - 24 and w["scroll"] <= w["vw"], w)
        check("...the map uses the whole width; the panel floats over its top-right corner, at least as wide as before",
              w["mapw"] == w["body"] and w["pos"] == "absolute" and w["over"] and 440 <= w["panel"] <= 470, [narrow, w])
        check("...a tab on the panel's edge folds it away; the map leaves the part under the panel out (its padding)",
              w["tab"] is not None and abs(w["tab"][0] - w["pl"]) <= 1 and w["tab"][2] == "\u25b8" and w["padr"] == "%dpx" % (w["panel"] + 20), w)
        fs = page.evaluate("[getComputedStyle(document.querySelector('.lf-panel > *')).fontSize, getComputedStyle(document.querySelector('.lf-panel .lf-sm') || document.body).fontSize]")
        check("...its print a size up, easier to read", fs == ["15px", "13px"], fs)
        if SHOTS:
            page.screenshot(path=str(SHOTS / "wide-window.png"))
        # a menu at the side (as some themes have): the page stays clear of it
        page.evaluate("""() => { const m = document.createElement('div'); m.id = 'sidemenu';
            m.style.cssText = 'position:fixed;left:0;top:0;bottom:0;width:450px;background:#345;z-index:5'; document.body.appendChild(m); }""")
        page.evaluate("window.view.fitWide()")
        w = wide()
        check("a menu at the side: the page grows up to it, not under it", 466 <= w["left"] <= 490 and w["right"] <= w["vw"] - 24 and w["width"] > 1000, w)
        page.evaluate("document.getElementById('sidemenu').style.width = '540px'; window.view.fitWide()")
        w = wide()
        check("...and not at all on that side when the menu reaches the page", w["left"] == 550 and w["right"] > 1550, w)
        page.evaluate("document.getElementById('sidemenu').remove()")
        # something that would cut the page off (a column that hides what runs over it): the page stays inside
        page.evaluate("""() => { const r = document.getElementById('root'); r.style.overflowX = 'hidden'; window.view.fitWide(); }""")
        w = wide()
        check("a column that would cut the page off: the page stays in it", w["width"] == 1000 and w["left"] == 550, w)
        page.evaluate("""() => { const r = document.getElementById('root'); r.style.overflowX = ''; window.view.fitWide(); }""")
        # a window is open: the page keeps its width (nothing moves behind the window)
        page.evaluate("document.body.classList.add('modal-overlay-active'); document.getElementById('root').style.maxWidth = '900px'; window.view.fitWide()")
        held = page.evaluate("getComputedStyle(document.querySelector('.lf-app')).getPropertyValue('--lf-wide-l')")
        page.evaluate("document.body.classList.remove('modal-overlay-active'); document.getElementById('root').style.maxWidth = '1000px'; window.view.fitWide()")
        check("while a window is open the page's width is left alone", held.strip() == "170px", held)
        page.evaluate("() => { const r = document.getElementById('root'); r.style.maxWidth = ''; r.style.margin = ''; window.view.fitWide(); }")
        # a page as wide as the window (FreshTomato, Merlin, DD-WRT): the map spans it, the panel floats over its corner;
        # its tab folds it away into the corner and brings it back
        page.wait_for_timeout(300)
        w = wide()
        check("a page as wide as the window: the map spans it, the panel over its top-right corner",
              w["mapw"] == w["body"] and w["pos"] == "absolute" and w["over"] and w["panel"] == 470, w)

        # the server search box: its "Search IP / country" never cut off at the end (it was, in a 470 pixel panel
        # in print a size up); where the row is too narrow, the lists and Clear move together to the next line
        def search_row():
            return page.evaluate("""() => { const i = document.querySelector('.lf-search input'), cs = getComputedStyle(i),
                    c = document.createElement('canvas').getContext('2d'), row = document.querySelector('.lf-search').getBoundingClientRect();
                c.font = cs.fontStyle + ' ' + cs.fontWeight + ' ' + cs.fontSize + ' ' + cs.fontFamily;
                const kids = [ i ].concat([ ...document.querySelectorAll('.lf-search-opts > *') ]).map((e) => e.getBoundingClientRect());
                return { need: Math.ceil(c.measureText(i.placeholder).width), have: Math.floor(i.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight)),
                         font: cs.fontSize, inside: kids.every((k) => k.left >= row.left - 0.5 && k.right <= row.right + 0.5),
                         lines: [ ...new Set(kids.map((k) => Math.round(k.top))) ].length,
                         optsTogether: new Set(kids.slice(1).map((k) => Math.round(k.top))).size === 1 }; }""")
        sr = search_row()
        check("...the search box shows all of \"Search IP / country\" (the lists beside it or under it, all inside the panel)",
              sr["have"] >= sr["need"] and sr["inside"] and sr["optsTogether"] and sr["font"] == "15px", sr)
        if SHOTS:
            page.screenshot(path=str(SHOTS / "wide-page.png"))
        page.locator(".lf-ptab").click()
        page.wait_for_timeout(200)
        w2 = wide()
        check("...its tab folds the panel away: the tab stays in the map's corner, the whole map in view (no padding)",
              page.evaluate("window.view.panelHidden") is True and w2["tab"] is not None and abs(w2["tab"][0] - (w2["mr"] - 11)) <= 2
              and w2["tab"][2] == "\u25c2 Panel" and w2["padr"] == "0px", w2)
        page.locator(".lf-ptab").click()
        page.wait_for_timeout(200)
        w3 = wide()
        check("...and brings it back", page.evaluate("window.view.panelHidden") is False and w3["over"] and w3["padr"] == "%dpx" % (w3["panel"] + 20), w3)
        page.set_viewport_size({"width": 1400, "height": 900})
        page.wait_for_timeout(150)
        w = wide()
        check("back in a window as wide as the page: as before", w["width"] == narrow["width"] and w["left"] == narrow["left"] and w["panel"] == narrow["panel"], [narrow, w])
        sr = search_row()
        check("...the search box whole there too", sr["have"] >= sr["need"] and sr["inside"] and sr["optsTogether"], sr)

        # a crash and an error the router recorded an hour ago by its own clock (years behind this PC's)
        page.evaluate("""() => { const s = window.view.status; window.__upd = s.updated; s.updated = 1700000000;
            s.problems = { crashes: 1, crash_time: 1699996400, error: 'test error', error_time: 1699999000 }; window.view.renderStatus(); }""")
        txt = page.locator(".lf-panel").inner_text()
        check("crash and error notes go by the router's clock", "stopped unexpectedly (1 h ago)" in txt and "Last error, 16 min ago" in txt, txt[-400:])
        # (FreshTomato) started fresh after the router was reset to its defaults: said for a week, with a way back
        page.evaluate("""() => { const s = window.view.status; s.updated = 1700000000;
            s.problems = { crashes: 0, crash_time: 0, error: '', error_time: 0, fresh_time: 1699996400, fresh_why: 'reset' }; window.view.renderStatus(); }""")
        txt = page.locator(".lf-panel").inner_text()
        check("after a reset to factory defaults: the panel says LobbyFence started fresh and the earlier zones are kept",
              "The router was reset to its default settings, so LobbyFence started fresh too (1 h ago)" in txt and "earlier zones and learned servers are kept" in txt, txt[-500:])
        page.evaluate("window.__execs = []; window.__execResult = { code: 1, stdout: '', stderr: 'there are no settings from before a reset (or a fresh start) to bring back' }")
        page.locator(".lf-restore").click()
        modal = page.locator("#modal")
        modal.get_by_role("button", name="Bring them back").click()
        page.wait_for_function("document.querySelector('#modal').innerText.includes('Could not bring them back')")
        check("Bring them back… asks the router to restore; a refusal is shown, nothing reloads",
              page.evaluate("window.__execs.slice(-1)[0]") == ["/usr/sbin/lobbyfence", "restore"] and "there are no settings from before" in modal.inner_text()
              and modal.get_by_role("button", name="Bring them back").is_enabled())
        page.evaluate("window.__reloaded = 0; window.view.reloadPage = () => { window.__reloaded = 1; }; window.__execResult = { code: 0, stdout: 'brought back', stderr: '' }")
        modal.get_by_role("button", name="Bring them back").click()
        page.wait_for_function("window.__reloaded === 1", timeout=3000)
        check("...and when it worked, the page loads again (the earlier zones come from the router)", page.evaluate("window.__reloaded") == 1)
        page.locator("#modal").get_by_role("button", name="Cancel").click()
        page.evaluate("""() => { const s = window.view.status; s.problems.fresh_why = 'fresh'; window.view.renderStatus(); }""")
        check("a fresh start asked for by hand is said so", "LobbyFence was started fresh 1 h ago" in page.locator(".lf-panel").inner_text())
        page.evaluate("""() => { const s = window.view.status; s.problems.fresh_time = 1700000000 - 8 * 86400; window.view.renderStatus(); }""")
        check("...and no longer after a week", page.locator(".lf-restore").count() == 0)
        page.evaluate("window.__execResult = null")
        page.evaluate("() => { const s = window.view.status; s.updated = window.__upd; delete s.problems; window.view.renderStatus(); }")

        # ---- 6b. Servers file: see the saved servers by game, download / copy / import / paste
        sfile = "# LobbyFence servers file\nlobbyfence-servers 1\ngame game Test game\n45.10.0.1 51.5 -0.1 GB 1700000000\n80.20.0.1 40.7 -74.0 US 1700000000\ngame apex\n99.1.1.1 52.5 13.4 DE 1700000000 imported\n"
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }", sfile)
        # an older router without the list LobbyFence comes with: the window works as before, no error
        page.get_by_role("button", name="Servers file…").click()
        page.wait_for_function("document.querySelectorAll('.lf-servers-game').length === 2")
        page.wait_for_timeout(300)
        check("no built-in list from the router: that part is just not shown",
              page.locator(".lf-builtin-game").count() == 0 and "Could not" not in page.locator(".lf-servers-state").inner_text())
        page.locator("#modal").get_by_role("button", name="Close").click()
        # (what the router's builtin-servers gives: how many in each country and the first ones, by game - and as it was
        # before 1.5.2: address and country of every one, no counts)
        page.evaluate("t => { window.__builtin = t; }", "lobbyfence-builtin 1\ngame cod Call of Duty series\ncount US 12000\ncount DE 34\n"
                      + "".join("45.32.%d.%d US\n" % (i // 250, i % 250 + 1) for i in range(500)))
        page.get_by_role("button", name="Servers file…").click()
        page.wait_for_function("document.querySelectorAll('.lf-builtin-game').length === 1")
        big = page.locator("#modal .lf-builtin-game")
        b0 = big.locator("summary").inner_text()
        big.locator("summary").click()
        check("a long list LobbyFence comes with: how many there are in all, the first 500, and how many more",
              "12,034 server(s)" in b0 and "US 12000, DE 34" in b0 and big.locator("tr").count() == 501 and big.locator("p").inner_text() == "+11,534 more", [b0, big.locator("tr").count()])
        page.locator("#modal").get_by_role("button", name="Close").click()
        page.evaluate("t => { window.__builtin = t; }", "lobbyfence-builtin 1\ngame apex Apex Legends\n3.67.124.64 DE\n"
                      "13.113.128.68 JP\n63.177.165.222 DE\ngame cod Call of Duty series\n45.32.7.134 US\n")
        page.get_by_role("button", name="Servers file…").click()
        sm = page.locator("#modal")
        page.wait_for_function("document.querySelectorAll('.lf-servers-game').length === 2")
        check("dialog opens with the servers saved on the router", page.evaluate("window.__execs.slice(-1)[0]") == ["/usr/sbin/lobbyfence", "export"])
        page.wait_for_function("document.querySelectorAll('.lf-builtin-game').length === 2")
        bi = sm.locator(".lf-servers-builtin")
        b1 = bi.locator(".lf-builtin-game").nth(0).locator("summary").inner_text()
        check("the servers LobbyFence comes with have their own part, one line per game",
              "Comes with LobbyFence" in bi.inner_text() and b1.startswith("Apex Legends") and "3 server(s)" in b1 and "DE 2, JP 1" in b1
              and bi.locator(".lf-builtin-game").nth(1).locator("summary").inner_text().startswith("Call of Duty series - 1 server(s)"), b1)
        bi.locator(".lf-builtin-game").nth(0).locator("summary").click()
        cells = bi.locator(".lf-builtin-game").nth(0).locator("tr").nth(1).locator("td")
        check("opening one lists its servers (address, country)", cells.count() == 2 and cells.nth(0).inner_text() == "3.67.124.64" and cells.nth(1).inner_text() == "DE",
              [cells.nth(k).inner_text() for k in range(cells.count())])
        check("...read-only: nothing to tick or delete there", bi.locator("input, button").count() == 0)
        bi.locator(".lf-builtin-game").nth(0).locator("summary").click()
        g1 = sm.locator(".lf-servers-game").nth(0).locator("summary").inner_text()
        g2 = sm.locator(".lf-servers-game").nth(1).locator("summary").inner_text()
        check("one line per game: name, count, this router vs imported, countries",
              "Test game" in g1 and "2 server(s)" in g1 and "2 from this router, 0 imported" in g1 and "GB 1" in g1, g1)
        check("a game known only from an import gets its preset's name", g2.startswith("Apex Legends") and "0 from this router, 1 imported" in g2, g2)
        sm.locator(".lf-servers-game").nth(1).locator("summary").click()
        row = sm.locator(".lf-servers-game").nth(1).locator("tr.lf-imp td")
        check("opening a game lists its servers (address, country, from)", row.nth(1).inner_text() == "99.1.1.1" and row.nth(2).inner_text() == "DE"
              and row.nth(4).inner_text() == "imported", [row.nth(k).inner_text() for k in range(row.count())])
        with page.expect_download() as dl:
            sm.get_by_role("button", name="Download servers").click()
        got = open(dl.value.path()).read()
        check("download is the router's servers file", got == sfile and dl.value.suggested_filename.startswith("lobbyfence-servers-"), dl.value.suggested_filename)
        page.wait_for_function("document.querySelector('.lf-servers-state').innerText.includes('Downloaded')")
        st = sm.locator(".lf-servers-state").inner_text()
        check("download counts servers and games, and says what to do if the browser blocks it", "3 server(s)" in st and "2 game(s)" in st and "Keep" in st, st)
        sm.get_by_role("button", name="Copy").click()
        page.wait_for_function("document.querySelector('.lf-servers-state').innerText.includes('Cop')")
        check("Copy gives feedback", "Copied 3 server(s)" in sm.locator(".lf-servers-state").inner_text() or "Could not copy" in sm.locator(".lf-servers-state").inner_text(),
              sm.locator(".lf-servers-state").inner_text())
        upf = os.path.join(tempfile.mkdtemp(), "friends-servers.txt")
        pathlib.Path(upf).write_bytes(sfile.encode("utf-8"))
        page.evaluate("window.__execResult = { code: 0, stdout: 'imported 2 new server location(s) of 3 in the file.\\n3 imported location(s) kept' }")
        sm.locator(".lf-servers-input").set_input_files(upf)
        page.wait_for_function("document.querySelector('.lf-servers-state').innerText.includes('imported 2 new')")
        ex = page.evaluate("window.__execs.slice(-2)")
        check("import writes the file, runs import-servers, then shows the list again", page.evaluate("window.__writes.slice(-1)[0]") == ["/tmp/lobbyfence/servers-import.txt", sfile]
              and ex == [["/usr/sbin/lobbyfence", "import-servers", "/tmp/lobbyfence/servers-import.txt"], ["/usr/sbin/lobbyfence", "export"]], ex)
        # pick single servers to delete
        sm.locator(".lf-servers-game").nth(0).locator("summary").click()
        g0 = sm.locator(".lf-servers-game").nth(0)
        ds = g0.locator(".lf-servers-delsel")
        check("Delete selected waits for a pick", ds.is_disabled())
        g0.locator(".lf-servers-pick").nth(1).check()
        check("picking a server enables Delete selected (1)", ds.is_enabled() and "(1)" in ds.inner_text(), ds.inner_text())
        g0.locator(".lf-servers-all").check()
        check("select all picks every server", g0.locator(".lf-servers-pick:checked").count() == 2 and "(2)" in ds.inner_text())
        g0.locator(".lf-servers-all").uncheck()
        g0.locator("label", has_text="80.20.0.1").click()
        n = len(page.evaluate("window.__execs"))
        ds.click()
        check("Delete selected asks once more first", len(page.evaluate("window.__execs")) == n and "Click again to delete 1" in ds.inner_text()
              and "The rest of the list stays" in sm.locator(".lf-servers-state").inner_text(), ds.inner_text())
        page.evaluate("window.__execResult = { code: 0, stdout: 'removed 1 chosen server(s) of game' }")
        ds.click()
        page.wait_for_function("document.querySelector('.lf-servers-state').innerText === 'Removed 1 chosen server(s).'")
        check("second click deletes just the picked server", ["/usr/sbin/lobbyfence", "remove-servers", "game", "80.20.0.1"] in page.evaluate("window.__execs"))
        page.wait_for_function("document.querySelector('.lf-servers-game[data-game=game]') && document.querySelector('.lf-servers-game[data-game=game]').open")
        check("the game stays open after the list is read again", True)
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }", sfile)
        sm.locator(".lf-servers-game").nth(1).locator("summary").click()
        rb = sm.locator(".lf-servers-game").nth(1).locator(".lf-servers-remove")
        n = len(page.evaluate("window.__execs"))
        rb.click()
        check("Remove asks once more first", len(page.evaluate("window.__execs")) == n and "Click again" in rb.inner_text()
              and "Whitelists, blacklists and regions stay" in sm.locator(".lf-servers-state").inner_text(), rb.inner_text())
        page.evaluate("window.__execResult = { code: 0, stdout: 'removed 1 server(s) of apex' }")
        rb.click()
        page.wait_for_function("document.querySelector('.lf-servers-state').innerText === 'Removed 1 server(s).'")
        check("second click removes that game's list on the router", page.evaluate("window.__execs").__contains__(["/usr/sbin/lobbyfence", "remove-servers", "apex"]))
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }", sfile)
        n = len(page.evaluate("window.__execs"))
        bad = os.path.join(tempfile.mkdtemp(), "other.txt")
        open(bad, "w").write("1.2.3.4\n")
        sm.locator(".lf-servers-input").set_input_files(bad)
        page.wait_for_function("document.querySelector('.lf-servers-state').innerText.includes('not a LobbyFence servers file')")
        check("other files are refused in the page", len(page.evaluate("window.__execs")) == n)
        sm.get_by_role("button", name="Paste…").click()
        check("Paste opens a box to paste a friend's file into", sm.locator(".lf-servers-paste").is_visible())
        sm.locator(".lf-servers-paste").fill(sfile)
        page.evaluate("window.__execResult = { code: 0, stdout: 'imported 0 new server location(s) of 3 in the file.' }")
        sm.get_by_role("button", name="Import pasted text").click()
        page.wait_for_function("document.querySelector('.lf-servers-state').innerText.includes('imported 0 new')")
        check("pasted text is imported the same way", page.evaluate("window.__writes.slice(-1)[0]") == ["/tmp/lobbyfence/servers-import.txt", sfile]
              and sm.locator(".lf-servers-paste").input_value() == "")
        page.evaluate("window.__execResult = { code: 1, stdout: '', stderr: 'lobbyfence: busy' }")
        sm.locator(".lf-servers-input").set_input_files(upf)
        page.wait_for_function("document.querySelector('.lf-servers-state').innerText.includes('Could not import it: busy')")
        check("router errors are shown", True)
        sm.get_by_role("button", name="Close").click()
        page.evaluate("window.__execResult = { code: 0, stdout: 'lobbyfence-servers 1\\n' }")
        page.get_by_role("button", name="Servers file…").click()
        page.wait_for_function("document.querySelector('.lf-servers-empty')")
        check("nothing saved yet says so", "No located servers saved yet" in page.locator("#modal").inner_text())
        page.locator("#modal").get_by_role("button", name="Close").click()
        # every server on the router comes with LobbyFence now (its finds were sent in and added):
        # the window says where they went rather than looking empty
        page.evaluate("window.__execResult = { code: 0, stdout: '# builtin cod 735 Call of Duty series\\nlobbyfence-servers 1\\n' }")
        page.get_by_role("button", name="Servers file…").click()
        page.wait_for_function("document.querySelector('.lf-servers-empty')")
        t = page.locator("#modal .lf-servers-empty").inner_text()
        check("all of the router's servers come with LobbyFence: it says so, with how many",
              "comes with LobbyFence now (Call of Duty series: 735)" in t and "No located servers" not in t, t)
        page.locator("#modal").get_by_role("button", name="Send to LobbyFence…").click()
        t = page.locator("#modal .lf-servers-state").inner_text()
        check("...and Send says there is nothing new (they come with LobbyFence already)", "come with LobbyFence already" in t, t)
        page.locator("#modal").get_by_role("button", name="Close").click()
        # where each server came from: one from an imported file keeps that label after the device
        # has played on it - not "this router" (the ones LobbyFence comes with are not in the file)
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }",
                      "# builtin apex 12 Apex Legends\n# builtin cod 735 Call of Duty series\n"
                      "lobbyfence-servers 1\ngame apex Apex Legends\n"
                      "45.77.0.9 51.5 -0.1 GB 1794184300\n3.120.9.9 50.11 8.68 DE 1794184000 imported\n")
        page.get_by_role("button", name="Servers file…").click()
        sm = page.locator("#modal")
        page.wait_for_function("document.querySelectorAll('.lf-servers-game').length === 1")
        s1 = sm.locator(".lf-servers-game").nth(0).locator("summary").inner_text()
        check("imported servers are counted apart from this router's finds",
              "2 server(s)" in s1 and "1 from this router, 1 imported" in s1, s1)
        check("...a game's servers that come with LobbyFence now are counted next to it",
              "12 more come with LobbyFence" in s1, s1)
        t = sm.locator(".lf-servers-builtin-rest").inner_text()
        check("...and a game with all of them in LobbyFence is named under the list",
              "Not listed, as LobbyFence comes with them now: Call of Duty series: 735." in t, t)
        sm.locator(".lf-servers-game").nth(0).locator("summary").click()
        trs = sm.locator(".lf-servers-game").nth(0).locator("tr")
        froms = {trs.nth(k).locator("td").nth(1).inner_text(): trs.nth(k).locator("td").nth(4).inner_text() for k in range(1, trs.count())}
        check("...and each one says where it came from", froms == {"45.77.0.9": "this router", "3.120.9.9": "imported"}, froms)
        page.wait_for_function("document.querySelectorAll('.lf-builtin-game').length >= 1")
        check("...the list LobbyFence comes with says its servers are not added to the lists",
              "not added to the lists above" in sm.locator(".lf-servers-builtin").inner_text(), sm.locator(".lf-servers-builtin").inner_text()[:300])
        sm.get_by_role("button", name="Close").click()
        page.evaluate("window.__execResult = null")

        # ---- 6b2. Send to LobbyFence: only data-centre servers of listed games go,
        # under the games' own names - no zone labels, no players' addresses - copied, and the
        # maintainer's private form opens to paste them into
        share_src = ("lobbyfence-servers 1\n# exported 2026-11-12 01:00 - LobbyFence 1.3.3\n"
                     "game apex Riley's PS5 zone\n155.133.248.36 52.2961 4.9549 NL 1794416301\n"
                     "73.12.44.5 40.7 -74.0 US 1794416301\n155.133.248.36 52.2961 4.9549 NL 1794416301\n"
                     "3.120.9.9 50.11 8.68 DE 1794416301 imported\n45.77.0.9 51.5 -0.1 GB 1794416200\n"
                     "game sf6 My fighting zone\n98.10.20.30 40 -70 US 1794416301\n3.4.5.6 40 -70 US 1794416250\n"
                     "game gta GTA\n98.10.20.31 40 -70 US 1794416301\n"
                     "game other Custom thing\n3.4.5.8 40 -70 US 1794416301\n")
        page.evaluate("""t => { window.__execResult = { code: 0, stdout: t }; window.__opened = []; window.__copied = [];
            window.view.openWindow = u => window.__opened.push(u);
            window.__copyOk = true; window.view.copyText = x => { window.__copied.push(x); return Promise.resolve(window.__copyOk); }; }""", share_src)
        page.get_by_role("button", name="Servers file…").click()
        sm = page.locator("#modal")
        page.wait_for_function("document.querySelectorAll('.lf-servers-game').length >= 1")
        check("the window offers Send to LobbyFence", sm.locator(".lf-servers-share").is_visible() and not sm.locator(".lf-servers-sharebox").is_visible())
        check("every zone set to a listed game (Apex): no notice about servers that never go", sm.locator(".lf-servers-unshared").count() == 0)
        sm.locator(".lf-servers-share").click()
        info = sm.locator(".lf-servers-shareinfo").inner_text()
        check("first it says what will be sent and what is left out, nothing sent yet",
              "3 server(s) for Apex Legends (2), Street Fighter 6 (1) will be sent" in info and "4 address(es) are left out" in info
              and "1 imported server(s) are left out too" in info
              and page.evaluate("window.__opened.length") == 0 and "privately" in sm.locator(".lf-servers-sharebox").inner_text()
              and "nobody else sees it" in sm.locator(".lf-servers-sharebox").inner_text(), info)
        if SHOTS:
            sm.locator(".lf-servers-sharebox").scroll_into_view_if_needed()
            page.screenshot(path=str(SHOTS / "servers-send.png"))
        sm.locator(".lf-servers-sendgh").click()
        page.wait_for_function("document.querySelector('.lf-servers-state').innerText.includes('Copied')")
        sent = page.evaluate("window.__copied.slice(-1)[0]")
        check("the file sent has only the data-centre servers this router found, each once, under the game's own name",
              sent == "lobbyfence-servers 1\n# sent with Send to LobbyFence - LobbyFence 1.3.3 - game servers in data-centre networks only\n"
                      "game apex Apex Legends\n155.133.248.36 52.2961 4.9549 NL 1794416301\n45.77.0.9 51.5 -0.1 GB 1794416200\n"
                      "game sf6 Street Fighter 6\n3.4.5.6 40 -70 US 1794416250\n"
              , sent)
        check("no zone label, home address or peer-to-peer game's player goes - only that game's own data-centre server",
              not any(x in sent for x in ("Riley", "73.12.44.5", "98.10.20.30", "98.10.20.31", "Rockstar", "3.4.5.8", "imported", "fighting")), sent)
        check("...and nothing imported goes back", "3.120.9.9" not in sent, sent)
        op = page.evaluate("window.__opened")
        check("the form opens - nothing about the servers in its address",
              len(op) == 1 and re.match(r"https://docs\.google\.com/forms/d/e/[\w-]+/viewform$", op[0]) and "155.133" not in op[0] and "apex" not in op[0].lower(), op)
        check("then it says to paste it into the form and submit", "paste it into the box" in sm.locator(".lf-servers-state").inner_text()
              and "Submit" in sm.locator(".lf-servers-state").inner_text(), sm.locator(".lf-servers-state").inner_text())
        # where copying doesn't work, the file is downloaded instead
        page.evaluate("window.__copyOk = false")
        sm.locator(".lf-servers-share").click()
        with page.expect_download() as dl:
            sm.locator(".lf-servers-sendgh").click()
        check("copy not possible: the same text is downloaded, and the form still opens",
              open(dl.value.path()).read() == sent and dl.value.suggested_filename.startswith("lobbyfence-share-")
              and page.evaluate("window.__opened.length") == 2, dl.value.suggested_filename)
        page.wait_for_function("document.querySelector('.lf-servers-state').innerText.includes('downloaded')")
        check("and it says how to paste from the file", "select all, copy" in sm.locator(".lf-servers-state").inner_text())
        sm.get_by_role("button", name="Close").click()
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }",
                      "lobbyfence-servers 1\ngame sf6 SF\n98.10.20.30 40 -70 US 1794416301\ngame apex A\n73.12.44.5 40.7 -74.0 US 1794416301\n")
        page.get_by_role("button", name="Servers file…").click()
        page.wait_for_function("document.querySelectorAll('.lf-servers-game').length >= 1")
        sm.locator(".lf-servers-share").click()
        check("nothing that may be shared: it says so and opens nothing",
              "Nothing to send yet" in sm.locator(".lf-servers-state").inner_text() and page.evaluate("window.__opened.length") == 2
              and not sm.locator(".lf-servers-sharebox").is_visible(), sm.locator(".lf-servers-state").inner_text())
        sm.get_by_role("button", name="Close").click()
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }",
                      "lobbyfence-servers 1\ngame apex A\n3.120.9.9 50.11 8.68 DE 1794416301 imported\n")
        page.get_by_role("button", name="Servers file…").click()
        page.wait_for_function("document.querySelectorAll('.lf-servers-game').length >= 1")
        sm.locator(".lf-servers-share").click()
        check("only imported servers: nothing new to send, nothing opens",
              "Nothing new to send" in sm.locator(".lf-servers-state").inner_text() and page.evaluate("window.__opened.length") == 2
              and not sm.locator(".lf-servers-sharebox").is_visible(), sm.locator(".lf-servers-state").inner_text())
        sm.get_by_role("button", name="Close").click()
        page.evaluate("window.__execResult = null")

        # ---- 6b3. ...or by itself once a day: the router's share-servers, shown and switched here
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; window.__share = null; }", share_src)
        page.get_by_role("button", name="Servers file…").click()
        sm = page.locator("#modal")
        page.wait_for_function("document.querySelectorAll('.lf-servers-game').length >= 1")
        page.wait_for_timeout(300)
        check("an older router: no once-a-day choice", not sm.locator(".lf-servers-autorow").is_visible())
        sm.get_by_role("button", name="Close").click()
        page.evaluate("""() => { const now = Math.floor(Date.now() / 1000);
            window.__share = { auto: 0, last: now - 3600, last_ok: 1, last_n: 7, next: 0, pending: 4, sent: 7, now: now }; window.__shareCalls = [];
            window.__gameWas = uciState.game.game; uciState.game.game = 'any_udp'; }""")
        page.get_by_role("button", name="Servers file…").click()
        page.wait_for_function("document.querySelector('.lf-servers-autorow') && document.querySelector('.lf-servers-autorow').style.display !== 'none'")
        note = sm.locator(".lf-servers-unshared")
        check("a zone set to Any game: the window says its servers are never sent, and how to change that",
              note.count() == 1 and "Nothing is sent from your zones" in note.inner_text() and "\u201cGame\u201d" in note.inner_text()
              and "Change" in note.inner_text(), note.all_inner_texts())
        # a peer-to-peer game on its own ports: its own servers go, and the window says the players never do
        sm.get_by_role("button", name="Close").click()
        page.evaluate("() => { uciState.game.game = 'sf6'; }")
        page.get_by_role("button", name="Servers file…").click()
        page.wait_for_function("document.querySelector('.lf-servers-unshared')")
        note = sm.locator(".lf-servers-unshared")
        check("a peer-to-peer game: the window says only its login and matchmaking servers go, never the players - not that nothing goes",
              note.count() == 1 and "peer-to-peer" in note.inner_text() and "login and matchmaking" in note.inner_text()
              and "never sent" in note.inner_text() and "Nothing is sent" not in note.inner_text() and "Any game" not in note.inner_text(), note.all_inner_texts())
        page.evaluate("() => { if (window.__gameWas === undefined) delete uciState.game.game; else uciState.game.game = window.__gameWas; }")
        # a listed game, but the zone watches every server port: never sent either, and the fix is its ports
        sm.get_by_role("button", name="Close").click()
        page.evaluate("() => { window.__rpWas = uciState.game.remote_port; uciState.game.remote_port = [ '1024-65535' ]; }")
        page.get_by_role("button", name="Servers file…").click()
        page.wait_for_function("document.querySelector('.lf-servers-unshared')")
        note = sm.locator(".lf-servers-unshared")
        check("a listed game on every port (1024-65535): never sent either - the window says so, and to narrow the ports",
              note.count() == 1 and "Nothing is sent from your zones" in note.inner_text() and "every server port (1024-65535)" in note.inner_text()
              and "Ports" in note.inner_text() and "Any game" not in note.inner_text(), note.all_inner_texts())
        sm.get_by_role("button", name="Close").click()
        page.evaluate("() => { uciState.game.remote_port = window.__rpWas; }")
        page.get_by_role("button", name="Servers file…").click()
        page.wait_for_function("document.querySelector('.lf-servers-autorow') && document.querySelector('.lf-servers-autorow').style.display !== 'none'")
        check("...its own ports again: no notice", sm.locator(".lf-servers-unshared").count() == 0)
        # one that blocks relays looks at every high port too: the servers it only saw there are in a list of their
        # own and stay, the others go - so there is nothing to change, and no notice
        sm.get_by_role("button", name="Close").click()
        page.evaluate("""() => { uciState.game.block_relays = '1'; window.__execResult = { code: 0, stdout: 'lobbyfence-servers 1\\ngame apex Riley\\n45.77.0.9 51.5 -0.1 GB 1794416200\\n'
            + 'game apex_allports Riley\\n45.77.0.10 51.5 -0.1 GB 1794416200\\n104.29.138.253 40.7 -74.1 US 1794416200\\n' }; }""")
        page.get_by_role("button", name="Servers file…").click()
        page.wait_for_function("document.querySelectorAll('.lf-servers-game').length === 2")
        games = sm.locator(".lf-servers-game")
        check("a zone that blocks relays: no notice", sm.locator(".lf-servers-unshared").count() == 0)
        check("...what it only saw on other ports is a list of its own, which says so",
              games.nth(0).locator("summary strong").inner_text() == "Apex Legends" and games.nth(1).locator("summary strong").inner_text() == "Apex Legends - not confirmed"
              and games.nth(0).locator(".lf-servers-unsure").count() == 0 and "never sent" in games.nth(1).locator(".lf-servers-unsure").text_content(),
              games.locator("summary").all_inner_texts())
        sm.locator(".lf-servers-share").click()
        info = sm.locator(".lf-servers-shareinfo").inner_text()
        check("...and only the game's own are sent", "1 server(s) for Apex Legends (1) will be sent" in info and "2 address(es) are left out" in info, info)
        games.nth(1).locator("summary").click()
        games.nth(1).locator(".lf-servers-remove").click()
        check("...removing that list: it says which one, and which zones", "deletes the Apex Legends - not confirmed list" in sm.locator(".lf-servers-state").inner_text()
              and "zones set to Apex Legends (" in sm.locator(".lf-servers-state").inner_text(), sm.locator(".lf-servers-state").inner_text())
        sm.get_by_role("button", name="Close").click()
        page.evaluate("t => { delete uciState.game.block_relays; window.__execResult = { code: 0, stdout: t }; }", share_src)
        page.get_by_role("button", name="Servers file…").click()
        page.wait_for_function("document.querySelector('.lf-servers-autorow') && document.querySelector('.lf-servers-autorow').style.display !== 'none'")
        row = sm.locator(".lf-servers-autorow")
        check("the once-a-day choice shows what was sent and what is waiting, off",
              not sm.locator(".lf-servers-auto").is_checked() and "sent 7 server(s)" in row.inner_text()
              and "4 new server(s) found" in row.inner_text(), row.inner_text())
        sm.locator(".lf-servers-auto").check()
        page.wait_for_function("document.querySelector('.lf-servers-autostate').innerText.includes('next around')")
        check("switching it on asks the router and shows when it sends next",
              "share-servers auto on" in page.evaluate("window.__shareCalls") and sm.locator(".lf-servers-auto").is_checked()
              and "once a day" in sm.locator(".lf-servers-state").inner_text(), page.evaluate("window.__shareCalls"))
        sm.locator(".lf-servers-auto").uncheck()
        page.wait_for_function("!document.querySelector('.lf-servers-autostate').innerText.includes('next around')")
        check("switching it off asks the router too", page.evaluate("window.__shareCalls").count("share-servers auto off") == 1
              and "no longer sends" in sm.locator(".lf-servers-state").inner_text())
        page.evaluate("() => { window.__share.last_ok = 0; }")
        sm.get_by_role("button", name="Close").click()
        page.get_by_role("button", name="Servers file…").click()
        page.wait_for_function("document.querySelector('.lf-servers-autostate') && document.querySelector('.lf-servers-autostate').innerText.includes('could not send')")
        check("a failed send is shown", "tries again later" in sm.locator(".lf-servers-autorow").inner_text())
        sm.get_by_role("button", name="Close").click()
        page.evaluate("window.__execResult = null; window.__share = null")

        # ---- 6b4. the automatic reports: switched, previewed and sent from the Debug window,
        # and said once on the page (they are on unless switched off)
        page.evaluate("window.__rep = null")
        page.evaluate("window.view.openDebug()")
        page.wait_for_function("document.querySelector('#modal .lf-debug-text') && document.querySelector('#modal .lf-debug-text').style.display !== 'none'")
        page.wait_for_timeout(300)
        check("an older router: no automatic reports in the Debug window", not page.locator("#modal .lf-reports").is_visible())
        page.evaluate("ui.hideModal()")
        page.evaluate("""() => { const now = Math.floor(Date.now() / 1000);
            window.__rep = { auto: 1, id: '3f9a1c2e', last: now - 7200, last_ok: 1, last_why: 'weekly', next: now + 86400 * 6, due: '', now: now };
            window.__repCalls = []; }""")
        page.evaluate("window.view.openDebug()")
        page.wait_for_function("document.querySelector('#modal .lf-reports') && document.querySelector('#modal .lf-reports').style.display !== 'none'")
        rb = page.locator("#modal .lf-reports")
        check("the Debug window: reports on, when the last went and the next goes, this router's mark, what is left out",
              page.locator("#modal .lf-reports-auto").is_checked() and "Last sent" in rb.inner_text() and "The next weekly one around" in rb.inner_text()
              and "3f9a1c2e" in rb.inner_text() and "no home location" in rb.inner_text(), rb.inner_text())
        page.locator("#modal .lf-reports-preview").click()
        page.wait_for_function("document.querySelector('#modal .lf-reports-text').style.display !== 'none'")
        check("reports: what the text below is, on a line of its own right above it", page.locator("#modal .lf-reports-head").inner_text().startswith("This is what would be sent (")
              and page.evaluate("document.querySelector('#modal .lf-reports-head').nextElementSibling === document.querySelector('#modal .lf-reports-text')")
              and "would be sent" not in page.locator("#modal .lf-reports-state").inner_text(), page.locator("#modal .lf-reports-state").inner_text())
        check("See what is sent: the router's report, as it would go",
              page.locator("#modal .lf-reports-text").input_value().startswith("lobbyfence-report 1") and "reports preview" in page.evaluate("window.__repCalls"))
        page.locator("#modal .lf-reports-auto").uncheck()
        page.wait_for_function("document.querySelector('#modal .lf-reports-state').innerText.includes('Off: nothing is sent')")
        check("unticking switches them off on the router", "reports auto off" in page.evaluate("window.__repCalls")
              and not page.locator("#modal .lf-reports-auto").is_checked())
        page.locator("#modal .lf-reports-send").click()
        page.wait_for_function("document.querySelector('#modal .lf-reports-state').innerText.includes('Sent - thank you')")
        check("Send one now sends one (also while they are off)", "reports now" in page.evaluate("window.__repCalls"))
        page.evaluate("window.__lostReceipt = true")
        page.locator("#modal .lf-reports-send").click()
        page.wait_for_function("document.querySelector('#modal .lf-reports-state').innerText.includes('Delivery unconfirmed')")
        check("a lost receipt does not claim success or promise a retry",
              "will not be resent automatically" in rb.inner_text() and "Last sent" not in rb.inner_text()
              and "Sent - thank you" not in rb.inner_text() and "tried again later" not in rb.inner_text())
        page.evaluate("window.__lostReceipt = false")
        page.locator("#modal .lf-reports-auto").check()
        page.wait_for_function("document.querySelector('#modal .lf-reports-state').innerText.includes('Switched on')")
        check("ticking switches them on again", "reports auto on" in page.evaluate("window.__repCalls")
              and page.evaluate("localStorage.getItem('lobbyfence.reportsSeen')") == "true")
        page.evaluate("ui.hideModal()")
        page.evaluate("localStorage.removeItem('lobbyfence.reportsSeen'); window.view.status = Object.assign(window.view.status || {}, { reports: 1 }); window.view.renderStatus()")
        rn = page.locator(".lf-reports-note")
        check("the page says once that reports are sent, and where to see them or switch them off",
              rn.count() == 1 and "with the personal data taken out" in rn.inner_text() and "Debug…" in rn.inner_text(), rn.all_inner_texts())
        rn.locator(".lf-reports-ok").click()
        check("OK: not said again in this browser", page.locator(".lf-reports-note").count() == 0
              and page.evaluate("localStorage.getItem('lobbyfence.reportsSeen')") == "true")
        page.evaluate("localStorage.removeItem('lobbyfence.reportsSeen'); window.view.status.reports = 0; window.view.renderStatus()")
        check("switched off on the router: nothing to say", page.locator(".lf-reports-note").count() == 0)
        page.evaluate("window.view.status.reports = 1; window.view.renderStatus()")
        page.locator(".lf-reports-note .lf-reports-open").click()
        page.wait_for_function("document.querySelector('#modal .lf-reports') && document.querySelector('#modal .lf-reports').style.display !== 'none'")
        check("Settings… opens the Debug window with them", page.locator(".lf-reports-note").count() == 0)
        page.evaluate("ui.hideModal(); window.__rep = null")

        # ---- 6c. the lists follow the router by themselves
        page.evaluate("window.__live = null")
        page.locator(".lf-search select").last.select_option("all")
        page.locator(".lf-tab", has_text="Allowed").click()
        allowed = lambda: int(page.locator(".lf-tab[data-list=in] .lf-muted").inner_text())
        a0 = allowed()
        def more_servers(*ips):
            page.evaluate("t => { window.__files['/tmp/lobbyfence/game.servers'] += t; }",
                          "".join("%s in 50.11 8.68 DE 1700000400\n" % ip for ip in ips))
        more_servers("45.10.0.7", "45.10.0.8")
        # (nobody clicks, LuCI's own refresh loop is paused: the page's own check every few seconds)
        page.evaluate("window.view.watchdogMs = 300")
        try:
            page.wait_for_function(f"+document.querySelector('.lf-tab[data-list=in] .lf-muted').innerText === {a0 + 2}", timeout=6000)
            ok = True
        except Exception:
            ok = False
        check("the server list updates by itself, also while LuCI's refresh loop is paused", ok, [a0, allowed()])
        page.evaluate("window.view.watchdogMs = 0")
        # one part failing (the map) must not keep the list from updating
        page.evaluate("""() => { const v = window.view, d = v.drawServers;
            v.drawServers = function() { v.drawServers = d; throw new Error('test: map failed'); }; }""")
        more_servers("45.10.0.9")
        page.evaluate("window.__poll()")
        page.wait_for_timeout(300)
        check("...and when drawing the map fails once, the list still updates", allowed() == a0 + 3, [a0, allowed()])
        page.evaluate("window.__poll()")
        page.wait_for_timeout(300)
        check("...and the map is drawn again on the next refresh", page.evaluate("window.__map.sources['lf-servers'].data.features.length") >= a0 + 3,
              page.evaluate("window.__map.sources['lf-servers'].data.features.length"))
        # the Servers file window: new servers show up while it is open (not while some are ticked)
        page.evaluate("window.view.serversFollowMs = 400")
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; window.__builtin = null; }", sfile)
        page.get_by_role("button", name="Servers file…").click()
        page.wait_for_function("document.querySelectorAll('.lf-servers-game').length === 2")
        c0 = page.locator(".lf-servers-game").nth(0).locator(".lf-servers-count").inner_text()
        page.locator(".lf-servers-game").nth(0).locator("summary").click()
        page.locator(".lf-servers-game").nth(0).locator(".lf-servers-pick").nth(0).check()
        page.evaluate("t => { window.__execResult = { code: 0, stdout: t }; }", sfile.replace("game game Test game\n", "game game Test game\n45.10.0.9 50.1 8.7 DE 1700000400\n"))
        page.wait_for_timeout(1200)
        check("Servers file: nothing is redrawn while servers are ticked", page.locator(".lf-servers-game").nth(0).locator(".lf-servers-count").inner_text() == c0
              and page.locator(".lf-servers-pick:checked").count() == 1)
        page.locator(".lf-servers-game").nth(0).locator(".lf-servers-pick").nth(0).uncheck()
        try:
            page.wait_for_function(f"document.querySelector('.lf-servers-game .lf-servers-count').innerText !== {json.dumps(c0)}", timeout=4000)
            ok = True
        except Exception:
            ok = False
        c1 = page.locator(".lf-servers-game").nth(0).locator(".lf-servers-count").inner_text()
        check("Servers file: new servers show up while the window is open", ok and c1 != c0, [c0, c1])
        check("...the game that was open stays open, and the window says it follows", page.locator(".lf-servers-game").nth(0).evaluate("d => d.open")
              and "Updates by itself" in page.locator(".lf-servers-live").inner_text())
        page.locator("#modal").get_by_role("button", name="Close").click()
        page.evaluate("window.view.serversFollowMs = 0; window.__execResult = null")

        if SHOTS:
            SHOTS.mkdir(parents=True, exist_ok=True)
            page.locator(".lf-tab", has_text="Blocked").click()
            page.screenshot(path=str(SHOTS / "midnight.png"))

        # ---- 7. theme switch
        n_styles = page.evaluate("window.__map.styles.length")
        page.locator(".lf-bar select").last.select_option("light")
        page.wait_for_function(f"window.__map.styles.length > {n_styles} && window.__map.layers['lf-servers']")
        check("Light theme: basemap colours untouched",
              page.evaluate("window.__map.style.layers[0].paint['background-color']") == "#f8f8f8")
        check("Light theme: app no longer dark", page.locator(".lf-app.lf-dark").count() == 0)
        check("Light theme: overlay colours swapped",
              "#2563eb" in json.dumps(page.evaluate("window.__map.layers['lf-circle-line'].paint['line-color']")))
        page.locator(".lf-bar select").last.select_option("terminal")
        page.wait_for_function("window.__map.layers['lf-circle-line'] && JSON.stringify(window.__map.layers['lf-circle-line'].paint['line-color']).includes('#e6ffe6')")
        check("Terminal theme: the shapes in its own colour, the home pin still blue",
              "#e6ffe6" in json.dumps(page.evaluate("window.__map.layers['lf-circle-fill'].paint['fill-color']"))
              and page.evaluate("window.__map.getLayer('lf-home') ? window.__map.getLayer('lf-home').layout['icon-image'] : 'lf-pin-3b82f6'") == "lf-pin-3b82f6")
        page.locator(".lf-bar select").last.select_option("light")
        page.wait_for_function("window.__map.layers['lf-circle-line'] && JSON.stringify(window.__map.layers['lf-circle-line'].paint['line-color']).includes('#2563eb')")
        check("theme switch keeps the camera", page.evaluate("window.__map.calls.slice(-1)[0][0]") == "flyTo")
        check("theme remembered", page.evaluate("localStorage.getItem('lobbyfence.theme')") == '"light"')
        if SHOTS:
            page.screenshot(path=str(SHOTS / "light.png"))
        check("no Slate theme any more", page.locator(".lf-bar select option[value=slate]").count() == 0)
        for fx_theme, part in (("galaxy", ".lf-fx-stars"),):
            page.locator(".lf-bar select").last.select_option(fx_theme)
            page.wait_for_timeout(150)
            check(fx_theme + " theme draws its effect", page.locator(".lf-fx " + part).count() > 0)
            check(fx_theme + " effect never catches clicks", page.evaluate("getComputedStyle(document.querySelector('.lf-fx')).pointerEvents") == "none")
            if SHOTS:
                page.screenshot(path=str(SHOTS / (fx_theme + ".png")))
        check("Blood theme is gone", page.locator(".lf-bar select").last.locator("option[value=blood]").count() == 0)
        check("galaxy stars move", "lf-stars-a" in page.evaluate("getComputedStyle(document.querySelector('.lf-fx-far')).animationName"))
        page.locator(".lf-bar select").last.select_option("satellite")
        page.wait_for_function("window.__map.style.layers[0].id === 'satellite'")
        st = page.evaluate("window.__map.style")
        check("Satellite: imagery with borders and place names on top",
              "eox.at" in st["sources"]["satellite"]["tiles"][0] and [l["id"] for l in st["layers"]] == ["satellite", "satellite-hd", "lf-polar-fade", "lf-side-fade"], [l["id"] for l in st["layers"]])
        # beside the panel the map is taller than the world and the room above it showed a dark fallback blue, the photo
        # ending in a hard line under it (a user's recording): the imagery's own sea there, the photo's top fading into it
        sea = page.evaluate("getComputedStyle(document.querySelector('.lf-app')).getPropertyValue('--lf-sea').trim()")
        fade = next(l for l in st["layers"] if l["id"] == "lf-polar-fade")
        strips = st["sources"]["lf-polar"]["data"]["features"]
        lats = [(max(c[1] for c in f["geometry"]["coordinates"][0]), min(c[1] for c in f["geometry"]["coordinates"][0])) for f in strips]
        alphas = [f["properties"]["a"] for f in strips]
        check("Satellite: past the world's edge the imagery's own sea (#15233e), not a dark fallback", sea == "#15233e", sea)
        check("Satellite: the photo's top edge fades into that sea - strips from 84.4 N up to the world's edge, the last one all but solid",
              fade["paint"]["fill-color"] == sea and fade["paint"]["fill-antialias"] is False and len(strips) == 12
              and abs(lats[0][0] - 85.0511) < 0.001 and abs(lats[-1][1] - 84.4) < 0.001
              and all(abs(lats[i][1] - lats[i + 1][0]) < 1e-9 for i in range(11))
              and alphas[0] > 0.98 and alphas[-1] < 0.02 and all(alphas[i] > alphas[i + 1] for i in range(11)), [lats[0], lats[-1], alphas])
        check("Satellite: dark controls", page.locator(".lf-app.lf-dark").count() == 1)
        if SHOTS:
            page.screenshot(path=str(SHOTS / "satellite.png"))

        # ---- 7a. lag simulator panel
        boot(page, cfg, files, services)
        lag = page.locator(".lf-lag")
        page.wait_for_function("document.querySelector('.lf-lag') && document.querySelector('.lf-lag').textContent.includes('Lag simulator')")
        check("lag: off by default, says so", "Off - your connection is not changed" in lag.inner_text())
        lag.get_by_role("button", name="?").click()
        check("lag: ? explains what it can and can't do", lag.get_by_text("What it can do").is_visible() and lag.get_by_text("What it can't do").is_visible()
              and lag.get_by_text("only adds lag", exact=False).is_visible())
        lag.locator(".lf-switch input").check()
        page.wait_for_timeout(100)
        dsel = lag.locator(".lf-lag-lag_direction")
        check("lag: direction choice, both ways by default", dsel.input_value() == "both"
              and dsel.locator("option").all_inner_texts() == ["Both ways", "Download only", "Upload only"]
              and "split half and half" in lag.inner_text().lower())
        dsel.select_option("up")
        page.wait_for_timeout(100)
        check("lag: upload only explained", "your moves and shots reach the server late" in lag.inner_text())
        lag.locator(".lf-lag-lag_delay").fill("60"); lag.locator(".lf-lag-lag_delay").dispatch_event("change")
        lag.locator(".lf-lag-lag_jitter").fill("15"); lag.locator(".lf-lag-lag_jitter").dispatch_event("change")
        lag.locator(".lf-lag-lag_loss").fill("1.5"); lag.locator(".lf-lag-lag_loss").dispatch_event("change")
        page.wait_for_timeout(700)
        saved_lag = page.evaluate("[window.__saved.game.lag, window.__saved.game.lag_delay, window.__saved.game.lag_jitter, window.__saved.game.lag_loss]")
        check("lag: settings saved like everything else", saved_lag == ["1", "60", "15", "1.5"], saved_lag)
        check("lag: direction saved", page.evaluate("window.__saved.game.lag_direction") == "up")
        check("lag: asks for Save & Apply", "Press Save & Apply to start it" in lag.inner_text())
        lag.locator(".lf-lag-lag_delay").fill("99999"); lag.locator(".lf-lag-lag_delay").dispatch_event("change")
        check("lag: impossible values refused", lag.locator(".lf-lag-lag_delay").input_value() == "60")
        # the 5-second refresh must not wipe what is being typed
        box = lag.locator(".lf-lag-lag_delay")
        box.click(); box.fill("12")
        page.evaluate("window.view.refresh()")
        page.wait_for_timeout(300)
        check("refresh keeps what you're typing", box.input_value() == "12" and page.evaluate("document.activeElement.classList.contains('lf-lag-lag_delay')"))
        # ...while the packet counts next to it go on
        page.evaluate("window.view.live = { zones: { game: { packets: 98765, blocked: 43 } } }; window.view.redrawPanel()")
        page.wait_for_timeout(200)
        check("...and the packet counts go on meanwhile", page.locator(".lf-counts").inner_text() == "Game packets: 98,765 · Blocked: 43", page.locator(".lf-counts").inner_text())
        check("...with the box still in use", box.input_value() == "12" and page.evaluate("document.activeElement.classList.contains('lf-lag-lag_delay')"))
        page.evaluate("window.view.live = null")
        bs_box = page.locator(".lf-burst-burst_servers")
        bs_box.click(); bs_box.fill("3")
        page.evaluate("window.view.refresh()")
        page.wait_for_timeout(300)
        check("...also in the server-test box", page.locator(".lf-burst-burst_servers").input_value() == "3")
        page.locator(".lf-burst-burst_servers").fill("0"); page.locator(".lf-burst-burst_servers").dispatch_event("change")
        box.fill("60"); box.dispatch_event("change")
        page.locator(".lf-laghead h4").click()
        page.wait_for_timeout(300)
        check("leaving the box catches up", page.locator(".lf-lag-lag_delay").input_value() == "60")
        cfg_lag = json.loads(json.dumps(cfg)); cfg_lag["game"].update(lag="1", lag_delay="60", lag_jitter="15", lag_loss="1.5", lag_direction="up")
        miss = json.loads(json.dumps(status)); miss.update(tc=False, pkg="apk")
        miss["zones"][0]["lag"] = {"on": True, "dir": "up", "delay": 60, "jitter": 15, "loss": 1.5, "active": False, "error": "notc"}
        boot(page, cfg_lag, dict(files, **{"/tmp/lobbyfence/status.json": json.dumps(miss)}), services)
        page.wait_for_function("document.querySelector('.lf-lag').innerText.includes('tc-full')")
        check("lag: missing packages explained with the install command", "apk add tc-full kmod-netem kmod-ifb kmod-sched-core kmod-sched-ctinfo" in lag.inner_text()
              and "missing" in lag.inner_text())
        act = json.loads(json.dumps(status)); act.update(tc=True)
        act["zones"][0]["lag"] = {"on": True, "dir": "up", "delay": 60, "jitter": 15, "loss": 1.5, "active": True, "error": ""}
        boot(page, cfg_lag, dict(files, **{"/tmp/lobbyfence/status.json": json.dumps(act)}), services)
        page.wait_for_function("document.querySelector('.lf-lag').innerText.includes('Active')")
        check("lag: active state shown (the loss as the page's language writes a per cent)", "Active (upload only): +60 ms ping, ±15 ms jitter, 1.5% loss" in lag.inner_text(), lag.inner_text())
        if SHOTS:
            page.screenshot(path=str(SHOTS / "lag.png"))
        # with lag, burst and the region open the panel is taller than the map: it scrolls
        lag.get_by_role("button", name="?").click()
        page.wait_for_timeout(100)
        sc = page.evaluate("(() => { const p = document.querySelector('.lf-panel'); return [p.scrollHeight, p.clientHeight, getComputedStyle(p).overflowY]; })()")
        check("panel scrolls when its content is taller than the screen", sc[0] > sc[1] and sc[2] == "auto", sc)
        page.evaluate("document.querySelector('.lf-panel').scrollTop = 1e6")
        page.wait_for_timeout(100)
        last = page.evaluate("""(() => { const p = document.querySelector('.lf-panel').getBoundingClientRect(),
            l = document.querySelector('.lf-list').getBoundingClientRect(); return [l.bottom <= p.bottom + 1, l.height]; })()""")
        check("scrolling down reaches the end of the server list", last[0] and last[1] >= 160, last)
        secs = page.evaluate("[...document.querySelectorAll('.lf-panel .lf-sec')].map(s => s.getBoundingClientRect().height)")
        check("no section is squashed", all(h == 0 or h > 30 for h in secs), secs)

        # ---- 7a+. phone-sized screen: nothing sticks out sideways
        page.set_viewport_size({"width": 390, "height": 844})
        boot(page, cfg_lag, files, services)
        page.wait_for_timeout(400)
        wide = page.evaluate("""(() => { const vw = document.documentElement.clientWidth, out = [];
            document.querySelectorAll('.lf-app *').forEach(e => { const r = e.getBoundingClientRect();
                if (r.width && r.right > vw + 1 && !e.closest('.lf-mapwrap')) out.push(e.className || e.tagName); });
            return [document.documentElement.scrollWidth, vw, out.slice(0, 8)]; })()""")
        check("phone width: no sideways overflow", wide[0] <= wide[1] + 1 and not wide[2], wide)
        bar = page.evaluate("""(() => { const w = document.querySelector('.lf-bar').getBoundingClientRect(), rows = {};
            [...document.querySelectorAll('.lf-bar > *')].forEach(e => { const r = e.getBoundingClientRect(); if (r.width) (rows[Math.round(r.top)] = rows[Math.round(r.top)] || []).push([r.left, r.right, r.height]); });
            return { n: Object.keys(rows).length, whole: Object.values(rows).every(a => Math.abs(a[0][0] - w.left) < 1 && Math.abs(a[a.length - 1][1] - w.right) < 1),
                     tall: Object.values(rows).flat().every(a => a[2] >= 40) }; })()""")
        check("phone width: the toolbar in four even rows, edge to edge, buttons a finger's size", bar == {"n": 4, "whole": True, "tall": True}, bar)
        page.evaluate("window.view.setFull(true)")
        page.wait_for_timeout(100)
        fb = page.evaluate("""(() => { const b = document.querySelector('.lf-bar'), r = b.getBoundingClientRect(), f = document.querySelector('.lf-b-full').getBoundingClientRect(),
            m = document.querySelector('.lf-mapwrap').getBoundingClientRect(); return { h: r.height, scrolls: b.scrollWidth > b.clientWidth, first: f.left - r.left, map: m.height / innerHeight }; })()""")
        check("phone, full screen: one row of buttons to swipe, the way out first, the map with the room", fb["h"] < 50 and fb["scrolls"] and fb["first"] < 1 and fb["map"] > 0.4, fb)
        page.evaluate("window.view.toggleViewMenu(true)")
        mn = page.evaluate("""(() => { const e = document.querySelector('.lf-menu'), r = e.getBoundingClientRect(), i = document.elementFromPoint(r.left + 40, r.bottom - 20);
            return r.left >= 0 && r.right <= innerWidth && r.bottom <= innerHeight && e.contains(i); })()""")
        check("phone, full screen: the View menu whole and on top", mn)
        page.evaluate("window.view.toggleViewMenu(false); window.view.setFull(false)")
        if SHOTS:
            page.screenshot(path=str(SHOTS / "phone.png"), full_page=True)
        page.set_viewport_size({"width": 1400, "height": 900})

        # ---- 7a++. the Region rows: every number whole in its box ("-87.6298" lost its
        # last digit to the spin arrows), the longest ones too, on a phone and a wide panel
        cfg_reg = {"globals": {".name": "globals", ".type": "globals", "enabled": "1"},
                   "fortnite": {".name": "fortnite", ".type": "zone", "enabled": "1", "label": "Fortnite", "mode": "enforce",
                                "strict": "1", "device": ["c0:15:1b:aa:bb:02"], "proto": "udp", "game": "fortnite", "platform": "pc",
                                "remote_port": ["9000-9199"], "circle": ["41.8781,-87.6298,1250", "-33.8688,-122.4194,20000"]}}
        boot(page, cfg_reg)
        def region_fit():
            return page.evaluate("""() => [ ...document.querySelectorAll('.lf-crow .lf-input') ].map((i) => {
                const cs = getComputedStyle(i), c = document.createElement('canvas').getContext('2d'), r = i.getBoundingClientRect();
                c.font = cs.fontStyle + ' ' + cs.fontWeight + ' ' + cs.fontSize + ' ' + cs.fontFamily;
                const box = r.width - parseFloat(cs.borderLeftWidth) - parseFloat(cs.borderRightWidth) - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight);
                return { v: i.value, need: Math.ceil(c.measureText(i.value).width), box: Math.floor(box), arrows: cs.appearance !== 'textfield',
                         inside: r.right <= i.closest('.lf-crow').getBoundingClientRect().right + 0.5 }; })""")
        for vw in (1400, 2100, 390):
            page.set_viewport_size({"width": vw, "height": 900})
            page.wait_for_timeout(200)
            rf = region_fit()
            check("coordinate labels appear only on phones at %d px" % vw,
                  page.locator(".lf-coord > span:visible").count() == (4 if vw <= 700 else 0))
            if vw == 390:
                check("phones have larger touch targets for circle editing",
                      page.locator(".lf-crow input").evaluate_all("inputs => inputs.every(i => i.getBoundingClientRect().height >= 40)"))
            check("Region rows at %d px: each latitude, longitude and radius shown whole (no spin arrows over them)" % vw,
                  len(rf) == 6 and all(x["need"] <= x["box"] and not x["arrows"] and x["inside"] for x in rf)
                  and [x["v"] for x in rf] == ["41.8781", "-87.6298", "1250", "-33.8688", "-122.4194", "20000"], rf)
        if SHOTS:
            page.locator(".lf-circles").screenshot(path=str(SHOTS / "region-rows.png"))
        page.set_viewport_size({"width": 1400, "height": 900})

        # ---- 7b. nothing learned: diagnostics + stopped service
        quiet = json.loads(json.dumps(status))
        quiet["zones"][0].update(packets=0, blocked=0, devices=[], macs=1)
        files2 = dict(files, **{"/tmp/lobbyfence/status.json": json.dumps(quiet)})
        boot(page, cfg, files2, services)
        page.wait_for_function("document.querySelector('.lf-panel').innerText.includes('No game traffic')")
        check("no traffic since the last start, but servers learned before: no alarm about the device or the ports",
              panel.get_by_text("No game traffic since the last start or change", exact=False).is_visible() and panel.get_by_text("the ports are wrong", exact=False).count() == 0,
              page.locator(".lf-panel").inner_text()[:600])
        files2["/tmp/lobbyfence/game.servers"] = ""
        boot(page, cfg, files2, services)
        page.wait_for_function("document.querySelector('.lf-panel').innerText.includes('No game traffic')")
        check("diagnostic: no game traffic yet", panel.get_by_text("No game traffic from this device yet", exact=False).is_visible())
        check("diagnostic: device not seen", panel.get_by_text("Device not seen on the network", exact=False).is_visible())
        off = json.loads(json.dumps(status)); off.update(offload=True, conntrack=False)
        boot(page, cfg, dict(files, **{"/tmp/lobbyfence/status.json": json.dumps(off)}), services)
        page.wait_for_function("document.querySelector('.lf-panel').innerText.includes('Flow offloading is on')")
        check("flow offloading warning", panel.get_by_text("Turn it off under Network", exact=False).is_visible())
        off.update(hnat=True)
        boot(page, cfg, dict(files, **{"/tmp/lobbyfence/status.json": json.dumps(off)}), services)
        page.wait_for_function("document.querySelector('.lf-panel').innerText.includes('hardware acceleration is on')")
        check("GL.iNet's hardware acceleration, where the game can't be kept out of it: said so, not as OpenWrt's flow offloading",
              panel.get_by_text("keep the game's connections out of it on this firmware", exact=False).first.is_visible() and "Flow offloading" not in page.locator(".lf-panel").inner_text())
        boot(page, cfg, files, services)
        page.wait_for_timeout(300)
        check("no offload warning normally", "Flow offloading" not in page.locator(".lf-panel").inner_text())
        boot(page, cfg, files2, {})
        page.wait_for_function("document.querySelector('.lf-panel').innerText.includes('Not running')")
        page.get_by_role("button", name="Start LobbyFence").click()
        page.wait_for_timeout(100)
        check("Start button restarts the service", page.evaluate("window.__execs.slice(-1)[0]") == ["/etc/init.d/lobbyfence", "restart"])

        # ---- 8. monitor mode wording
        cfg["game"]["mode"] = "monitor"
        boot(page, cfg, files, services)
        page.wait_for_function("document.querySelector('.lf-tabs').innerText.includes('Would block')")
        page.locator(".lf-tab", has_text="Would block").click()
        check("monitor mode explains the list", page.get_by_text("Monitor mode: these servers are still reachable").is_visible())

        # ---- 8b. delete zones from the map
        two = dict(cfg)
        two["second"] = {".name": "second", ".type": "zone", "label": "Second", "enabled": "1", "device": ["10.0.0.5"]}
        boot(page, two, files, services)
        page.evaluate("() => { window.view.handleSaveApply = function(ev, mode) { window.__applied = mode; return this.handleSave(); }; }")
        page.get_by_role("button", name="Delete zone").click()
        check("delete asks first", page.locator("#modal").get_by_text('Delete "Game"?', exact=False).is_visible())
        page.locator("#modal").get_by_role("button", name="Cancel").click()
        check("cancel keeps the zone", page.evaluate("!!uciState.game"))
        page.get_by_role("button", name="Delete zone").click()
        page.locator("#modal").get_by_role("button", name="Delete zone").click()
        check("zone deleted and applied", page.evaluate("!uciState.game && window.__applied === '0' && !window.__saved.game"))
        check("map switches to the next zone", page.locator(".lf-bar select").first.input_value() == "second")
        page.get_by_role("button", name="Delete zone").click()
        page.locator("#modal").get_by_role("button", name="Delete zone").click()
        check("deleting the last zone shows the welcome card", page.get_by_text("Welcome to LobbyFence").is_visible()
              and not page.get_by_role("button", name="Delete zone").is_visible())
        # a VPN on the router is fine (the game's traffic is checked before the tunnel); an app on the game device hides it
        wtext = page.locator(".lf-welcome").inner_text()
        check("welcome card: a VPN on the router works, a VPN app on the game device hides the game",
              "Works with a VPN on the router" in page.locator(".lf-welcome .lf-wyes").inner_text()
              and "VPN app on the game device itself" in page.locator(".lf-welcome .lf-wno").inner_text()
              and "won't filter while one is on" not in wtext, wtext[-600:])

        # ---- 9. no WebGL2
        boot(page, fresh, fail_gl=True)
        page.wait_for_function("document.body.innerText.includes('WebGL2')", timeout=5000)
        check("WebGL2 failure explained", True)
        check("panel still works without a map", page.locator(".lf-panel").get_by_text("API not used yet").is_visible())

        # ---- 10. hostile text from the router (labels, error messages, a device's address,
        # a country code from the network) is shown as text - nothing in it runs
        pay = '<img src=x onerror="window.__pwned=(window.__pwned||[]).concat(\'%s\')">'
        hcfg = {"globals": {".name": "globals", ".type": "globals", "enabled": "1", "home": "40.7,-74.0", "home_label": pay % "home_label"},
                "game": {".name": "game", ".type": "zone", "label": pay % "label", "enabled": "1", "mode": "enforce", "device": ["192.168.1.23"],
                         "circle": ["50.1,8.6,800"], "country": [pay % "country"]}}
        hst = {"version": "1.0.0", "enabled": True, "active": True, "updated": 1, "interval": 20,
               "geo": {"last_ok": 1, "pending": 0, "error": pay % "geo_error"},
               "problems": {"crashes": 2, "crash_time": 9999999999, "error": pay % "problem_error", "error_time": 9999999999},
               "zones": [{"id": "game", "label": pay % "status_label", "enabled": True, "mode": "enforce", "strict": True, "region": True,
                          "servers": 2, "inside": 1, "outside": 1, "pending": 0, "unlocatable": 0, "packets": 10, "blocked": 1,
                          "devices": [pay % "devices"], "macs": 0, "allow": [pay % "allow"], "block": [], "rev": 1,
                          "lag": {"on": True, "dir": "both", "delay": 50, "jitter": 0, "loss": 0, "active": False, "error": pay % "lag_error"}}]}
        hsrv = "45.10.0.1 in 50.11 8.68 DE 1700000000\n80.20.0.1 out 40.71 -74.0 <b>X 1700000100\n"
        boot(page, hcfg, {"/tmp/lobbyfence/game.servers": hsrv, "/tmp/lobbyfence/status.json": json.dumps(hst)}, services,
             hints={"aa:bb:cc:dd:ee:ff": {"name": pay % "hint", "ipaddrs": ["192.168.1.23"]}})
        page.wait_for_timeout(1500)
        page.evaluate("window.view.range = 'all'; window.view.renderServers(); window.view.renderStatus()")
        page.evaluate("window.view.openDebug()")
        page.wait_for_timeout(1200)
        shown = page.locator("body").inner_text()
        check("hostile text from the router is shown as text, nothing in it runs",
              not page.evaluate("window.__pwned || []") and shown.count("onerror") >= 3, [page.evaluate("window.__pwned || []"), shown.count("onerror")])
        # the page's own drop-down lists and the New zone device list too: a zone's
        # label and a device's name (it comes from the device itself, over DHCP)
        page.evaluate("ui.hideModal()")
        page.locator(".lf-bar select").first.click()
        page.wait_for_timeout(300)
        zl = page.evaluate("[...document.querySelectorAll('.lf-pagelist .lf-pl-opt')].map(e => e.textContent).join('|')")
        page.keyboard.press("Escape")
        page.evaluate("n => { window.__hints = [{ mac: 'aa:bb:cc:dd:ee:ff', name: n, ip: '192.168.1.23' }]; }", pay % "device_name")
        page.get_by_role("button", name="New zone…").click()
        page.wait_for_function("document.querySelectorAll('#modal select').length > 2 && document.querySelectorAll('#modal select')[2].options.length > 1")
        dl = page.evaluate("[...document.querySelectorAll('#modal select')[2].options].map(o => o.textContent).join('|')")
        imgs = page.evaluate("document.querySelectorAll('select img, .lf-pagelist img, #modal img').length")
        page.evaluate("ui.hideModal()")
        page.wait_for_timeout(300)
        check("hostile zone label and device name in the drop-down lists are text too",
              not page.evaluate("window.__pwned || []") and "onerror" in zl and "onerror" in dl
              and imgs == 0,
              [page.evaluate("window.__pwned || []"), zl[:80], dl[:80]])

        # ---- the panel with real scrollbars: this test's browser hides them,
        # but a Mac with a mouse, Windows and Linux desktops show them, and
        # one takes ~10 px off the panel. The server-test setting stays on one
        # line and the status buttons in one row, framed and borderless,
        # whether the panel scrolls or not.
        sb_browser = p.chromium.launch(ignore_default_args=["--hide-scrollbars"])
        sp = sb_browser.new_page(viewport={"width": 1400, "height": 640})
        sp.on("pageerror", lambda e: errors.append(str(e)))
        sp.route("http://router.test/", lambda r: r.fulfill(content_type="text/html", body=HARNESS))
        sp.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl.mjs",
                 lambda r: r.fulfill(content_type="text/javascript", body=FAKE_MAPLIBRE, headers={"Access-Control-Allow-Origin": "*"}))
        sp.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl.css",
                 lambda r: r.fulfill(content_type="text/css", body="", headers={"Access-Control-Allow-Origin": "*"}))
        sp.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl-worker.mjs",
                 lambda r: r.fulfill(content_type="text/javascript", body="", headers={"Access-Control-Allow-Origin": "*"}))
        sp.route("https://tiles.openfreemap.org/styles/positron",
                 lambda r: r.fulfill(content_type="application/json", body=json.dumps(FAKE_STYLE), headers={"Access-Control-Allow-Origin": "*"}))
        sp.route("https://api.github.com/repos/Femto-Gurifisu/Lobbyfence/releases/latest",
                 lambda r: r.fulfill(content_type="application/json", body='{"tag_name": "v1.1.0"}', headers={"Access-Control-Allow-Origin": "*"}))
        sb_cfg = {"globals": {".name": "globals", ".type": "globals", "enabled": "1"},
                  "game": {".name": "game", ".type": "zone", "label": "Game", "enabled": "1", "mode": "enforce", "circle": ["50.1109,8.6821,800"]}}
        sb_status = {"version": "1.0.0", "enabled": True, "active": True, "updated": 1, "interval": 60,
                     "geo": {"last_ok": 0, "pending": 1, "error": "no answer - check the router's internet connection"},
                     "zones": [{"id": "game", "label": "Game", "enabled": True, "mode": "enforce", "strict": False, "region": True,
                                "servers": 4, "inside": 1, "outside": 2, "pending": 1, "unlocatable": 0, "packets": 12345, "blocked": 67,
                                "devices": ["192.168.1.23", "fd00::23"], "macs": 1}]}
        sb_servers = ("45.10.0.1 in 50.11 8.68 DE 1700000000\n80.20.0.1 out 40.71 -74.0 US 1700000100\n"
                      "99.1.1.1 out 35.68 139.7 JP 1700000200\n9.9.9.9 pending - - -- 1700000300\n")
        boot(sp, sb_cfg, {"/tmp/lobbyfence/game.servers": sb_servers, "/tmp/lobbyfence/status.json": json.dumps(sb_status)},
             {"lobbyfence": {"instances": {"instance1": {"running": True}}}})
        sp.wait_for_function("document.querySelector('.lf-burst-burst_open') && document.querySelector('.lf-panel').innerText.includes('Servers file')")
        layout = """() => { const p = document.querySelector('.lf-panel'), r = e => e.getBoundingClientRect();
            const bs = document.querySelector('.lf-burst-burst_servers'), bo = document.querySelector('.lf-burst-burst_open');
            const btns = [...p.querySelectorAll('button')].filter(b => /^(Test API|Learn now|Debug…|Servers file…)$/.test(b.textContent.trim()));
            const st = getComputedStyle(p);
            return { scrolls: p.scrollHeight > p.clientHeight,
                     bar: p.offsetWidth - p.clientWidth - parseFloat(st.borderLeftWidth) - parseFloat(st.borderRightWidth),
                     oneLine: Math.abs(r(bs).top - r(bo).top) < 3, buttons: btns.length,
                     buttonRows: new Set(btns.map(b => Math.round(r(b).top))).size }; }"""
        seen_bar = False
        for borderless in (False, True):
            sp.evaluate("on => window.view.setBorderless(on)", borderless)
            for height in (640, 1400):
                sp.set_viewport_size({"width": 1400, "height": height})
                sp.wait_for_timeout(300)
                m = sp.evaluate(layout)
                seen_bar = seen_bar or (m["scrolls"] and m["bar"] >= 8)
                check("real scrollbars, %s, window %d px high: server-test setting on one line, status buttons in one row"
                      % ("borderless" if borderless else "framed", height),
                      m["oneLine"] and m["buttons"] == 4 and m["buttonRows"] == 1, m)
        check("real scrollbars: the panel did scroll with a scrollbar taking room", seen_bar)
        # sharp text over the map: Windows' browsers sharpen it with the pixels' three colours, but only on a layer known to
        # have one solid background throughout - the panel's halves, the View menu, a server's window and the hint while
        # drawing are one each, their shadows apart (in the panel, with its shadow and round corners, it was softer than
        # in the toolbar)
        solid = """(names) => { window.view.viewMenu.style.display = 'block';
            const box = document.createElement('div'); box.className = 'maplibregl-popup'; box.innerHTML = '<div class="maplibregl-popup-content"><div>x</div></div>';
            const hint = document.createElement('div'); hint.className = 'lf-prompt'; hint.innerHTML = '<span>x</span>';
            document.querySelector('.lf-mapwrap').append(box, hint);
            const out = names.map((n) => { const e = document.querySelector(n), c = getComputedStyle(e), a = getComputedStyle(e, '::after');
                return [n, c.transform !== 'none', /^rgb\\(/.test(c.backgroundColor), c.boxShadow, a.boxShadow !== 'none' && a.zIndex === '-1', c.willChange]; });
            out.push(getComputedStyle(box).willChange); box.remove(); hint.remove(); window.view.viewMenu.style.display = 'none'; return out; }"""
        want = [".lf-panel .lf-pinfo", ".lf-panel .lf-pservers", ".lf-menu", ".maplibregl-popup-content", ".lf-prompt"]
        got = sp.evaluate(solid, want)
        check("sharp text: the panel's halves, the View menu, a server's window and the drawing hint on layers with one solid background",
              got[-1] == "auto" and [g[:4] + [g[5]] for g in got[:-1]] == [[n, True, True, "none", "auto"] for n in want] and all(g[4] for g in got[2:-1]), got)
        # Retro arcade on the globe: the drone orbits the world (placed by the page, no side-to-side
        # animation), and it is out of sight - and out of reach - while it is behind the globe
        sp.evaluate("window.__random = Math.random; Math.random = () => .4; window.view.applyTheme('arcade'); window.view.setGlobe(true)")
        sp.wait_for_timeout(400)
        sp.evaluate("Math.random = window.__random")
        o = sp.evaluate("""() => { const d = document.querySelector('.lf-fx-ar-drone'), seen = new Set(), pos = new Set();
            return new Promise(res => { let n = 0; const t = setInterval(() => {
                seen.add(d.classList.contains('lf-behind')); pos.add(d.style.transform);
                if (++n === 85) { clearInterval(t); res({ orbit: d.classList.contains('lf-orbit'), anim: d.getAnimations().length,
                    behind: [...seen], moves: pos.size, pe: getComputedStyle(d).pointerEvents }); } }, 200); }); }""")
        check("Retro arcade on the globe: the drone orbits the world, in front and then behind it",
              o["orbit"] and o["anim"] == 0 and sorted(o["behind"]) == [False, True] and o["moves"] > 40, o)
        sp.evaluate("window.view.setGlobe(false)")
        sp.wait_for_timeout(300)
        f = sp.evaluate("(() => { const d = document.querySelector('.lf-fx-ar-drone'); return { orbit: d.classList.contains('lf-orbit'), anim: d.getAnimations().length, t: d.style.transform }; })()")
        check("...back on the flat map: side to side again", not f["orbit"] and f["anim"] == 1 and f["t"] == "", f)
        sb_browser.close()

        browser.close()

    real_errors = [e for e in errors if "no webgl2" not in e and "test: map failed" not in e]
    check("no JavaScript errors", not real_errors, real_errors)
    failed = [r for r in results if not r[1]]
    print("ALL BROWSER TESTS PASSED" if not failed else f"{len(failed)} FAILED")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
