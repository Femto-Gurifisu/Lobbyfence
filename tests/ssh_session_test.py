"""LobbyFence started from an SSH window. Run python3 tests/ssh_session_test.py <busybox> [package-root [firmware ...]]

The window is a real terminal session. Its shell has no job control, as on Asuswrt-Merlin: everything
typed there is in the window's own process group and gets its SIGHUP when it closes.
  - the learning loop started there goes on after the window closed (no "crash", nothing restarted)
  - a restart whose window closes half way still ends with LobbyFence on (loop, watchdog)
  - an install whose window closes half way still ends with LobbyFence installed and on
  - an add-on's programs (/opt: Entware, first in such a session's PATH) come after the router's own,
    and what another program answered about the firewall is forgotten at the next start
The real scripts of all four firmwares, with stand-ins for the firewall and the router's tools. Run it with
Merlin's own BusyBox too ("merlin" only): 1.25 minds SIGHUP again in every script it starts.
"""
import os
from pathlib import Path
import pty
import shutil
import signal
import subprocess
import sys
import tempfile
import time

BB = str(Path(shutil.which(sys.argv[1] if len(sys.argv) > 1 else "busybox")).resolve())
ROOT = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else Path(__file__).resolve().parents[1]
SHARE = ROOT / "files/usr/share/lobbyfence"
FIRMWARES = {"merlin": "asuswrt-merlin", "ipt": "freshtomato", "ddwrt": "ddwrt", "unifi": "unifi"}
WANTED = sys.argv[3:] or list(FIRMWARES)
failed = 0


def check(ok, text, more=""):
    global failed
    print(("PASS: " if ok else "FAIL: ") + text + ("" if ok else f"  [{more}]"))
    failed += not ok


def script(path, text):
    path.write_text(text, encoding="utf8")
    path.chmod(0o755)


class Router:
    """One firmware's LobbyFence in a folder of its own, every tool a stand-in."""

    def __init__(self, wd, fw):
        self.wd, self.fw, self.run, self.home = wd, fw, wd / "run", wd / "home"
        for d in ("bin", "bb", "run", "home/bin", "home/share", "home/www/lobbyfence", "home/data", "cron", "www"):
            (wd / d).mkdir(parents=True)
        for a in subprocess.run([BB, "--list"], capture_output=True, text=True).stdout.split():
            if a not in ("logger", "ip", "tc", "insmod", "modprobe"):
                (wd / "bb" / a).symlink_to(BB)
        if not (wd / "bb/sh").exists():
            (wd / "bb/sh").symlink_to(BB)
        for t in ("iptables ip6tables iptables-restore ip6tables-restore ipset ip tc modprobe insmod lighttpd curl "
                  "wget conntrack fc flock").split():
            script(wd / "bin" / t, "#!/bin/sh\nexit 0\n")
        script(wd / "bin/nvram", '#!/bin/sh\n[ "$1 $2" = "get lan_ipaddr" ] && echo 192.168.1.1\nexit 0\n')
        script(wd / "bin/logger", f'#!/bin/sh\nshift 4; echo "$*" >> {wd}/syslog\n')
        # (the pause: the moment the window closes in the middle of a restart)
        script(wd / "bin/cru", f'#!/bin/sh\ncase "$1" in a) echo on > {wd}/cru;; d) echo off > {wd}/cru; [ ! -f {wd}/slow ] || sleep 1;; esac\n')
        for f in list(SHARE.iterdir()) + [ROOT / "freshtomato/functions.sh", ROOT / "freshtomato/conf.awk"]:
            (self.home / "share" / f.name).symlink_to(f)
        (wd / "conf").write_text("config globals 'globals'\n\toption enabled '1'\n\toption interval '20'\n"
                                 f"\toption data_dir '{self.home}/data'\n", encoding="utf8")
        self.main, self.svc = self.home / "bin/lobbyfence-main", self.home / "lobbyfence"
        for src, dst in ((ROOT / "files/usr/sbin/lobbyfence", self.main), (ROOT / FIRMWARES[fw] / "lobbyfence", self.svc)):
            script(dst, src.read_text(encoding="utf8").replace("#!/bin/sh", f"#!{wd}/bb/sh", 1))
        self.path = f"{wd}/bin:{wd}/bb:/usr/bin:/bin"
        self.env = {
            "PATH": self.path, "LF_HOME": str(self.home), "LF_RUN": str(self.run), "LF_CONF_FILE": str(wd / "conf"),
            "LF_IPV6": "0", "LF_CROND": str(wd / "cron"), "LF_WWWUSER": str(wd / "www"), "LF_WWWEXT": str(wd / "www"),
            "LF_CUSTOM_SETTINGS": str(wd / "settings"), "LF_MENU_JS": str(wd / "no-menu.js"), "LF_MENU_TMP": str(wd / "menu.js"),
            "LF_HELPER": str(wd / "no-helper"), "LF_TOMATO_JS": str(wd / "no-tomato.js"), "LF_LEASES": str(wd / "leases"),
            "LF_UNIFI_HTTP": str(wd / "no-unifi"), "LF_UNIFI_PORTAL": str(wd / "no-unifi"), "LF_ETC_TZ": str(wd / "no-tz"),
            "LF_LIGHTTPD": "lighttpd", "LF_REPORT_URL": "http://127.0.0.1:9/", "HOME": str(wd), "TERM": "dumb"}
        (wd / "leases").touch()

    def read(self, name):
        try:
            return (self.wd / name).read_text(encoding="utf8", errors="replace")
        except OSError:
            return ""

    def loop(self):
        """the learning loop's pid while it runs"""
        pid = self.read("run/daemon.alive").split(" ")[0]
        try:
            line = Path(f"/proc/{pid}/cmdline").read_bytes().replace(b"\0", b" ").decode()
        except OSError:
            return 0
        return int(pid) if pid and f"{self.main} daemon " in line else 0

    def window(self, command):
        """types a command in a new window; closing the returned file closes it"""
        pid, fd = pty.fork()
        if pid == 0:
            os.execve(BB, ["sh", "-c", command + "; echo ready > " + str(self.wd / "ready") + "; read end"], self.env)
        self.shell = pid
        return fd

    def close(self, fd):
        os.close(fd)
        try:
            os.waitpid(self.shell, 0)
        except ChildProcessError:
            pass

    def do(self, *args, **env):
        return subprocess.run([str(self.svc), *args], env=dict(self.env, **env), capture_output=True, text=True,
                              stdin=subprocess.DEVNULL, timeout=90)

    def until(self, what, seconds=30):
        end = time.time() + seconds
        while time.time() < end:
            got = what()
            if got:
                return got
            time.sleep(.05)
        return what()

    def end(self):
        self.do("stop")
        pid = self.loop()
        if pid:
            os.kill(pid, signal.SIGKILL)


def watchdog_on(r):
    if r.fw in ("merlin", "ipt"):
        return r.read("cru").strip() == "on"
    return any("watchdog" in p.read_text(encoding="utf8") for p in (r.wd / "cron").iterdir() if p.is_file())


def windows(r):
    fw = r.fw
    fd = r.window(f"{r.svc} start")
    r.until(lambda: r.read("ready") and r.loop() and "waiting for the next pass" in r.read("run/phase"))
    pid = r.loop()
    tty_group = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[2:6] if pid else []
    check(bool(pid) and tty_group[0] == tty_group[3], f"{fw}: the loop runs, in the window's own process group",
          (pid, tty_group, r.read("syslog")[-600:], r.read("run/daemon.err")))
    r.close(fd)
    time.sleep(1.2)
    check(bool(pid) and r.loop() == pid, f"{fw}: it goes on after the window closed", (pid, r.loop()))
    r.do("watchdog")
    time.sleep(.6)
    check(r.loop() == pid and "was not running" not in r.read("run/log") and not r.read("run/crash.log") and
          not r.read("home/data/crash.log"), f"{fw}: nothing to restart, no crash on record", r.read("run/log")[-500:])

    # the window closes between a restart's stop and its start
    (r.wd / "ready").unlink(missing_ok=True)
    (r.wd / "slow").touch()
    fd = r.window(f"{r.svc} restart")
    r.until(lambda: r.loop() != pid, 40)
    r.close(fd)
    new = r.until(lambda: r.loop() not in (0, pid) and r.loop(), 40)
    r.until(lambda: "started" in r.read("run/log").split("intentional restart")[-1] and not (r.run / "svc.lock").exists(), 20)
    check(bool(new) and watchdog_on(r) and not (r.wd / "ready").exists(), f"{fw}: a restart whose window closed half way still "
          "ends with LobbyFence on", (pid, new, watchdog_on(r), r.read("run/log")[-600:]))
    check("intentional restart" in r.read("run/log") and not r.read("run/crash.log") and not r.read("home/data/crash.log"),
          f"{fw}: and it stopped cleanly on the way", r.read("run/log")[-500:])
    r.do("stop")
    check(not r.loop() and not r.read("run/daemon.alive"), f"{fw}: stop still stops it")


def programs(r):
    """the order programs are looked for in, and the answers of another one"""
    fw, asks = r.fw, str(r.wd / "asks")
    script(Path(asks), f"#!{r.wd}/bb/sh\n" + r'''
case "$1" in
	status) echo "$PATH";;
	apply) ls "$LF_RUN" | grep -c -e '^target\.' -e '^xtw\.' -e '^skiplog\.' > "$LF_RUN/../kept";;
	daemon) sleep 5;;
esac
''')
    plain, more = r.path, ":/usr/sbin:/sbin:/usr/bin:/bin" if fw in ("ddwrt", "unifi") else ""
    out = r.do("status", LF_MAIN=asks).stdout.strip()
    check(out == plain + more, f"{fw}: without an add-on the order of the programs stays as it is", out)
    if fw == "unifi":
        return
    bin_, rest = plain.split(":", 1)
    out = r.do("status", LF_MAIN=asks, PATH=f"/opt/bin:/opt/sbin:{bin_}:/opt/usr/bin:{rest}").stdout.strip()
    check(out == plain + more + ":/opt/bin:/opt/sbin:/opt/usr/bin", f"{fw}: an add-on's programs (/opt) come last", out)

    def answers():
        for n in ("target.4.SKIPLOG", "target.6.SKIPLOG", "target.4.SKIPLOG.mod", "xtw.iptables_restore", "skiplog.load"):
            (r.run / n).write_text("0\n", encoding="utf8")
        (r.wd / "kept").unlink(missing_ok=True)
        r.do("start", LF_MAIN=asks)
        return r.read("kept").strip()

    kept = answers()
    # (skiplog.load is Asus's own: the others have no such file)
    check(kept == ("0" if fw == "merlin" else "1"), f"{fw}: what was remembered about the firewall tools is asked again at a start", kept)
    kept = answers()
    check(kept == "5", f"{fw}: not under a running loop's feet", kept)
    r.do("stop", LF_MAIN=asks)


def installs(wd, fw):
    """the installer of the platform the window's SIGHUP reaches, cut off while it copies"""
    r = Router(wd, fw)
    jffs = wd / "jffs"
    for d in ("scripts", "addons", "etc/config"):
        (jffs / d).mkdir(parents=True)
    src = wd / "package"
    src.mkdir()
    for d in ROOT.iterdir():
        if d.name not in (".git", "files", FIRMWARES[fw]):
            (src / d.name).symlink_to(d)
    for d in ("files", FIRMWARES[fw]):
        shutil.copytree(ROOT / d, src / d, symlinks=True)
        # (the installed scripts start with #!/bin/sh: the window's shell stands in for it here)
        for f in [f for f in (src / d).rglob("*") if f.is_file() and not f.is_symlink()]:
            text = f.read_bytes()
            if text.startswith(b"#!/bin/sh"):
                f.write_bytes(text.replace(b"#!/bin/sh", f"#!{wd}/bb/sh".encode(), 1))
    home = jffs / ("addons/lobbyfence" if fw == "merlin" else "lobbyfence")
    r.home, r.main, r.svc = home, home / "bin/lobbyfence-main", home / "lobbyfence"
    home.mkdir(parents=True)
    (home / "lobbyfence.conf").write_text((wd / "conf").read_text().replace(f"{wd}/home", str(home)), encoding="utf8")
    r.env.update(LF_HOME=str(home), LF_CONF_FILE=str(home / "lobbyfence.conf"), LF_JFFS=str(jffs), LF_FORCE="1")
    real = (wd / "bb/cp").resolve()
    (wd / "bb/cp").unlink()
    # (cp itself is a program, which keeps SIGHUP off as the installer has it: so does this)
    script(wd / "bb/cp", f"#!{wd}/bb/sh\ntrap '' HUP\n" f'[ -f {wd}/copying ] || {{ echo > {wd}/copying; sleep 1; }}\nexec {real} cp "$@"\n')
    fd = r.window(f"sh {src / FIRMWARES[fw]}/install.sh")
    r.until(lambda: (wd / "copying").exists())
    r.close(fd)
    pid = r.until(r.loop, 60)
    check(bool(pid) and (home / "www").is_dir() and watchdog_on(r), f"{fw}: an install whose window closed half way still ends installed and on",
          (pid, sorted(p.name for p in home.iterdir()), watchdog_on(r), r.read("syslog")[-400:]))
    r.until(lambda: not (r.run / "svc.lock").exists(), 20)
    r.end()


with tempfile.TemporaryDirectory(prefix="lfssh") as tmp:
    for firmware in WANTED:
        router = Router(Path(tmp) / firmware, firmware)
        try:
            windows(router)
            programs(router)
        finally:
            router.end()
    for firmware in [f for f in ("merlin", "ipt") if f in WANTED]:
        installs(Path(tmp) / (firmware + "-install"), firmware)
print("ALL SSH SESSION TESTS PASSED" if not failed else f"{failed} FAILED")
sys.exit(bool(failed))
