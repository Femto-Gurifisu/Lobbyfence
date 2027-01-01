"""Every text of the map page can be read in every map style, in headless
Chromium: its colour against what is behind it (WCAG's contrast ratio, at
least 4.5) - the bar, the panel and its small print, the three lists, a
server's card, the View menu, the lag simulator's help, a drawing's hint, the
welcome card, the search box's hint, warnings, errors and links, and the
effects' own text. Warnings and errors in the windows too, whose colours are
the router page's own (light or dark).  usage: python3 browser_text_test.py
"""
import json

from playwright.sync_api import sync_playwright

import browser_map_test as bmt

results = []
LEAST = 4.5
THEMES = ["winter", "midnight", "satellite", "light", "galaxy", "spiral", "nebula", "antarctica", "cyberpunk", "storm", "arcade", "pirate", "terminal"]
CORS = {"Access-Control-Allow-Origin": "*"}


def check(name, cond, detail=""):
    results.append(bool(cond))
    print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else " (%s)" % (detail,)))


# every text below `sel`: how much it stands out from what is behind it (a see-through
# background over the next one, opacity counted); a button that is switched off is left out
AUDIT = r"""(sel) => {
  const px = document.createElement('canvas'); px.width = px.height = 1;
  const cx = px.getContext('2d', { willReadFrequently: true });
  const rgba = c => { cx.clearRect(0, 0, 1, 1); cx.fillStyle = '#000'; cx.fillStyle = c; cx.fillRect(0, 0, 1, 1); const d = cx.getImageData(0, 0, 1, 1).data; return [ d[0], d[1], d[2], d[3] / 255 ]; };
  const over = (f, b) => [ 0, 1, 2 ].map(i => f[i] * f[3] + b[i] * (1 - f[3])).concat(1);
  const lum = c => { const s = c.slice(0, 3).map(v => { v /= 255; return v <= .03928 ? v / 12.92 : Math.pow((v + .055) / 1.055, 2.4); }); return .2126 * s[0] + .7152 * s[1] + .0722 * s[2]; };
  const ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); };
  const back = el => {
    const st = []; let b = [ 255, 255, 255, 1 ];
    for (let e = el; e; e = e.parentElement) { const c = rgba(getComputedStyle(e).backgroundColor); if (c[3] > 0) { st.push(c); if (c[3] >= .999) break; } }
    st.reverse().forEach(c => { b = over(c, b); });
    return b;
  };
  const out = [];
  let seen = 0;
  document.querySelectorAll(sel).forEach(root => {
    const w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    while (w.nextNode()) {
      const t = w.currentNode.nodeValue.trim(), el = w.currentNode.parentElement;
      if (!t || !el || /^(SCRIPT|STYLE|OPTION)$/.test(el.tagName) || el.closest(':disabled')) continue;
      const r = el.getBoundingClientRect(), cs = getComputedStyle(el);
      if (!r.width || !r.height || cs.visibility === 'hidden') continue;
      let op = 1; for (let e = el; e; e = e.parentElement) op *= +getComputedStyle(e).opacity;
      if (op < .05) continue;
      const bg = back(el), fg = rgba(cs.color); fg[3] *= op; seen++;
      out.push([ +ratio(over(fg, bg), bg).toFixed(2), t.slice(0, 40), String(el.className || el.tagName).slice(0, 40) ]);
    }
    root.querySelectorAll('input[placeholder],textarea[placeholder]').forEach(i => {
      const cs = getComputedStyle(i, '::placeholder'), bg = back(i), fg = rgba(cs.color); fg[3] *= +cs.opacity; seen++;
      out.push([ +ratio(over(fg, bg), bg).toFixed(2), 'hint: ' + i.placeholder.slice(0, 24), 'placeholder' ]);
    });
  });
  return { seen: seen, low: out.filter(x => x[0] < LEAST).sort((a, b) => a[0] - b[0]) };
}""".replace("LEAST", str(LEAST))

NOW = 1770000000
CONFIG = {"globals": {".name": "globals", ".type": "globals", "enabled": "1"},
          "game": {".name": "game", ".type": "zone", "label": "Fortnite", "game": "fortnite", "enabled": "1", "mode": "enforce",
                   "device": ["192.168.1.23"], "circle": ["38.8,-78.2,973"]}}
STATUS = {"version": "1.5.4", "enabled": True, "active": True, "updated": NOW, "interval": 20, "tc": True,
          "geo": {"last_ok": NOW - 60, "pending": 1, "error": ""},
          "zones": [{"id": "game", "label": "Fortnite", "enabled": True, "mode": "enforce", "strict": True, "region": True, "servers": 5, "inside": 2,
                     "outside": 2, "pending": 1, "unlocatable": 0, "packets": 0, "blocked": 0, "devices": ["192.168.1.23"], "macs": 0,
                     "allow": ["45.10.0.4"], "block": []}]}
FILES = {"/tmp/lobbyfence/status.json": json.dumps(STATUS),
         "/tmp/lobbyfence/game.servers": "".join("%s %d\n" % (s, NOW - 90) for s in (
             "45.10.0.1 in 40.71 -74.0 US", "45.10.0.4 in 39.04 -77.49 US", "80.20.0.3 out 50.11 8.68 DE", "80.20.0.4 out 50.11 8.68 DE",
             "80.20.0.9 pending - - --"))}
SAMPLES = """() => ['lf-warn', 'lf-bad', 'lf-link', 'lf-muted'].forEach(c => ['.lf-notice', '.lf-panel .lf-sec', '.lf-mapwrap .lf-prompt'].forEach(at => {
    const n = document.querySelector(at), s = document.createElement('span'); if (!n) return; s.className = c; s.textContent = 'sample ' + c; n.appendChild(s); }))"""


def main():
    with sync_playwright() as p:
        browser = p.chromium.launch()
        for where, size in (("a computer", {"width": 1440, "height": 900}), ("a phone", {"width": 390, "height": 844})):
            page = browser.new_page(viewport=size)
            errors = []
            page.on("pageerror", lambda e: errors.append(str(e)))
            page.route("http://router.test/", lambda r: r.fulfill(content_type="text/html", body=bmt.HARNESS.replace(
                '<meta charset="utf-8">', '<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">')))
            page.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl.mjs", lambda r: r.fulfill(content_type="text/javascript", body=bmt.FAKE_MAPLIBRE, headers=CORS))
            page.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl.css", lambda r: r.fulfill(content_type="text/css", body="", headers=CORS))
            page.route("https://unpkg.com/maplibre-gl@*/dist/maplibre-gl-worker.mjs", lambda r: r.fulfill(content_type="text/javascript", body="", headers=CORS))
            page.route("https://tiles.openfreemap.org/styles/positron", lambda r: r.fulfill(content_type="application/json", body=json.dumps(bmt.FAKE_STYLE), headers=CORS))
            page.route("https://api.github.com/**", lambda r: r.fulfill(content_type="application/json", body='{"tag_name": "v9.9.9"}', headers=CORS))
            for theme in THEMES:
                bmt.boot(page, CONFIG, FILES, {"lobbyfence": {"instances": {"i": {"running": True}}}},
                         storage={"lobbyfence.theme": json.dumps(theme), "lobbyfence.range": json.dumps("all")},
                         hints=[{"mac": "AA:BB:CC:00:11:22", "ip": "192.168.1.23", "name": "PS5"}])
                page.wait_for_timeout(150)
                low, seen = {}, 0

                def look(state, sel=".lf-app"):
                    nonlocal seen
                    r = page.evaluate(AUDIT, sel)
                    seen += r["seen"]
                    for k, text, cls in r["low"]:
                        low.setdefault((k, text, cls), state)

                look("start")
                for i in range(3):
                    page.evaluate("(i) => document.querySelectorAll('.lf-app .lf-tab')[i].click()", i)
                    look("list %d" % (i + 1))
                page.evaluate("[...document.querySelectorAll('.lf-app .lf-btn')].find(b => /^View/.test(b.textContent)).click()")
                look("View menu")
                page.keyboard.press("Escape")
                page.evaluate("document.querySelectorAll('.lf-laghead .lf-btn').forEach(b => b.click())")
                look("the lag simulator's help")
                page.evaluate("[...document.querySelectorAll('.lf-app .lf-btn')].find(b => /^Draw polygon/.test(b.textContent)).click()")
                page.evaluate(SAMPLES)
                look("drawing, warnings, errors, links")
                page.keyboard.press("Escape")
                # (a page without a zone: the welcome card)
                page.evaluate("(() => { const z = view.zone; view.zone = null; view.renderWelcome(); view.zone = z; })()")
                card = page.locator(".lf-welcome").count()
                look("the welcome card")
                check("%s on %s: every text stands out (%d checked)" % (theme, where, seen), not low and seen > 150 and card == 1, (seen, card, sorted(low.items())))
                if theme in ("arcade", "terminal"):
                    hud = page.evaluate("[...document.querySelectorAll('.lf-fx-ar-hud,.lf-fx-ar-coin,.lf-fx-prompt')].map(e => [ e.className, getComputedStyle(e).zIndex ])")
                    check("%s on %s: the effects' own text lies above the screen's dark edges" % (theme, where), hud and all(z == "1" for _, z in hud), hud)
            check("all the page's styles were looked at on %s" % where, page.evaluate("[...view.themeSelect.options].map(o => o.value)") == THEMES)
            # windows: in the router page's own colours, light or dark
            for name, bg, fg in (("white", "#ffffff", "#404040"), ("dark", "#222222", "#cccccc")):
                page.evaluate("""([bg, fg]) => { document.querySelectorAll('#lf-win').forEach(n => n.remove());
                    const w = document.createElement('div'); w.id = 'lf-win'; w.style.cssText = 'padding:20px;background:' + bg + ';color:' + fg;
                    ['lf-warn', 'lf-bad', 'lf-muted'].forEach(c => { const q = document.createElement('p'); q.className = c; q.textContent = 'sample ' + c; w.appendChild(q); });
                    document.body.appendChild(w); }""", [bg, fg])
                r = page.evaluate(AUDIT, "#lf-win")
                check("a %s window on %s: warnings and errors stand out" % (name, where), r["seen"] == 3 and not r["low"], r)
            check("no JavaScript errors on %s" % where, not errors, errors)
            page.close()
        browser.close()
    print("ALL TEXT TESTS PASSED" if all(results) else "SOME TEXT TESTS FAILED")
    return 0 if all(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
