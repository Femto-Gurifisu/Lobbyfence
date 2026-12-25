#!/usr/bin/env python3
"""The Asus installer writes "_T" for "[" in LobbyFence's scripts (asuswrt-merlin/shell-test.sh:
that firmware's shell starts a program for every "["). Checked here:
  - _T gives what "[" gives, for thousands of texts and numbers (odd ones too), in each shell named
  - every place that would be changed is a command: not text, a comment, a pattern or a here-document,
    and not in a script in quotes for another shell (which wouldn't know _T)
  - the scripts as they are installed: the function is there, no "[" is left where a command
    stands, and the shells read them without a complaint
  usage: merlin_shell_test.py <shell or busybox> [more...]"""
import os, re, subprocess, sys, tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
FAIL = []


def check(name, ok, detail=""):
    print(("PASS: " if ok else "FAIL: ") + name + ("" if ok else " - " + str(detail)[:900]))
    if not ok:
        FAIL.append(name)


def sh(shell, *args, **kw):
    cmd = [shell, "sh", *args] if "busybox" in os.path.basename(shell) else [shell, *args]
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


COMPARE = r'''
. "$1"
n=0; bad=0
both() { # the arguments of [ without the closing ]
	[ "$@" ] 2>/dev/null; a=$?; _T "$@" ] 2>/dev/null; b=$?
	n=$((n + 1)); if [ "$a" != "$b" ]; then bad=$((bad + 1)); echo "DIFFERENT: [ $* ] $a, _T $b"; fi
}
nl='
'
for x in '' a b '*' '?' '[a]' 'a*' '\' 'a\b' '\*' '"' "'" ' ' 'a b' "$nl" "a$nl" '-n' '!' '=' '(' ']' ';' '$x' '~' é '#'; do
	for y in '' a b '*' '?' '[a]' 'a*' '\' 'a\b' '\*' '"' "'" ' ' 'a b' "$nl" "a$nl" '-n' '!' '=' '(' ']' ';' '$x' '~' é '#'; do
		both "$x" = "$y"; both "$x" != "$y"
	done
	both -n "$x"; both -z "$x"
done
for x in 0 1 2 9 10 007 08 09 00 -1 -5 '' x 1.5 ' 5' '5 ' +3 999999999 1000000000 1798106000 1999999999 2000000000 2147483647 2147483648 3000000000 4294967296 99999999999 9223372036854775807; do
	for y in 0 1 2 9 10 007 08 09 00 -1 -5 '' x 1.5 ' 5' +3 999999999 1000000000 1798106001 1999999999 2000000000 2147483647 2147483648 3000000000 4294967296 99999999999 9223372036854775807; do
		for o in -eq -ne -lt -le -gt -ge; do both "$x" $o "$y"; done
	done
done
both -f /etc/passwd; both -d /etc; both ! -f /etc; both -e /nope; both a; both ''; both ! a = b; both ! -n ''
both 1 -lt 2 -a 3 -lt 4; both 1 -gt 2 -o 3 -lt 4; both -s /etc/passwd; both -x /bin/sh; both
echo "$n compared, $bad different"
'''

PLACE = re.compile(r'(?:^|(?<=[\s(;{]))\[ ', re.M)
BEFORE = re.compile(r'(?:^|[;({!]|&&|\|\||\||\b(?:if|then|else|elif|while|until|do|time)|&)\s*$')
PATTERN = re.compile(r'(?:^|;;|\bin)\s*[^\s()$`][^()$`]*\)\s*$')      # a case pattern: "abc) [ ... ]"


def contexts(t):
    """what each character of a shell script is part of: 'c' / 'c(' code, 's' '...', 'd' "...", '#' a comment, 'h' a here-document, 'v' ${...}, 'a' $((...))"""
    out = [''] * len(t)
    stack = ['c']; depth = []; here = []
    i = 0; n = len(t)
    while i < n:
        c = t[i]; m = stack[-1]
        out[i] = m
        if m == 's':
            if c == "'": stack.pop()
            i += 1; continue
        if m == '#':
            if c == '\n': stack.pop(); continue
            i += 1; continue
        if c == '\\':
            if i + 1 < n: out[i + 1] = m
            i += 2; continue
        if m == 'd':
            if c == '"': stack.pop(); i += 1; continue
            if t.startswith('$((', i): stack.append('a'); i += 3; depth.append(0); continue
            if t.startswith('$(', i): stack.append('c('); i += 2; continue
            if t.startswith('${', i): stack.append('v'); i += 2; continue
            i += 1; continue
        if m == 'v':
            if c == '}': stack.pop(); i += 1; continue
            if c == "'":
                if 'd' not in stack: stack.append('s')      # (inside "${...}" a single quote is only a character)
                i += 1; continue
            if c == '"': stack.append('d'); i += 1; continue
            if t.startswith('$(', i): stack.append('c('); i += 2; continue
            if t.startswith('${', i): stack.append('v'); i += 2; continue
            i += 1; continue
        if m == 'a':
            if t.startswith('))', i) and depth[-1] == 0: stack.pop(); depth.pop(); i += 2; continue
            if t.startswith('$(', i): stack.append('c('); i += 2; continue
            if c == '(': depth[-1] += 1
            if c == ')': depth[-1] -= 1
            i += 1; continue
        if c == "'": stack.append('s'); i += 1; continue
        if c == '"': stack.append('d'); i += 1; continue
        if c == '#' and (i == 0 or t[i - 1] in ' \t\n;('): stack.append('#'); continue
        if t.startswith('$((', i): stack.append('a'); depth.append(0); i += 3; continue
        if t.startswith('$(', i): stack.append('c('); i += 2; continue
        if t.startswith('${', i): stack.append('v'); i += 2; continue
        if c == '(' and m == 'c(': stack.append('c('); i += 1; continue
        if c == ')' and m == 'c(':
            # (the ")" of a case pattern inside $( ) closes nothing)
            line = t[t.rfind('\n', 0, i) + 1:i]; before = t[max(0, i - 400):i]
            if re.search(r'(?:\bin|;;|\n|^)\s*[^()\s][^()]*$', line) and re.search(r'\bcase\b', before) and ';;' in t[i:i + 200] \
                    and not re.search(r'\besac\b', before[before.rfind('case'):]):
                i += 1; continue
            stack.pop(); i += 1; continue
        if t.startswith('<<', i) and not t.startswith('<<<', i):
            w = re.match(r'<<(-?)\s*(["\']?)(\w+)\2', t[i:])
            if w: here.append((w[3], w[1]))
            i += 2; continue
        if c == '\n' and here:
            for word, dash in here:
                e = re.compile('^' + (r'\t*' if dash else '') + re.escape(word) + '$', re.M).search(t, i + 1)
                end = e.end() if e else n
                for k in range(i + 1, end): out[k] = 'h'
                i = end
            here = []; continue
        i += 1
    return out


def places(t):
    """the places the installer changes, and those of them that are no command"""
    ctx = contexts(t); total = 0; wrong = []
    for m in PLACE.finditer(t):
        total += 1
        line = t[t.rfind('\n', 0, m.start()) + 1:m.start()]
        if ctx[m.start()] not in ('c', 'c(') or not (BEFORE.search(line) or PATTERN.search(line)):
            ln = t.count('\n', 0, m.start()) + 1
            wrong.append("line %d (%s): %s" % (ln, ctx[m.start()], t.split('\n')[ln - 1].strip()[:160]))
    return total, wrong


def main():
    shells = sys.argv[1:] or ["/bin/sh"]
    fn = REPO / "asuswrt-merlin/shell-test.sh"
    for s in shells:
        r = sh(s, "-c", COMPARE, "x", str(fn))
        check("_T gives what [ gives: %s (%s)" % ((r.stdout.strip().split("\n") or ["?"])[-1], "/".join(s.split("/")[-2:])),
              re.search(r"^\d{4,} compared, 0 different$", r.stdout, re.M) and not r.stderr, r.stdout[-600:] + r.stderr[-300:])

    # what the installer changes: from its own line
    inst = (REPO / "asuswrt-merlin/install.sh").read_text()
    m = re.search(r"^\tscript\(\) \{.*\}$", inst, re.M)
    which = re.search(r"^\t+(\S+\)) script ", inst, re.M)
    files = [f.split(":")[:2] for f in re.findall(r"^(\S+:\S+:\d+)$", inst, re.M)]
    pats = which[1].rstrip(")").split("|") if which else []
    scripts = [(a, b) for a, b in files if any(Path(b).match(p) if "*" in p else b == p for p in pats)]
    check("the installer changes its scripts, the learning loop's among them (%d files)" % len(scripts),
          m and any(b == "bin/lobbyfence-main" for a, b in scripts) and any(b == "lobbyfence" for a, b in scripts) and len(scripts) >= 5, (bool(m), pats, scripts))
    if not m or not scripts:
        return
    total = 0; wrong = []
    for a, b in scripts:
        n, w = places((REPO / a).read_text())
        total += n; wrong += [a + " " + x for x in w]
    check("all %d places it changes are commands" % total, total > 500 and not wrong, "\n".join(wrong))
    with tempfile.TemporaryDirectory() as d:
        out = {}
        for a, b in scripts:
            r = subprocess.run(["/bin/sh", "-c", m[0].strip() + '\nscript "$1"', "x", str(REPO / a)], capture_output=True, text=True, env={**os.environ, "SRC": str(REPO)})
            p = Path(d) / b.replace("/", "_"); p.write_text(r.stdout); out[b] = p
        left = [b for b, p in out.items() if places(p.read_text())[0] != places(fn.read_text())[0]]
        missing = [b for b, p in out.items() if p.read_text().count("\n_T() {\n") != 1 or not p.read_text().startswith("#!") and b in ("lobbyfence", "bin/lobbyfence-main")]
        check("as installed: the function is in each script once, and no [ is left where a command stands", not left and not missing, (left, missing))
        bad = []
        for s in shells:
            for b, p in out.items():
                r = sh(s, "-n", str(p))
                if r.returncode or r.stderr: bad.append((s, b, r.stderr[:200]))
        check("the shells read the installed scripts without a complaint", not bad, bad)


main()
sys.exit(1 if FAIL else 0)
