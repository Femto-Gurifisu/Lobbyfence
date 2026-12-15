"""UniFi's sidebar entry (unifi/www/unifi-link.js) in headless Chromium, on a
stand-in for UniFi Network's sidebar whose icon style paints every icon one
colour: the entry is added once, links to LobbyFence's page in a new tab, isn't
shown as the page you're on, and shows LobbyFence's app icon in its own colours
(the globe on its dark rounded square, a green server inside, a red one outside);
a redrawn sidebar gets it back.
    usage: python3 browser_unifi_link_test.py
"""
import pathlib

from playwright.sync_api import sync_playwright

ROOT = pathlib.Path(__file__).resolve().parent.parent
results = []

PAGE = """<!DOCTYPE html><html><head><style>
  body { background: #1f2329; color: #aaa; font: 13px sans-serif; }
  nav ul { list-style: none; width: 56px; padding: 8px; }
  nav li a { display: flex; align-items: center; justify-content: center; height: 40px; color: #8a8f98; }
  .ico { width: 20px; height: 20px; }
  .ico, .ico * { fill: currentColor; stroke: currentColor; }
  li.active a { color: #4797ff; }
</style></head><body>
<nav><ul id="side">
  <li class="active"><a href="/network/default/dashboard" aria-current="page"><svg class="ico" viewBox="0 0 20 20"><rect x="3" y="3" width="14" height="14"/></svg></a></li>
  <li class="active"><a href="/network/default/settings" aria-current="page"><svg class="ico" viewBox="0 0 20 20"><circle cx="10" cy="10" r="7"/></svg></a></li>
</ul></nav>
<script>%s</script></body></html>"""


def check(name, cond, detail=""):
    results.append(bool(cond))
    print(("PASS: " if cond else "FAIL: ") + name + ("" if cond else " (%s)" % detail))


def main():
    js = (ROOT / "unifi/www/unifi-link.js").read_text().replace("@LFURL@", "http://192.168.0.1:8095/")
    with sync_playwright() as p:
        browser = p.chromium.launch()
        page = browser.new_page(viewport={"width": 240, "height": 200})
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.set_content(PAGE % js)
        page.wait_for_timeout(200)
        e = page.evaluate("""() => { const li = document.getElementById('lobbyfence-sidebar-link'), a = li && li.querySelector('a'),
            fill = (sel) => getComputedStyle(li.querySelector(sel)).fill;
            return li && { n: document.querySelectorAll('#lobbyfence-sidebar-link').length, href: a.getAttribute('href'), target: a.target,
                current: a.hasAttribute('aria-current') || li.classList.contains('active'), last: li === li.parentNode.lastElementChild,
                green: fill('circle[cx="214"][r="32"]'), red: fill('circle[cx="352"]'), globe: fill('svg > circle[r="168"]'), grid: getComputedStyle(li.querySelector('ellipse')).stroke, gridFill: getComputedStyle(li.querySelector('ellipse')).fill,
                square: fill('svg > rect'), rx: li.querySelector('svg > rect').getAttribute('rx'),
                stops: Array.prototype.map.call(li.querySelectorAll('#lf-icon-bg stop'), (s) => getComputedStyle(s).stopColor).join(' '),
                w: Math.round(li.querySelector('svg').getBoundingClientRect().width) }; }""")
        check("the entry added once, at the end of the sidebar", e and e["n"] == 1 and e["last"], e)
        check("it opens LobbyFence's page in a new tab", e and e["href"] == "http://192.168.0.1:8095/" and e["target"] == "_blank", e)
        check("not shown as the page you're on", e and not e["current"], e)
        check("LobbyFence's globe in its own colours (UniFi's one-colour icon style doesn't paint over it)",
              e and e["green"] == "rgb(34, 197, 94)" and e["red"] == "rgb(239, 68, 68)" and e["globe"] == "rgb(24, 33, 45)"
              and e["grid"] == "rgb(58, 74, 95)" and e["gridFill"] == "none", e)
        check("on the app icon's dark rounded square (its gradient, not UniFi's icon colour)",
              e and e["square"] == 'url("#lf-icon-bg")' and e["rx"] == "112" and e["stops"] == "rgb(30, 42, 61) rgb(13, 19, 28)", e)
        check("as big as UniFi's own icons (their class kept)", e and e["w"] == 20, e)
        page.screenshot(path="/tmp/unifi_link.png")
        page.evaluate("() => { const ul = document.getElementById('side'); ul.innerHTML = ul.innerHTML.replace(/<li id=\"lobbyfence-sidebar-link\"[\\s\\S]*<\\/li>/, ''); }")
        page.evaluate("() => document.getElementById('lobbyfence-sidebar-link') && document.getElementById('lobbyfence-sidebar-link').remove()")
        page.wait_for_timeout(200)
        check("UniFi redraws its sidebar: the entry comes back, once",
              page.evaluate("document.querySelectorAll('#lobbyfence-sidebar-link').length") == 1)
        check("no JavaScript errors", not errors, errors)
        browser.close()
    print("ALL UNIFI LINK TESTS PASSED" if all(results) else "SOME UNIFI LINK TESTS FAILED")
    return 0 if all(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
