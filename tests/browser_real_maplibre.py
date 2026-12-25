"""The map page against the REAL MapLibre GL JS build (WebGL via SwiftShader).

browser_map_test.py uses a small MapLibre stand-in so it runs anywhere; this
test loads the actual library files, so drawing (shapes, server dots, the home
pin), themes, the globe and the View menu are checked on the real renderer.
    usage: python3 browser_real_maplibre.py <maplibre-dist-dir> [screenshot-dir] [positron style.json]
    (the dist directory of a maplibre-gl release, e.g. from its GitHub dist.zip)
"""
import json
import math
import os
import pathlib
import sys

sys.argv, ARGS = sys.argv[:1] + sys.argv[2:3], sys.argv[1:]
import browser_map_test as T  # noqa: E402  (harness, LuCI stand-ins, boot())
from playwright.sync_api import sync_playwright  # noqa: E402

DIST = pathlib.Path(ARGS[0])
# optional: the OpenFreeMap positron style.json (github.com/hyperknot/openfreemap-styles)
POSITRON = pathlib.Path(ARGS[2]) if len(ARGS) > 2 else None
SHOTS = pathlib.Path(ARGS[1]) if len(ARGS) > 1 else None
check = T.check

STYLE = {"version": 8, "sources": {}, "layers": [{"id": "background", "type": "background", "paint": {"background-color": "#ddd"}}]}

# the satellite imagery: a stand-in all in the lightest blue the real imagery's Arctic fill gets (#1a2a4a, north of
# Canada) - the worst case where the photo's top edge meets the sea past it
SAT_TILE = (0x1a, 0x2a, 0x4a)


def solid_png(rgb):
    import io
    from PIL import Image
    b = io.BytesIO()
    Image.new("RGB", (256, 256), rgb).save(b, "PNG")
    return b.getvalue()


def satellite_seam(page):
    """Satellite on a map taller than the world: the rows from the room above the world down through the photo's top
    edge, each averaged across the part in view (clear of the zoom buttons and the panel)."""
    import io
    from PIL import Image
    g = page.evaluate("""(() => { const m = window.view.map, c = m.getCanvas().getBoundingClientRect(),
        n = parseInt(getComputedStyle(document.querySelector('.lf-app')).getPropertyValue('--lf-sea').trim().slice(1), 16);
        return { left: c.left, top: c.top, w: c.width, h: c.height, pad: m.getPadding().right || 0,
                 edge: m.project([0, 85.0511]).y, fade: m.project([0, 84.4]).y, sea: [n >> 16, (n >> 8) & 255, n & 255] }; })()""")
    im = Image.open(io.BytesIO(page.screenshot(clip={"x": g["left"], "y": g["top"], "width": g["w"], "height": g["h"]}))).convert("RGB")
    px = im.load()
    xs = range(80, int(g["w"] - g["pad"]) - 20, 7)
    row = lambda y: [round(sum(px[x, y][k] for x in xs) / len(xs)) for k in range(3)]
    far = lambda a, b: max(abs(p - q) for p, q in zip(a, b))
    edge, fade = int(round(g["edge"])), int(round(g["fade"]))
    rows = [row(y) for y in range(max(0, edge - 8), min(im.size[1], fade + 8))]
    return {"room": edge, "fade_px": fade - edge, "sea": g["sea"], "band": row(max(0, edge // 2)), "edge": row(edge + 1),
            "photo": row(fade + 4), "step": max(far(rows[i], rows[i + 1]) for i in range(len(rows) - 1)),
            "band_off": far(row(max(0, edge // 2)), g["sea"]), "edge_off": far(row(edge + 1), g["sea"]), "photo_off": far(row(fade + 4), SAT_TILE)}


def serve_dist(route):
    name = route.request.url.split("/dist/")[1].split("?")[0]
    f = DIST / name
    if not f.exists():
        return route.fulfill(status=404, body="")
    ctype = "text/css" if name.endswith(".css") else "text/javascript"
    route.fulfill(content_type=ctype, body=f.read_bytes(), headers={"Access-Control-Allow-Origin": "*"})


def globe_edge_gaps(page, lngs):
    """The globe turned to each longitude, small, and its outline measured row by row against the circle it should
    be: the most any row falls short of it (pixels - 0 when whole), and the map's padding on the panel's side."""
    import io
    from PIL import Image
    worst, where, shot = 0, None, None
    pad = page.evaluate("window.view.map.getPadding().right || 0")
    # (the map itself: the page's own layers - shapes, servers, the pin - hidden meanwhile, their edges aren't the globe's)
    hidden = page.evaluate("""(() => { const m = window.view.map, ids = m.getStyle().layers.map(l => l.id)
            .filter(id => id.startsWith('lf-') && m.getLayoutProperty(id, 'visibility') !== 'none');
        ids.forEach(id => m.setLayoutProperty(id, 'visibility', 'none')); return ids; })()""")
    for lng in lngs:
        page.evaluate("lng => window.view.map.jumpTo({ center: [lng, 5], zoom: 1.2, bearing: 0, pitch: 0 })", lng)
        page.wait_for_function("window.view.map.loaded() && window.view.map.areTilesLoaded()", timeout=15000)
        page.wait_for_timeout(250)
        g = page.evaluate("""(() => { const m = window.view.map, c = m.getCanvas().getBoundingClientRect(), p = m.project(m.getCenter()),
            n = parseInt(getComputedStyle(document.querySelector('.lf-app')).getPropertyValue('--lf-space').trim().slice(1), 16);
            return { left: c.left, top: c.top, w: c.width, h: c.height, x: p.x, y: p.y, space: [n >> 16, (n >> 8) & 255, n & 255] }; })()""")
        im = Image.open(io.BytesIO(page.screenshot(clip={"x": g["left"], "y": g["top"], "width": g["w"], "height": g["h"]}))).convert("RGB")
        px, W, H = im.load(), im.size[0], im.size[1]
        globe = lambda x, y: sum(abs(a - b) for a, b in zip(px[x, y], g["space"])) > 18
        cx = int(round(g["x"]))
        col = [y for y in range(H) if globe(cx, y)]
        if not col:
            worst, where = 999, (lng, "no globe")
            break
        top, bot = col[0], col[-1]
        r, cy = (bot - top) / 2.0, (bot + top) / 2.0
        lo, hi = max(0, int(cx - r - 30)), min(W - 1, int(cx + r + 30))
        for y in range(int(cy - 0.85 * r), int(cy + 0.85 * r), 3):
            half = math.sqrt(r * r - (y - cy) ** 2)
            xs = [x for x in range(lo, hi + 1) if globe(x, y)]
            if not xs:
                worst, where = 999, (lng, "row %d empty" % y)
                break
            short = max(xs[0] - (cx - half), (cx + half) - xs[-1])   # (the edge left of / right of where it should be)
            if short > worst:
                worst, where, shot = short, (lng, y, xs[0], xs[-1], round(cx - half), round(cx + half)), im
    page.evaluate("ids => ids.forEach(id => window.view.map.setLayoutProperty(id, 'visibility', 'visible'))", hidden)
    if SHOTS and shot:
        shot.save(str(SHOTS / "real-globe-edge.png"))   # (where it fell shortest)
    return {"worst": round(worst, 1), "at": where, "pad": pad}


def hav_deg(la1, lo1, la2, lo2):
    """great-circle distance in degrees"""
    p1, p2, dla, dlo = map(math.radians, (la1, la2, la2 - la1, lo2 - lo1))
    a = math.sin(dla / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dlo / 2) ** 2
    return math.degrees(2 * math.atan2(math.sqrt(min(1, a)), math.sqrt(max(0, 1 - a))))


def cover_km(c):
    """the radius that takes in the whole map (map.js circleCoverKm)"""
    merc = lambda la: math.log(math.tan(math.pi / 4 + math.radians(max(-85.05, min(85.05, la))) / 2))
    la = max(-85.05, min(85.05, c["lat"]))
    return math.ceil(math.hypot(math.pi, abs(merc(la)) + merc(90)) * 6371.0088 * math.cos(math.radians(la)))


def circle_as_router(page, c, views, extra=()):
    """One circle on the map, checked pixel by pixel against the router's rule (round on the flat map): the map
    drawn with the circle against the map drawn without it, at points on a grid clear of its edge, for each view
    (projection, centre lng, centre lat, zoom). On the globe the points go right up to the poles (a pole inside: its
    cap filled). `extra`: more (lng, lat) points, where the circle's fill must show and its outline must not (no
    line drawn from the circle straight up the map). Returns the points that came out wrong, and how many there were."""
    import io
    from PIL import Image
    # the router's rule (lobbyfence.awk in_circle): round on the flat map, the radius east-west at the middle
    merc = lambda la: math.log(math.tan(math.pi / 4 + math.radians(max(-85.05, min(85.05, la))) / 2))
    cla = max(-85.05, min(85.05, c["lat"]))
    cy, cr = merc(cla), c["r"] / 6371.0088 / math.cos(math.radians(cla))

    def reach(lat, lng):
        dx = math.radians((lng - c["lon"] + 540) % 360 - 180)
        return math.hypot(dx, merc(lat) - cy) / cr
    keep = page.evaluate("""(() => { const v = window.view, m = v.map, ids = m.getStyle().layers.map(l => l.id)
            .filter(id => id.startsWith('lf-') && id !== 'lf-circle-fill' && id !== 'lf-circle-line' && m.getLayoutProperty(id, 'visibility') !== 'none');
        ids.forEach(id => m.setLayoutProperty(id, 'visibility', 'none'));
        const ce = m.getCenter();
        return { ids, circles: v.circles[v.zone], polygons: v.polygons[v.zone], globe: v.globe, fit: v.fitWorld,
                 cam: { center: [ce.lng, ce.lat], zoom: m.getZoom(), bearing: m.getBearing(), pitch: m.getPitch() } }; })()""")
    space = page.evaluate("""(() => { const n = parseInt(getComputedStyle(document.querySelector('.lf-app')).getPropertyValue('--lf-space').trim().slice(1), 16);
        return [n >> 16, (n >> 8) & 255, n & 255]; })()""")
    wrong, n = [], 0
    for proj, lng, lat, zoom in views:
        page.evaluate("g => { window.view.fitWorld = false; window.view.setGlobe(g); }", proj == "globe")
        page.wait_for_timeout(300)
        # (the globe's size goes with the latitude in view, like the flat map's scale there: kept about the same)
        z = zoom + (math.log2(max(0.25, math.cos(math.radians(lat)))) if proj == "globe" else 0)
        page.evaluate("v => window.view.map.jumpTo({ center: [v[0], v[1]], zoom: v[2], bearing: 0, pitch: 0 })", [lng, lat, z])
        shots = []
        for on in (False, True):
            page.evaluate("""([c, on]) => { const v = window.view; v.circles[v.zone] = on ? [c] : []; v.polygons[v.zone] = []; v.selected = null;
                v.markers.forEach(m => m.remove()); v.markers = []; v.updateRegionSource(); }""", [c, on])
            page.wait_for_timeout(200)
            page.wait_for_function("window.view.map.loaded() && window.view.map.areTilesLoaded()", timeout=15000)
            page.wait_for_timeout(500)
            g = page.evaluate("""(() => { const m = window.view.map, r = m.getCanvas().getBoundingClientRect(), ce = m.getCenter();
                /* (what lies over the map: its buttons, credits, the panel's tab) */
                const over = [...document.querySelectorAll('.maplibregl-ctrl, .lf-ptab')].map(e => e.getBoundingClientRect())
                    .map(b => [b.left - r.left - 4, b.top - r.top - 4, b.right - r.left + 4, b.bottom - r.top + 4]);
                return { left: r.left, top: r.top, w: r.width, h: r.height, pad: m.getPadding().right || 0, lng: ce.lng, lat: ce.lat, over }; })()""")
            shots.append(Image.open(io.BytesIO(page.screenshot(clip={"x": g["left"], "y": g["top"], "width": g["w"], "height": g["h"]}))).convert("RGB"))
        top = 88 if proj == "globe" else 80
        grid = [(x, y, False) for y in range(-top, top + 1, 4) for x in range(-178, 180, 8)] + [(x, y, True) for x, y in extra]
        pts = page.evaluate("ps => ps.map(p => { const q = window.view.map.project([p[0], p[1]]); return [q.x, q.y]; })", grid)
        a, b = shots[0].load(), shots[1].load()
        W, H = g["w"] - g["pad"], g["h"]

        def off_globe(px, py):   # (space within 12 px: round the back, or squeezed at the globe's edge)
            return any(max(abs(u - v) for u, v in zip(a[qx, qy], space)) < 4
                       for qx in range(max(0, int(px) - 12), min(int(W), int(px) + 13), 4)
                       for qy in range(max(0, int(py) - 12), min(int(H), int(py) + 13), 4))
        for (x, y, must), (px, py) in zip(grid, pts):
            d = reach(y, x)
            if abs(d - 1) < 0.06 or not (6 <= px < W - 6 and 6 <= py < H - 6):
                continue
            if any(o[0] <= px <= o[2] and o[1] <= py <= o[3] for o in g["over"]):
                continue
            if proj == "globe" and (hav_deg(g["lat"], g["lng"], y, x) > 80 or off_globe(px, py)):
                continue
            n += 1
            diff = sum(abs(p - q) for p, q in zip(a[int(px), int(py)], b[int(px), int(py)]))
            shown = diff > 10
            if shown != (d <= 1) or (must and diff > 90):
                wrong.append((proj, x, y, round(d, 2), diff))
    page.evaluate("""k => { const v = window.view, m = v.map; k.ids.forEach(id => m.setLayoutProperty(id, 'visibility', 'visible'));
        v.circles[v.zone] = k.circles; v.polygons[v.zone] = k.polygons; v.setGlobe(k.globe); v.drawRegions(); }""", keep)
    page.wait_for_timeout(400)
    page.evaluate("k => { window.view.map.jumpTo(k.cam); window.view.fitWorld = k.fit; }", keep)
    page.wait_for_timeout(500)
    return wrong, n


def main():
    with sync_playwright() as p:
        browser = p.chromium.launch(args=["--use-gl=angle", "--use-angle=swiftshader", "--enable-unsafe-swiftshader", "--ignore-gpu-blocklist"])
        page = browser.new_page(viewport={"width": 1400, "height": 900})
        errs = []
        page.on("pageerror", lambda e: errs.append(str(e)))
        page.on("console", lambda m: m.type == "error" and "Failed to load resource" not in m.text and errs.append(m.text))
        page.route("http://router.test/", lambda r: r.fulfill(content_type="text/html", body=T.HARNESS))
        page.route("https://unpkg.com/maplibre-gl@*/dist/*", serve_dist)
        page.route("https://tiles.openfreemap.org/styles/positron",
                   lambda r: r.fulfill(content_type="application/json", body=json.dumps(STYLE), headers={"Access-Control-Allow-Origin": "*"}))
        sat_png = solid_png(SAT_TILE)
        page.route("https://tiles.maps.eox.at/**", lambda r: r.fulfill(content_type="image/png", body=sat_png, headers={"Access-Control-Allow-Origin": "*"}))
        page.route("https://server.arcgisonline.com/**", lambda r: r.abort())
        page.route("https://tile.openstreetmap.org/**", lambda r: r.abort())
        page.route("https://api.github.com/repos/Femto-Gurifisu/Lobbyfence/releases/latest", lambda r: r.fulfill(content_type="application/json", body='{"tag_name": "v1.1.0"}', headers={"Access-Control-Allow-Origin": "*"}))   # (the page asks GitHub for the newest version)

        cfg = {"globals": {".name": "globals", ".type": "globals", "enabled": "1", "home": "40.75060,-73.99710", "home_label": "10001, Manhattan"},
               "game": {".name": "game", ".type": "zone", "label": "Game", "enabled": "1", "mode": "enforce", "device": ["192.168.1.23"],
                        "circle": ["50.1109,8.6821,800"], "polygon": ["30.0000,-100.0000;30.0000,-80.0000;45.0000,-80.0000;45.0000,-100.0000"]}}
        servers = "45.10.0.1 in 50.11 8.68 DE 1700000000\n80.20.0.1 out 40.71 -74.0 US 1700000100\n"
        status = {"version": "1.0.0", "enabled": True, "active": True, "updated": 1, "interval": 20, "tc": True,
                  "geo": {"last_ok": 1, "pending": 0, "error": ""},
                  "zones": [{"id": "game", "label": "Game", "enabled": True, "mode": "enforce", "strict": True, "region": True,
                             "servers": 2, "inside": 1, "outside": 1, "pending": 0, "unlocatable": 0, "packets": 10, "blocked": 1,
                             "devices": ["192.168.1.23"], "macs": 0, "allow": [], "block": []}]}
        files = {"/tmp/lobbyfence/game.servers": servers, "/tmp/lobbyfence/status.json": json.dumps(status)}
        services = {"lobbyfence": {"instances": {"i": {"running": True}}}}
        T.boot(page, cfg, files, services, fail_gl=True, storage={"lobbyfence.range": json.dumps("all")})  # (fail_gl only skips the stand-in wait)
        page.evaluate("window.view.range = 'all'; window.view.renderServers && window.view.renderServers()")
        try:
            page.wait_for_function("window.view && window.view.map && window.view.styleReady", timeout=30000)
            ok = True
        except Exception:
            ok = False
        check("real MapLibre: map and style load (WebGL)", ok, errs[:3])
        if not ok:
            browser.close()
            return
        page.wait_for_function("window.view.map.getLayer('lf-home')", timeout=10000)
        page.evaluate("window.view.drawServers()")
        page.wait_for_timeout(1500)
        layers = page.evaluate("['lf-circle-fill','lf-servers','lf-home'].map(id => !!window.view.map.getLayer(id))")
        check("real MapLibre: shape, server and home layers exist", all(layers), layers)
        pin = page.evaluate("""(() => { const m = window.view.map, img = m.getLayer('lf-home').layout && m.getLayoutProperty('lf-home', 'icon-image');
            return [img, m.hasImage(img)]; })()""")
        check("real MapLibre: home pin image loaded", pin[1] and pin[0] == "lf-pin-3b82f6", pin)
        page.evaluate("window.view.map.jumpTo({ center: [-73.9971, 40.7506], zoom: 5 })")
        page.wait_for_timeout(1500)
        hit = page.evaluate("""(() => { const m = window.view.map, p = m.project([-73.9971, 40.7506]);
            return m.queryRenderedFeatures([[p.x - 4, p.y - 30], [p.x + 4, p.y - 2]], { layers: ['lf-home'] }).length; })()""")
        check("real MapLibre: the pin is drawn just above home (tip on the spot)", hit >= 1, hit)
        box = page.evaluate("""(() => { const m = window.view.map, p = m.project([-73.9971, 40.7506]), r = m.getCanvas().getBoundingClientRect();
            return [r.left + p.x, r.top + p.y - 16]; })()""")
        page.mouse.click(box[0], box[1])
        page.wait_for_timeout(500)
        check("real MapLibre: clicking the pin shows the home address", page.locator(".maplibregl-popup").filter(has_text="10001, Manhattan").count() == 1)
        page.keyboard.press("Escape")
        no_dom = page.evaluate("document.querySelectorAll('.maplibregl-marker.lf-home, .lf-home').length")
        check("real MapLibre: no HTML box for the pin", no_dom == 0, no_dom)
        if SHOTS:
            page.screenshot(path=str(SHOTS / "real-midnight.png"))
        page.evaluate("window.view.map.jumpTo({ center: [8.68, 50.11], zoom: 3 })")
        page.wait_for_timeout(1200)
        srv = page.evaluate("""(() => { const m = window.view.map, p = m.project([8.68, 50.11]);
            return m.queryRenderedFeatures([[p.x - 8, p.y - 8], [p.x + 8, p.y + 8]], { layers: ['lf-servers'] }).length; })()""")
        check("real MapLibre: server dot drawn", srv >= 1, srv)
        circ = page.evaluate("""(() => { const m = window.view.map, p = m.project([8.68, 50.11]);
            return m.queryRenderedFeatures(p, { layers: ['lf-circle-fill'] }).length; })()""")
        check("real MapLibre: circle drawn", circ >= 1, circ)

        # Circles drawn as the router decides: round on the flat map (a user's recording: one grew as an oval, and past a
        # pole turned into a band with a line straight up the map; on the globe the poles showed dark spots)
        for name, c, views, extra in [] if os.environ.get("LF_SKIP_CIRCLES") else [
                ("an ordinary circle", {"lat": 50.11, "lon": 8.68, "r": 800}, [("mercator", 0, 20, 0.9), ("globe", 8, 45, 1.3)], ()),
                ("a circle across the antimeridian", {"lat": -17.7, "lon": 178.1, "r": 1500}, [("mercator", 0, 0, 0.9), ("globe", 178, -17, 1.3)], ()),
                ("a big circle", {"lat": 23.7521, "lon": -41.6226, "r": 10646}, [("mercator", 0, 20, 0.9), ("globe", -41.6, 30, 1.3)], ()),
                ("one past the top of the map", {"lat": 75, "lon": 30, "r": 3000}, [("mercator", 0, 20, 0.9), ("globe", 30, 75, 1.3)], ()),
                ("one past the bottom", {"lat": -70, "lon": -60, "r": 4000}, [("mercator", 0, -20, 0.9), ("globe", -60, -75, 1.3)], ()),
                ("one grown to take in the whole map", {"lat": 35.5114, "lon": 6.6392, "r": 0}, [("mercator", 0, 20, 0.9), ("globe", 6.6, 35, 1.3),
                 ("globe", -173.4, -35, 1.3), ("globe", 0, 75, 1.3), ("globe", 0, -75, 1.3)], ()),
                ("one wider than the world", {"lat": 40, "lon": 0, "r": 18000},
                 [("mercator", 0, 0, 0.9), ("globe", 180, 20, 1.3), ("globe", 0, 75, 1.3)],
                 [(180, y) for y in range(-40, 71, 5)])]:   # (down the far side, where it meets itself: no line there)
            if not c["r"]:
                c["r"] = cover_km(c)
            wrong, n = circle_as_router(page, c, views, extra)
            check("real MapLibre: %s drawn as the router decides, flat and on the globe (%d points)" % (name, n), not wrong and n > 100, wrong[:6])
        if SHOTS:
            page.screenshot(path=str(SHOTS / "real-after-circles.png"))

        for theme in ("light", "galaxy", "satellite", "midnight"):
            page.locator(".lf-bar select").last.select_option(theme)
            page.wait_for_timeout(1500)
            st = page.evaluate("""(() => { const m = window.view.map, img = m.getLayer('lf-home') && m.getLayoutProperty('lf-home', 'icon-image');
                return [!!m.getLayer('lf-circle-fill'), !!m.getLayer('lf-servers'), !!img && m.hasImage(img)]; })()""")
            check("real MapLibre: theme %s keeps shapes, servers and the pin" % theme, all(st), st)
            if SHOTS:
                page.screenshot(path=str(SHOTS / ("real-theme-%s.png" % theme)))

        page.get_by_role("button", name="Globe").click()
        page.wait_for_timeout(1500)
        proj = page.evaluate("(window.view.map.getProjection && window.view.map.getProjection() || {}).type")
        check("real MapLibre: globe projection", proj == "globe", proj)
        # around the globe: space that sets it apart - its sea is the colour of the flat map's surroundings, so with
        # those around it the globe melted into the background (a user's recording)
        bgjs = """(() => { const a = document.querySelector('.lf-app'), cs = getComputedStyle(a), hex = (h) => { const n = parseInt(h.slice(1), 16);
            return 'rgb(' + (n >> 16) + ', ' + ((n >> 8) & 255) + ', ' + (n & 255) + ')'; };
            return { bg: getComputedStyle(document.querySelector('.lf-mapwrap')).backgroundColor, space: hex(cs.getPropertyValue('--lf-space').trim()),
                     sea: hex(cs.getPropertyValue('--lf-sea').trim()), globe: a.classList.contains('lf-globe') }; })()"""
        bg = page.evaluate(bgjs)
        check("real MapLibre: around the globe, space that sets it apart - not the sea colour", bg["globe"] and bg["bg"] == bg["space"] and bg["space"] != bg["sea"], bg)
        # labels on a spinning globe: placed afresh every frame - with MapLibre's fade between placements names from the
        # far side showed through, in the wrong places, for a moment (a user's recording)
        check("real MapLibre: on the globe, labels placed on every frame (no fade between placements)", page.evaluate("window.view.map._fadeDuration") == 0)
        # the globe's edge on the panel's side, turning it: whole - with the view off-centre (clear of the panel) MapLibre
        # left out the tiles at the edge there and a slice of the globe went missing as it turned (a user's recording)
        fixed = page.evaluate("""(() => { const t = window.view.map._camera.transform, v = t && t._verticalPerspectiveTransform;
            return !!(v && Object.getPrototypeOf(v).lfFullDepth); })()""")
        check("real MapLibre: the globe's tiles worked out with the view off-centre (the fix is in place)", fixed)
        gaps = globe_edge_gaps(page, range(-150, 180, 15))
        check("real MapLibre: the globe's edge whole all the way round as it turns, panel open (no slice missing)",
              gaps["pad"] > 0 and gaps["worst"] <= 3, gaps)
        if SHOTS:
            page.screenshot(path=str(SHOTS / "real-globe.png"))
        page.get_by_role("button", name="Globe").click()
        page.wait_for_timeout(800)
        bg = page.evaluate(bgjs)
        check("real MapLibre: ...the flat map again: the sea past the world's edge", not bg["globe"] and bg["bg"] == bg["sea"], bg)
        check("real MapLibre: ...and labels fading in and out again", page.evaluate("window.view.map._fadeDuration") == 300)

        page.locator("button", has_text="View").click()
        page.locator(".lf-menu").get_by_text("Endless map").click()
        page.locator(".lf-menu").get_by_text("Country borders").click()
        # Zoomed out as far as it goes, the whole world is in view - Greenland's north to Antarctica (WORLD_BOUNDS), all the
        # way round - as big as it fits in the part of the map in view (the panel over the map's corner covers the rest:
        # the map's padding). That is Fit's view too. A world smaller than the part in view sits in its middle (sea around
        # it); a bigger one never shows empty space at its edges.
        whole = """() => { const m = window.view.map, c = m.getContainer(), w = c.clientWidth - (m.getPadding().right || 0), h = c.clientHeight;
            const l = m.project([-180, 0]).x, r = m.project([180, 0]).x, t = m.project([0, 84]).y, b = m.project([0, -78]).y;
            const endless = window.view.endless, ws = r - l;
            return [(endless || (l >= -1 && r <= w + 1)) && t >= -1 && b <= h + 1 && (ws >= w - 3 || b - t >= h - 3)
                    && (endless || ws >= w - 3 || Math.abs((l + r) / 2 - w / 2) < 2), [l, r, t, b, w, h].map(Math.round), m.getZoom(), m.getMinZoom()]; }"""
        proper = """() => { const m = window.view.map, c = m.getContainer(), w = c.clientWidth - (m.getPadding().right || 0), h = c.clientHeight;
            const l = m.project([-180, 0]).x, r = m.project([180, 0]).x, t = m.project([0, 85.0511]).y, b = m.project([0, -85.0511]).y;
            const okx = window.view.endless || (r - l > w ? l <= 2 && r >= w - 2 : Math.abs((l + r) / 2 - w / 2) < 2);
            const oky = b - t > h ? t <= 2 && b >= h - 2 : Math.abs((t + b) / 2 - h / 2) < 2;
            return [okx && oky, [l, r, t, b, w, h].map(Math.round), m.getZoom()]; }"""
        page.evaluate("window.view.map.zoomTo(-2, { duration: 0 })")
        page.wait_for_timeout(300)
        r = page.evaluate(whole)
        check("real MapLibre: zoomed out as far as it goes, the whole world is in view (Greenland to Antarctica, all the way round)", r[0], r)
        page.evaluate("window.view.map.zoomTo(-2, { duration: 0 })")
        r2 = page.evaluate(whole)
        check("real MapLibre: ...and no further (the world does not shrink past that)", r2[0] and abs(r2[2] - r[2]) < 0.01, [r, r2])
        # the bug from a user's recording: endless map off after scrolling sideways left an empty strip
        # (the world half off-screen) until the next zoom - now put right at once
        page.evaluate("window.view.setEndless(true)")
        page.evaluate("window.view.map.jumpTo({ center: [150, 0], zoom: 2.2 })")
        page.wait_for_timeout(300)
        page.evaluate("window.view.setEndless(false)")
        page.wait_for_timeout(300)
        r = page.evaluate(proper)
        check("real MapLibre: endless map off after scrolling sideways - no empty strip, without touching the map", r[0], r)
        # the map area changes size (borderless, panel) while zoomed out all the way: still the whole world, at once
        page.evaluate("window.view.map.zoomTo(-2, { duration: 0 })")
        page.wait_for_timeout(300)
        page.evaluate("window.view.setBorderless(true)")
        page.wait_for_timeout(900)
        r = page.evaluate(whole)
        check("real MapLibre: zoomed out, borderless on: the whole world fitted to the bigger area at once", r[0], r)
        page.evaluate("window.view.setBorderless(false); window.view.setPanel(false)")
        page.wait_for_timeout(900)
        r = page.evaluate(whole)
        check("real MapLibre: ...borderless off, panel hidden: fitted again at once", r[0], r)
        page.evaluate("window.view.setPanel(true)")
        page.wait_for_timeout(900)
        page.set_viewport_size({"width": 390, "height": 844})
        page.wait_for_timeout(900)
        r = page.evaluate(whole)
        check("real MapLibre: on a phone too (the world is wider than the screen at zoom 0)", r[0] and r[2] < 0, r)
        if SHOTS:
            page.screenshot(path=str(SHOTS / "real-zoomout-phone.png"))
        page.set_viewport_size({"width": 1400, "height": 900})
        page.wait_for_timeout(900)
        check("real MapLibre: no Whole world in the View menu (zoomed out, the whole world is in view anyway)",
              page.evaluate("window.view.toggleViewMenu(true), [...document.querySelectorAll('.lf-menu .lf-mitem')].every(l => !/Whole world/.test(l.innerText))"))
        page.keyboard.press("Escape")
        # Fit: the whole world, as big as it fits in the part in view, in its middle
        seen = """() => { const m = window.view.map, c = m.getContainer(), pad = m.getPadding().right || 0;
            const w = c.clientWidth, h = c.clientHeight, v = w - pad, l = m.project([-180, 0]).x, r = m.project([180, 0]).x;
            const t = m.project([0, 84]).y, u = m.project([0, -78]).y, p = document.querySelector('.lf-panel'), pr = p.getBoundingClientRect(),
                  cr = c.getBoundingClientRect(), at = document.querySelector('.maplibregl-ctrl-attrib').getBoundingClientRect(),
                  nav = document.querySelector('.maplibregl-ctrl-zoom-in').getBoundingClientRect();
            return { w, h, pad, zoom: m.getZoom(), fit: window.view.fitWorld, ws: Math.round(r - l),
                     whole: l >= -1 && r <= v + 1 && t >= -1 && u <= h + 1 && (r - l >= v - 3 || u - t >= h - 3),
                     centred: Math.abs((l + r) / 2 - v / 2) < 2, sides: r - l < v - 3,
                     over: p.offsetParent !== null && getComputedStyle(p).position === 'absolute', panel: Math.round(pr.width),
                     inview: pad === 0 || Math.abs(cr.right - pr.left + 10 - pad) <= 2,
                     attrib: at.right <= cr.right - pad + 1, navleft: nav.left - cr.left < 60,
                     sea: getComputedStyle(document.querySelector('.lf-mapwrap')).backgroundColor,
                     floor: m.unproject([(c.clientWidth - pad) / 2, c.clientHeight - 1]).lat > -85.04 }; }"""
        seawater = """(() => { const c = (window.view.theme().map || {}).water || '#0b1622', n = parseInt(c.slice(1), 16);
                  return 'rgb(' + (n >> 16) + ', ' + ((n >> 8) & 255) + ', ' + (n & 255) + ')'; })()"""
        page.evaluate("window.view.fitWorldView(false)")
        page.wait_for_timeout(600)
        r = page.evaluate(seen)
        check("real MapLibre: the panel over the map's corner (%d px); the map leaves the part under it out" % r["panel"],
              r["over"] and r["pad"] == r["panel"] + 20 and r["inview"], r)
        check("real MapLibre: ...Fit: the whole world, Greenland to Antarctica, as big as it fits in the part in view (%dx%d), in its middle"
              % (r["w"] - r["pad"], r["h"]), r["whole"] and r["centred"] and r["fit"], r)
        check("real MapLibre: ...the map's credits are not under the panel, the zoom buttons top left", r["attrib"] and r["navleft"], r)
        if SHOTS:
            page.screenshot(path=str(SHOTS / "real-fit-page.png"))
        page.evaluate("window.view.map.zoomTo(-2, { duration: 0 }, { originalEvent: {} })")
        page.wait_for_timeout(300)
        r2 = page.evaluate(seen)
        check("real MapLibre: ...zooming out goes no further than Fit: Fit and the zoomed-out map are one and the same",
              abs(r2["zoom"] - r["zoom"]) < 0.01 and r2["whole"], [r, r2])
        # folding the panel away: the whole map in view, Fit (still in effect) fits the world to all of it
        page.evaluate("window.view.fitWorldView(false)")
        page.locator(".lf-ptab").click()
        page.wait_for_timeout(700)
        r = page.evaluate(seen)
        check("real MapLibre: the panel folded away: no padding, Fit fits the world to the whole map, in its middle",
              r["pad"] == 0 and r["whole"] and r["centred"] and r["fit"] and r["attrib"], r)
        check("real MapLibre: ...the space at its sides (a map wider than the world is tall) is the style's sea, not the panel colour",
              r["sides"] and r["sea"] == page.evaluate(seawater), r)
        page.locator(".lf-ptab").click()
        page.wait_for_timeout(700)
        r = page.evaluate(seen)
        check("real MapLibre: ...back: Fit fits the part in view again", r["pad"] == r["panel"] + 20 and r["whole"] and r["centred"] and r["fit"], r)
        # the full window / borderless on a wide screen: the map spans it, the panel over its corner, the world in the middle
        page.set_viewport_size({"width": 2100, "height": 1000})
        page.evaluate("window.view.setBorderless(true)")
        page.wait_for_timeout(900)
        page.evaluate("window.view.fitWorldView(false)")
        page.wait_for_timeout(600)
        r = page.evaluate(seen)
        check("real MapLibre: a wide screen, borderless (%dx%d map, %d px panel over it): Fit shows the whole world, sea at its sides"
              % (r["w"], r["h"], r["panel"]), r["over"] and r["whole"] and r["centred"] and r["sides"] and r["fit"], r)
        if SHOTS:
            page.screenshot(path=str(SHOTS / "real-fit-wide-panel.png"))
        page.set_viewport_size({"width": 2400, "height": 1000})
        page.evaluate("window.view.setPanel(false)")
        page.wait_for_timeout(900)
        r = page.evaluate(seen)
        check("real MapLibre: ...wider still, the panel hidden (Fit stays in effect): the whole world in the middle", r["pad"] == 0 and r["whole"] and r["centred"] and r["fit"], r)
        if SHOTS:
            page.screenshot(path=str(SHOTS / "real-fit-wide.png"))
        # zoomed in by hand, then out again: back to the whole world, no further
        page.evaluate("window.view.map.zoomTo(3, { duration: 0 }, { originalEvent: {} })")
        page.wait_for_timeout(400)
        r = page.evaluate(proper)
        check("real MapLibre: zoomed in by hand: no empty space at the edges", r[0] and page.evaluate("window.view.fitWorld === false"), r)
        page.evaluate("window.view.map.zoomTo(-2, { duration: 0 })")
        page.wait_for_timeout(400)
        r = page.evaluate(whole)
        check("real MapLibre: ...zoomed out again: the whole world", r[0], r)
        page.set_viewport_size({"width": 1400, "height": 900})
        page.evaluate("window.view.setBorderless(false); window.view.setPanel(true)")
        page.wait_for_timeout(900)
        # the map beside the panel taller than the whole world is (OpenWrt's page on a tall screen): the room left over
        # goes above it, against the Arctic sea - not a strip of sea under Antarctica's land (a user's recording)
        page.set_viewport_size({"width": 1300, "height": 1246})
        page.wait_for_timeout(900)
        page.evaluate("window.view.fitWorldView(false)")
        page.wait_for_timeout(600)
        r = page.evaluate(seen)
        check("real MapLibre: a map taller than the world beside the panel (%dx%d): Fit's whole world, Antarctica down to the map's bottom edge"
              % (r["w"] - r["pad"], r["h"]), r["whole"] and r["fit"] and r["floor"], r)
        # ...Satellite there: the room above the world is the imagery's own sea, and the photo's top edge fades into it -
        # no line where the photo ends (a user's recording: a hard line under a band of darker, greyer blue)
        page.locator(".lf-bar select").last.select_option("satellite")
        page.wait_for_function("window.view.map.getLayer('satellite') && window.view.map.loaded() && window.view.map.areTilesLoaded()", timeout=15000)
        page.evaluate("window.view.fitWorldView(false)")
        page.wait_for_timeout(900)
        s = satellite_seam(page)
        check("real MapLibre: Satellite beside the panel: the room above the world (%d px) in the imagery's own sea, the photo fading into it - no line"
              % s["room"], s["room"] > 30 and s["fade_px"] >= 8 and s["band_off"] <= 2 and s["edge_off"] <= 2 and s["photo_off"] <= 2 and s["step"] <= 3, s)
        if SHOTS:
            page.screenshot(path=str(SHOTS / "real-satellite-panel.png"))
        page.get_by_role("button", name="Globe").click()
        page.wait_for_timeout(1200)
        vis = page.evaluate("window.view.map.getLayer('lf-polar-fade') && window.view.map.getLayoutProperty('lf-polar-fade', 'visibility')")
        check("real MapLibre: ...on the globe no fade (MapLibre stretches the photo's top row over the pole)", vis == "none", vis)
        page.get_by_role("button", name="Globe").click()
        page.wait_for_timeout(1200)
        vis = page.evaluate("window.view.map.getLayer('lf-polar-fade') && window.view.map.getLayoutProperty('lf-polar-fade', 'visibility')")
        check("real MapLibre: ...the flat map again: the fade back", vis == "visible", vis)
        page.locator(".lf-bar select").last.select_option("midnight")
        page.wait_for_function("!window.view.map.getLayer('lf-polar-fade') && window.view.map.getLayer('lf-home')", timeout=15000)
        page.set_viewport_size({"width": 390, "height": 844})
        page.wait_for_timeout(900)
        page.evaluate("window.view.fitWorldView(false)")
        page.wait_for_timeout(600)
        r = page.evaluate(seen)
        check("real MapLibre: a phone: the panel below the map (not over it), Fit shows the whole world across the screen",
              not r["over"] and r["pad"] == 0 and r["whole"] and r["fit"] and r["floor"], r)
        page.set_viewport_size({"width": 1400, "height": 900})
        page.wait_for_timeout(900)
        page.get_by_role("button", name="Draw polygon").click()
        for lng, lat in [(-10, 0), (12, 3), (10, 20), (-12, 17)]:
            page.evaluate("([lng, lat]) => { const m = window.view.map; m.fire('click', { lngLat: { lng, lat }, point: m.project([lng, lat]) }); }", [lng, lat])
        page.keyboard.press("Enter")
        page.wait_for_timeout(500)
        check("real MapLibre: align offer after drawing", page.locator(".lf-prompt").is_visible())
        page.get_by_role("button", name="Align").click()
        page.wait_for_timeout(500)
        pts = page.evaluate("window.view.polygons.game[window.view.polygons.game.length - 1]")
        straight = all(abs(pts[i][1] - pts[(i + 1) % len(pts)][1]) < 1e-9 or abs(pts[i][0] - pts[(i + 1) % len(pts)][0]) < 1e-9 for i in range(len(pts)))
        check("real MapLibre: Align gives a rectangle", straight and len(pts) == 4, pts)

        # real mouse: drag the new rectangle, then one of its corners
        page.keyboard.press("Escape")
        page.evaluate("window.view.map.jumpTo({ center: [0, 10], zoom: 3 })")
        page.wait_for_timeout(800)
        def px(lng, lat):
            return page.evaluate("""([lng, lat]) => { const m = window.view.map, p = m.project([lng, lat]), r = m.getCanvas().getBoundingClientRect();
                return [r.left + p.x, r.top + p.y]; }""", [lng, lat])
        before = page.evaluate("window.view.polygons.game[window.view.polygons.game.length - 1]")
        cx = sum(q[0] for q in before) / 4; cy = sum(q[1] for q in before) / 4
        a = px(cx, cy)
        page.mouse.click(a[0], a[1])
        page.wait_for_timeout(300)
        check("real MapLibre: clicking a shape selects it", page.evaluate("window.view.selected && window.view.selected.kind") == "polygon")
        page.mouse.move(a[0], a[1]); page.mouse.down(); page.mouse.move(a[0] + 60, a[1] + 40, steps=8); page.mouse.up()
        page.wait_for_timeout(400)
        after = page.evaluate("window.view.polygons.game[window.view.polygons.game.length - 1]")
        check("real MapLibre: dragging moves the shape", after[0][0] > before[0][0] + 1 and after[0][1] < before[0][1] - 1, [before[0], after[0]])
        v = page.locator(".lf-vertex").first
        bb = v.bounding_box()
        check("real MapLibre: corner handles shown", page.locator(".lf-vertex").count() == 4)
        page.mouse.move(bb["x"] + bb["width"] / 2, bb["y"] + bb["height"] / 2); page.mouse.down()
        page.mouse.move(bb["x"] + 40, bb["y"] - 30, steps=8); page.mouse.up()
        page.wait_for_timeout(400)
        moved = page.evaluate("window.view.polygons.game[window.view.polygons.game.length - 1]")
        straight = all(abs(moved[i][1] - moved[(i + 1) % 4][1]) < 1e-9 or abs(moved[i][0] - moved[(i + 1) % 4][0]) < 1e-9 for i in range(4))
        unchanged = sum(1 for q in moved if q in after)
        check("real MapLibre: dragging a corner moves only that corner's edges (rectangle kept)", straight and unchanged == 1, [after, moved])
        page.keyboard.press("Delete")
        page.wait_for_timeout(300)
        check("real MapLibre: Delete removes it", len(page.evaluate("window.view.polygons.game")) == 1)

        # circle: select it, drag its edge handle outwards -> bigger radius, same centre
        page.locator(".lf-crow .lf-num").first.click()
        page.wait_for_function("!window.view.map.isMoving()", timeout=10000)
        page.wait_for_timeout(300)
        r0 = page.evaluate("window.view.circles.game[0].r")
        c0 = page.evaluate("[window.view.circles.game[0].lat, window.view.circles.game[0].lon]")
        edge = page.evaluate("""(() => { const els = [...document.querySelectorAll('.maplibregl-marker')].filter(e => getComputedStyle(e).cursor === 'ew-resize' || e.style.cursor === 'ew-resize' || e.querySelector('[style*="ew-resize"]'));
            const r = els.length ? els[0].getBoundingClientRect() : null; return r ? [r.left + r.width / 2, r.top + r.height / 2] : null; })()""")
        check("real MapLibre: circle edge handle shown", edge is not None, edge)
        if edge:
            page.mouse.move(edge[0], edge[1]); page.mouse.down(); page.mouse.move(edge[0] + 80, edge[1], steps=8); page.mouse.up()
            page.wait_for_timeout(400)
            r1 = page.evaluate("window.view.circles.game[0].r")
            c1 = page.evaluate("[window.view.circles.game[0].lat, window.view.circles.game[0].lon]")
            check("real MapLibre: dragging the edge resizes the circle, centre stays", r1 > r0 * 1.05 and c1 == c0, [r0, r1, c0, c1])
            # dragged off the map's side, the circle takes in the whole map (a user's recording: it never did) - with the
            # endless map off and on (MapLibre hands the handle's position over differently)
            for endless in (False, True):
                # (zoomed out so the whole world is beside the panel, as in the recording)
                page.evaluate("e => { const v = window.view; v.setEndless(e); v.select('circle', 0); v.drawRegions(); v.map.jumpTo({ center: [0, 20], zoom: 0.4 }); }", endless)
                page.wait_for_timeout(700)
                edge = page.evaluate("""(() => { const e = document.querySelector('.maplibregl-marker.lf-h-edge'), r = e && e.getBoundingClientRect();
                    return r ? [r.left + r.width / 2, r.top + r.height / 2] : null; })()""")
                right = page.evaluate("""(() => { const m = window.view.map, r = m.getCanvas().getBoundingClientRect();
                    return [r.left + m.project([179.9, 20]).x + 30, r.top + m.project([0, 20]).y]; })()""")
                if edge:
                    page.mouse.move(edge[0], edge[1]); page.mouse.down(); page.mouse.move(right[0] - 60, right[1], steps=6)
                    page.mouse.move(right[0], right[1], steps=6); page.mouse.up()
                    page.wait_for_timeout(400)
                cov = page.evaluate("""(() => { const c = window.view.circles.game[0], m = window.view.map, r = m.getCanvas().getBoundingClientRect();
                    const ok = [[-85, -179], [85, 179], [-85, c.lon + 180], [85, c.lon + 180]].every(p => window.view.classify({ lat: p[0], lon: p[1], cc: 'XX' }) === 'in');
                    const h = document.querySelector('.maplibregl-marker.lf-h-edge');
                    const b = h && h.getBoundingClientRect();
                    return { r: c.r, ok, handle: !!b && b.left >= r.left && b.right <= r.right - (m.getPadding().right || 0) && b.top >= r.top && b.bottom <= r.bottom }; })()""")
                check("real MapLibre: the edge handle dragged off the map's side: the circle takes in the whole map, its handle still in view%s"
                      % (" (endless map)" if endless else ""), cov["ok"] and cov["handle"], cov)
            page.evaluate("const v = window.view; v.circles.game[0].r = 800; v.setEndless(false); v.drawRegions();")
        page.keyboard.press("Escape")

        # ---- a finger on a server inside a circle: the server, also when the finger lands a little beside its dot
        # (that went to the circle); beside every server the circle; moving the map from inside a circle selects nothing
        tc = browser.new_context(viewport={"width": 390, "height": 844}, device_scale_factor=2, is_mobile=True, has_touch=True)
        tp = tc.new_page()
        tp.on("pageerror", lambda e: errs.append(str(e)))
        tp.route("**/*", lambda r: r.abort())
        tp.route("http://router.test/", lambda r: r.fulfill(content_type="text/html", body=T.HARNESS.replace('<meta charset="utf-8">',
                 '<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">')))
        tp.route("https://unpkg.com/maplibre-gl@*/dist/*", serve_dist)
        tp.route("https://tiles.openfreemap.org/styles/positron",
                 lambda r: r.fulfill(content_type="application/json", body=json.dumps(STYLE), headers={"Access-Control-Allow-Origin": "*"}))
        tfiles = dict(files)
        tfiles["/tmp/lobbyfence/game.servers"] = "45.10.0.1 in 50.11 8.68 DE 1700000000\n45.10.0.2 in 48.86 2.35 FR 1700000000\n"
        T.boot(tp, cfg, tfiles, services, fail_gl=True, storage={"lobbyfence.range": json.dumps("all")})
        tp.wait_for_function("window.view && window.view.map && window.view.styleReady && window.view.map.getLayer('lf-servers')", timeout=30000)
        tp.evaluate("window.view.range = 'all'; window.view.drawServers()")
        cdp = tc.new_cdp_session(tp)

        def finger(x, y, dx=0, steps=0):
            cdp.send("Input.dispatchTouchEvent", {"type": "touchStart", "touchPoints": [{"x": x, "y": y}]})
            tp.wait_for_timeout(30)
            for k in range(1, steps + 1):
                cdp.send("Input.dispatchTouchEvent", {"type": "touchMove", "touchPoints": [{"x": x + dx * k / steps, "y": y}]})
                tp.wait_for_timeout(15)
            cdp.send("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})
            tp.wait_for_timeout(250)

        def fresh(sel=False, zoom=4.5):
            tp.evaluate("""([s, z]) => { const v = window.view; if (v.popup) v.popup.remove(); v.popup = null; v.popupIps = null;
                v.circles.game = [{ lat: 50.11, lon: 8.68, r: 800 }]; v.polygons.game = []; v.select(s ? 'circle' : null, 0);
                v.map.jumpTo({ center: [8.68, 50.11], zoom: z }); }""", [sel, zoom])
            tp.wait_for_timeout(200)
            return tp.evaluate("""(() => { const m = window.view.map, r = m.getCanvas().getBoundingClientRect();
                return [[8.68, 50.11], [2.35, 48.86]].map(p => { const q = m.project(p); return [r.left + q.x, r.top + q.y]; }); })()""")

        state = """(() => { const v = window.view; return { ip: document.querySelector('.lf-server-popup') ? v.popupIps.join(' ') : '',
            sel: v.selected ? v.selected.kind : '', c: v.circles.game[0], n: v.circles.game.length, lng: v.map.getCenter().lng }; })()"""
        for full in (False, True):
            tp.evaluate("on => window.view.setFull(on)", full)
            tp.wait_for_timeout(500)
            where = "full screen" if full else "on the page"
            for sel in (False, True):
                got = []
                for a in range(0, 360, 45):
                    q = fresh(sel)[0]
                    finger(q[0] + 16 * math.cos(math.radians(a)), q[1] + 16 * math.sin(math.radians(a)))
                    got.append(tp.evaluate(state)["ip"])
                check("touch, %s: a tap 16 px beside a server in a%s circle opens that server, from every side" % (where, " selected" if sel else ""),
                      got == ["45.10.0.1"] * 8, got)
            q = fresh(zoom=2.6)
            finger((q[0][0] * 0.35 + q[1][0] * 0.65), (q[0][1] * 0.35 + q[1][1] * 0.65))
            st = tp.evaluate(state)
            check("touch, %s: between two servers close together: the nearer one" % where, st["ip"] == "45.10.0.2", st)
            q = fresh()
            finger(q[0][0] + 20, q[0][1] + 60)
            st = tp.evaluate(state)
            check("touch, %s: a tap in the circle away from its servers selects the circle" % where, st["sel"] == "circle" and not st["ip"], st)
        tp.evaluate("window.view.setFull(false)")
        tp.wait_for_timeout(500)
        q = fresh()
        lng = tp.evaluate(state)["lng"]
        finger(q[0][0] + 20, q[0][1] + 60, 80, 6)
        tp.wait_for_timeout(600)
        st = tp.evaluate(state)
        check("touch: moving the map with a finger inside a circle moves the map and selects nothing", abs(st["lng"] - lng) > 1 and not st["sel"] and not st["ip"], [lng, st])
        q = fresh(True)
        finger(q[0][0] + 3, q[0][1] + 3, 60, 6)
        st = tp.evaluate(state)
        check("touch: the circle's middle handle still drags it, over a server too", st["c"]["lon"] > 9.5 and not st["ip"], st)
        q = fresh(True, 2.6)   # (zoomed out: empty map around the circle)
        finger(q[0][0], q[0][1] - 170)
        st = tp.evaluate(state)
        check("touch: a tap on the empty map lets the circle go", st["sel"] == "" and not st["ip"], st)
        q = fresh()
        tp.evaluate("window.view.setDrawMode('circle')")
        finger(q[0][0] + 10, q[0][1] + 8)
        st = tp.evaluate(state)
        check("touch: Add circle puts a circle where tapped, a server there or not", st["n"] == 2 and not st["ip"], st)
        tc.close()

        # the real OpenFreeMap "positron" style (tiles are offline here; its layers are what matter)
        if POSITRON:
            st = json.loads(POSITRON.read_text().replace("__TILEJSON_DOMAIN__", "tiles.openfreemap.org"))
            page.unroute("https://tiles.openfreemap.org/styles/positron")
            page.route("https://tiles.openfreemap.org/styles/positron",
                       lambda r: r.fulfill(content_type="application/json", body=json.dumps(st), headers={"Access-Control-Allow-Origin": "*"}))
            page.route("https://tiles.openfreemap.org/**", lambda r: r.abort() if "/styles/" not in r.request.url else r.fallback())
            T.boot(page, cfg, files, services, fail_gl=True, storage={"lobbyfence.theme": json.dumps("midnight")})
            page.wait_for_function("window.view && window.view.styleReady", timeout=30000)
            page.evaluate("window.__merr = []; window.view.map.on('error', e => { const m = String(e.error && e.error.message || e.error); if (!/fetch|AJAX|Failed|network/i.test(m)) window.__merr.push(m); })")
            for theme in ("midnight", "light", "galaxy", "satellite"):
                page.locator(".lf-bar select").last.select_option(theme)
                page.wait_for_function("window.view.map.isStyleLoaded() || window.view.map.getStyle()", timeout=10000)
                page.wait_for_timeout(1500)
                info = page.evaluate("""(() => { const s = window.view.map.getStyle(), ids = s.layers.map(l => l.id);
                    return { ant: ids.includes('lf-label-continent'), borders: ids.filter(i => /boundary/.test(i)).length,
                             ours: ['lf-circle-fill', 'lf-servers', 'lf-home'].every(i => ids.includes(i)), n: ids.length }; })()""")
                check("real style, %s: Antarctica label, borders and LobbyFence layers" % theme, info["ant"] and info["borders"] >= 2 and info["ours"], info)
            page.locator(".lf-bar select").last.select_option("midnight")
            page.wait_for_timeout(1500)
            page.locator("button", has_text="View").click()
            page.locator(".lf-menu").get_by_text("Country borders").click()
            page.wait_for_timeout(300)
            vis = page.evaluate("window.view.map.getStyle().layers.filter(l => /boundary/.test(l.id)).map(l => (l.layout || {}).visibility || 'visible')")
            check("real style: Country borders off hides every border line", vis and all(x == "none" for x in vis), vis)
            page.locator(".lf-menu").get_by_text("Country borders").click()
            page.wait_for_timeout(300)
            vis = page.evaluate("window.view.map.getStyle().layers.filter(l => /boundary/.test(l.id)).map(l => (l.layout || {}).visibility || 'visible')")
            check("real style: and back on", all(x == "visible" for x in vis), vis)
            page.locator(".lf-menu").get_by_text("Country borders").click()     # off, then a theme change must keep it off
            page.keyboard.press("Escape")
            page.locator(".lf-bar select").last.select_option("light")
            page.wait_for_timeout(1500)
            vis = page.evaluate("window.view.map.getStyle().layers.filter(l => /boundary/.test(l.id)).map(l => (l.layout || {}).visibility || 'visible')")
            check("real style: borders stay off after changing theme", vis and all(x == "none" for x in vis), vis)
            # Place names off: a plain map - every name layer of the real style hidden, also across a theme change
            names = """window.view.map.getStyle().layers.filter(l => l.type === 'symbol' && (!/^lf-/.test(l.id) || l.id === 'lf-label-continent'))
                .map(l => (l.layout || {}).visibility || 'visible')"""
            page.evaluate("window.view.toggleViewMenu(true)")
            page.locator(".lf-menu").get_by_text("Place names").click()
            page.keyboard.press("Escape")
            page.wait_for_timeout(300)
            vis = page.evaluate(names)
            ours = page.evaluate("(window.view.map.getLayoutProperty('lf-home', 'visibility') || 'visible')")
            check("real style: Place names off hides every name (%d name layers), the home pin stays" % len(vis), len(vis) >= 5 and all(x == "none" for x in vis) and ours == "visible", [vis, ours])
            if SHOTS:
                page.screenshot(path=str(SHOTS / "real-no-names.png"))
            page.locator(".lf-bar select").last.select_option("satellite")
            page.wait_for_timeout(1500)
            vis = page.evaluate(names)
            check("real style: names stay off after changing theme (satellite)", vis and all(x == "none" for x in vis), vis)
            page.evaluate("window.view.toggleViewMenu(true)")
            page.locator(".lf-menu").get_by_text("Place names").click()
            page.keyboard.press("Escape")
            page.wait_for_timeout(300)
            vis = page.evaluate(names)
            check("real style: and back on", vis and all(x == "visible" for x in vis), vis)
            check("real style: MapLibre accepts every themed style", not page.evaluate("window.__merr"), page.evaluate("window.__merr"))
            # the page in other languages: the map's names in the language - and MapLibre still takes every style
            # (a wrong expression and it refuses the whole style: no map at all)
            for lang, loc in (("de", "de"), ("zh-cn", "zh-CN"), ("ja", "ja"), ("tr", "tr"), ("pt-br", "pt-BR")):
                page.evaluate("([l, c]) => { window.LFI18N = { lang: l, locale: c, tr: () => null }; }", [lang, loc])
                for theme in ("light", "midnight", "satellite"):
                    page.locator(".lf-bar select").last.select_option(theme)
                    page.wait_for_function("window.view.map.isStyleLoaded() || window.view.map.getStyle()", timeout=10000)
                    page.wait_for_timeout(1200)
                    info = page.evaluate("""(([lang, loc]) => { const s = window.view.map.getStyle(), dn = new Intl.DisplayNames([ loc ], { type: 'region' });
                        const tf = s.layers.filter(l => l.type === 'symbol' && !/^lf-/.test(l.id) && /name/.test(JSON.stringify((l.layout || {})['text-field'])))
                            .map(l => [ l.id, JSON.stringify(l.layout['text-field']) ]);
                        const key = { 'zh-cn': 'name:zh', 'pt-br': 'name:pt' }[lang] || 'name:' + lang;
                        const country = tf.filter(t => /country/.test(t[0]));
                        const ant = (s.sources['lf-labels'] || { data: { features: [ { properties: {} } ] } }).data.features[0].properties.name;
                        return { names: tf.length, all: tf.every(t => t[1].indexOf('["get","' + key + '"]') >= 0),
                                 countries: country.length && country.every(t => t[1].indexOf('"DE","' + dn.of('DE') + '"') > 0),
                                 ant: ant === dn.of('AQ') ? ant : [ ant, dn.of('AQ') ] }; })""", [lang, loc])
                    check("real style, %s, %s: the map's names in the language (%d name layers, Antarctica: %s)"
                          % (lang, theme, info["names"], info["ant"]),
                          info["names"] >= 3 and info["all"] and info["countries"] and isinstance(info["ant"], str), info)
            check("real style in other languages: MapLibre accepts every style", not page.evaluate("window.__merr"), page.evaluate("window.__merr"))
            page.evaluate("delete window.LFI18N")

        real = [e for e in errs if "net::" not in e and "AJAXError" not in e and "Failed to fetch" not in e]
        check("real MapLibre: no JavaScript errors", not real, real[:5])
        browser.close()


if __name__ == "__main__":
    main()
    bad = [r for r in T.results if not r[1]]
    print("ALL REAL-MAPLIBRE TESTS PASSED" if not bad else "%d FAILED" % len(bad))
    sys.exit(1 if bad else 0)
