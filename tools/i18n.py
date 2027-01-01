#!/usr/bin/env python3
"""LobbyFence's translations: the text of its pages, and the catalogs.

The pages are written in English. Text meant for people is marked in the
scripts with _('...') (or N_('...'), translated where it is used) and in the
HTML pages with data-lf-i18n (the element's text) or data-lf-i18n-title (its
title). i18n/<language>.json holds a
language's translations: { "English text": "translation", ... }, in the order
the text appears in the pages. The pages load it as i18n-<language>.json next
to lf-i18n.js (see the installers' file lists).

  python3 tools/i18n.py list              every text to translate, with where it is
  python3 tools/i18n.py check [lang...]   what each catalog lacks or has too much of,
                                          and placeholders (%s, %d, ...) that differ
  python3 tools/i18n.py update <lang>     add what <lang> lacks (as "") and drop what
                                          no page has any more, in the pages' order

SPDX-License-Identifier: GPL-3.0-or-later
"""
import html
import json
import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
I18N = REPO / "i18n"

# the files with text for people (scripts: _('...'); pages: data-lf-i18n)
SCRIPTS = [
    "luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/map.js",
    "luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/zones.js",
    "freshtomato/www/lobbyfence/settings.js",
    "freshtomato/www/lobbyfence/lf-shim.js",
    "freshtomato/www/lobbyfence/lf-app.js",
    "asuswrt-merlin/www/lobbyfence/lf-merlin.js",
]
# shell scripts that print a page (DD-WRT's My Page): $(t "...")
SHELL = ["ddwrt/mypage.sh"]
PAGES = [
    "asuswrt-merlin/www/lobbyfence/app.asp",
    "asuswrt-merlin/www/lobbyfence.asp",
    "freshtomato/www/lobbyfence/app.asp",
    "freshtomato/www/lobbyfence.asp",
    "ddwrt/www/index.html",
    "unifi/www/index.html",
    "mikrotik/www/index.html",
]

# _('...') - and N_('...'): text translated later, where it is used (the games' names)
CALL = re.compile(r"""(?<![\w$.])N?_\(\s*('(?:[^'\\\n]|\\.)*'|"(?:[^"\\\n]|\\.)*")\s*[,)]""")
ESC = {"n": "\n", "t": "\t", "r": "\r", "b": "\b", "f": "\f", "v": "\v", "0": "\0"}


def js_string(lit):
    """the text of a JavaScript string literal"""
    body, out, i = lit[1:-1], [], 0
    while i < len(body):
        c = body[i]
        if c != "\\":
            out.append(c)
            i += 1
            continue
        n = body[i + 1]
        if n == "u":
            out.append(chr(int(body[i + 2:i + 6], 16)))
            i += 6
        elif n == "x":
            out.append(chr(int(body[i + 2:i + 4], 16)))
            i += 4
        else:
            out.append(ESC.get(n, n))
            i += 2
    return "".join(out)


def norm(s):
    """as the pages look text up: spaces and line breaks tidied (LuCI does the same)"""
    return re.sub(r"[ \t\n]+", " ", s.strip())


def texts():
    """every text to translate, in order: { text: [ "file:line", ... ] }"""
    found = {}

    def add(s, where):
        s = norm(s)
        if s:
            found.setdefault(s, []).append(where)

    for rel in SHELL:
        src = (REPO / rel).read_text(encoding="utf-8")
        for m in re.finditer(r'\$\(t "((?:[^"\\]|\\.)*)"\)', src):
            add(re.sub(r'\\(.)', r'\1', m.group(1)), "%s:%d" % (rel, src.count("\n", 0, m.start()) + 1))
    for rel in SCRIPTS + PAGES:
        src = (REPO / rel).read_text(encoding="utf-8")
        name = rel
        for m in CALL.finditer(src):
            add(js_string(m.group(1)), "%s:%d" % (name, src.count("\n", 0, m.start()) + 1))
        if rel in PAGES:
            # <tag ... data-lf-i18n ...>text</tag>  (text without markup inside)
            for m in re.finditer(r"<(\w+)([^>]*\sdata-lf-i18n(?=[\s>=])[^>]*)>([^<]*)</\1>", src):
                attrs, text = m.group(2), m.group(3)
                v = re.search(r'\sdata-lf-i18n="([^"]*)"', attrs)
                add(html.unescape(v.group(1) if v and v.group(1) else text),
                    "%s:%d" % (name, src.count("\n", 0, m.start()) + 1))
            for m in re.finditer(r"<\w+[^>]*\sdata-lf-i18n-title[^>]*>", src):
                t = re.search(r'\stitle="([^"]*)"', m.group(0))
                if t:
                    add(html.unescape(t.group(1)), "%s:%d" % (name, src.count("\n", 0, m.start()) + 1))
    return found


PLACEHOLDER = re.compile(r"%(?:%|[-+ 0#]*\d*(?:\.\d+)?[sdifxXoceEgGqhj])")


def placeholders(s):
    return [p for p in PLACEHOLDER.findall(s) if p != "%%"]


def catalogs(langs=None):
    files = sorted(I18N.glob("*.json"))
    out = {}
    for f in files:
        if langs and f.stem not in langs:
            continue
        out[f.stem] = json.loads(f.read_text(encoding="utf-8"))
    return out


def problems(lang, cat, want):
    """what is wrong with one catalog: [ text, ... ]"""
    bad = []
    keys = set(norm(k) for k in cat)
    missing = [k for k in want if k not in keys]
    extra = [k for k in cat if norm(k) not in want]
    untranslated = [k for k, v in cat.items() if norm(k) in want and not v]
    for k in missing:
        bad.append("%s: missing: %r" % (lang, k))
    for k in extra:
        bad.append("%s: no page has this any more: %r" % (lang, k))
    for k in untranslated:
        bad.append("%s: not translated yet: %r" % (lang, k))
    for k, v in cat.items():
        if not v or norm(k) not in want:
            continue
        if not isinstance(v, str):
            bad.append("%s: not a text: %r" % (lang, k))
            continue
        if placeholders(k) != placeholders(v):
            bad.append("%s: placeholders differ (%s / %s): %r -> %r" % (lang, " ".join(placeholders(k)), " ".join(placeholders(v)), k, v))
    return bad


def main(argv):
    cmd = argv[1] if len(argv) > 1 else "check"
    want = texts()
    if cmd == "list":
        for k, where in want.items():
            print("%s\n    %s" % (json.dumps(k, ensure_ascii=False), ", ".join(where[:4]) + (" ..." if len(where) > 4 else "")))
        print("%d texts" % len(want))
        return 0
    if cmd == "check":
        bad = []
        for lang, cat in catalogs(argv[2:]).items():
            bad += problems(lang, cat, want)
        for b in bad:
            print(b)
        print("%d texts; %s" % (len(want), "%d problems" % len(bad) if bad else "every catalog complete"))
        return 1 if bad else 0
    if cmd == "update" and len(argv) == 3:
        lang = argv[2]
        f = I18N / ("%s.json" % lang)
        old = json.loads(f.read_text(encoding="utf-8")) if f.exists() else {}
        old = {norm(k): v for k, v in old.items()}
        new = {k: old.get(k, "") for k in want}
        I18N.mkdir(exist_ok=True)
        f.write_text(json.dumps(new, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
        print("%s: %d texts, %d to translate" % (f.relative_to(REPO), len(new), sum(1 for v in new.values() if not v)))
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
