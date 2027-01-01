"""The map themes' moving parts, in headless Chromium (the UniFi page as a
stand-in): they only ever move (transform) or fade (opacity) - nothing drawn
again frame after frame, no blending modes or filters on what moves; they all
change on one clock of 20 a second (steps()), and keep moving while nobody is
at the page. What is tied to places on the map (the aurora, penguins) is drawn
on canvases of its own, no more often than it needs.
    usage: python3 browser_theme_fx_test.py
"""
import io
import json
import pathlib
import re

from PIL import Image, ImageChops
from playwright.sync_api import sync_playwright

import browser_map_test as bmt
import browser_unifi_layout_test as ul

ROOT = pathlib.Path(__file__).resolve().parent.parent
MAPJS = ROOT / "luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/map.js"
results = []
THEMES = ["winter", "galaxy", "cyberpunk", "storm", "arcade", "terminal", "pirate", "spiral", "nebula", "antarctica"]


def check(name, cond, detail=""):
    results.append(bool(cond))
    print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else " (%s)" % detail))


def frames(browser, page, ms):
    browser.start_tracing(page=page, categories=["disabled-by-default-devtools.timeline.frame", "viz"])
    page.wait_for_timeout(ms)
    ev = json.loads(browser.stop_tracing())
    ev = ev["traceEvents"] if isinstance(ev, dict) else ev
    return sum(1 for e in ev if e.get("name") == "DirectRenderer::DrawFrame")


def routes(ctx):
    """the page's parts; the map library is a stand-in"""
    ctx.route("http://router.test/**", ul.site)
    ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl.css", lambda r: r.fulfill(content_type="text/css", body="",
              headers={"Access-Control-Allow-Origin": "*"}))
    ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl-worker.mjs", lambda r: r.fulfill(content_type="text/javascript", body="",
              headers={"Access-Control-Allow-Origin": "*"}))
    ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl.mjs", lambda r: r.fulfill(content_type="text/javascript",
              body=bmt.FAKE_MAPLIBRE, headers={"Access-Control-Allow-Origin": "*"}))
    ctx.route("https://tiles.openfreemap.org/**", lambda r: r.fulfill(content_type="application/json",
              body=json.dumps(bmt.FAKE_STYLE), headers={"Access-Control-Allow-Origin": "*"}))
    ctx.route("https://api.github.com/**", lambda r: r.fulfill(content_type="application/json", body='{"tag_name": "v1.5.4"}',
              headers={"Access-Control-Allow-Origin": "*"}))


def main():
    with sync_playwright() as p:
        browser = p.chromium.launch()
        ctx = browser.new_context(viewport={"width": 1400, "height": 900})
        ctx.add_init_script("window.LF_TEST_MAPLIBRE_SHA256 = { 'maplibre-gl.mjs': '*', 'maplibre-gl-worker.mjs': '*', 'maplibre-gl.css': '*' };"
                            "")
        routes(ctx)
        page = ctx.new_page()
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.goto("http://router.test/#t=" + "a" * 32)
        page.wait_for_selector(".lf-mapwrap", timeout=20000)
        page.wait_for_timeout(800)
        bad, clocks, blends = [], [], []
        for th in THEMES:
            page.mouse.move(300, 300); page.mouse.move(310, 305)
            page.evaluate("""(t) => { const s = Array.from(document.querySelectorAll('select')).find(x => Array.from(x.options).some(o => o.value === t));
                s.value = t; s.dispatchEvent(new Event('change', {bubbles: true})); }""", th)
            page.wait_for_timeout(300)
            info = page.evaluate("""() => {
                const out = [];
                document.querySelectorAll('.lf-fx *, .lf-back *').forEach(el => {
                    const cs = getComputedStyle(el);
                    el.getAnimations().forEach(a => {
                        if (a instanceof CSSTransition) return;   /* (a picture fading in, once) */
                        const props = new Set();
                        a.effect.getKeyframes().forEach(k => Object.keys(k).forEach(x => {
                            if (!['offset', 'easing', 'composite', 'computedOffset'].includes(x)) props.add(x); }));
                        /* (a CSS animation's timing function is on its keyframes) */
                        const tm = a.effect.getComputedTiming(), easing = (a.effect.getKeyframes()[0] || {}).easing;
                        out.push({ cls: el.className, props: [...props], dur: tm.duration, easing: easing,
                                   blend: cs.mixBlendMode, filter: cs.filter });
                    });
                });
                return out; }""")
            for a in info:
                if [x for x in a["props"] if x not in ("transform", "opacity")]:
                    bad.append((th, a["cls"], a["props"]))
                m = re.match(r"steps\((\d+)", a["easing"] or "")
                # one step every twentieth of a second (a blink - steps(1) - changes even less often)
                if not m or (int(m.group(1)) != 1 and abs(int(m.group(1)) - a["dur"] / 50) > 0.5):
                    clocks.append((th, a["cls"], a["easing"], a["dur"]))
                if a["blend"] != "normal" or a["filter"] != "none":
                    blends.append((th, a["cls"], a["blend"], a["filter"]))
        check("the themes' moving parts only move or fade (transform / opacity): nothing drawn again on every frame", not bad, bad)
        check("all on one clock: a step every twentieth of a second (steps())", not clocks, clocks)
        check("no blending mode or filter on anything that moves", not blends, blends)

        # Retro arcade's mini game: the drone is the one thing that catches clicks
        page.evaluate("""() => { const s = Array.from(document.querySelectorAll('select')).find(x => Array.from(x.options).some(o => o.value === 'arcade'));
            s.value = 'arcade'; s.dispatchEvent(new Event('change', {bubbles: true})); }""")
        page.wait_for_timeout(300)
        g = page.evaluate("""() => { const d = document.querySelector('.lf-fx-ar-drone'), cs = getComputedStyle(d);
            return { pe: cs.pointerEvents, fx: getComputedStyle(document.querySelector('.lf-fx')).pointerEvents, hud: document.querySelector('.lf-fx-ar-hud').textContent }; }""")
        check("Retro arcade: only the drone catches clicks, the score starts at 0", g["pe"] == "auto" and g["fx"] == "none" and "1UP  000000" in g["hud"], g)
        page.evaluate("localStorage.removeItem('lobbyfence.arcade_hi')")
        page.evaluate("document.querySelector('.lf-fx-ar-drone').dispatchEvent(new PointerEvent('pointerdown', {bubbles: true, cancelable: true}))")
        page.wait_for_timeout(100)
        hit = page.evaluate("""() => ({ hud: document.querySelector('.lf-fx-ar-hud').textContent, boom: !!document.querySelector('.lf-fx-ar-boom'),
            pts: (document.querySelector('.lf-fx-ar-pts') || {}).textContent, hidden: document.querySelector('.lf-fx-ar-drone').classList.contains('lf-hit'),
            hint: getComputedStyle(document.querySelector('.lf-fx-ar-coin')).display, hi: localStorage.getItem('lobbyfence.arcade_hi') })""")
        check("...shot down: +100, it explodes, the hint goes, the best score is kept",
              "1UP  000100" in hit["hud"] and hit["boom"] and hit["pts"] == "+100" and hit["hidden"] and hit["hint"] == "none" and hit["hi"] == "100", hit)
        page.evaluate("document.querySelector('.lf-fx-ar-drone').dispatchEvent(new PointerEvent('pointerdown', {bubbles: true, cancelable: true}))")
        check("...no second hit on a drone that's already down", "1UP  000100" in page.evaluate("document.querySelector('.lf-fx-ar-hud').textContent"))
        page.wait_for_timeout(1500)
        back = page.evaluate("""() => { const d = document.querySelector('.lf-fx-ar-drone'), a = d.getAnimations()[0];
            return { hidden: d.classList.contains('lf-hit'), boom: !!document.querySelector('.lf-fx-ar-boom'), dur: a.effect.getComputedTiming().duration, easing: a.effect.getKeyframes()[0].easing }; }""")
        check("...the next drone comes 15% faster (6.8 s a pass, not 8), still on the 20-a-second clock",
              not back["hidden"] and not back["boom"] and abs(back["dur"] - 6800) < 60 and back["easing"] == "steps(%d)" % round(back["dur"] / 50), back)
        page.evaluate("document.querySelector('.lf-fx-ar-drone').dispatchEvent(new PointerEvent('pointerdown', {bubbles: true, cancelable: true}))")
        page.wait_for_timeout(100)
        check("...the second hit scores 200 more", "1UP  000300" in page.evaluate("document.querySelector('.lf-fx-ar-hud').textContent")
              and page.evaluate("localStorage.getItem('lobbyfence.arcade_hi')") == "300")

        # Winter holidays moving: about 20 frames a second, and it keeps moving while nobody is at the page
        page.mouse.move(400, 400)
        page.evaluate("""() => { const s = Array.from(document.querySelectorAll('select')).find(x => Array.from(x.options).some(o => o.value === 'winter'));
            s.value = 'winter'; s.dispatchEvent(new Event('change', {bubbles: true})); }""")
        page.wait_for_timeout(300)
        busy = frames(browser, page, 2000)
        check("Winter holidays moving: about 20 frames a second, not one per screen refresh", 25 <= busy <= 50, busy)
        page.wait_for_timeout(3000)
        states = page.evaluate("[...new Set([...document.querySelectorAll('.lf-fx *')].flatMap(e => e.getAnimations().map(a => getComputedStyle(e).animationPlayState)))]")
        check("left alone, the effects keep moving (they don't pause)", states == ["running"], states)
        src = MAPJS.read_text()
        check("people who ask for less motion get none (prefers-reduced-motion)",
              "@media (prefers-reduced-motion:reduce){.lf-fx *,.lf-back *{animation:none!important}}" in src)

        # what is tied to places on the map: on canvases, painted 20 or 24 times a second at most - a still one only
        # when the map has moved - and at once when it moves; the canvases of a style that was left are let go
        def pick(t):
            page.evaluate("""(t) => { const s = Array.from(document.querySelectorAll('select')).find(x => Array.from(x.options).some(o => o.value === t));
                s.value = t; s.dispatchEvent(new Event('change', {bubbles: true})); }""", t)
            page.wait_for_timeout(700)
        page.evaluate("""() => { const p = CanvasRenderingContext2D.prototype, o = p.clearRect; window.painted = new Map();
            p.clearRect = function() { window.painted.set(this.canvas, (window.painted.get(this.canvas) || 0) + 1); return o.apply(this, arguments); };
            /* (the aurora, the nebula: by the graphics chip) */
            const q = WebGL2RenderingContext.prototype, e = q.viewport; q.viewport = function() { window.painted.set(this.canvas, (window.painted.get(this.canvas) || 0) + 1); return e.apply(this, arguments); }; }""")
        for t, most, still, back in (("antarctica", [24, 20], 0, 0), ("spiral", [], 2, 2), ("nebula", [], 2, 2)):
            pick(t)
            if back:
                # (its program is made ready beside the page's other work: the picture fades in)
                page.wait_for_function("[...document.querySelectorAll('.lf-bk-live')].every(c => c.style.opacity === '')", timeout=60000)
                page.wait_for_timeout(600)
            r = page.evaluate("""async () => { const cs = [...document.querySelectorAll('.lf-fx canvas, .lf-back .lf-fx-canvas')], n0 = cs.map(c => window.painted.get(c) || 0), t0 = performance.now();
                await new Promise(f => setTimeout(f, 2000)); const s = (performance.now() - t0) / 1000, n1 = cs.map(c => window.painted.get(c) || 0);
                window.__map.fire('move', {}); const n2 = cs.map(c => window.painted.get(c) || 0);
                return { rate: cs.map((c, i) => (n1[i] - n0[i]) / s), moved: cs.map((c, i) => n2[i] - n1[i]), total: n1, back: document.querySelectorAll('.lf-back > *').length, sizes: cs.map(c => [c.width, c.height]) }; }""")
            ok = len(r["rate"]) == len(most) + still and r["back"] == back and all(x > 0 for x in r["total"])
            ok = ok and all(3 < x <= m + 2 for x, m in zip(r["rate"], most)) and all(x < 1 for x in r["rate"][len(most):]) and r["moved"] == ([0, 1] if back else [1] * len(r["moved"]))
            check("%s: %s" % (t, "painted %s times a second at most" % " and ".join(map(str, most)) if most else "a picture behind the map, painted once"), ok, r)
        page.evaluate("window.left = [...document.querySelectorAll('.lf-fx canvas, .lf-back .lf-fx-canvas')]")
        pick("antarctica")
        page.evaluate("window.left.push(...document.querySelectorAll('.lf-fx canvas'))")
        pick("midnight")
        page.wait_for_timeout(300)
        n0 = page.evaluate("window.left.map(c => window.painted.get(c) || 0)")
        page.wait_for_timeout(1000)
        check("a style that was left paints nothing any more, and leaves nothing behind", n0 == page.evaluate("window.left.map(c => window.painted.get(c) || 0)")
              and page.evaluate("document.querySelectorAll('.lf-fx > *, .lf-back > *').length") == 0, n0)

        # quickly from style to style: the graphics chip's programs are let go again (a browser has room for 16, and takes the map's away for a new one)
        lost = page.evaluate("""async () => { const made = [], g = HTMLCanvasElement.prototype.getContext, sel = Array.from(document.querySelectorAll('select')).find(x => Array.from(x.options).some(o => o.value === 'nebula'));
            HTMLCanvasElement.prototype.getContext = function(k) { const c = g.apply(this, arguments); if (k === 'webgl2' && c && !made.includes(c)) made.push(c); return c; };
            for (let i = 0; i < 6; i++) for (const t of ['nebula', 'antarctica', 'spiral', 'midnight']) { sel.value = t; sel.dispatchEvent(new Event('change', {bubbles: true})); await new Promise(f => setTimeout(f, 60)); }
            await new Promise(f => setTimeout(f, 500)); HTMLCanvasElement.prototype.getContext = g; return [ made.length, made.filter(c => !c.isContextLost()).length ]; }""")
        check("from style to style 24 times: no drawing context left open", lost[0] >= 12 and lost[1] == 0, lost)

        # The nebula and the galaxy: without a graphics chip (as here) a still picture; with one they are alive - the gas flows, the galaxy turns,
        # the stars twinkle, painted 30 times a second at most and not more often when the map moves - but not for people who ask for less motion
        def sky(pg):
            pg.add_style_tag(content=".lf-mapwrap .lf-fx,.lf-mapwrap > *:not(.lf-back),.lf-back canvas:last-child{visibility:hidden!important}")
            return lambda: Image.open(io.BytesIO(pg.locator(".lf-back").screenshot())).convert("L")

        def differ(a, b):
            d = ImageChops.difference(a, b).histogram()
            return sum(i * n for i, n in enumerate(d)) / sum(d)
        for theme, motion in (("nebula", "no-preference"), ("nebula", "reduce"), ("spiral", "no-preference"), ("spiral", "reduce")):
            c2 = browser.new_context(viewport={"width": 900, "height": 640}, reduced_motion=motion)
            c2.add_init_script("window.LF_TEST_MAPLIBRE_SHA256 = { 'maplibre-gl.mjs': '*', 'maplibre-gl-worker.mjs': '*', 'maplibre-gl.css': '*' }; localStorage.setItem('lobbyfence.theme', '\"" + theme + "\"');"
                               "{ const p = WebGL2RenderingContext.prototype, g = p.getParameter; p.getParameter = function(k) { return k === 0x1F01 ? 'ANGLE (a graphics chip)' : g.call(this, k); };"
                               " const v = p.viewport; window.painted = new Map(); p.viewport = function() { window.painted.set(this.canvas, (window.painted.get(this.canvas) || 0) + 1); return v.apply(this, arguments); }; }")
            routes(c2)
            p2 = c2.new_page()
            p2.on("pageerror", lambda e: errors.append(str(e)))
            p2.goto("http://router.test/#t=" + "a" * 32)
            p2.wait_for_function("document.querySelector('.lf-bk-live') && document.querySelector('.lf-bk-live').style.opacity === ''", timeout=60000)
            p2.wait_for_timeout(1000)
            shot = sky(p2)
            one = shot()
            lit = sum(one.histogram()[40:]) / (one.width * one.height)
            n = p2.evaluate("""async () => { const c = document.querySelector('.lf-bk-live'), n0 = window.painted.get(c), t0 = performance.now(); window.__map.fire('move', {}); const m = window.painted.get(c) - n0;
                await new Promise(f => setTimeout(f, 2000)); return { rate: (window.painted.get(c) - n0) / (performance.now() - t0) * 1000, moved: m, size: [c.width, c.height, c.clientWidth, c.clientHeight] }; }""")
            two = shot()
            n["lit"], n["change"] = round(lit, 2), round(differ(one, two), 2)
            if motion == "reduce":
                check("%s: stands still for people who ask for less motion" % theme, n["rate"] == 0 and n["change"] < 0.3 and lit > 0.15, n)
            else:
                check("%s: alive - it changes all the time, painted 30 times a second at most" % theme, 1 < n["rate"] <= 32 and n["moved"] == 0 and n["change"] > 1.5 and lit > 0.15 and n["size"][0] == n["size"][2], n)
            c2.close()
        check("no JavaScript errors", not errors, errors)
        browser.close()
    print("ALL THEME FX TESTS PASSED" if all(results) else "SOME THEME FX TESTS FAILED")
    return 0 if all(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
