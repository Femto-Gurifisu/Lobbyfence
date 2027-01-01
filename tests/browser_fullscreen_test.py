"""Full screen (the browser's real one) in the REAL LuCI framework: every window the page opens, its messages and its
drop-down lists show there - on a phone, on a computer, and with the page in a frame, as on ASUS and FreshTomato.
(A browser in full screen shows one element of the page and what is in it, nothing else.)
    usage: python3 browser_fullscreen_test.py <luci resources dir> <maplibre dist dir> [screenshot-dir]
"""
import pathlib
import re
import sys

from playwright.sync_api import sync_playwright

import browser_luci_save_test as base      # (the pretend router)

SHOTS = pathlib.Path(sys.argv[3]) if len(sys.argv) > 3 else None
check, results = base.check, base.results
PHONE = {"viewport": {"width": 390, "height": 844}, "device_scale_factor": 2, "is_mobile": True, "has_touch": True}
# LuCI's Bootstrap theme: a window sits at z-index 900, under the full page
THEME = ("#modal_overlay{position:fixed;top:0;bottom:0;background:rgba(0,0,0,.7);z-index:900;overflow:auto;opacity:0;visibility:hidden}"
         ".modal{width:90%;margin:5em auto;max-width:600px;background:#fff;color:#222;padding:1em;box-sizing:border-box}"
         "body.modal-overlay-active #modal_overlay{left:0;right:0;opacity:1;visibility:visible}")
WINDOWS = [("Check for updates", ".lf-update-check"), ("Ports…", ".lf-portsseen"), ("Change…", ".lf-changegame"), ("Devices…", "text=Devices…"), ("Debug…", "text=Debug…"),
           ("Servers file…", "text=Servers file…"), ("Manage lists…", "text=Manage lists…"), ("New zone…", "text=New zone…"), ("Delete zone", ".lf-bar >> text=Delete zone")]
# what is on the screen at the middle of `sel`: is it that element (or something in it)?
ON_TOP = """(sel) => { const m = [ ...document.querySelectorAll(sel) ].filter(e => e.getClientRects().length).pop(); if (!m) return 'not there';
    const r = m.getBoundingClientRect(), e = document.elementFromPoint(r.left + r.width / 2, Math.min(r.top + r.height / 2, innerHeight - 4));
    return e && (m.contains(e) || e === m) ? 'shown' : 'covered by ' + (e ? e.tagName + '.' + String(e.className).slice(0, 40) : 'nothing'); }"""


def into_view(q):
    # (the panel is written anew with every look at the router: a button can be another one a moment later)
    for left in (2, 1, 0):
        try:
            return q.scroll_into_view_if_needed()
        except Exception as e:
            if not left or "not attached" not in str(e):
                raise


def run(name, context, frame=False):
    class Phone(base.Router):
        CONTEXT = context
    with Phone(20) as r:
        page = win = r.page
        if frame:      # the page in a frame of the router's own page
            url = page.url
            page.route("http://127.0.0.1:*/frame", lambda q: q.fulfill(content_type="text/html", body='<body style="margin:0"><h1>Router</h1><iframe id="lf-frame" src="' + url +
                       '" allow="fullscreen; clipboard-write" allowfullscreen style="width:100%;height:700px;border:0"></iframe>'))
            page.goto(url.split("/cgi-bin/")[0] + "/frame")
            win = page.frame_locator("#lf-frame")
            f = next(x for x in page.frames if x != page.main_frame)
            f.wait_for_function("document.querySelector('.lf-app') && document.querySelector('.maplibregl-canvas') && document.querySelector('.lf-panel').innerText.includes('Running')", timeout=30000)
        else:
            f = page.main_frame
        f.add_style_tag(content=THEME)
        tap = (lambda q: q.tap()) if context.get("has_touch") else (lambda q: q.click())
        full = win.get_by_role("button", name="Full screen", exact=True)
        into_view(full)
        tap(full)
        page.wait_for_timeout(700)
        real = f.evaluate("!!document.fullscreenElement")
        check(name + ": Full screen is the browser's real one", real and f.evaluate("document.querySelector('.lf-app').classList.contains('lf-full')"))
        bad, left = [], []
        for title, sel in WINDOWS:
            b = win.locator(sel).first
            into_view(b)
            tap(b)
            page.wait_for_timeout(350)
            got = f.evaluate(ON_TOP, "#modal_overlay .modal")
            if got != "shown":
                bad.append(title + ": " + got)
            if SHOTS and title in ("Check for updates", "Ports…") and not frame:
                page.screenshot(path=str(SHOTS / ("full-%s-%s.png" % (name.split()[1], title.split()[0].strip("…").lower()))))
            f.evaluate("L.ui.hideModal()")
            page.wait_for_timeout(120)
            if not f.evaluate("!!document.fullscreenElement"):
                left.append(title)
        check(name + ": every window shows in full screen (updates, ports, devices, zones ...)", not bad, bad)
        check(name + ": ...and full screen stays on", not left, left)
        f.evaluate("L.ui.addNotification(null, E('p', {}, 'A message'), 'error')")
        page.wait_for_timeout(200)
        got = f.evaluate(ON_TOP, ".alert-message")
        check(name + ": a message shows in full screen", got == "shown", got)
        f.evaluate("document.querySelectorAll('.alert-message').forEach(m => m.remove())")
        if not context.get("has_touch"):      # (phones have a list of their own)
            win.locator(".lf-b-theme").click()
            page.wait_for_timeout(200)
            got = f.evaluate(ON_TOP, ".lf-pagelist")
            check(name + ": the page's drop-down lists open in full screen", got == "shown", got)
            page.keyboard.press("Tab")
        tap(win.get_by_role("button", name="Exit full screen"))
        page.wait_for_timeout(500)
        check(name + ": Exit full screen leaves it", f.evaluate("!document.fullscreenElement && !document.querySelector('.lf-app').classList.contains('lf-full')"))
        full = win.get_by_role("button", name="Full screen", exact=True)
        into_view(full)
        tap(full)
        page.wait_for_timeout(500)
        f.evaluate("document.fullscreenElement && document.exitFullscreen()")      # (Esc, or a phone's way back)
        page.wait_for_timeout(500)
        check(name + ": left the browser's own way: the page is as before", f.evaluate("!document.fullscreenElement && !document.querySelector('.lf-app').classList.contains('lf-full') && document.body.style.overflow === ''"))
        # the Borderless view (View menu): the map covers the page then too - also after full screen
        COVERED = "() => getComputedStyle(document.body).overflowY === 'hidden' && document.documentElement.clientWidth === innerWidth && document.querySelector('.lf-app').classList.contains('lf-full')"
        f.evaluate("document.body.style.minHeight = '3000px'")      # (a page long enough to scroll)
        view = win.get_by_role("button", name=re.compile("^View"))
        tap(view)
        page.wait_for_timeout(150)
        tap(win.get_by_text("Borderless", exact=True))
        page.wait_for_timeout(200)
        if win.get_by_text("Borderless", exact=True).is_visible():
            tap(view)                       # (the menu stays open to tick more than one)
        page.wait_for_timeout(200)
        before = f.evaluate(COVERED)
        gap = f.evaluate("() => { const n = document.querySelector('.lf-notice'), r = document.createRange(); r.selectNodeContents(n); return [ n.innerText.length, r.getBoundingClientRect().left ]; }")
        check(name + ": Borderless: the line under the buttons keeps a distance from the edge", gap[0] > 0 and gap[1] >= 6, gap)
        tap(win.get_by_role("button", name="Full screen", exact=True))
        page.wait_for_timeout(400)
        tap(win.get_by_role("button", name="Exit full screen"))
        page.wait_for_timeout(400)
        after = f.evaluate(COVERED)
        check(name + ": back from full screen to Borderless: no scroll bar of the page over the map", before and after, [before, after])
        f.evaluate("document.body.style.minHeight = ''")
        check(name + ": no error on the page", not r.errs, r.errs[:3])


def main():
    with sync_playwright() as pw:
        base.PW = pw
        run("a phone", PHONE)
        run("a computer", {"viewport": {"width": 1400, "height": 900}})
        run("a frame", {"viewport": {"width": 1200, "height": 900}}, frame=True)
    print(f"\n{sum(results)} passed, {len(results) - sum(results)} failed")
    sys.exit(0 if all(results) else 1)


if __name__ == "__main__":
    main()
