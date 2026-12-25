"""LobbyFence's scripts only use commands and options the router has. FreshTomato's, Asuswrt-Merlin's and DD-WRT's
BusyBox leave out many everyday ones - the first two's shell has no "command -v" either - and a missing command
fails quietly: with 1.5.1, updating from the page worked on neither, for want of "command -v" and sha256sum. Where one of them is used all the same, another way must be next to it.
An option can be missing as quietly: FreshTomato's sort takes -k and sorts by the whole line.
    usage: python3 router_commands_test.py
"""
import pathlib
import re
import subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
# not in the firmware (from its BusyBox configuration); ordinary words that also are commands left out
MISSING = {
    "FreshTomato": "base64 cksum comm command crontab fold fuser hexdump logname logread mkfifo mktemp nproc od pgrep pkill printenv readlink realpath "
                   "renice setsid sha1sum sha256sum sha512sum shuf stat stty sysctl taskset timeout truncate uniq unlink whoami xargs xxd",
    "Asuswrt-Merlin": "base64 cksum comm command fold fuser lsof mkfifo mktemp nproc od pgrep pkill printenv realpath setsid sha1sum sha256sum sha512sum "
                      "shuf stat sysctl tac taskset timeout truncate unlink whoami xxd",
    "DD-WRT": "base64 cksum comm crontab flock fold fuser logname logread lsof mktemp nproc od patch pgrep pkill printenv readlink realpath "
              "renice seq setsid sha1sum sha256sum sha512sum shuf split stat tac taskset timeout truncate unlink xxd zcat",
}
COMMON = ["files/usr/sbin/lobbyfence", "files/usr/share/lobbyfence/update.sh", "files/usr/share/lobbyfence/fw-ipt.sh", "freshtomato/functions.sh"]
FILES = {
    "FreshTomato": COMMON + ["freshtomato/lobbyfence", "freshtomato/install.sh", "freshtomato/www/lobbyfence.cgi"],
    "Asuswrt-Merlin": COMMON + ["asuswrt-merlin/lobbyfence", "asuswrt-merlin/install.sh", "files/usr/share/lobbyfence/fw-merlin.sh"],
    "DD-WRT": COMMON + ["ddwrt/lobbyfence", "ddwrt/install.sh", "ddwrt/mypage.sh", "ddwrt/www/cgi-bin/lobbyfence.cgi", "files/usr/share/lobbyfence/fw-ddwrt.sh"],
}
# used with another way next to it: the command, and what must be on the same line or the next two
FALLBACK = {"sha256sum": "openssl", "cksum": "md5sum", "od": "awk", "logread": "have logread"}
# options left out of one or the other (BusyBox's own settings: FEATURE_SORT_BIG, FEATURE_TR_CLASSES and so on)
OPTIONS = {
    "sort by a field": r"\bsort\s(?:[^|;)>]*\s)?-[a-zA-Z]*[ktcbdfiogMh]",
    "tr's [:classes:]": r"\btr\s[^|;)]*\[:",
    "find's -maxdepth, -mmin and so on": r"\bfind\s[^|;)]*-(?:maxdepth|mindepth|mmin|mtime|newer|size|delete)\b",
    "readlink -f": r"\breadlink\s+-",
    "parts of a second": r"\b(?:sleep|read\s+-t)\s+[0-9]*\.[0-9]",
    "getopts": r"\bgetopts\b",
    "dd status=": r"\bdd\s[^|;)]*status=",
    "date's %N": r"\bdate\s[^|;)]*%N",
    "$RANDOM": r"\$\{?RANDOM\b",
}
COMMAND = re.compile(r"(?:^|[|;&(`{])\s*(?:(?:then|do|else|elif|if|while|until|exec|!|have \S+ &&|[A-Z_]+=\S*)\s+)*([a-z][a-z0-9_-]*)\b(?![=(])")


def main():
    ok = True
    for fw, names in MISSING.items():
        missing, bad, other = set(names.split()), [], 0
        for f in FILES[fw]:
            lines = (ROOT / f).read_text().splitlines()
            for i, line in enumerate(lines):
                s = line.strip()
                if s.startswith("#"):
                    continue
                for w in COMMAND.findall(s):
                    if w not in missing:
                        continue
                    if w in FALLBACK and FALLBACK[w] in "\n".join(lines[i:i + 3]):
                        other += 1
                    else:
                        bad.append("%s:%d %s" % (f, i + 1, w))
        ok = ok and not bad
        print("%s: %s: no command its BusyBox doesn't have, or another way next to it (%d such)%s" % (
            "FAIL" if bad else "PASS", fw, other, " - " + ", ".join(bad) if bad else ""))
    bad = ["%s:%d %s" % (f, i + 1, what) for f in sorted(set(sum(FILES.values(), [])))
           for i, line in enumerate((ROOT / f).read_text().splitlines()) if not line.strip().startswith("#")
           for what, pattern in OPTIONS.items() if re.search(pattern, line)]
    ok = ok and not bad
    print("%s: none of the options one of them leaves out (%d kinds)%s" % ("FAIL" if bad else "PASS", len(OPTIONS), " - " + ", ".join(bad) if bad else ""))
    main_script = (ROOT / "files/usr/sbin/lobbyfence").read_text()
    helper = re.search(r"^largest_first\(\) \{\n.*?^\}\n", main_script, re.S | re.M)
    lines = "udp/9 5 -1 a\nudp/7 12 3 b\nudp/8 12 2147483700 c\ntcp/1 100 0 d  e\nudp/6 5 0 f\nudp/5 5 0 g\n"
    want = "tcp/1 100 0 d  e\nudp/8 12 2147483700 c\nudp/7 12 3 b\nudp/5 5 0 g\nudp/6 5 0 f\nudp/9 5 -1 a\n"
    got = subprocess.run(["sh", "-c", (helper.group(0) if helper else "") + "largest_first 2 3"], input=lines, capture_output=True, text=True).stdout
    ok = ok and got == want
    print("%s: sorted by number without them: the largest first, then by the second field%s" % (
        "PASS" if got == want else "FAIL", "" if got == want else " - " + repr(got)))
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
