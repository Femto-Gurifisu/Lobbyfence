"""The map themes' moving parts, in headless Chromium (the UniFi page as a
stand-in): they only ever move (transform) or fade (opacity) - nothing drawn
again frame after frame, no blending modes or filters on what moves; they all
change on one clock of 20 a second (steps()), and keep moving while nobody is
at the page.
    usage: python3 browser_theme_fx_test.py
"""
import json
import pathlib
import re

from playwright.sync_api import sync_playwright

import browser_map_test as bmt
import browser_unifi_layout_test as ul

ROOT = pathlib.Path(__file__).resolve().parent.parent
MAPJS = ROOT / "luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/map.js"
results = []
THEMES = ["winter", "galaxy", "cyberpunk", "storm", "arcade", "terminal", "pirate"]


def check(name, cond, detail=""):
    results.append(bool(cond))
    print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else " (%s)" % detail))


def frames(browser, page, ms):
    browser.start_tracing(page=page, categories=["disabled-by-default-devtools.timeline.frame", "viz"])
    page.wait_for_timeout(ms)
    ev = json.loads(browser.stop_tracing())
    ev = ev["traceEvents"] if isinstance(ev, dict) else ev
    return sum(1 for e in ev if e.get("name") == "DirectRenderer::DrawFrame")


def main():
    with sync_playwright() as p:
        browser = p.chromium.launch()
        ctx = browser.new_context(viewport={"width": 1400, "height": 900})
        ctx.add_init_script("window.LF_TEST_MAPLIBRE_SHA256 = { 'maplibre-gl.mjs': '*', 'maplibre-gl-worker.mjs': '*', 'maplibre-gl.css': '*' };"
                            "")
        ctx.route("http://router.test/**", ul.site)
        ctx.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl.mjs", lambda r: r.fulfill(content_type="text/javascript",
                  body=bmt.FAKE_MAPLIBRE, headers={"Access-Control-Allow-Origin": "*"}))
        ctx.route("https://unpkg.com/maplibre-gl@*/dist/*", lambda r: r.fulfill(content_type="text/css", body="",
                  headers={"Access-Control-Allow-Origin": "*"}))
        ctx.route("https://tiles.openfreemap.org/**", lambda r: r.fulfill(content_type="application/json",
                  body=json.dumps(bmt.FAKE_STYLE), headers={"Access-Control-Allow-Origin": "*"}))
        ctx.route("https://api.github.com/**", lambda r: r.fulfill(content_type="application/json", body='{"tag_name": "v1.5.1"}',
                  headers={"Access-Control-Allow-Origin": "*"}))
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
                document.querySelectorAll('.lf-fx *').forEach(el => {
                    const cs = getComputedStyle(el);
                    el.getAnimations().forEach(a => {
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
              "@media (prefers-reduced-motion:reduce){.lf-fx *{animation:none!important}}" in src)
        check("no JavaScript errors", not errors, errors)
        browser.close()
    print("ALL THEME FX TESTS PASSED" if all(results) else "SOME THEME FX TESTS FAILED")
    return 0 if all(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
