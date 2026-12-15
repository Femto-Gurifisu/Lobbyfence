# LobbyFence firewall backend: UniFi OS gateways (iptables + ipset), checked
# on the UniFi Cloud Gateway Ultra (UniFi OS 6.0, Debian 13, kernel 5.4 ipq5322)
# Sourced by the lobbyfence script - see "firewall backend" there for the API.
#
# The same chains and sets as on FreshTomato (fw-ipt.sh), with what differs on
# UniFi OS:
#
#  * UniFi's own firewall (ubios-udapi-server) is rebuilt whenever a setting
#    changes in the Network app: LobbyFence's chains (LF_*) are its own and
#    stay, the jumps into them are checked on every learning pass and put
#    back first in FORWARD / mangle.
#  * firewall marks: UniFi routes with 0x3ffe0000 and 0x10000 - the lag
#    simulator's zone number lives in bits 8-11 instead (LAG_MASK below).
#  * lag simulator: UniFi OS kernels have no netem, so LobbyFence's lf-lagd
#    adds the lag, as on Asus routers: the zone's marked packets go to its
#    NFQUEUE queue in mangle POSTROUTING (the last rule there).
#  * hardware acceleration (Qualcomm NSS ECM): a connection that is already
#    running is handed to the accelerator and skips the firewall. New servers
#    are still checked (their first packet always goes through the firewall);
#    the lag and the packet counters can stop for an accelerated connection -
#    the status page and the debug report say whether ECM is on.
#
# SPDX-License-Identifier: GPL-3.0-or-later

. "${LF_SHARE:-/data/lobbyfence/share}/fw-ipt.sh"

TC="${LF_TC:-$( [ -x /usr/sbin/tc ] && echo /usr/sbin/tc || echo tc )}"
LF_LAGD="${LF_LAGD:-${LF_HOME:-/data/lobbyfence}/bin/lf-lagd}"
LAG_QBASE=7400                       # queues 7401..7412, one per lag zone
# (UniFi's marks: 0x3ffe0000 multi-WAN routing, 0x10000 DNS redirection)
LAG_MASK=0x00000f00
LAG_SHIFT=8
LAG_SUPPORTED=0
[ -x "$LF_LAGD" ] && LAG_SUPPORTED=1
[ -n "${LF_LAG_SUPPORTED:-}" ] && LAG_SUPPORTED="$LF_LAG_SUPPORTED"
# no Broadcom CTF here
fw_ctf() { return 1; }

# Qualcomm's acceleration engine (ECM): on when its module is loaded (LF_ECM=0|1 overrides)
fw_ecm() {
	case "${LF_ECM:-auto}" in 0) return 1;; 1) return 0;; esac
	grep -q '^ecm ' "${LF_PROC_MODULES:-/proc/modules}" 2>/dev/null
}

# a module of the firmware's own
unifi_kmod() { # name -> its file
	local k="${LF_KMODS:-/lib/modules/$(uname -r 2>/dev/null)}"
	[ -d "$k" ] && find "$k" -name "$1.ko" 2>/dev/null | head -n 1
}

# ---- lf-lagd: the lag (there is no netem)

# netem is not part of UniFi OS kernels: the lag goes to lf-lagd straight away
ipt_netem_load() {
	NETEM_ERR="nonetem"; NETEM_WHY="UniFi OS kernels have no netem"
	return 1
}

# NFQUEUE for lf-lagd: the firmware's modules, loaded the first time a lag
# zone could need them (once per boot)
unifi_nfqueue_load() {
	local m fw_queue_ko r=""
	[ -f "$LF_RUN/nfqueue.load" ] && return 0
	for m in nfnetlink nfnetlink_queue xt_NFQUEUE; do
		grep -q "^$m " "${LF_PROC_MODULES:-/proc/modules}" 2>/dev/null && continue
		fw_queue_ko="$(unifi_kmod "$m")"
		[ -n "$fw_queue_ko" ] || continue
		if insmod "$fw_queue_ko" >/dev/null 2>&1; then r="$r $m"; else r="$r $m(refused)"; fi
	done
	echo "${r:- nothing to load}" > "$LF_RUN/nfqueue.load"
	[ -n "$r" ] && log notice "lag simulator: the firmware's NFQUEUE modules:$r"
	return 0
}

# can lf-lagd carry the lag here? (it is installed, the kernel has NFQUEUE)
unifi_lagd_ok() { # family
	[ -x "$LF_LAGD" ] || return 1
	unifi_nfqueue_load
	ipt_target_ok "$1" "$(lag_queue_target $LAG_QBASE)" mangle
}

# the rules that hand each lag zone's packets (its mark) to its lf-lagd
unifi_lagq_rules() {
	local zn n
	for zn in $LAG_ZONES; do
		n="${zn#*:}"
		echo "-A LF_LAGQ -m mark --mark $(printf '0x%08x' $((n << LAG_SHIFT)))/$LAG_MASK -j $(lag_queue_target $((LAG_QBASE + n)))"
	done
}

# the hand-over chain, in the rules file whenever a lag zone could use it -
# its rules only while lf-lagd runs. Hooked in as the LAST rule of mangle
# POSTROUTING: the queue's verdict ends the table for the packet, so UniFi's
# own marks there come first.
fw_mangle_extra() { # family
	[ "$LAG_SUPPORTED" = 1 ] && [ -n "$LAG_ZONES" ] || return 0
	unifi_lagd_ok "$1" || return 0
	echo ":LF_LAGQ - [0:0]"
	[ "$(cat "$LF_RUN/lag.kind" 2>/dev/null)" = nfqueue ] && unifi_lagq_rules
	MANGLE_HOOKS_END="$MANGLE_HOOKS_END POSTROUTING:LF_LAGQ"
}

# the hand-over rules in place now (on) or taken out (off)
unifi_lagq_set() { # on|off
	local f
	for f in $(fw_families); do
		[ "$f" = 6 ] && [ -f "$LF_RUN/v6.off" ] && continue
		if [ "$1" = off ]; then
			$(ipt_of "$f") -t mangle -F LF_LAGQ 2>/dev/null
			continue
		fi
		unifi_lagd_ok "$f" || { [ "$f" = 4 ] && return 1; continue; }
		{
			echo "*mangle"
			echo ":LF_LAGQ - [0:0]"
			unifi_lagq_rules
			ipt_jump "$f" mangle POSTROUTING LF_LAGQ 1 end
			echo "COMMIT"
		} > "$LF_RUN/lagq.$f"
		ipt_restore "$f" "$LF_RUN/lagq.$f" quiet || { [ "$f" = 4 ] && return 1; }
	done
	return 0
}

# lf-lagd adds the lag (there is no netem): 0 when it carries the lag now (a
# zone it could not start for says so), 1 when it can't
fw_lag_fallback() {
	local zn z n
	# (whatever stopped netem first - tc or the kernel: there is none on UniFi OS)
	NETEM_ERR="nonetem"; NETEM_WHY="UniFi OS kernels have no netem"
	if [ ! -x "$LF_LAGD" ]; then
		NETEM_WHY="$NETEM_WHY; lf-lagd is not installed"
		return 1
	fi
	if ! unifi_lagq_set on; then
		NETEM_ERR="noqueue"; NETEM_WHY="this firmware's kernel has no NFQUEUE for lf-lagd"
		log warning "lag simulator: there is no netem on UniFi OS, and NFQUEUE (for lf-lagd) is missing too"
		return 1
	fi
	echo nfqueue > "$LF_RUN/lag.kind"
	echo "$NETEM_ERR" > "$LF_RUN/lag.why"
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
	[ "$(cat "$LF_RUN/lag.kind" 2>/dev/null)" = nfqueue ] && unifi_lagq_set off
	rm -f "$LF_RUN/lag.kind" "$LF_RUN/lag.why" "$LF_RUN/lag.whytext" "$LF_RUN"/lagq.[46]
}

fw_diag() {
	local p
	fw_v6
	echo "IPv6: $(if [ -f "$LF_RUN/v6.off" ]; then echo "not filtered ($(v6_off_why))"; elif [ "$FW_V6" != 1 ]; then echo 'not in use'; elif [ -f "$LF_RUN/v6.noset" ]; then echo 'filtered, servers learned from the connection table'; else echo filtered; fi)"
	fw_ecm && echo "hardware acceleration (Qualcomm ECM): ON - new servers are checked, but connections that are already running can skip the lag simulator and the packet counts"
	echo "lag simulator: $(if [ ! -x "$LF_LAGD" ]; then echo "lf-lagd not installed"; elif [ "$(cat "$LF_RUN/lag.kind" 2>/dev/null)" = nfqueue ]; then
		echo "lf-lagd, running for:$(for p in "$LF_RUN"/lagd.*.pid; do [ -f "$p" ] && kill -0 "$(cat "$p")" 2>/dev/null && { p="${p##*/lagd.}"; printf ' %s' "${p%.pid}"; }; done)"
		else echo "lf-lagd (not in use)"; fi)"
	echo "  lf-lagd: $(if [ ! -x "$LF_LAGD" ]; then echo "not installed"; else echo "installed, NFQUEUE: $(ipt_target_ok 4 "$(lag_queue_target $LAG_QBASE)" mangle && echo yes || echo no)$([ -s "$LF_RUN/nfqueue.load" ] && echo " (modules:$(cat "$LF_RUN/nfqueue.load"))")"; fi)"
	[ -s "$LF_RUN/lag.detail" ] && echo "  last time it could not start, the system said: $(head -n 1 "$LF_RUN/lag.detail")"
	for p in "$LF_RUN"/lagd.*.log; do [ -s "$p" ] && echo "  ${p##*/}: $(tail -n 1 "$p")"; done
	return 0
}

fw_status_json() {
	printf '"platform":"unifi","lag_supported":%s,"offload":%s,' "$([ "$LAG_SUPPORTED" = 1 ] && echo true || echo false)" \
		"$(fw_ecm && echo true || echo false)"
	printf '"kernel":"%s","netem":false,"lag_step":0,"lag_kind":"%s","lag_why":"%s",' "$(uname -r 2>/dev/null)" \
		"$(cat "$LF_RUN/lag.kind" 2>/dev/null || echo nfqueue)" "$(head -n 1 "$LF_RUN/lag.why" 2>/dev/null | tr -cd 'a-z')"
	printf '"ipv6":"%s",' "$(if [ -f "$LF_RUN/v6.off" ]; then echo off; elif ! fw_v6; then echo none; elif [ -f "$LF_RUN/v6.noset" ]; then echo no-learning; else echo on; fi)"
	printf '"ctf":false,"conntrack":%s,"tc":%s,"pkg":"",' "$(have conntrack && echo true || echo false)" "$(have "$TC" && echo true || echo false)"
}
