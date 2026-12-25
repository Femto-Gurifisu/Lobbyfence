"""Offline loop lifecycle tests. Run python3 tests/loop_exit_test.py busybox [package-root backend]."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

bb = str(Path(shutil.which(sys.argv[1] if len(sys.argv) > 1 else "busybox")).resolve())
root = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else Path(__file__).resolve().parents[1]
fw = sys.argv[3] if len(sys.argv) > 3 else "nft"
service = {"nft": "files/etc/init.d", "ipt": "freshtomato", "merlin": "asuswrt-merlin",
           "ddwrt": "ddwrt", "unifi": "unifi"}[fw]
lib, marker, dispatch = (root / "files/usr/sbin/lobbyfence").read_text("utf8").partition('\ncmd="$1";')
assert marker
svc = (root / service / "lobbyfence").read_text("utf8")


def function(name):
    start = svc.index("\n" + name + "() {")
    return svc[start:svc.index("\n}", start) + 2] + "\n"


# Exercise the real loop, recovery, log, crash storage and report code.
# No real service signals, firewall operations, system logs, or form submissions.
stubs = r'''
G_DATA=./data
G_INTERVAL=20
load_config() { :; }
ensure_dirs() { :; }
lock_acquire() { :; }
lock_release() { :; }
logger() { :; }
now() { echo 1800000000; }
cs_now() { eval "$1=10025"; }
is_loop() { [ "$1" = "$live" ]; }
flash_room() { return 1; }
persist() { [ "$interrupt" != yes ] || exit 91; echo persisted > saved; }
fw_remove() { :; }
write_status() { :; }
dmesg() { cat kernel; }
report_system() { echo "backend $LF_FW"; }
report_zones() { :; }
report_settings() { :; }
debug_open_files() { :; }
debug_tools() { :; }
debug_processes() { :; }
debug_syslog() { :; }
fw_debug() { :; }
fw_diag() { :; }
config_get() { eval "$1=''"; }
do_cycle() { exit 23; }
report_maybe() {
    case "$test" in
        clean|interrupted|external)
            if [ "$test" != external ]; then
                echo "$$ $LF_LOOP_SINCE restart" > "$LF_RUN/daemon.request"
            fi
            [ "$test" != interrupted ] || interrupt=yes
            loop_stop TERM;;
        zero) exit 0;;
    esac
}
'''
if fw == "nft":
    assert 'do_teardown "$1"' in dispatch
    stubs += function("stop_service") + function("start_service") + r'''
PROG=fake_main
fake_main() { [ "$1" = teardown ] && do_teardown "$2"; }
config_load() { :; }
config_get_bool() { enabled=0; }
request() {
    live=4201
    action="$1"
    if [ "$action" = disable ]; then start_service; else stop_service; fi
}
'''
else:
    assert "do_stop restart" in svc and "daemon_stop reload" in svc
    # Replace the signal command before running the service code, even on test failures.
    stubs += function("daemon_stop").replace('kill ', 'fake_kill ') + function("do_stop") + r'''
MAIN=:
cron_off() { :; }
daemon_pid() { [ -f done ] || echo 4201; }
loop_is() { [ "$force" != no ]; }
sleep() { :; }
usleep() { :; }
fake_kill() {
    echo "$*" >> signals
    if [ "$1" = -9 ] || [ "$force" = no ]; then touch done; fi
    [ "$1" != -9 ] || [ "$force" = yes ]
}
request() {
    force="$2"
    case "$1" in
        reload) daemon_stop reload;;
        restart) do_stop restart;;
        stop) do_stop;;
    esac
}
'''


def shell(text, rc=0):
    (wd / "run.sh").write_bytes((lib + "\n" + stubs + "\n" + text + "\n").encode())
    r = subprocess.run([bb, "sh", "run.sh"], cwd=wd, env=env, capture_output=True, text=True, timeout=20)
    assert r.returncode == rc, (text, r.returncode, r.stdout, r.stderr, read("daemon.err"))
    return r.stdout


def read(name):
    path = wd / "run" / name
    return path.read_text("utf8") if path.exists() else ""


def fresh(event="running", intent="", kernel=""):
    for path in (wd / "run").iterdir():
        if path.is_file():
            path.unlink()
    for name in ("done", "signals", "saved"):
        (wd / name).unlink(missing_ok=True)
    (wd / "kernel").write_text(kernel, encoding="utf8")
    records = {"daemon.alive": "4201 1799997600", "phase": "waiting for the next pass",
               "daemon.exit": "4201 1799997600 10025 " + event if event else "",
               "daemon.request": intent}
    for name, value in records.items():
        if value:
            (wd / "run" / name).write_bytes((value + "\n").encode())


def check(ok, message):
    assert ok, (message, read("daemon.last"), read("crash.log"), read("daemon.err"))
    print("PASS:", fw, message)


# Once a signal has come in, "read" never returns in BusyBox 1.38's shell (DD-WRT's since late
# 2026): nothing that the loop does on its way out may use it - nor anything it calls for that.
def on_the_way_out():
    text = "\n".join([lib] + [(root / "files/usr/share/lobbyfence" / f).read_text("utf8") for f in ("fw-%s.sh" % fw,)])
    known = {m[1]: m[2] for m in re.finditer(r"^([a-z_0-9]+)\(\) \{(.*?)(?:^\}|\}$)", text, re.S | re.M)}
    todo, seen = ["loop_stop"], set()
    while todo:
        name = todo.pop()
        if name in seen:
            continue
        seen.add(name)
        code = "\n".join(line for line in known[name].splitlines() if not line.lstrip().startswith("#"))
        yield name, code
        todo += [w for w in re.findall(r"[a-z_0-9]+", code) if w in known]


path = dict(on_the_way_out())
used = [name for name, code in path.items() if re.search(r"(^|[\s;&|(])read\s", code)]
assert not used and {"persist", "lock_acquire", "loop_request", "lf_logfile"} <= set(path), ("read after a signal", used, sorted(path))
print("PASS:", fw, "nothing the loop does on its way out uses \"read\"")


def recovery():
    return shell('crash_check; crash_check; debug_loop; crash_summary; report_sig > current; report_new empty current')


with tempfile.TemporaryDirectory() as tmp:
    wd = Path(tmp)
    for name in ["run", "data"]:
        (wd / name).mkdir()
    (wd / "empty").touch()
    (wd / "data/reports.id").write_bytes(b"1234abcd\n")
    env = dict(os.environ, LF_FW=fw, LF_SHARE=(root / "files/usr/share/lobbyfence").as_posix(),
               LF_RUN="./run", LF_FUNCTIONS="./empty", LF_DEBUG_EXTRA="", LF_LEASES="./empty",
               LF_HOSTNAME_FILE="./empty", LF_DATA_DEFAULT="./data")
    fresh(event="")
    out = recovery()
    check("unexpected stop (cause unknown)" in out and "1 1800000000\ncrash" in out and
          "waiting for the next pass" in read("crash.log") and "2400 s" in read("crash.log"),
          "a legacy stop with no exit evidence remains unexplained and is counted once")
    preview = shell("do_reports preview")
    check("last stop: unexpected stop (cause unknown)" in preview and "==== End of report" in preview,
          "automatic report preview includes last stop")
    shell("debug_clear")
    check(not read("daemon.last") and not read("crash.log"), "debug clear forgets the stop")
    # A hard stop bypasses EXIT. Only terminate our own disposable fixture
    # after it has installed the traps and blocked on the test's input pipe.
    (wd / "run.sh").write_bytes((lib + "\n" + stubs + """
report_maybe() { echo ready > waiting; read -r end; exit 1; }
do_daemon
""").encode())
    with subprocess.Popen([bb, "sh", "run.sh"], cwd=wd, env=env, stdin=subprocess.PIPE) as child:
        try:
            for _ in range(300):
                if (wd / "waiting").exists() or child.poll() is not None:
                    break
                time.sleep(.02)
            assert (wd / "waiting").exists() and child.poll() is None
        finally:
            child.kill()
            child.wait(timeout=10)
    check(read("daemon.exit").strip().endswith(" running") and "cause unknown" in recovery(),
          "an external hard stop without signal evidence stays unknown")
    # A router at its limit for the memory of all programs (FreshTomato, Asus: overcommit_memory 2; an RT-AX82U's
    # loop ended twice, 270 MB free): the crash record says so, from what the shell said or from the numbers.
    proc = wd / "proc"
    (proc / "sys/vm").mkdir(parents=True)
    env["LF_PROC"] = "./proc"
    limit = "its limit for the memory of all programs"
    for name, event, strict, used, err, when, want in (
            ("can't fork, strict limit", "running", 2, 300000, "main: line 1: can't fork", 1799999000, f"unexpected stop (the router could not start another program: {limit} was reached - a swap file helps)"),
            ("can't fork, exit status", "2", 2, 300000, "main: line 1: can't fork", 1799999000, f"unexpected exit (status 2: the router could not start another program: {limit} was reached - a swap file helps)"),
            ("can't fork, no such limit", "2", 0, 300000, "main: line 1: can't fork", 1799999000, "unexpected exit (status 2: the router could not start another program)"),
            ("an earlier run's can't fork", "running", 2, 300000, "main: line 1: can't fork", 1799990000, "unexpected stop (cause unknown)"),
            ("at the limit, not a word", "running", 2, 495000, "", 0, f"unexpected stop (cause unknown - the router is at {limit}, a swap file helps)"),
            ("as full, no such limit", "running", 0, 495000, "", 0, "unexpected stop (cause unknown)"),
            ("a word about something else", "running", 2, 300000, "awk: a warning", 1799999000, "unexpected stop (cause unknown)")):
        fresh(event=event)
        shell("debug_clear")
        (proc / "sys/vm/overcommit_memory").write_text(f"{strict}\n")
        (proc / "meminfo").write_text(f"MemTotal:         509408 kB\nMemAvailable:     273080 kB\nCommitLimit:      509408 kB\nCommitted_AS:     {used} kB\n")
        (proc / "loadavg").write_text("0.70 0.81 0.85 1/212 5035\n")
        if err:
            (wd / "run/daemon.err").write_text(err + "\n")
            os.utime(wd / "run/daemon.err", (when, when))
        fresh_records = {"daemon.alive": "4201 1799997600", "daemon.exit": "4201 1799997600 10025 " + event}
        for f, v in fresh_records.items():
            (wd / "run" / f).write_text(v + "\n")
        out = recovery()
        check(f"last stop: {want}\n" in out and want in read("crash.log") and "programs running: 212 (limit" in read("crash.log")
              and f"{used // 1024} MB" + (" (limit 497 MB)" if strict == 2 else " (no limit)") in read("crash.log"), f"{name}: {want}")
    shell("debug_clear")
    del env["LF_PROC"]
    for test, rc in (("fatal", 23), ("zero", 0), ("interrupted", 91), ("clean", 0), ("external", 0)):
        fresh()
        (wd / "run/daemon.alive").unlink()
        shell("test=" + test + "; do_daemon", rc)
        out = recovery()
        if test == "interrupted":
            check("interrupted shutdown" in out and "during intentional restart" in out and
                  "0 0\nerror" in out, "interrupted restart reports a cleanup error without counting a crash")
        elif test in ("clean", "external"):
            label = "intentional restart" if test == "clean" else "clean shutdown"
            check(label + " (TERM)" in out and "0 0" in out and not read("last_error") and
                  not read("daemon.alive") and (wd / "saved").exists(), label + " saves data without a crash")
        else:
            check(f"unexpected exit (status {rc})" in out and "1 1800000000" in out, f"actual EXIT trap records {rc}")
    for action in (["restart", "stop", "shutdown", "disable"] if fw == "nft" else ["restart", "stop", "reload"]):
        fresh(event="TERM")
        shell("request " + action + " no")
        check(read("daemon.request").strip() == "4201 1799997600 " + action, "service marks " + action)
    if fw != "nft":
        for force in ("yes", "failed"):
            fresh(event="TERM")
            shell("request restart " + force)
            out = recovery()
            assert (wd / "signals").read_text().splitlines() == ["4201", "-9 4201"]
            if force == "yes":
                check("forced shutdown during intentional restart" in out and "0 0" in out and
                      not read("last_error") and not read("crash.log"), "confirmed service escalation is a warning")
            else:
                check("interrupted shutdown" in out and "SIGKILL" not in out, "failed escalation cannot claim a kill")
    fresh(intent="4201 1799997600 restart", event="42")
    check("unexpected exit (status 42) during intentional restart" in recovery(), "intent alone cannot hide a failure")
    fresh(intent="4201 1799997600 restart KILL", event="17")
    check("unexpected exit (status 17)" in recovery(), "a recorded shell failure takes precedence over a late kill")
    fresh(intent="4201 1700000000 restart KILL")
    (wd / "run/daemon.exit").write_bytes(b"4201 1700000000 10025 17\n")
    check("cause unknown" in recovery(), "stale evidence for a recycled PID ignored")
    fresh(intent="4201 1799997600 stop KILL")
    shell("live=4201; loop_claim && exit 1; exit 0")
    check(read("daemon.alive") and read("daemon.request") and not read("crash.log"), "duplicate start leaves live owner alone")
    msg = "Out of memory: Killed process 4201 (sh)"
    fresh(kernel=f"[ 100.240000] {msg}\n[123.000] {msg.replace('4201', '42010')}\n{msg}\n")
    check("cause unknown" in recovery(), "old, unrelated and undated memory events ignored")
    fresh(kernel=f"[  101.500000] {msg}\n")
    out = recovery()
    check("forced shutdown (kernel out of memory)" in out and "1 1800000000\ncrash" in out,
          "matching kernel kill is identified and remains reportable")
