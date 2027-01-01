# LobbyFence firewall backend: DD-WRT (iptables + ipset), checked on the
# Netgear R7000 (Broadcom Northstar, kernel 4.4)
# Sourced by the lobbyfence script - see "firewall backend" there for the API.
#
# The same chains and sets as on FreshTomato (fw-ipt.sh), with what differs
# on DD-WRT:
#
#  * hardware acceleration (CTF, "Shortcut Forwarding Engine: CTF"): DD-WRT's
#    kernel takes a connection out of CTF when a MARK rule XORs the packet mark
#    with its magic value 0xB16B00B5. LobbyFence does that twice in a row for
#    the game devices' packets, so the connection is excluded and the packet's
#    mark ends up as it was (QoS and the lag simulator keep their marks).
#  * the software fast path (SFE, "Shortcut Forwarding Engine: SFE") has no
#    such switch: once a connection has carried 128 packets it skips the
#    firewall. New servers are still checked; the status page says what that
#    means and how to turn it off.
#  * lag simulator: DD-WRT brings tc, and its kernel had netem built in (the
#    R7000's builds of 2026 up to r66396 at least); a build with netem as a
#    module of its own gets that loaded - the same marks and queues as on
#    FreshTomato. Where netem can't be used (missing, refused, or crashing -
#    a crash is remembered for that firmware build and netem is not tried on
#    it again), LobbyFence's own lf-lagd adds the lag, as on Asus routers:
#    the zone's marked packets go to its NFQUEUE queue in mangle POSTROUTING,
#    after the firewall (and the CTF exclusion) are done with them. tc's and
#    the kernel's own words go to the map and the debug report.
#
# SPDX-License-Identifier: GPL-3.0-or-later

. "${LF_SHARE:-/jffs/lobbyfence/share}/fw-ipt.sh"

# DD-WRT r66951: now and then a program LobbyFence runs crashes ("Segmentation
# fault" in the learning loop's error output, in several steps) and neither
# the shell nor the kernel says which. The everyday tools are named when they
# crash (a crash's signal: illegal instruction, abort, bus error, arithmetic,
# segmentation fault - not a closed pipe).
for _lf_t in awk sort tr grep cut sed cat head tail wc; do
	eval "$_lf_t() { command $_lf_t \"\$@\"; _lf_r=\$?
		case \$_lf_r in 132|134|135|136|139) echo \"crashed: $_lf_t (signal \$((_lf_r - 128)))\" >&2;; esac
		return \$_lf_r; }"
done
unset _lf_t

TC="${LF_TC:-$( [ -x /usr/sbin/tc ] && echo /usr/sbin/tc || echo tc )}"
LF_LAGD="${LF_LAGD:-${LF_HOME:-/jffs/lobbyfence}/bin/lf-lagd}"
# netem without the firmware's tc (r66951's fails at netem without a word)
LF_NETEM_HELPER="${LF_NETEM_HELPER:-${LF_HOME:-/jffs/lobbyfence}/bin/lf-netem}"
LAG_QBASE=7400                       # queues 7401..7412, one per lag zone
# netem is part of the kernel (or a module of the firmware's): tried wherever
# tc is; lf-lagd where netem can't be used
LAG_SUPPORTED=0
{ type "$TC" >/dev/null 2>&1 || [ -x "$LF_LAGD" ]; } && LAG_SUPPORTED=1
[ -n "${LF_LAG_SUPPORTED:-}" ] && LAG_SUPPORTED="$LF_LAG_SUPPORTED"
CTF_XOR=0xb16b00b5

# CTF on: DD-WRT sets ctf_disable=0 when the "Shortcut Forwarding Engine"
# setting is CTF (nvram sfe=2). LF_CTF=0|1 overrides.
fw_ctf() {
	case "${LF_CTF:-auto}" in 0) return 1;; 1) return 0;; esac
	have nvram || return 1
	[ "$(nvram get ctf_disable 2>/dev/null)" = 0 ] || [ "$(nvram get sfe 2>/dev/null)" = 2 ]
}

# the software fast path (sfe=1): established connections skip the firewall
fw_sfe() {
	case "${LF_SFE:-auto}" in 0) return 1;; 1) return 0;; esac
	have nvram && [ "$(nvram get sfe 2>/dev/null)" = 1 ] && return 0
	grep -q '^fast_classifier ' "${LF_PROC_MODULES:-/proc/modules}" 2>/dev/null
}

# the zone's devices -> LF_CTF_X (the double XOR) in ipt_ctf_zone; the chains
# are hooked in by ipt_mangle (LF_CTF_IN in PREROUTING, LF_CTF_OUT in POSTROUTING)
CTF_TARGET=LF_CTF_X

# (called inside ipt_mangle, which has "ctf" set)
fw_mangle_extra() { # family
	if [ "${ctf:-0}" = 1 ]; then
		echo ":LF_CTF_X - [0:0]"
		echo "-A LF_CTF_X -j MARK --xor-mark $CTF_XOR"
		echo "-A LF_CTF_X -j MARK --xor-mark $CTF_XOR"
	fi
	ddwrt_lagq_chain "$1"
}

# a module of the firmware's own, if this build has it as one
ddwrt_kmod() { # name -> its file
	local k="${LF_KMODS:-/lib/modules/$(uname -r 2>/dev/null)}"
	[ -d "$k" ] && find "$k" -name "$1.ko" 2>/dev/null | head -n 1
}

# the firmware's own netem module, if this build has one (else netem is built
# in - or missing, which setting up the queue then says)
ddwrt_netem_ko() { ddwrt_kmod sch_netem; }

# ---- lf-lagd: the lag without netem

# NFQUEUE for lf-lagd: built into the kernel, or the firmware's own modules -
# loaded the first time a lag zone could need them (once per boot)
ddwrt_nfqueue_load() {
	local m fw_queue_ko r=""
	[ -f "$LF_RUN/nfqueue.load" ] && return 0
	for m in nfnetlink nfnetlink_queue xt_NFQUEUE; do
		grep -q "^$m " "${LF_PROC_MODULES:-/proc/modules}" 2>/dev/null && continue
		fw_queue_ko="$(ddwrt_kmod "$m")"
		[ -n "$fw_queue_ko" ] || continue
		if insmod "$fw_queue_ko" >/dev/null 2>&1; then r="$r $m"; else r="$r $m(refused)"; fi
	done
	echo "${r:- nothing to load}" > "$LF_RUN/nfqueue.load"
	[ -n "$r" ] && log notice "lag simulator: the firmware's NFQUEUE modules:$r"
	return 0
}

# can lf-lagd carry the lag here? (it is installed, the kernel has NFQUEUE)
ddwrt_lagd_ok() { # family
	[ -x "$LF_LAGD" ] || return 1
	ddwrt_nfqueue_load
	ipt_target_ok "$1" "$(lag_queue_target $LAG_QBASE)" mangle
}

# the rules that hand each lag zone's packets (its mark) to its lf-lagd
ddwrt_lagq_rules() {
	local zn n
	for zn in $LAG_ZONES; do
		n="${zn#*:}"
		echo "-A LF_LAGQ -m mark --mark $(printf '0x%08x' $((n << LAG_SHIFT)))/$LAG_MASK -j $(lag_queue_target $((LAG_QBASE + n)))"
	done
}

# the hand-over chain, in the rules file whenever a lag zone could use it -
# its rules only while lf-lagd carries the lag. Hooked in as the LAST rule of
# mangle POSTROUTING: the queue's verdict ends the table for the packet, so
# the CTF exclusion (and DD-WRT's own marks there) come first.
ddwrt_lagq_chain() { # family
	[ "$LAG_SUPPORTED" = 1 ] && [ -n "$LAG_ZONES" ] || return 0
	ddwrt_lagd_ok "$1" || return 0
	echo ":LF_LAGQ - [0:0]"
	[ "$(cat "$LF_RUN/lag.kind" 2>/dev/null)" = nfqueue ] && ddwrt_lagq_rules
	MANGLE_HOOKS_END="$MANGLE_HOOKS_END POSTROUTING:LF_LAGQ"
}

# the hand-over rules in place now (on) or taken out (off)
ddwrt_lagq_set() { # on|off
	local f
	for f in $(fw_families); do
		[ "$f" = 6 ] && [ -f "$LF_RUN/v6.off" ] && continue
		if [ "$1" = off ]; then
			$(ipt_of "$f") -t mangle -F LF_LAGQ 2>/dev/null
			continue
		fi
		ddwrt_lagd_ok "$f" || { [ "$f" = 4 ] && return 1; continue; }
		{
			echo "*mangle"
			echo ":LF_LAGQ - [0:0]"
			ddwrt_lagq_rules
			ipt_jump "$f" mangle POSTROUTING LF_LAGQ 1 end
			echo "COMMIT"
		} > "$LF_RUN/lagq.$f"
		ipt_restore "$f" "$LF_RUN/lagq.$f" quiet || { [ "$f" = 4 ] && return 1; }
	done
	return 0
}

# (with QoS on one side of the connection, lf-lagd still adds the lag both ways)
fw_lag_has_fallback() { ddwrt_lagd_ok 4; }

# netem can't add the lag on this build (NETEM_ERR, NETEM_WHY say why):
# lf-lagd does, where the kernel has NFQUEUE. 0: lf-lagd carries the lag now
# (a zone it could not start for says so); 1: it can't either - the netem
# error stands, NETEM_WHY says why lf-lagd couldn't stand in
fw_lag_fallback() {
	local zn z n
	[ -x "$LF_LAGD" ] || return 1
	if ! ddwrt_lagq_set on; then
		NETEM_WHY="${NETEM_WHY:+$NETEM_WHY; }lf-lagd can't stand in: no NFQUEUE in this firmware's kernel"
		log warning "lag simulator: netem can't be used ($NETEM_ERR) and this firmware's kernel has no NFQUEUE for lf-lagd either"
		return 1
	fi
	log notice "lag simulator: netem can't be used on this firmware build ($NETEM_ERR${NETEM_WHY:+: $NETEM_WHY}) - lf-lagd adds the lag instead"
	echo nfqueue > "$LF_RUN/lag.kind"
	echo "$NETEM_ERR" > "$LF_RUN/lag.why"
	[ -n "$NETEM_WHY" ] && echo "$NETEM_WHY" > "$LF_RUN/lag.whytext"
	for zn in $LAG_ZONES; do
		z="${zn%%:*}"; n="${zn#*:}"
		zone_load "$z"
		if lagd_start "$z" $((LAG_QBASE + n)); then
			echo "queue$((LAG_QBASE + n))" >> "$LF_RUN/lag.devs"
			log notice "zone $z: lag simulator on with lf-lagd ($Z_LAG_DIR: $(lagd_args))"
		elif grep -q "netlink socket\|Protocol not supported\|not supported" "$LF_RUN/lagd.$z.log" 2>/dev/null; then
			echo noqueue > "$LF_RUN/lag.$z.err"
		else
			echo lagdfail > "$LF_RUN/lag.$z.err"
		fi
	done
	return 0
}

# lf-lagd and its hand-over rules stopped (the lag is set up again, or ends)
fw_lag_stop() {
	lagd_stop_all
	[ "$(cat "$LF_RUN/lag.kind" 2>/dev/null)" = nfqueue ] && ddwrt_lagq_set off
	rm -f "$LF_RUN/lag.kind" "$LF_RUN/lag.why" "$LF_RUN/lag.whytext" "$LF_RUN"/lagq.[46]
}

# netem crashed tc on this firmware build (tc was killed by a signal - also
# what happens to the program when the kernel itself trips over netem):
# remembered on JFFS with how it went, and netem is not tried again on this
# build - not by the lag simulator, not by the debug report. A new build
# (another kernel version or build date) gets tried again.
LF_NETEM_CRASHED="${LF_NETEM_CRASHED:-${LF_HOME:-/jffs/lobbyfence}/.netem-crashed}"
ddwrt_build_id() { echo "${LF_BUILD_ID:-$(uname -r 2>/dev/null) $(uname -v 2>/dev/null)}"; }
ddwrt_netem_crashed() { [ -f "$LF_NETEM_CRASHED" ] && [ "$(head -n 1 "$LF_NETEM_CRASHED" 2>/dev/null)" = "$(ddwrt_build_id)" ]; }
# the kernel's last report of an oops, if any
ddwrt_oops() {
	dmesg 2>/dev/null | grep -i -E 'oops|internal error|unable to handle|kernel bug' | tail -n 1 | sed 's/^\[[ 0-9.]*\] *//' | cut -c1-120 | grep .
}
ddwrt_netem_crash_note() { # what tc's end said
	local k
	# (the kernel's own words, if it reported an oops)
	k="$(ddwrt_oops)"
	{ ddwrt_build_id; echo "$1${k:+; kernel: $k}"; } 2>/dev/null > "$LF_NETEM_CRASHED"
	sync
}

# netem: guarded as on FreshTomato (a restart while netem is set up or in use
# and it is not used again - the lag goes to lf-lagd then), and loaded once if
# it is a module of the firmware's
ipt_netem_load() {
	local fw_netem_ko err
	if ddwrt_netem_crashed; then
		NETEM_ERR="tccrash"; NETEM_WHY="$(sed -n 2p "$LF_NETEM_CRASHED" 2>/dev/null)"
		return 1
	fi
	if ! netem_trial; then
		NETEM_ERR="netemcrash"; NETEM_WHY="the router restarted while netem was in use ($LF_NETEM_GUARD)"
		return 1
	fi
	grep -q '^sch_netem ' "${LF_PROC_MODULES:-/proc/modules}" 2>/dev/null && return 0
	fw_netem_ko="$(ddwrt_netem_ko)"
	[ -n "$fw_netem_ko" ] || return 0
	err="$(insmod "$fw_netem_ko" 2>&1)" && { log notice "lag simulator: loaded the firmware's netem module ($fw_netem_ko)"; return 0; }
	NETEM_ERR="netemrefused"; NETEM_WHY="$(echo "$err" | grep . | head -n 1)"
	log warning "lag simulator: the firmware's netem module ($fw_netem_ko) did not load: ${NETEM_WHY:-no message}"
	return 1
}

# is netem part of the running kernel? yes (its module is loaded, or its
# functions are in the kernel's symbol table), no, or unknown (no symbol table)
LF_KALLSYMS="${LF_KALLSYMS:-/proc/kallsyms}"
ddwrt_kernel_netem() {
	grep -q '^sch_netem ' "${LF_PROC_MODULES:-/proc/modules}" 2>/dev/null && { echo yes; return; }
	[ -r "$LF_KALLSYMS" ] || { echo unknown; return; }
	if grep -q 'netem' "$LF_KALLSYMS" 2>/dev/null; then echo yes; else echo no; fi
}

# netem's queue: with the firmware's tc - unless it can't do netem at all
# (fails, or doesn't know it - while the kernel has netem): then LobbyFence's
# lf-netem sets the queue up, talking to the kernel itself. Found out once per
# boot (tc.nonetem holds what tc did).
ddwrt_tc_nonetem() { [ -f "$LF_RUN/tc.nonetem" ]; }
fw_netem_add() { # device parent handle
	local e rc
	if ! ddwrt_tc_nonetem; then
		# shellcheck disable=SC2046
		e="$($TC qdisc add dev "$1" parent "$2" handle "$3" netem $(ipt_netem_args) 2>&1)" && return 0
		rc=$?
		# a crash, the kernel's own refusal, no helper, no netem in the kernel: as it is
		if [ "$rc" -gt 128 ] || [ ! -x "$LF_NETEM_HELPER" ] || [ "$(ddwrt_kernel_netem)" = no ]; then echo "$e"; return "$rc"; fi
		case "$e" in *"RTNETLINK answers"*) echo "$e"; return "$rc";; esac
		e="$(echo "$e" | grep . | head -n 1)"
		echo "${e:-$(tc_silent_why "$rc")}" > "$LF_RUN/tc.nonetem"
		log notice "lag simulator: this firmware's tc can't set up netem ($(cat "$LF_RUN/tc.nonetem")) - LobbyFence's lf-netem sets it up instead"
	fi
	# shellcheck disable=SC2046
	"$LF_NETEM_HELPER" "$1" "$2" "$3" $(ipt_netem_args) 2>&1
}

# the lag band's filter: tc - or, where this firmware's tc can't do netem (it
# can't do the "fw" filter either then, r66951), lf-netem too
fw_filter_add() { # device parent mark/mask flowid
	local e rc
	e="$($TC filter add dev "$1" parent "$2" protocol all prio 1 handle "$3" fw flowid "$4" 2>&1)" && return 0
	rc=$?
	if ! ddwrt_tc_nonetem || [ "$rc" -gt 128 ] || [ ! -x "$LF_NETEM_HELPER" ]; then echo "${e:-$(tc_silent_why "$rc")}"; return "$rc"; fi
	case "$e" in *"RTNETLINK answers"*) echo "$e"; return "$rc";; esac
	"$LF_NETEM_HELPER" filter "$1" "$2" 1 "$3" "$4" 2>&1
}

# tc could not set up netem (NETEM_WHY: its first line, empty when it said
# nothing): with no words from tc, the kernel's symbol table can still tell
# whether this build has netem at all; tc killed by a signal is a crash
fw_netem_fail() { # tc's exit code
	case "$NETEM_WHY" in
		*"nknown qdisc"*) NETEM_ERR=tcnonetem;;
		*"No such file or directory"*) NETEM_ERR=nonetem;;
		*)
			NETEM_ERR=tcfail
			if ddwrt_tc_nonetem; then
				# (lf-netem did it: killed by a signal is a crash only when the
				# kernel reported one - else it is lf-netem's own failure)
				[ -n "$NETEM_WHY" ] || NETEM_WHY="$(tc_silent_why "$1" lf-netem)"
				NETEM_WHY="$NETEM_WHY (tc: $(cat "$LF_RUN/tc.nonetem" 2>/dev/null))"
				if [ "$1" -gt 128 ] 2>/dev/null && ddwrt_oops >/dev/null; then
					NETEM_ERR=tccrash; ddwrt_netem_crash_note "$NETEM_WHY"
					NETEM_WHY="$(sed -n 2p "$LF_NETEM_CRASHED" 2>/dev/null)"
					log err "lag simulator: setting up netem crashed the kernel on this firmware build - netem is not tried again on it ($NETEM_WHY)"
				fi
			elif [ "$1" -gt 128 ] 2>/dev/null; then
				NETEM_ERR=tccrash
				[ -n "$NETEM_WHY" ] || NETEM_WHY="$(tc_silent_why "$1")"
				ddwrt_netem_crash_note "$NETEM_WHY"
				NETEM_WHY="$(sed -n 2p "$LF_NETEM_CRASHED" 2>/dev/null)"
				log err "lag simulator: setting up netem crashed tc on this firmware build - netem is not tried again on it ($NETEM_WHY)"
			elif [ -z "$NETEM_WHY" ] && [ "$(ddwrt_kernel_netem)" = no ]; then
				NETEM_ERR=nonetem; NETEM_WHY="$(tc_silent_why "$1"); no netem in the kernel's symbol table"
			fi;;
	esac
	[ -n "$NETEM_WHY" ] || NETEM_WHY="$(tc_silent_why "$1")"
}

# for the debug report: is there netem? (a module, or a quick try on the
# loopback device - its queue is taken away again right after)
ddwrt_netem_state() {
	local m e rc r
	if grep -q '^sch_netem ' "${LF_PROC_MODULES:-/proc/modules}" 2>/dev/null; then echo "module loaded"; return; fi
	m="$(ddwrt_netem_ko)"
	[ -n "$m" ] && { echo "the firmware's module $m (not loaded yet)"; return; }
	have "$TC" || { echo "unknown (no tc)"; return; }
	if ddwrt_netem_crashed; then
		echo "not tried: it crashed tc on this firmware build before ($(sed -n 2p "$LF_NETEM_CRASHED" 2>/dev/null)); in the kernel: $(ddwrt_kernel_netem)"
		return
	fi
	netem_guard
	case $? in
		0) [ "$(cat "$LF_RUN/lag.kind" 2>/dev/null)" != nfqueue ] && [ -s "$LF_RUN/lag.devs" ] && { echo "in use"; return; };;
		1) echo "not tried: the router restarted while netem was in use ($LF_NETEM_GUARD - delete it to try netem again); in the kernel: $(ddwrt_kernel_netem)"; return;;
	esac
	case "$($TC qdisc show dev lo 2>/dev/null | awk '/ root / { print $2, $3; exit }')" in
		""|*" 0:") ;;
		*) echo "not tried (the loopback device has a queue)"; return;;
	esac
	# (guarded like a real use: should the router go down meanwhile, netem
	# is not used again)
	netem_trial
	e="$($TC qdisc add dev lo root handle 1fe: netem limit 1000 2>&1)"; rc=$?
	if [ "$rc" = 0 ]; then
		$TC qdisc del dev lo root 2>/dev/null
		e="built into the kernel (tried: works)"
	else
		e="$(echo "$e" | grep . | head -n 1)"
		[ -n "$e" ] || e="$(tc_silent_why "$rc")"
		# (a crash is remembered: not tried again on this build)
		[ "$rc" -gt 128 ] && ddwrt_netem_crash_note "$e"
		r=""
		# tc can't, the kernel may: LobbyFence's lf-netem tries
		if [ "$rc" -le 128 ] && [ -x "$LF_NETEM_HELPER" ] && [ "$(ddwrt_kernel_netem)" != no ]; then
			case "$e" in
				*"RTNETLINK answers"*) ;;
				*) if r="$("$LF_NETEM_HELPER" lo root 1fe: limit 1000 2>&1)"; then
					$TC qdisc del dev lo root 2>/dev/null; r=works
				   else r="$(echo "$r" | grep . | head -n 1)"; r="${r:-failed}"; fi;;
			esac
		fi
		if [ "$r" = works ]; then e="built into the kernel (tried: tc can't set it up - $e - lf-netem can)"
		else e="tried on the loopback device: did not work (tc: $e${r:+; lf-netem: $r}); in the kernel: $(ddwrt_kernel_netem)"; fi
	fi
	# (the guard stays while the lag simulator uses netem)
	[ -s "$LF_RUN/lag.devs" ] && [ "$(cat "$LF_RUN/lag.kind" 2>/dev/null)" != nfqueue ] || netem_trial_unused
	echo "$e"
}

# where uploads leave when the routing table can't say (DD-WRT's nvram name)
NV_WAN_IF=wan_ifname

fw_diag() {
	local p
	fw_v6
	echo "IPv6: $(if [ -f "$LF_RUN/v6.off" ]; then echo "not filtered ($(v6_off_why))"; elif [ "$FW_V6" != 1 ]; then echo 'not in use'; elif [ -f "$LF_RUN/v6.noset" ]; then echo 'filtered, servers learned from the connection table'; else echo filtered; fi)"
	echo "hardware acceleration (CTF): $(fw_ctf && echo 'on - game devices are excluded so their traffic is still checked' || echo off)"
	fw_sfe && echo "software fast path (SFE): ON - connections that are already running skip the filter and the lag simulator; set Setup > Basic Setup > Shortcut Forwarding Engine to CTF or Disable"
	if [ "$(cat "$LF_RUN/lag.kind" 2>/dev/null)" = nfqueue ]; then
		echo "lag simulator: lf-lagd, running for:$(for p in "$LF_RUN"/lagd.*.pid; do [ -f "$p" ] && kill -0 "$(cat "$p")" 2>/dev/null && { p="${p##*/lagd.}"; printf ' %s' "${p%.pid}"; }; done) (netem not used: $(cat "$LF_RUN/lag.why" 2>/dev/null)$([ -s "$LF_RUN/lag.whytext" ] && echo " - $(head -n 1 "$LF_RUN/lag.whytext")"))"
		echo "  netem: $(ddwrt_netem_state)"
	else
		echo "lag simulator: $(if have "$TC"; then echo "tc $TC, netem: $(ddwrt_netem_state)"; else echo "tc is missing"; fi)"
	fi
	echo "  queue timer: $(cat "${LF_PSCHED:-/proc/net/psched}" 2>/dev/null) - $(st="$(lag_timer_step)"; [ "$st" -gt 0 ] && echo "steps of $st ms (netem's delay is set $(us_ms $((st * 500))) ms lower to match on average)" || echo "fine")"
	[ -s "$LF_RUN/tc.nonetem" ] && echo "  this firmware's tc can't set up netem ($(cat "$LF_RUN/tc.nonetem")) - lf-netem does it instead"
	echo "  lf-netem: $([ -x "$LF_NETEM_HELPER" ] && echo installed || echo 'not installed')"
	echo "  lf-lagd: $(if [ ! -x "$LF_LAGD" ]; then echo "not installed"; else echo "installed, NFQUEUE: $(ipt_target_ok 4 "$(lag_queue_target $LAG_QBASE)" mangle && echo yes || echo no)$([ -s "$LF_RUN/nfqueue.load" ] && echo " (modules:$(cat "$LF_RUN/nfqueue.load"))")"; fi)"
	[ -s "$LF_RUN/lag.detail" ] && echo "  last time it could not start, the system said: $(head -n 1 "$LF_RUN/lag.detail")"
	for p in "$LF_RUN"/lagd.*.log; do [ -s "$p" ] && echo "  ${p##*/}: $(tail -n 1 "$p")"; done
	return 0
}

fw_status_json() {
	printf '"platform":"ddwrt","lag_supported":%s,"offload":%s,' "$([ "$LAG_SUPPORTED" = 1 ] && echo true || echo false)" \
		"$(fw_sfe && echo true || echo false)"
	# "lag_kind": netem, or lf-lagd's nfqueue - "lag_why": why netem isn't used then
	printf '"kernel":"%s","netem":%s,"lag_step":%s,"lag_kind":"%s","lag_why":"%s",' "$(uname -r 2>/dev/null)" \
		"$(have "$TC" && ! ddwrt_netem_crashed && echo true || echo false)" "$(lag_timer_step)" \
		"$(cat "$LF_RUN/lag.kind" 2>/dev/null || echo netem)" "$(head -n 1 "$LF_RUN/lag.why" 2>/dev/null | tr -cd 'a-z')"
	printf '"ipv6":"%s",' "$(if [ -f "$LF_RUN/v6.off" ]; then echo off; elif ! fw_v6; then echo none; elif [ -f "$LF_RUN/v6.noset" ]; then echo no-learning; else echo on; fi)"
	printf '"ctf":%s,"conntrack":false,"tc":%s,"pkg":"",' "$(fw_ctf && echo true || echo false)" "$(have "$TC" && echo true || echo false)"
}
