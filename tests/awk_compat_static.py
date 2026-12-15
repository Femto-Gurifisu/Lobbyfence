#!/usr/bin/env python3
"""awk that every router's BusyBox reads the same way.

BusyBox 1.33 (OpenWrt 21.02 - GL.iNet's firmware 4.x) takes a name followed by
blanks and "(" for a function call: out = out (n ? "," : "") x stops the whole
program with "Call to undefined function". BusyBox 1.34 and later, gawk and mawk
read that as joining out and (...), and take a call to one of the program's own
functions only without the blank: f(x). So in the awk LobbyFence puts on a
router (the .awk files and every awk program in its scripts) a name never comes
right before blanks and "(", unless it is a keyword, a built-in function or the
name in a "function f (...)" line.

Fails on:
  * a name followed by blanks and "(" (BusyBox 1.33 reads a call)
  * a call to the program's own function with blanks before "(" (BusyBox 1.34+,
    gawk and mawk read a variable)
  usage: awk_compat_static.py [repo]
"""
import re
import sys
from pathlib import Path

REPO = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent)

AWK_FILES = ["files/usr/share/lobbyfence/lobbyfence.awk", "freshtomato/conf.awk"]
SCRIPTS = [
    "install.sh", "files/etc/init.d/lobbyfence", "files/usr/sbin/lobbyfence",
    "files/usr/share/lobbyfence/fw-nft.sh", "files/usr/share/lobbyfence/fw-ipt.sh",
    "files/usr/share/lobbyfence/fw-ddwrt.sh", "files/usr/share/lobbyfence/fw-merlin.sh",
    "freshtomato/install.sh", "freshtomato/lobbyfence", "freshtomato/functions.sh",
    "freshtomato/www/lobbyfence.cgi", "freshtomato/modules/build-netem.sh",
    "ddwrt/install.sh", "ddwrt/lobbyfence", "ddwrt/mypage.sh", "ddwrt/www/cgi-bin/lobbyfence.cgi",
    "asuswrt-merlin/install.sh", "asuswrt-merlin/lobbyfence", "asuswrt-merlin/lagd/build.sh",
]

KEYWORDS = set("""if else while for do in return getline print printf function func delete
exit next nextfile break continue BEGIN END""".split())
BUILTINS = set("""length substr index split sub gsub match sprintf sin cos atan2 exp log
sqrt int rand srand tolower toupper system close fflush and or xor compl lshift rshift
strftime systime mktime gensub""".split())


def programs(rel, text):
    """(first line, program) of the awk programs in a file: the whole file for
    a .awk file, else each awk '...' in the script (-f programs are the .awk files)"""
    if rel.endswith(".awk"):
        yield 1, text
        return
    for m in re.finditer(r"(?<![\w./$-])awk\b", text):
        i, n = m.end(), len(text)
        while i < n:
            while i < n and text[i] in " \t":
                i += 1
            if text.startswith("\\\n", i):
                i += 2
                continue
            if i < n and text[i] == "-":
                j = i
                while j < n and text[j] not in " \t\n'\"":
                    j += 1
                opt, i = text[i:j], j
                if opt.startswith("-f"):
                    i = n  # a program from a file
                    break
                if opt in ("-v", "-F"):
                    while i < n and text[i] in " \t":
                        i += 1
                # the option's value: words and quoted pieces
                while i < n and text[i] not in " \t\n;|&)":
                    if text[i] == "'":
                        i = text.index("'", i + 1) + 1
                    elif text[i] == '"':
                        k = i + 1
                        while text[k] != '"':
                            k += 2 if text[k] == "\\" else 1
                        i = k + 1
                    else:
                        i += 1
                continue
            break
        if i < n and text[i] == "'":
            parts, j = [], i + 1
            while True:
                k = text.index("'", j)
                parts.append(text[j:k])
                if text.startswith("\\''", k + 1):  # '\'' - a quote inside the program
                    parts.append("'")
                    j = k + 4
                    continue
                break
            yield text.count("\n", 0, i) + 1, "".join(parts)


def blank_out(prog):
    """the program with strings, regular expressions and comments emptied
    (line breaks kept, so line numbers still match)"""
    out, i, n, last = [], 0, len(prog), "op"
    while i < n:
        c = prog[i]
        if c == "#":
            while i < n and prog[i] != "\n":
                i += 1
            continue
        if c == '"':
            j = i + 1
            while j < n and prog[j] != '"':
                j += 2 if prog[j] == "\\" else 1
            out.append('""' + "\n" * prog[i:j].count("\n"))
            i, last = j + 1, "operand"
            continue
        if c == "/" and last != "operand":
            j, bracket = i + 1, False
            while j < n and (prog[j] != "/" or bracket):
                if prog[j] == "\\":
                    j += 2
                    continue
                if prog[j] == "[":
                    bracket = True
                elif prog[j] == "]":
                    bracket = False
                j += 1
            out.append("//")
            i, last = j + 1, "operand"
            continue
        m = re.match(r"[A-Za-z_]\w*|\d+(\.\d*)?([eE][+-]?\d+)?", prog[i:])
        if m:
            w = m.group(0)
            out.append(w)
            i += len(w)
            last = "op" if w in KEYWORDS else "operand"
            continue
        if prog.startswith("++", i) or prog.startswith("--", i):
            out.append(prog[i:i + 2])
            i += 2
            continue
        if c in ")]":
            last = "operand"
        elif not c.isspace():
            last = "op"
        out.append(c)
        i += 1
    return "".join(out)


problems = []
for rel in AWK_FILES + SCRIPTS:
    path = REPO / rel
    if not path.exists():
        continue
    text = path.read_text(encoding="utf-8", errors="replace")
    lines = text.split("\n")
    for first, prog in programs(rel, text):
        code = blank_out(prog)
        own = set(re.findall(r"\bfunc(?:tion)?\s+([A-Za-z_]\w*)", code))
        for m in re.finditer(r"(?<![\w.])([A-Za-z_]\w*)(?:[ \t]|\\\n)+\(", code):
            name = m.group(1)
            if name in KEYWORDS or name in BUILTINS:
                continue
            if re.search(r"\bfunc(?:tion)?\s+$", code[max(0, m.start() - 12):m.start()]):
                continue
            ln = first + code.count("\n", 0, m.start())
            why = ("a call to its own function with a blank before ( - BusyBox 1.34+, gawk and mawk read a variable"
                   if name in own else "a name, blanks and ( - BusyBox 1.33 reads a function call")
            problems.append(f"{rel}:{ln}: {name}: {why}\n    {lines[ln - 1].strip()}")

for p in problems:
    print("FAIL:", p)
if problems:
    sys.exit(1)
print("PASS: awk programs read the same by BusyBox 1.33 and 1.34+, gawk and mawk")
