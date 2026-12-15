#!/bin/sh
# DD-WRT's lag simulator and its netem, without a router: netem built into the
# kernel, a module of the firmware's own (loaded once), a kernel or a tc
# without it (said so, with the system's own words, nothing left behind), a tc
# that fails without a word or crashes (remembered for that firmware build),
# lf-lagd standing in where netem can't be used (NFQUEUE in mangle
# POSTROUTING, started again when it stops, stopped with the lag) - and what
# the debug report says about it.
#   usage: ddwrt_lag_unit.sh <workdir> [shell]
W="$1"; SH="${2:-sh}"
HERE="$(cd "$(dirname "$0")" && pwd)"
FAILS=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAILS=$((FAILS + 1)); }
rm -rf "$W"; mkdir -p "$W/bin" "$W/kmods" "$W/tc" "$W/home"
# the router's tools: ip (route get), nvram, insmod (logs; refuses when told to)
cat > "$W/bin/ip" <<'EOT'
#!/bin/sh
case "$*" in *"8.8.8.8"*) echo "8.8.8.8 via 10.0.0.1 dev vlan2 src 10.0.0.2";; *) echo "$3 dev br0 src 192.168.1.1";; esac
EOT
cat > "$W/bin/nvram" <<'EOT'
#!/bin/sh
case "$2" in lan_ifname) echo br0;; wan_ifname) echo vlan2;; esac
EOT
cat > "$W/bin/insmod" <<EOT
#!/bin/sh
echo "insmod \$*" >> "$W/insmod.log"
[ -f "$W/insmod-refuses" ] && { echo "insmod: can't insert '\$1': unknown symbol in module, or unknown parameter" >&2; exit 1; }
echo "sch_netem 9000 0 - Live 0x00000000" >> "$W/modules"
EOT
# iptables: logged (the firewall has no rules of its own here); iptables-restore:
# what it was given kept, NFQUEUE refused when the kernel has none
cat > "$W/bin/iptables" <<EOT
#!/bin/sh
echo "iptables \$*" >> "$W/ipt.log"
exit 0
EOT
cat > "$W/bin/iptables-restore" <<EOT
#!/bin/sh
in="\$(cat)"
case "\$in" in *NFQUEUE*) [ -f "$W/no-nfqueue" ] && { echo "iptables-restore: line 3 failed" >&2; exit 1; };; esac
{ echo "\$in"; echo "----"; } >> "$W/restore.log"
exit 0
EOT
cat > "$W/bin/dmesg" <<EOT
#!/bin/sh
cat "$W/dmesg.out" 2>/dev/null
EOT
chmod +x "$W/bin/"*
cat > "$W/run.sh" <<EOT
PATH="$W/bin:\$PATH"
LF_RUN="$W/run"; mkdir -p "\$LF_RUN"
LF_SHARE="$HERE/../files/usr/share/lobbyfence" LF_TC="$HERE/fake_tomato_tc.sh" LF_IP="$W/bin/ip"
LF_PROC_MODULES="$W/modules" LF_KMODS="$W/kmods" LF_HOME="$W/home" LF_BOOT_ID="$W/boot_id" LF_KALLSYMS="$W/kallsyms"
export FAKE_TC_DIR="$W/tc"
LF_IPV6=0
have() { type "\$1" >/dev/null 2>&1; }
log() { echo "\$*" >> "$W/log"; }
is_uint() { case "\$1" in ''|*[!0-9]*) return 1;; esac; }
. "$HERE/../files/usr/share/lobbyfence/fw-ddwrt.sh"
zone_load() { Z_LAG=1; Z_LAG_DIR=both; Z_LAG_DELAY=40; Z_LAG_JITTER=0; Z_LAG_LOSS=0; Z_ENABLED=1; }
ZONES_ON="game"
echo 192.168.1.23 > "\$LF_RUN/game.dev"
case "\$1" in
	apply) ipt_lag_apply;;
	state) ddwrt_netem_state;;
	check) ipt_lag_check;;
	clear) ipt_lag_clear;;
	diag) fw_diag;;
	json) fw_status_json;;
	mangle) ipt_lag_zones; ctf=\$2; fw_mangle_extra 4; echo "hooks end:\$MANGLE_HOOKS_END";;
	jump) ipt_jump 4 mangle POSTROUTING LF_LAGQ 1 end;;
esac
EOT
touch "$W/modules"; echo boot-a > "$W/boot_id"
# the kernel's symbol table: netem built in (as on the R7000's builds up to r66396)
ksyms_netem() { printf 'c0123400 t netem_enqueue\nc0123500 t netem_dequeue\nc0100000 T printk\n' > "$W/kallsyms"; }
ksyms_none() { printf 'c0100000 T printk\nc0100100 T pfifo_qdisc_ops\n' > "$W/kallsyms"; }
ksyms_netem
run() { $SH "$W/run.sh" "$@" 2>>"$W/stderr.log"; }
err() { cat "$W/run/lag.game.err" 2>/dev/null; }
detail() { cat "$W/run/lag.detail" 2>/dev/null; }
queues() { cat "$W/tc/dev/"* 2>/dev/null; }

# 1. netem built into the kernel (the R7000's builds up to r66396): nothing loaded, the queues set up
run apply
[ -z "$(err)" ] && queues | grep -q "netem 81: netem limit 10000 delay 20ms" && [ ! -f "$W/insmod.log" ] \
	&& pass "netem built in: nothing to load, the lag queues set up" || fail "built in: err=$(err) queues=$(queues) $(cat "$W/insmod.log" 2>/dev/null)"
[ "$(run state)" = "in use" ] && pass "debug report: netem in use" || fail "state: $(run state)"
rm -rf "$W/tc"; mkdir -p "$W/tc"; rm -rf "$W/run"
[ "$(run state)" = "built into the kernel (tried: works)" ] && [ -z "$(cat "$W/tc/dev/lo" 2>/dev/null)" ] \
	&& pass "debug report: tries netem on the loopback device, takes it away again" || fail "state: $(run state) lo=$(cat "$W/tc/dev/lo" 2>/dev/null)"

# 2. a kernel without netem (a later build): said so with the kernel's words, nothing left behind
touch "$W/tc/no-netem"; : > "$W/log"
run apply
[ "$(err)" = nonetem ] && [ "$(detail)" = "RTNETLINK answers: No such file or directory" ] && [ -z "$(queues)" ] \
	&& grep -q "netem could not be set up: RTNETLINK answers: No such file or directory" "$W/log" \
	&& pass "kernel without netem: nonetem, the kernel's words kept and logged, queues taken back" \
	|| fail "no netem: err=$(err) detail=$(detail) queues=$(queues) log=$(cat "$W/log")"
ksyms_none
[ "$(run state)" = "tried on the loopback device: did not work (tc: RTNETLINK answers: No such file or directory); in the kernel: no" ] \
	&& pass "debug report: netem did not work, with tc's words and what the kernel has" || fail "state: $(run state)"
rm -f "$W/tc/no-netem"; ksyms_netem

# 3. a tc that doesn't know netem
rm -rf "$W/run"; touch "$W/tc/tc-no-netem"
run apply
[ "$(err)" = tcnonetem ] && detail | grep -q 'Unknown qdisc "netem"' && [ -z "$(queues)" ] \
	&& pass "tc without netem: tcnonetem, tc's words kept" || fail "tc no netem: err=$(err) detail=$(detail)"
rm -f "$W/tc/tc-no-netem"
# ...and it works again: the old words go
run apply
[ -z "$(err)" ] && [ -z "$(detail)" ] && pass "netem back: no error, no old words" || fail "after: err=$(err) detail=$(detail)"

# 3b. a tc that fails without a word (DD-WRT r66951): not "no netem" - how tc ended is kept
rm -rf "$W/run" "$W/tc"; mkdir -p "$W/tc"; touch "$W/tc/tc-silent"; : > "$W/log"
run apply
[ "$(err)" = tcfail ] && [ "$(detail)" = "tc failed without a message (exit code 2)" ] && [ -z "$(queues)" ] \
	&& grep -q "netem could not be set up: tc failed without a message (exit code 2)" "$W/log" \
	&& pass "a silent tc, netem in the kernel: tcfail, its exit code kept and logged" || fail "silent: err=$(err) detail=$(detail) log=$(cat "$W/log")"
[ "$(run state)" = "tried on the loopback device: did not work (tc: tc failed without a message (exit code 2)); in the kernel: yes" ] \
	&& pass "debug report: the silent tc, netem in the kernel" || fail "state: $(run state)"
# ...and the kernel has no netem either: that is why
rm -rf "$W/run"; ksyms_none
run apply
[ "$(err)" = nonetem ] && [ "$(detail)" = "tc failed without a message (exit code 2); no netem in the kernel's symbol table" ] \
	&& pass "a silent tc, no netem in the kernel's symbols: nonetem, both facts kept" || fail "silent, no netem: err=$(err) detail=$(detail)"
# ...no symbol table to look in: can't tell, tcfail
rm -rf "$W/run"; rm -f "$W/kallsyms"
run apply
[ "$(err)" = tcfail ] && [ "$(run state)" = "tried on the loopback device: did not work (tc: tc failed without a message (exit code 2)); in the kernel: unknown" ] \
	&& pass "no symbol table: tcfail, the report says unknown" || fail "no kallsyms: err=$(err) state=$(run state)"
rm -f "$W/tc/tc-silent"; ksyms_netem
# 3c. a tc that crashes (as when the kernel itself trips over netem): tccrash, the kernel's
# words kept, remembered on JFFS for this firmware build
# (the shell itself may say "Segmentation fault" - that is all it may say)
rm -rf "$W/run"; touch "$W/tc/tc-crash"; : > "$W/log"
echo "[  812.104411] Internal error: Oops: 17 [#1] SMP ARM" > "$W/dmesg.out"
$SH "$W/run.sh" apply 2>"$W/crash.err"
grep -v -x "Segmentation fault.*" "$W/crash.err" >> "$W/stderr.log"
crashed="tc crashed without a message (signal 11: segmentation fault); kernel: Internal error: Oops: 17 [#1] SMP ARM"
[ "$(err)" = tccrash ] && [ "$(detail)" = "$crashed" ] && [ -z "$(queues)" ] && [ -f "$W/home/.netem-crashed" ] \
	&& grep -q "crashed tc on this firmware build - netem is not tried again" "$W/log" \
	&& pass "a crashing tc: tccrash, with the kernel's words, remembered on JFFS" || fail "crash: err=$(err) detail=$(detail) queues=$(queues) log=$(cat "$W/log")"
# not tried again on this build - neither by the lag simulator nor by the debug report
rm -f "$W/tc/tc-crash"; rm -rf "$W/run"; : > "$W/tc/tc.log"
run apply
[ "$(err)" = tccrash ] && [ "$(detail)" = "$crashed" ] && ! grep -q netem "$W/tc/tc.log" \
	&& pass "after a crash: netem not tried again on this build, the error and its words kept" || fail "after crash: err=$(err) tc=$(cat "$W/tc/tc.log")"
[ "$(run state)" = "not tried: it crashed tc on this firmware build before ($crashed); in the kernel: yes" ] && ! grep -q netem "$W/tc/tc.log" \
	&& pass "debug report: says it crashed before, doesn't try it" || fail "state after crash: $(run state)"
# a new firmware build: tried again (and works)
rm -rf "$W/run"
LF_BUILD_ID="4.4.302-rt232-st81 #16500 SMP" run apply
[ -z "$(err)" ] && grep -q "netem limit 10000" "$W/tc/tc.log" \
	&& pass "another firmware build: netem tried again" || fail "new build: err=$(err)"
rm -rf "$W/run" "$W/tc" "$W/home/.netem-crashed" "$W/dmesg.out"; mkdir -p "$W/tc"

# 4. a build with netem as a module of its own: loaded once, then used
rm -rf "$W/run" "$W/tc"; mkdir -p "$W/tc" "$W/kmods/kernel/net/sched"; touch "$W/kmods/kernel/net/sched/sch_netem.ko"; : > "$W/modules"; : > "$W/log"
[ "$(run state)" = "the firmware's module $W/kmods/kernel/net/sched/sch_netem.ko (not loaded yet)" ] \
	&& pass "debug report: the firmware's own netem module, not loaded yet" || fail "state: $(run state)"
run apply
[ -z "$(err)" ] && grep -q "insmod $W/kmods/kernel/net/sched/sch_netem.ko" "$W/insmod.log" && grep -q "loaded the firmware's netem module" "$W/log" \
	&& pass "netem as a module: loaded, the lag queues set up" || fail "module: err=$(err) $(cat "$W/insmod.log") $(cat "$W/log")"
n="$(wc -l < "$W/insmod.log")"; run apply
[ "$(wc -l < "$W/insmod.log")" = "$n" ] && [ "$(run state)" = "module loaded" ] && pass "loaded once: not again, the report says loaded" || fail "loaded twice: $(cat "$W/insmod.log")"

# 5. a module the kernel refuses: netemrefused, insmod's words
rm -rf "$W/run" "$W/insmod.log" "$W/tc"; mkdir -p "$W/tc"; : > "$W/modules"; touch "$W/insmod-refuses"
run apply
[ "$(err)" = netemrefused ] && detail | grep -q "unknown symbol" && [ -z "$(queues)" ] \
	&& pass "a module the kernel refuses: netemrefused, insmod's words kept" || fail "refused: err=$(err) detail=$(detail) queues=$(queues)"


# 6. lf-lagd stands in where netem can't be used: the zone's mark goes to its
# NFQUEUE queue (the last rule of mangle POSTROUTING), its lf-lagd holds the packets
mkdir -p "$W/home/bin"
cat > "$W/home/bin/lf-lagd" <<EOT
#!/bin/sh
# (stand-in: binds its queue - or can't, when the kernel has no queue support)
[ -f "$W/lagd-dies" ] && { echo "lf-lagd: netlink socket: Protocol not supported" >&2; exit 3; }
echo "lf-lagd: queue \$2: delay \$4 ms, jitter \$6 ms, loss \$8 %" >&2
echo "\$*" >> "$W/lagd.args"
trap 'kill \$! 2>/dev/null; exit 0' TERM INT
sleep 30 & wait
EOT
chmod 755 "$W/home/bin/lf-lagd"
lagd_running() { for p in $(cat "$W/run"/lagd.*.pid 2>/dev/null); do grep -q lf-lagd "/proc/$p/cmdline" 2>/dev/null && echo "$p"; done; }
# (netem built in again: no module, nothing refused)
rm -rf "$W/run" "$W/tc" "$W/kmods"; mkdir -p "$W/tc" "$W/kmods"; rm -f "$W/insmod-refuses" "$W/insmod.log"; : > "$W/modules"
: > "$W/log"; : > "$W/restore.log"; : > "$W/ipt.log"; rm -f "$W/lagd.args"
touch "$W/tc/no-netem"
run apply
q="-A LF_LAGQ -m mark --mark 0x01000000/0x7f000000 -j NFQUEUE --queue-num 7401 --queue-bypass"
[ -z "$(err)" ] && [ "$(cat "$W/run/lag.kind")" = nfqueue ] && [ "$(cat "$W/run/lag.why")" = nonetem ] \
	&& grep -qx "queue7401" "$W/run/lag.devs" && [ -n "$(lagd_running)" ] && grep -qx -- "-q 7401 -d 20 -j 0 -l 0" "$W/lagd.args" \
	&& grep -qx -- "$q" "$W/restore.log" && grep -qx -- "-A POSTROUTING -j LF_LAGQ" "$W/restore.log" && [ -z "$(queues)" ] \
	&& grep -q "lf-lagd adds the lag instead" "$W/log" && grep -q "zone game: lag simulator on with lf-lagd (both: -d 20 -j 0 -l 0)" "$W/log" \
	&& pass "no netem: lf-lagd carries the lag - its queue's rule appended to mangle POSTROUTING, half the delay each way" \
	|| fail "lf-lagd: err=$(err) kind=$(cat "$W/run/lag.kind" 2>/dev/null) devs=$(cat "$W/run/lag.devs" 2>/dev/null) args=$(cat "$W/lagd.args" 2>/dev/null) restore=$(cat "$W/restore.log") log=$(cat "$W/log")"
run json | grep -q '"lag_kind":"nfqueue","lag_why":"nonetem"' && pass "status: the lag kind and why netem isn't used" || fail "json: $(run json)"
d="$(run diag)"
echo "$d" | grep -q "^lag simulator: lf-lagd, running for: game (netem not used: nonetem - RTNETLINK answers: No such file or directory)" \
	&& echo "$d" | grep -q "^  lf-lagd: installed, NFQUEUE: yes" && pass "debug report: lf-lagd running, why netem isn't used, NFQUEUE there" || fail "diag: $d"
# the rules file keeps the hand-over while lf-lagd carries the lag (a firewall
# reload doesn't drop it), the chain alone otherwise; its hook goes last
m="$(run mangle 1)"
echo "$m" | grep -qx -- "$q" && echo "$m" | grep -qx ":LF_CTF_X - \[0:0\]" && echo "$m" | grep -qx "hooks end: POSTROUTING:LF_LAGQ" \
	&& pass "rules file: the CTF chain, the hand-over chain with its rules, hooked in last" || fail "mangle: $m"
[ "$(run jump)" = "-A POSTROUTING -j LF_LAGQ" ] && pass "the hand-over hook is appended, not inserted" || fail "jump: $(run jump)"
# an lf-lagd that stopped is started again
for p in $(lagd_running); do kill "$p"; done; sleep 1; : > "$W/log"
run check
[ -n "$(lagd_running)" ] && grep -q "lf-lagd was not running - starting it again" "$W/log" && [ -z "$(err)" ] \
	&& pass "an lf-lagd that stopped is started again" || fail "restart: running=$(lagd_running) log=$(cat "$W/log")"
# the lag switched off: lf-lagd stopped, its rules flushed, nothing left
run clear
[ -z "$(lagd_running)" ] && grep -q -- "-t mangle -F LF_LAGQ" "$W/ipt.log" && [ ! -f "$W/run/lag.kind" ] && [ ! -f "$W/run/lag.devs" ] \
	&& pass "lag off: lf-lagd stopped, the hand-over rules flushed" || fail "clear: running=$(lagd_running) ipt=$(cat "$W/ipt.log")"
m="$(run mangle 0)"
echo "$m" | grep -qx ":LF_LAGQ - \[0:0\]" && ! echo "$m" | grep -q NFQUEUE && ! echo "$m" | grep -q LF_CTF_X \
	&& pass "rules file without lf-lagd in use: the chain, no rules" || fail "mangle without: $m"

# 7. no NFQUEUE in the kernel: the netem error stands, the reason lf-lagd can't stand in with it
rm -rf "$W/run"; touch "$W/no-nfqueue"; : > "$W/log"; rm -f "$W/lagd.args"
run apply
[ "$(err)" = nonetem ] && [ "$(detail)" = "RTNETLINK answers: No such file or directory; lf-lagd can't stand in: no NFQUEUE in this firmware's kernel" ] \
	&& [ ! -f "$W/lagd.args" ] && [ ! -f "$W/run/lag.kind" ] \
	&& pass "no NFQUEUE either: the netem error, with why lf-lagd can't stand in" || fail "no nfqueue: err=$(err) detail=$(detail)"
echo "$(run diag)" | grep -q "^  lf-lagd: installed, NFQUEUE: no" && pass "debug report: no NFQUEUE" || fail "diag no nfqueue: $(run diag)"
rm -f "$W/no-nfqueue"

# 8. a kernel without queue support for lf-lagd itself: noqueue for the zone
rm -rf "$W/run"; touch "$W/lagd-dies"
run apply
[ "$(err)" = noqueue ] && [ -z "$(lagd_running)" ] && pass "lf-lagd can't bind its queue: noqueue" || fail "lagd dies: err=$(err)"
rm -f "$W/lagd-dies" "$W/tc/no-netem"

# 9. a crash, then lf-lagd: the crash is why
rm -rf "$W/run" "$W/tc"; mkdir -p "$W/tc"; touch "$W/tc/tc-crash"; : > "$W/dmesg.out"
$SH "$W/run.sh" apply 2>"$W/crash.err"
grep -v -x "Segmentation fault.*" "$W/crash.err" >> "$W/stderr.log"
[ -z "$(err)" ] && [ "$(cat "$W/run/lag.why")" = tccrash ] && [ -n "$(lagd_running)" ] && [ -f "$W/home/.netem-crashed" ] \
	&& pass "netem crashed tc: lf-lagd carries the lag, the crash is why" || fail "crash+lagd: err=$(err) why=$(cat "$W/run/lag.why" 2>/dev/null)"
rm -f "$W/tc/tc-crash"; run clear; rm -f "$W/home/.netem-crashed"

# 10. the router restarted while netem was in use (the guard from an earlier
# boot): netem is not used again, lf-lagd carries the lag
rm -rf "$W/run" "$W/tc"; mkdir -p "$W/tc"; rm -f "$W/home/.netem-loading"
run apply
[ -z "$(err)" ] && [ -f "$W/home/.netem-loading" ] && [ ! -f "$W/run/lag.kind" ] && pass "netem in use: guarded on JFFS" || fail "guard: err=$(err)"
echo boot-b > "$W/boot_id"; rm -rf "$W/run" "$W/tc"; mkdir -p "$W/tc"; : > "$W/tc/tc.log"
run apply
[ -z "$(err)" ] && [ "$(cat "$W/run/lag.why")" = netemcrash ] && ! grep -q netem "$W/tc/tc.log" && [ -n "$(lagd_running)" ] \
	&& pass "a restart while netem was in use: not used again, lf-lagd instead" || fail "restart: err=$(err) why=$(cat "$W/run/lag.why" 2>/dev/null) tc=$(cat "$W/tc/tc.log")"
run state | grep -q "^not tried: the router restarted while netem was in use" && pass "debug report: doesn't try netem after that restart" || fail "state after restart: $(run state)"
run clear; rm -f "$W/home/.netem-loading"; echo boot-a > "$W/boot_id"
pkill -f "$W/home/bin/lf-lagd" 2>/dev/null

# 11. a tc that can't set up netem while the kernel has it (DD-WRT r66951:
# exit code 1, no word): LobbyFence's lf-netem sets the queue up instead
cat > "$W/home/bin/lf-netem" <<EOT
#!/bin/sh
echo "lf-netem \$*" >> "$W/tc/tc.log"
[ -f "$W/netem-helper-fails" ] && { echo "RTNETLINK answers: Invalid argument"; exit 2; }
mkdir -p "$W/tc/dev"
if [ "\$1" = filter ]; then echo "filter \$3 protocol all prio \$4 handle \$5 fw flowid \$6 (lf-netem)" >> "$W/tc/dev/\$2"; exit 0; fi
if [ "\$2" = root ]; then echo "qdisc netem \$3 root refcnt 2" > "$W/tc/dev/\$1"
else d="\$1"; p="\$2"; h="\$3"; shift 3; echo "qdisc netem \$h: netem \$* parent \$p" >> "$W/tc/dev/\$d"; fi
EOT
chmod 755 "$W/home/bin/lf-netem"
# (lf-lagd out of the way: no NFQUEUE)
touch "$W/no-nfqueue"
rm -rf "$W/run" "$W/tc"; mkdir -p "$W/tc"; touch "$W/tc/tc-silent"; ksyms_netem; : > "$W/log"
run apply
[ -z "$(err)" ] && [ ! -f "$W/run/lag.kind" ] && grep -q "lf-netem br0 7a:4 81: limit 10000 delay 20ms" "$W/tc/tc.log" \
	&& grep -q "lf-netem vlan2 7a:4 81: limit 10000 delay 20ms" "$W/tc/tc.log" && [ "$(cat "$W/run/tc.nonetem")" = "tc failed without a message (exit code 2)" ] \
	&& grep -q "this firmware's tc can't set up netem (tc failed without a message (exit code 2)) - LobbyFence's lf-netem sets it up instead" "$W/log" \
	&& grep -q "lf-netem filter br0 7a: 1 0x1000000/0x7f000000 7a:4" "$W/tc/tc.log" && grep -q "filter 7a: protocol all prio 1 handle 0x1000000/0x7f000000 fw flowid 7a:4 (lf-netem)" "$W/tc/dev/br0" \
	&& pass "tc can't set up netem (nor its filter), the kernel can: lf-netem sets up the queues and filters, netem adds the lag" || fail "lf-netem: err=$(err) tc=$(cat "$W/tc/tc.log") log=$(cat "$W/log")"
[ "$(grep -c "netem limit 10000\|lf-netem" "$W/tc/tc.log")" -ge 3 ] && n="$(grep -c "^tc .* netem " "$W/tc/tc.log")" && [ "$n" = 1 ] \
	&& pass "tc is asked once per boot, lf-netem after that" || fail "tc asked: $(grep netem "$W/tc/tc.log")"
rm -rf "$W/run" "$W/tc"; mkdir -p "$W/tc"; touch "$W/tc/tc-silent"
[ "$(run state)" = "built into the kernel (tried: tc can't set it up - tc failed without a message (exit code 2) - lf-netem can)" ] \
	&& [ ! -f "$W/tc/dev/lo" ] && pass "debug report: tc can't, lf-netem can (and takes the test queue away)" || fail "state: $(run state)"
# lf-netem refused by the kernel: its words and what tc did
rm -rf "$W/run"; touch "$W/netem-helper-fails"
run apply
[ "$(err)" = tcfail ] && [ "$(detail)" = "RTNETLINK answers: Invalid argument (tc: tc failed without a message (exit code 2)); lf-lagd can't stand in: no NFQUEUE in this firmware's kernel" ] && [ -z "$(queues)" ] \
	&& pass "lf-netem refused too: tcfail with the kernel's words and tc's" || fail "helper fails: err=$(err) detail=$(detail)"
# ...and the kernel has no netem at all: lf-netem isn't tried
rm -rf "$W/run" "$W/tc"; mkdir -p "$W/tc"; touch "$W/tc/tc-silent"; rm -f "$W/netem-helper-fails"; ksyms_none
run apply
[ "$(err)" = nonetem ] && ! grep -q "lf-netem" "$W/tc/tc.log" && pass "no netem in the kernel: lf-netem not tried" || fail "no netem: err=$(err) $(cat "$W/tc/tc.log")"
ksyms_netem; rm -f "$W/tc/tc-silent" "$W/home/bin/lf-netem" "$W/no-nfqueue"; run clear

# 12. a coarse queue timer (no high-resolution timers, 100 Hz: 10 ms steps):
# half a step taken off netem's delay, so the extra ping matches on average
printf '000003e8 00000040 000f4240 00000064\n' > "$W/psched"
rm -rf "$W/run" "$W/tc"; mkdir -p "$W/tc"; : > "$W/log"
LF_PSCHED="$W/psched" run apply
[ -z "$(err)" ] && grep -q "netem limit 10000 delay 15ms" "$W/tc/tc.log" && grep -q "(both: limit 10000 delay 15ms)" "$W/log" \
	&& pass "10 ms timer steps: 20 ms each way asked as 15 ms (the step's half on average)" || fail "timer: $(grep netem "$W/tc/tc.log") $(cat "$W/log")"
LF_PSCHED="$W/psched" run json | grep -q '"netem":true,"lag_step":10,' && pass "status: the timer step" || fail "json step: $(LF_PSCHED="$W/psched" run json)"
LF_PSCHED="$W/psched" run diag | grep -q "^  queue timer: 000003e8 00000040 000f4240 00000064 - steps of 10 ms (netem's delay is set 5 ms lower to match on average)" \
	&& pass "debug report: the queue timer" || fail "diag timer: $(LF_PSCHED="$W/psched" run diag)"
printf '000003e8 00000040 000f4240 3b9aca00\n' > "$W/psched"; rm -rf "$W/run" "$W/tc"; mkdir -p "$W/tc"
LF_PSCHED="$W/psched" run apply
grep -q "netem limit 10000 delay 20ms" "$W/tc/tc.log" && pass "a fine timer: the delay as set" || fail "fine timer: $(grep netem "$W/tc/tc.log")"
run clear
# (an odd delay both ways: half a millisecond each - 15 ms is 7.5 + 7.5, not 7 + 7)
( . "$HERE/../files/usr/share/lobbyfence/fw-ipt.sh" 2>/dev/null; LF_PSCHED="$W/psched"; Z_LAG_DIR=both; Z_LAG_DELAY=15; Z_LAG_JITTER=3; Z_LAG_LOSS=0
  echo "$(ipt_netem_args)|$(lagd_args)" ) > "$W/odd.args"
[ "$(cat "$W/odd.args")" = "limit 10000 delay 7.5ms 1.5ms|-d 7.5 -j 1.5 -l 0" ] \
	&& pass "an odd delay both ways: 7.5 ms each way for netem and lf-lagd" || fail "odd: $(cat "$W/odd.args")"
printf '000003e8 00000040 000f4240 0000012c\n' > "$W/psched"
( . "$HERE/../files/usr/share/lobbyfence/fw-ipt.sh" 2>/dev/null; LF_PSCHED="$W/psched"; Z_LAG_DIR=both; Z_LAG_DELAY=20; Z_LAG_JITTER=0; Z_LAG_LOSS=0
  ipt_netem_args ) > "$W/odd.args"
grep -qx "limit 10000 delay 8.5ms" "$W/odd.args" && pass "300 Hz timer (3 ms steps): 1.5 ms taken off, not 1" || fail "3 ms steps: $(cat "$W/odd.args")"

[ ! -s "$W/stderr.log" ] && pass "no stray error output" || fail "stderr: $(head -c 400 "$W/stderr.log")"
[ "$FAILS" = 0 ] && echo "ALL DD-WRT LAG UNIT TESTS PASSED" || { echo "$FAILS FAILED"; exit 1; }
