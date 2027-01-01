# LobbyFence firewall backend: iptables + ipset (FreshTomato, Tomato64)
# Sourced by the lobbyfence script - see "firewall backend" there for the API.
#
# Learned servers live in ipsets (hash:ip), the rules in a few small chains
# (LF_*) hooked into FORWARD. Tomato rebuilds its firewall from scratch now
# and then (WAN reconnect, settings saved): the sets survive that, and the
# "Firewall" script hook ("lobbyfence fwhook") puts the chains back.
#
# SPDX-License-Identifier: GPL-3.0-or-later

IPT_BIN="${LF_IPT:-iptables}"
IP6T_BIN="${LF_IP6T:-ip6tables}"
IPT_RESTORE_BIN="${LF_IPT_RESTORE:-iptables-restore}"
IP6T_RESTORE_BIN="${LF_IP6T_RESTORE:-ip6tables-restore}"
# every call goes through xt_run (below): it waits out the xtables lock
IPT=lf_ipt4
IP6T=lf_ipt6
IPT_RESTORE=lf_iptr4
IP6T_RESTORE=lf_iptr6
IPSET="${LF_IPSET:-ipset}"
LF_CONNTRACK="${LF_CONNTRACK:-/proc/net/nf_conntrack}"
# lag simulator: FreshTomato's kernel has no netem built in; LobbyFence brings
# the module, built from FreshTomato's own kernel source for its kernel version.
# Tomato64's kernel has it: nothing to load, and none of the guarding below
TC="${LF_TC:-tc}"
IPCMD="${LF_IP:-ip}"
LAG_MASK=0x7f000000
# where a lag zone's number sits in the mark (zone n: n << LAG_SHIFT, inside LAG_MASK)
LAG_SHIFT=24
LAG_HANDLE=7a
KREL="$(uname -r 2>/dev/null)"
LF_NETEM_KO="${LF_NETEM_KO:-${LF_HOME:-/jffs/lobbyfence}/modules/$KREL/sch_netem.ko}"
# netem is guarded on every boot it is used: the guard file (holding this
# boot's id) is written before the module is loaded and stays while the lag
# queues are up; a clean stop (lag switched off, LobbyFence stopped, the
# router shut down properly) takes it away. A guard left over from an earlier
# boot means the router restarted while netem was in use - maybe the module
# crashed it: it is never loaded again by itself, so a module that crashes a
# router (a new firmware with the same kernel version, say) does so once, not
# on every boot. .netem-ok records the kernel build and module netem has
# carried traffic with for LF_NETEM_TRIAL seconds (for the page).
LF_NETEM_GUARD="${LF_NETEM_GUARD:-${LF_HOME:-/jffs/lobbyfence}/.netem-loading}"
LF_NETEM_OK="${LF_NETEM_OK:-${LF_HOME:-/jffs/lobbyfence}/.netem-ok}"
LF_NETEM_TRIAL="${LF_NETEM_TRIAL:-120}"
LF_BOOT_ID="${LF_BOOT_ID:-/proc/sys/kernel/random/boot_id}"
LAG_SUPPORTED=0
NETEM_BUILTIN=0
# (fw-merlin.sh finds that out for itself)
if [ "${LF_FW:-}" = merlin ]; then :
elif [ -f "$LF_NETEM_KO" ] || grep -q '^sch_netem ' "${LF_PROC_MODULES:-/proc/modules}" 2>/dev/null; then LAG_SUPPORTED=1
elif [ "${LF_FW:-ipt}" = ipt ] && grep -q '/sch_netem\.ko$' "${LF_MODULES_BUILTIN:-/lib/modules/$KREL/modules.builtin}" 2>/dev/null; then
	LAG_SUPPORTED=1; NETEM_BUILTIN=1
fi
# ipset names hold 31 characters, iptables chain names 28: lf_<zone>_burst4_t
LF_ZONE_MAXLEN=16
FW_RULES="$LF_RUN/rules"
FW_SETS="$LF_RUN/sets.ipset"
# Broadcom CTF (hardware NAT acceleration) leaves alone connections whose
# packets carry this mark - the same bypass FreshTomato uses for its VPNs
CTF_MARK="0x01/0x7"
CTF_TARGET="MARK --set-mark $CTF_MARK"

# --------------------------------------------------------------- helpers

# The system's own firewall scripts (a firewall rebuild, UPnP, a VPN) hold the
# xtables lock for a moment at a time. Depending on the build, iptables then
# fails at once ("Another app is currently holding the xtables lock"), or
# waits - for good. Every LobbyFence call waits a bounded time instead:
# with "-w <seconds>" where iptables has it, else tried again once a second;
# up to LF_XT_WAIT seconds (15), then the command's own error is reported.
# Once a wait has run out, calls in the next 30 s barely wait, so a lock
# that is never let go costs one wait, not one per command.
xt_wait_opt() { # binary -> 1 when it has "-w <seconds>" (checked once per boot)
	local k="${1##*/}" v=""
	while :; do case "$k" in *[!A-Za-z0-9_]*) k="${k%%[!A-Za-z0-9_]*}_${k#*[!A-Za-z0-9_]}";; *) break;; esac; done
	k="$LF_RUN/xtw.$k"
	read -r v 2>/dev/null < "$k"
	case "$v" in 0|1) ;; *)
		if "$1" -h 2>&1 | grep -q -e '-w \[seconds\]' -e '--wait=<seconds>'; then v=1; else v=0; fi
		{ echo "$v" > "$k"; } 2>/dev/null;;
	esac
	[ "$v" = 1 ]
}
# (its error output is caught in the shell itself - fd 7 is the command's own
# output meanwhile: this runs for every single call of iptables, and on Asus
# routers "[", echo, cat and rm around it took longer than iptables)
xt_run() { # binary args...   (stdin: from the file in $XT_IN, so a retry gets it again)
	local bin="$1" i=0 rc err g="$LF_RUN/xt.gaveup.$$" t="" wait="${LF_XT_WAIT:-15}" native=0
	shift
	is_uint "$wait" || wait=15
	if read -r t 2>/dev/null < "$g"; then
		[ $(( $(date +%s) - ${t:-0} )) -lt 30 ] 2>/dev/null && wait=1
	fi
	xt_wait_opt "$bin" && { native=1; set -- -w "$wait" "$@"; }
	while :; do
		if [ -n "$XT_IN" ]; then
			{ err="$("$bin" "$@" 2>&1 >&7 7>&- < "$XT_IN")"; rc=$?; } 7>&1
		else
			{ err="$("$bin" "$@" 2>&1 >&7 7>&-)"; rc=$?; } 7>&1
		fi
		if [ "$rc" = 0 ]; then
			[ -n "$t" ] && rm -f "$g"
			break
		fi
		case "$err" in *'xtables lock'*) ;; *) break;; esac
		if [ "$native" = 1 ] || [ "$i" -ge "$wait" ]; then
			{ date +%s > "$g"; } 2>/dev/null
			break
		fi
		i=$((i + 1))
		sleep 1
	done
	[ -z "$err" ] || printf '%s\n' "$err" >&2
	return "$rc"
}
lf_ipt4() { xt_run "$IPT_BIN" "$@"; }
lf_ipt6() { xt_run "$IP6T_BIN" "$@"; }
lf_iptr() { # binary args... < rules
	local in="$LF_RUN/xt.in.$$" rc
	[ -d "$LF_RUN" ] || { "$@"; return; }
	cat > "$in"
	XT_IN="$in"
	xt_run "$@"
	rc=$?
	XT_IN=""
	rm -f "$in"
	return "$rc"
}
lf_iptr4() { lf_iptr "$IPT_RESTORE_BIN" "$@"; }
lf_iptr6() { lf_iptr "$IP6T_RESTORE_BIN" "$@"; }

# IPv6 filtering: only when the router does IPv6 (LF_IPV6=0|1 overrides)
fw_v6() {
	if [ -z "$FW_V6" ]; then
		[ -f "$LF_RUN/v6.off" ] && FW_V6=0
	fi
	if [ -z "$FW_V6" ]; then
		case "${LF_IPV6:-auto}" in
			0) FW_V6=0;;
			1) FW_V6=1;;
			*) FW_V6=0
			   [ -f /proc/net/if_inet6 ] && have "$IP6T_BIN" && \
				$IP6T -n -L FORWARD >/dev/null 2>&1 && FW_V6=1;;
		esac
	fi
	[ "$FW_V6" = 1 ]
}

fw_families() { fw_v6 && echo "4 6" || echo 4; }

fw_modules() {
	[ -f "$LF_RUN/.modules" ] && return 0
	local m
	for m in ip_set ip_set_hash_ip ip_set_hash_net xt_set; do
		modprobe "$m" >/dev/null 2>&1
	done
	: > "$LF_RUN/.modules"
}

# CTF bypass wanted: CTF on (ctf_disable=0) and QoS off (QoS turns CTF off
# and uses the packet marks itself). LF_CTF=0|1 overrides.
fw_ctf() {
	case "${LF_CTF:-auto}" in 0) return 1;; 1) return 0;; esac
	have nvram || return 1
	[ "$(nvram get ctf_disable 2>/dev/null)" = 0 ] && [ "$(nvram get qos_enable 2>/dev/null)" != 1 ]
}

# Tomato64's flow offloading (Advanced > Firewall; it comes switched off): a
# connection that runs is taken past the firewall. FreshTomato has no such setting
fw_offload() {
	have nvram || return 1
	case "$(nvram get flow_offloading 2>/dev/null)" in 1|2) return 0;; esac
	return 1
}

netem_loaded() { [ "$NETEM_BUILTIN" = 1 ] || grep -q '^sch_netem ' "${LF_PROC_MODULES:-/proc/modules}" 2>/dev/null; }

ipt_of() { [ "$1" = 6 ] && echo "$IP6T" || echo "$IPT"; }
ipt_f() { local f="$1"; shift; if [ "$f" = 6 ]; then $IP6T "$@"; else $IPT "$@"; fi; }   # 4|6 args...

# load an iptables-restore file without touching anyone else's rules
ipt_restore() { # 4|6 file [quiet]
	local r="$IPT_RESTORE"
	[ "$1" = 6 ] && r="$IP6T_RESTORE"
	if ! $r -n < "$2" 2> "$LF_RUN/ipt.err"; then
		[ -n "$3" ] || log err "iptables-restore rejected $2: $(head -n 3 "$LF_RUN/ipt.err" | tr '\n' ' ')"
		return 1
	fi
	rm -f "$LF_RUN/ipt.err"
}

# what a refused rules file was refused for, in one line: the tool's message
# and - when it names a line - that line of the file
ipt_err_text() { # file
	local n
	n="$(sed -n 's/.*line \([0-9][0-9]*\) failed.*/\1/p' "$LF_RUN/ipt.err" 2>/dev/null | head -n 1)"
	printf '%s' "$(head -n 2 "$LF_RUN/ipt.err" 2>/dev/null | tr '\n' ' ')"
	is_uint "$n" && printf '(line %s of the rules: %s)' "$n" "$(sed -n "${n}p" "$1" 2>/dev/null)"
}

# IPv6 rules for what this firmware's ip6tables can do -> the file to load
#   v6.noset  no SET target (some FreshTomato builds): the lines that add
#             servers to sets go, and what only works through them - the
#             "open for server tests" burst (its jump on new connections, the
#             checks of its set). IPv6 servers are then learned from the
#             connection table (v6_from_conntrack).
#   v6.noct   no connection-state match (IPv6 is switched off in the firmware,
#             so its connection tracking isn't loaded): the lines with it go
ipt_v6_file() { # file
	if [ -f "$LF_RUN/v6.noset" ]; then
		sed -e '/ -j SET /d' -e '/ -m conntrack /d' -e '/ --match-set lf_[A-Za-z0-9_]*_op6 /d' "$1" > "$1.noset"
		echo "$1.noset"
	elif [ -f "$LF_RUN/v6.noct" ]; then
		sed '/ -m conntrack /d' "$1" > "$1.noct"
		echo "$1.noct"
	else
		echo "$1"
	fi
}

# load one family's rules file. When ip6tables refuses the IPv6 rules, they
# are tried again without what it can't do (ipt_v6_file); what is left still
# filters. Strict zones drop new IPv6 servers before they reach the connection
# table, so without the SET target the game uses IPv4 there. IPv6 problems
# never stop IPv4.
ipt_load() { # 4|6 file
	local f="$1" file="$2" try
	if [ "$f" != 6 ]; then
		ipt_restore 4 "$file" quiet && return 0
		log err "iptables-restore rejected $file: $(ipt_err_text "$file")"
		return 1
	fi
	try="$(ipt_v6_file "$file")"
	ipt_restore 6 "$try" quiet && { rm -f "$LF_RUN/v6.refused"; return 0; }
	if [ ! -f "$LF_RUN/v6.noset" ] && grep -q "SET" "$LF_RUN/ipt.err" 2>/dev/null; then
		: > "$LF_RUN/v6.noset"
		try="$(ipt_v6_file "$file")"
		if ipt_restore 6 "$try" quiet; then
			log warning "IPv6: this firmware's ip6tables can't add servers to ipsets - IPv6 game servers are learned from the connection list instead (strict zones block new IPv6 servers before they can be learned, so the game uses IPv4 there)"
			rm -f "$LF_RUN/v6.refused"
			return 0
		fi
		rm -f "$LF_RUN/v6.noset"
	elif [ ! -f "$LF_RUN/v6.noset" ] && [ ! -f "$LF_RUN/v6.noct" ]; then
		: > "$LF_RUN/v6.noct"
		try="$(ipt_v6_file "$file")"
		if ipt_restore 6 "$try" quiet; then
			log warning "IPv6: this firmware's ip6tables refuses rules that look at the state of a connection (IPv6 switched off in the firmware?) - IPv6 is filtered without them: servers that contact the device first are not learned, and \"open for server tests\" does not open IPv6"
			rm -f "$LF_RUN/v6.refused"
			return 0
		fi
		rm -f "$LF_RUN/v6.noct"
	fi
	ipt_v6_off rejected "$(ipt_err_text "$try")" "$try"
	return 0
}

# why IPv6 is left out, for diag
v6_off_why() {
	case "$(head -n 1 "$LF_RUN/v6.refused" 2>/dev/null)" in
		incomplete*) echo "its rules were not all there after loading - see the debug report";;
		*) echo "ip6tables refused the rules";;
	esac
}

# IPv6 left out until the next apply (each one tries again): LobbyFence's IPv6
# rules taken away, IPv6 traffic passes unfiltered, IPv4 goes on as usual. For
# the debug report: what went wrong, what the kernel said, the rules
ipt_v6_off() { # rejected|incomplete detail rules-file
	log err "IPv6 rules $1 - IPv6 traffic is not filtered: $2"
	{
		echo "$( [ "$1" = rejected ] && echo refused || echo "$1") $(date '+%F %T' 2>/dev/null): $2"
		echo "kernel messages (last 5):"
		dmesg 2>/dev/null | tail -n 5 | sed 's/^/  /'
		echo "the rules:"
		awk '{ printf "%4d  %s\n", NR, $0 }' "$3" 2>/dev/null | head -n 120
	} > "$LF_RUN/v6.refused" 2>/dev/null
	: > "$LF_RUN/v6.off"
	ipt_remove 6
}

# (a kernel older than the ipset program - UniFi OS on the UDM Pro, kernel 4.19 -
# makes every ipset command warn "Kernel support protocol versions 6-6 while
# userspace supports protocol versions 6-7": harmless, and not the reason)
ipset_restore() { # file
	[ -s "$1" ] || return 0
	if ! $IPSET -exist restore < "$1" 2> "$LF_RUN/ipset.err"; then
		log err "ipset rejected $1: $(grep -v 'protocol versions' "$LF_RUN/ipset.err" | head -n 3 | tr '\n' ' ')"
		return 1
	fi
	rm -f "$LF_RUN/ipset.err"
}

# Lines for a restore file (ipset's, iptables'): put together here with "o" and
# written in one go with "o_flush" - on Asus routers every echo is a program of
# its own. (In pieces of 10 KB: there printf takes no more than 128 KB.)
OUT=""
o() {
	OUT="$OUT$1
"
	case "${#OUT}" in ?????*) o_flush;; esac
}
o_flush() { [ -z "$OUT" ] || { printf '%s' "$OUT"; OUT=""; }; }

# restore commands that give set $1 exactly the members of the list $4
# ("a, b, c", as addr_list writes it) - swapped in: no gap
ipset_fill() { # name type family list -> o
	local n="$1" a l="$4"
	o "create $n $2 family $3"
	o "create ${n}_t $2 family $3"
	o "flush ${n}_t"
	words_fix l
	set -f
	for a in $l; do o "add ${n}_t $a"; done
	set +f
	o "swap ${n}_t $n"
	o "destroy ${n}_t"
}

# a set with timeouts: kept (with its contents) while its parameters are the
# same, otherwise replaced by a fresh one
ipset_timed() { # name family maxelem timeout -> o
	local n="$1" fa="$2" mx="$3" to="$4" cur=""
	ipset_want "$n"
	# (SETS_HAVE: "<name> <family> <maxelem> <timeout>", one per line)
	case "$SETS_HAVE" in
		*"
$n "*) cur="${SETS_HAVE#*"
$n "}"; cur="${cur%%"
"*}";;
	esac
	if [ "$cur" = "$fa $mx $to" ]; then
		return 0
	elif [ -n "$cur" ]; then
		o "create ${n}_t hash:ip family $fa maxelem $mx timeout $to"
		o "swap ${n}_t $n"
		o "destroy ${n}_t"
	else
		o "create $n hash:ip family $fa maxelem $mx timeout $to"
	fi
}

ipset_want() { SETS_WANT="$SETS_WANT$1
"; }

# "3074 3075-3079" -> multiport lists of at most 15 ports (a range counts 2),
# with spaces between them: port_chunks VAR ports
port_chunks() {
	local all="" out="" w=0 t a b c l="$2"
	words_fix l
	set -f
	for t in $l; do
		case "$t" in
			*[!0-9-]*|-*|*-|*-*-*) log warning "zone $Z_ID: ignoring bad port '$t'"; continue;;
		esac
		a="${t%-*}"; b="${t#*-}"
		num_fix a b
		if [ "$a" -lt 1 ] || [ "$b" -gt 65535 ] || [ "$b" -lt "$a" ]; then
			log warning "zone $Z_ID: ignoring bad port '$t'"; continue
		fi
		[ "$a" = "$b" ] && { c=1; t="$a"; } || { c=2; t="$a:$b"; }
		if [ $((w + c)) -gt 15 ]; then all="$all$out "; out=""; w=0; fi
		out="${out:+$out,}$t"; w=$((w + c))
	done
	set +f
	eval "$1=\$all\$out"
}

# --------------------------------------------------------------- rules

# the game ports of one group of the zone's devices (zone_group done): rules
# sending the devices' outgoing packets from chain $1 to $3 and their incoming
# ones from $2 to $4 (each packet once). $5: where the outgoing ones on the zone's
# own ports go instead (what is looked at against relays goes to $3)
ipt_port_rules() { # out-chain in-chain out-target in-target [own-ports-target] -> o
	local po="$1" pi="$2" go="${5:-$3}" gi="$4" protos p lp rp pp tp l r s d n
	case "$Z_PROTO" in udp) protos=udp;; tcp) protos=tcp;; *) protos="udp tcp";; esac
	port_chunks lp "$G_LPORT"; port_chunks rp "$G_RPORT"; port_chunks pp "$G_PORT"; port_chunks tp "$G_TPORT"
	for p in $protos; do
		if [ -n "$lp$rp" ]; then
			for l in ${lp:-ANY}; do for r in ${rp:-ANY}; do
				s=""; d=""
				[ "$l" = ANY ] || { s=" -m multiport --sports $l"; d=" -m multiport --dports $l"; }
				[ "$r" = ANY ] || { s="$s -m multiport --dports $r"; d="$d -m multiport --sports $r"; }
				o "-A $po -p $p$s -g $go"
				o "-A $pi -p $p$d -g $gi"
			done; done
		fi
		# either side: server port or device port
		for l in $pp; do o "-A $po -p $p -m multiport --dports $l -g $go"; o "-A $pi -p $p -m multiport --sports $l -g $gi"; done
		for l in $pp; do o "-A $po -p $p -m multiport --sports $l -g $go"; o "-A $pi -p $p -m multiport --dports $l -g $gi"; done
		[ -z "$lp$rp$pp" ] && { o "-A $po -p $p -g $go"; o "-A $pi -p $p -g $gi"; }
	done
	# server ports a zone for UDP filters over TCP as well
	for r in $tp; do o "-A $po -p tcp -m multiport --dports $r -g $go"; o "-A $pi -p tcp -m multiport --sports $r -g $gi"; done
	# Against relays: every server on a high UDP port is checked like those on the zone's own
	# ports; over TCP, on high ports, the relays and the servers known to be outside only
	if [ "$Z_RELAYS" = 1 ]; then
		go="$3"
		# (up to the first port left out, and from the last one on)
		n="$((${LF_RELAY_NOT% *} - 1)),$((${LF_RELAY_NOT#* } + 1))"
		o "-A $po -p udp -m multiport --dports $LF_RELAY_PORT:$n:65535 -g $go"
		o "-A $pi -p udp -m multiport --sports $LF_RELAY_PORT:$n:65535 -g $gi"
		# (the chain's name ends with the family)
		case "$po" in *4) r="lf_relay4 lf_${Z_ID}_out4";; *) r="lf_${Z_ID}_out6";; esac
		for s in $r; do
			o "-A $po -p tcp -m multiport --dports $LF_RELAY_TPORT:$n:65535 -m set --match-set $s dst -g $go"
			o "-A $pi -p tcp -m multiport --sports $LF_RELAY_TPORT:$n:65535 -m set --match-set $s src -g $gi"
		done
	fi
	return 0
}

# rules sending one group's devices' packets (zone_group done) to chains $2
# (from the device) and $3 (to the device) - with "up" or "down" only the one
ipt_dev_rules() { # parent out-chain in-chain family [up|down] -> o
	local s="lf_${Z_ID}_$G_TAG" f="$4" way="${5:-both}" d mac macs="$G_MACS"
	eval "d=\"\$G_DEV$f\""
	if [ -n "$d" ]; then
		[ "$way" = down ] || o "-A $1 -m set --match-set ${s}dev$f src -j $2"
		[ "$way" = up ] || o "-A $1 -m set --match-set ${s}dev$f dst -j $3"
	fi
	if [ -n "$macs" ]; then
		words_fix macs
		[ "$way" = down ] || for mac in $macs; do o "-A $1 -m mac --mac-source $mac -j $2"; done
		[ "$way" = up ] || o "-A $1 -m set --match-set ${s}mip$f dst -j $3"
	fi
	return 0
}

# chains and rules of one zone for one family -> stdout (zone_load done)
ipt_zone() { # zone family
	local z="$1" f="$2" s="lf_$1" c="LF_$1" p g sk w=""

	for p in "po$f" "pi$f" "o$f" "i$f" cm x; do o ":${c}_$p - [0:0]"; done
	# against relays the zone looks at every high port: the servers used on its own ports are
	# noted on the way in - of the others nobody can tell whose they are
	if [ "$Z_RELAYS" = 1 ]; then
		w="${c}_w$f"
		o ":$w - [0:0]"
		o "-A $w -j SET --add-set ${s}_own$f dst --exist"
		o "-A $w -g ${c}_o$f"
	fi
	[ "$Z_BURST" -gt 0 ] && { o ":${c}_b$f - [0:0]"; o ":${c}_co - [0:0]"; }

	# which packets belong to the zone: its devices and their game ports - the
	# devices on the zone's ports, then each type that has ports of its own
	for g in "" $Z_GROUPS; do
		zone_group "$g"
		[ "$f" = 4 ] && [ -z "$G_LPORT$G_RPORT$G_PORT" ] && [ -n "$G_DEV4$G_DEV6$G_MACS" ] && \
			log warning "zone $z: no ports set, ALL $Z_PROTO traffic of its devices is filtered"
		[ -n "$g" ] && { o ":${c}_${G_TAG}po$f - [0:0]"; o ":${c}_${G_TAG}pi$f - [0:0]"; }
		ipt_dev_rules LF_FWD "${c}_${G_TAG}po$f" "${c}_${G_TAG}pi$f" "$f"
		ipt_port_rules "${c}_${G_TAG}po$f" "${c}_${G_TAG}pi$f" "${c}_o$f" "${c}_i$f" "$w"
	done

	# outbound (device -> server)
	o "-A ${c}_o$f -m set --match-set lf_priv$f dst -j RETURN"
	# hardware acceleration would let the game's later packets skip all this
	# (FW_SKIP4 / FW_SKIP6: a target that keeps the flow out of it, if any)
	eval "sk=\"\$FW_SKIP$f\""
	[ -n "$sk" ] && o "-A ${c}_o$f -j $sk"
	# lag simulator: the game's packets get the zone's mark, tc sends marked
	# packets through netem (uploads on the WAN side, downloads on the LAN side)
	[ -n "$Z_LAG_MARK" ] && [ "$Z_LAG_DIR" != down ] && o "-A ${c}_o$f -j MARK --set-xmark $Z_LAG_MARK/$LAG_MASK"
	o "-A ${c}_o$f -j ${c}_cm"
	# "active now": the device sent to this server within the last seconds;
	# every packet keeps the server "seen" (long matches stay current)
	o "-A ${c}_o$f -j SET --add-set ${s}_now$f dst --exist"
	o "-A ${c}_o$f -j SET --add-set ${s}_seen$f dst --exist"
	o "-A ${c}_o$f -m set --match-set ${s}_fa$f dst -j RETURN"
	o "-A ${c}_o$f -m set --match-set ${s}_fb$f dst -g ${c}_x"
	[ "$f$Z_RELAYS" = 41 ] && o "-A ${c}_o4 -m set --match-set lf_relay4 dst -g ${c}_x"
	if [ "$Z_BURST" -gt 0 ]; then
		o "-A ${c}_o$f -m conntrack --ctstate NEW -j ${c}_b$f"
		o "-A ${c}_o$f -m set --match-set ${s}_op$f src -g ${c}_co"
	fi
	o "-A ${c}_o$f -m set --match-set ${s}_in$f dst -j RETURN"
	o "-A ${c}_o$f -m set --match-set ${s}_out$f dst -g ${c}_x"
	o "-A ${c}_o$f -j SET --add-set ${s}_nw$f dst --exist"
	# (one nobody has placed yet, but in a data centre inside the region)
	[ "$f$Z_STRICT" = 41 ] && o "-A ${c}_o4 -m set --match-set ${s}_dc4 dst -j RETURN"
	[ "$Z_STRICT" = 1 ] && o "-A ${c}_o$f -g ${c}_x"

	# inbound (server -> device): new connections count as "seen"
	o "-A ${c}_i$f -m set --match-set lf_priv$f src -j RETURN"
	[ -n "$sk" ] && o "-A ${c}_i$f -j $sk"
	[ -n "$Z_LAG_MARK" ] && [ "$Z_LAG_DIR" != up ] && o "-A ${c}_i$f -j MARK --set-xmark $Z_LAG_MARK/$LAG_MASK"
	o "-A ${c}_i$f -j ${c}_cm"
	o "-A ${c}_i$f -m conntrack --ctstate NEW -j SET --add-set ${s}_seen$f src --exist"
	o "-A ${c}_i$f -m set --match-set ${s}_fa$f src -j RETURN"
	o "-A ${c}_i$f -m set --match-set ${s}_fb$f src -g ${c}_x"
	[ "$f$Z_RELAYS" = 41 ] && o "-A ${c}_i4 -m set --match-set lf_relay4 src -g ${c}_x"
	[ "$Z_BURST" -gt 0 ] && o "-A ${c}_i$f -m set --match-set ${s}_op$f dst -g ${c}_co"
	o "-A ${c}_i$f -m set --match-set ${s}_in$f src -j RETURN"
	o "-A ${c}_i$f -m set --match-set ${s}_out$f src -g ${c}_x"
	o "-A ${c}_i$f -m conntrack --ctstate NEW -j SET --add-set ${s}_nw$f src --exist"
	[ "$f$Z_STRICT" = 41 ] && o "-A ${c}_i4 -m set --match-set ${s}_dc4 src -j RETURN"
	[ "$Z_STRICT" = 1 ] && o "-A ${c}_i$f -g ${c}_x"

	# "open for server tests": a new server that no longer fits into the
	# size-limited burst set means "more than N servers at once" - (re)open
	if [ "$Z_BURST" -gt 0 ]; then
		o "-A ${c}_b$f -j SET --add-set ${s}_bu$f dst"
		o "-A ${c}_b$f -m set ! --match-set ${s}_bu$f dst -j SET --add-set ${s}_op$f src --exist"
		o "-A ${c}_co -j RETURN"
	fi
	# counting chains: their last rule carries the count
	o "-A ${c}_cm -j RETURN"
	[ "$G_LOG" = 1 ] && o "-A ${c}_x -m limit --limit 6/min --limit-burst 3 -j LOG --log-prefix \"lobbyfence $z: \" --log-level 6"
	if [ "$Z_MODE" = enforce ]; then o "-A ${c}_x -j DROP"; else o "-A ${c}_x -j RETURN"; fi
	o_flush
}

# the zone's sets (static ones filled, the others kept) -> o;
# ZONE_DEVS=1 when the zone has a device address
ipset_zone() { # zone family
	local f="$2" s="lf_$1" fa g
	fa=inet; [ "$f" = 6 ] && fa=inet6
	# the devices on the zone's ports, then each type that has ports of its own
	# (the current addresses of MAC devices: filled by refresh_sets)
	ZONE_DEVS=0
	for g in "" $Z_GROUPS; do
		zone_group "$g"
		eval "ipset_fill \"\${s}_\${G_TAG}dev$f\" hash:net \"\$fa\" \"\$G_DEV$f\""
		o "create ${s}_${G_TAG}mip$f hash:ip family $fa"
		ipset_want "${s}_${G_TAG}dev$f"; ipset_want "${s}_${G_TAG}mip$f"
		[ -n "$G_DEV4$G_DEV6$G_MACS" ] && ZONE_DEVS=1
	done
	ipset_fill "${s}_fa$f" hash:net "$fa" "$(addr_list "$f" $Z_ALLOW)"
	ipset_fill "${s}_fb$f" hash:net "$fa" "$(addr_list "$f" $Z_BLOCK)"
	ipset_want "${s}_fa$f"; ipset_want "${s}_fb$f"
	# filled by refresh_sets: created here when missing
	o "create ${s}_in$f hash:ip family $fa maxelem 262144"
	o "create ${s}_out$f hash:ip family $fa maxelem 262144"
	ipset_want "${s}_in$f"; ipset_want "${s}_out$f"
	# strict: the data centres inside the region (zone_nets) - up to some thousands, so
	# not one by one through the shell
	if [ "$f$Z_STRICT" = 41 ]; then
		o "create ${s}_dc4 hash:net family inet"
		o "create ${s}_dc4_t hash:net family inet"
		o "flush ${s}_dc4_t"
		o_flush
		zone_nets "$1" | sed "s/^/add ${s}_dc4_t /"
		o "swap ${s}_dc4_t ${s}_dc4"
		o "destroy ${s}_dc4_t"
		ipset_want "${s}_dc4"
	fi
	ipset_timed "${s}_seen$f" "$fa" 65536 "$SEEN_TIMEOUT"
	ipset_timed "${s}_now$f" "$fa" 65536 "$LF_NOW_TIMEOUT"
	# servers the zone knows nothing about yet (not inside, outside or listed):
	# the learning loop's quick check every 2 s - emptied by each learning pass
	ipset_timed "${s}_nw$f" "$fa" 65536 "$SEEN_TIMEOUT"
	# (kept a little longer than in "seen": see fw_own)
	[ "$Z_RELAYS" = 1 ] && ipset_timed "${s}_own$f" "$fa" 65536 "$((SEEN_TIMEOUT + 60))"
	if [ "$Z_BURST" -gt 0 ]; then
		ipset_timed "${s}_bu$f" "$fa" "$Z_BURST" "$Z_BURST_WIN"
		ipset_timed "${s}_op$f" "$fa" 1024 "$Z_BURST_OPEN"
	fi
}

# CTF bypass for the zone's devices (mangle table): every group's packets go
# to CTF_TARGET (FreshTomato: the mark CTF leaves alone) -> o
ipt_ctf_zone() { # zone family
	local f="$2" t="$CTF_TARGET" s d mac g
	for g in "" $Z_GROUPS; do
		zone_group "$g"
		s="lf_${1}_$G_TAG"
		eval "d=\"\$G_DEV$f\""
		[ -n "$d" ] && { o "-A LF_CTF_IN -m set --match-set ${s}dev$f src -j $t"; o "-A LF_CTF_OUT -m set --match-set ${s}dev$f dst -j $t"; }
		if [ -n "$G_MACS" ]; then
			d="$G_MACS"; words_fix d
			for mac in $d; do o "-A LF_CTF_IN -m mac --mac-source $mac -j $t"; done
			o "-A LF_CTF_OUT -m set --match-set ${s}mip$f dst -j $t"
		fi
	done
}

# LobbyFence's chains that exist right now in a table: ipt_chains 4|6 filter|mangle
ipt_chains() { ipt_f "$1" -t "$2" -S 2>/dev/null | awk '$1 == "-N" && $2 ~ /^LF_/ { print $2 }'; }

# does this kernel / iptables know a target (in that table)? Tried once in a
# scratch chain, remembered until the next reboot.  ipt_target_ok 4|6 'TARGET [options]' [table]
ipt_target_ok() {
	local f="$1" t="$2" tb="${3:-filter}" key r="" k="$2"
	while :; do case "$k" in *[!A-Za-z0-9_]*) k="${k%%[!A-Za-z0-9_]*}_${k#*[!A-Za-z0-9_]}";; *) break;; esac; done
	[ "$tb" = filter ] || k="$tb.$k"
	key="$LF_RUN/target.$f.$k"
	read -r r 2>/dev/null < "$key"
	case "$r" in 0|1) ;; *)
		r="$IPT_RESTORE"; [ "$f" = 6 ] && r="$IP6T_RESTORE"
		if printf '*%s\n:LF_TEST - [0:0]\n-A LF_TEST -j %s\nCOMMIT\n' "$tb" "$t" | $r -n >/dev/null 2>&1; then
			echo 1 > "$key"
		else
			echo 0 > "$key"
		fi
		printf '*%s\n:LF_TEST - [0:0]\n-X LF_TEST\nCOMMIT\n' "$tb" | $r -n >/dev/null 2>&1
		r=0; read -r r 2>/dev/null < "$key";;
	esac
	[ "$r" = 1 ]
}

# the iptables-restore lines that leave exactly <want> (0|1) jumps from a
# built-in chain to one of LobbyFence's: counted, not just checked - a jump
# added twice (two applies at once, a check that failed on the xtables lock)
# would otherwise stay behind when LobbyFence is stopped. Nothing is changed
# when iptables can't be asked. A new jump goes first in the chain - or last,
# with "end".   ipt_jump 4|6 table chain target want [end]
ipt_jump() {
	local out n
	out="$(ipt_f "$1" -t "$2" -S "$3" 2>/dev/null)" || return 0
	n="$(printf '%s\n' "$out" | grep -c -x -- "-A $3 -j $4")"
	if [ "${n:-0}" -lt "$5" ]; then
		if [ "${6:-}" = end ]; then echo "-A $3 -j $4"; else echo "-I $3 1 -j $4"; fi
	else
		while [ "$n" -gt "$5" ]; do echo "-D $3 -j $4"; n=$((n - 1)); done
	fi
}

# (re)write the rules files for every family -> $FW_RULES.<4|6>
ipt_rules() {
	local f ctf=0
	fw_ctf && ctf=1
	fw_prepare
	ipt_lag_zones
	for f in $(fw_families); do
		ipt_rules_file "$f" "$ctf" || return 1
	done
	return 0
}

# one family's rules file, which must hold every zone's chains: one that came
# out without them (an Asus router's IPv6 file once did, its IPv4 file written
# just before was complete) is written again. Still incomplete: IPv4 fails the
# apply; IPv6 is loaded as it is and found incomplete there (ipt_load_all)
ipt_rules_file() { # 4|6 ctf
	local f="$1" n=0 miss
	while :; do
		ipt_rules_write "$f" "$2"
		miss="$(ipt_file_missing "$f")"
		[ -z "$miss" ] && return 0
		n=$((n + 1))
		ipt_file_note "$f" "$miss" "$n"
		[ "$n" -lt 2 ] || break
		log warning "the IPv$f rules came out without$miss - writing them again"
	done
	log err "the IPv$f rules keep coming out without$miss"
	[ "$f" = 6 ]
}

ipt_rules_write() { # 4|6 ctf
	local f="$1" z old zp want e="$LF_RUN/rules.err.$$"
	{
		echo "*filter"
		echo ":LF_FWD - [0:0]"
		# The zones' part is kept in memory. It went through a file of its own
		# before - and an Asus router found that file gone right after writing
		# it, twice (the IPv6 rules came out without their zone). Heredocs, not
		# printf: on Asus printf is a program, and takes no argument over 128 KB.
		zp="$(for z in $ZONES_ON; do
			zone_load "$z"
			Z_LAG_MARK="$(ipt_lag_mark "$z")"
			ipt_zone "$z" "$f"
		done)"
		# (for a note when the file comes out without a zone: how big the zones' part was)
		RW_PART="${#zp} bytes"
		want=" $(awk '/^:/ { printf "%s ", substr($1, 2) }' <<EOF
$zp
EOF
)LF_FWD "
		# chains of zones that are gone: emptied, then removed below
		for old in $(ipt_chains "$f" filter); do case "$want" in *" $old "*) ;; *) echo ":$old - [0:0]";; esac; done
		[ -n "$zp" ] && cat <<EOF
$zp
EOF
		ipt_jump "$f" filter FORWARD LF_FWD 1
		for old in $(ipt_chains "$f" filter); do case "$want" in *" $old "*) ;; *) echo "-X $old";; esac; done
		echo "COMMIT"
		# (some firmware has no mangle table for IPv6)
		ipt_f "$f" -t mangle -n -L FORWARD >/dev/null 2>&1 && ipt_mangle "$f" "$2"
	} > "$FW_RULES.$f" 2> "$e"
	# what the shell and the tools said meanwhile: kept for that note, and passed on
	RW_ERR="$(head -n 3 "$e" 2>/dev/null | tr '\n' ' ')"
	cat "$e" >&2 2>/dev/null
	rm -f "$e"
}

# the zones a family's rules file has no chains for: " zone <a> zone <b>"
# (nothing when it is complete). A chain counts when the filter part declares
# it and does not delete it again: a file whose zone part went missing still
# declares the zone's chains the firewall has now - to empty them and delete
# them (-X) as chains no longer wanted
ipt_file_missing() { # 4|6
	local z want=""
	for z in $ZONES_ON; do want="$want $z"; done
	[ -n "$want" ] || return 0
	awk -v f="$1" -v zones="$want" '/^\*/ { t = substr($1, 2); next }
		t != "filter" { next }
		/^:/ { have[substr($1, 2)] = 1; next }
		$1 == "-X" { delete have[$2] }
		END { n = split(zones, z, " ")
			for (i = 1; i <= n; i++)
				if (!(("LF_" z[i] "_o" f) in have) || !(("LF_" z[i] "_i" f) in have)) o = (o == "" ? " " : o ", ") "zone " z[i]
			printf "%s", o }' "$FW_RULES.$1" 2>/dev/null
}

# what of LobbyFence's filter rules the firewall lacks right now: the jump into
# them, each zone's chains (nothing when all is there - or iptables could not
# be asked: that is never taken for "missing"). The listing goes through a
# file: a whole filter table can be over 128 KB, more than one argument may be
# where printf is a program of its own (Asus)
ipt_missing() { # 4|6 zones
	local f="$1" t="$LF_RUN/ipt.S.$$"
	ipt_f "$f" -t filter -S > "$t" 2>/dev/null || { rm -f "$t"; return 0; }
	awk -v f="$f" -v zones="$2" '
		/^-P FORWARD / { asked = 1 }
		$0 == "-A FORWARD -j LF_FWD" { jump = 1 }
		$1 == "-N" { have[$2] = 1 }
		END {
			if (!asked) exit
			if (!jump) o = " the jump into its rules"
			n = split(zones, z, " ")
			for (i = 1; i <= n; i++)
				if (!(("LF_" z[i] "_o" f) in have) || !(("LF_" z[i] "_i" f) in have)) o = (o == "" ? " " : o ", ") "zone " z[i]
			printf "%s", o
		}' "$t"
	rm -f "$t"
}

# every family's rules loaded, then looked for in the firewall itself. Rules
# iptables-restore took without a complaint, yet not all there (an Asus
# router's IPv4 rules once lacked their zone's chains right after loading; a
# load moments later was fine): that family's LobbyFence rules taken out,
# written again for the firewall as it is then and loaded once more. Still
# not all there: IPv4 fails; IPv6 is left out (ipt_v6_off) - IPv6 problems
# never stop IPv4
ipt_load_all() {
	local f miss try ctf
	for f in $(fw_families); do
		try=1
		while :; do
			ipt_load "$f" "$FW_RULES.$f" || return 1
			miss=""
			[ "$f" = 6 ] && [ -f "$LF_RUN/v6.off" ] && break
			miss="$(ipt_missing "$f" "$ZONES_ON")"
			[ -n "$miss" ] || break
			ipt_incomplete_note "$f" "$miss" "$try"
			[ "$try" = 1 ] || break
			try=2
			log warning "the IPv$f rules were loaded, but the firewall lacks$miss - taking them out and loading them again"
			ipt_remove "$f"
			ctf=0; fw_ctf && ctf=1
			ipt_rules_file "$f" "$ctf" || return 1
		done
		[ -z "$miss" ] && continue
		if [ "$f" != 6 ]; then
			log err "the IPv4 rules were loaded, but the firewall lacks$miss"
			return 1
		fi
		ipt_v6_off incomplete "they were loaded, but the firewall lacks$miss" "$FW_RULES.6"
	done
	# (what the learning pass checks: the zones put in place, not ones saved
	# meanwhile that the next apply puts in)
	echo "$ZONES_ON" > "$LF_RUN/zones.applied"
	return 0
}

# for the debug report: a rules file that came out without a zone - the zones
# it was written for, how big their part came out, the files the command had
# open, what the shell and the tools said while it was written
ipt_file_note() { # family missing write
	{
		echo "$(date '+%F %T' 2>/dev/null) IPv$1 rules file, write $3 of 2: it came out without$2"
		echo "  zones: ${ZONES_ON:-none}; their part: ${RW_PART:-?}; open files: $(ls /proc/$$/fd 2>/dev/null | wc -l | tr -d ' ') (limit $(ulimit -n 2>/dev/null))"
		echo "  the shell and the tools said: ${RW_ERR:-nothing}"
	} >> "$LF_RUN/ipt.incomplete" 2>/dev/null
	ipt_note_trim
}

# the notes keep their last 60 lines (RAM, until the router restarts)
ipt_note_trim() {
	tail -n 60 "$LF_RUN/ipt.incomplete" > "$LF_RUN/ipt.incomplete.tmp" 2>/dev/null && mv "$LF_RUN/ipt.incomplete.tmp" "$LF_RUN/ipt.incomplete"
}

# for the debug report: rules not all there right after loading - what was
# missing, what the rules file declared (and deleted), what the firewall had then
ipt_incomplete_note() { # family missing try
	local f="$1"
	{
		echo "$(date '+%F %T' 2>/dev/null) IPv$f, load $3 of 2: the firewall lacks$2"
		awk '/^\*/ { t = substr($1, 2); next } t != "filter" { next }
			/^:/ { d = d " " substr($1, 2); nd++; next } $1 == "-X" { x = x " " $2 } $1 == "-A" || $1 == "-I" { nr++ }
			END { printf "  the rules file: %d chain(s), %d rule(s)%s\n  declared:%s\n", nd, nr, (x != "" ? ", deleted:" x : ""), d }' "$FW_RULES.$f" 2>/dev/null
		$(ipt_of "$f") -t filter -S 2>/dev/null | awk '$1 == "-N" { n++; if ($2 ~ /^LF_/) lf = lf " " $2 } $0 == "-A FORWARD -j LF_FWD" { j++ }
			END { printf "  the firewall right after: %d chain(s) in its filter table, jumps to LF_FWD: %d, LobbyFence chains:%s\n", n, j, (lf == "" ? " none" : lf) }'
	} >> "$LF_RUN/ipt.incomplete" 2>/dev/null
	ipt_note_trim
}

# the learning pass: all of LobbyFence's rules still there, in both families?
# (fw_exists only looks for IPv4's hook) -> FW_MISSING says what is not
fw_complete() {
	local zones t n
	if read -r t 2>/dev/null < "$LF_RUN/sets.wait"; then
		n="$(now)"
		is_uint "$t" && [ "$n" -ge "$t" ] && [ $((n - t)) -lt 60 ] || { FW_MISSING="the saved settings are newer than the rules"; return 1; }
	fi
	zones="$(cat "$LF_RUN/zones.applied" 2>/dev/null)"
	FW_MISSING="$(ipt_missing 4 "$zones")"
	[ -z "$FW_MISSING" ] || { FW_MISSING="IPv4:$FW_MISSING"; return 1; }
	if fw_v6 && [ ! -f "$LF_RUN/v6.off" ]; then
		FW_MISSING="$(ipt_missing 6 "$zones")"
		[ -z "$FW_MISSING" ] || { FW_MISSING="IPv6:$FW_MISSING"; return 1; }
	fi
	return 0
}

# the mangle table: CTF bypass chains (FreshTomato) and what the platform adds
# (fw_mangle_extra: chain lines and rules on stdout, its hooks in MANGLE_HOOKS
# as "BUILTIN:CHAIN ..." - first in the built-in chain - or MANGLE_HOOKS_END -
# last in it); LobbyFence chains no longer wanted are taken out
ipt_mangle() { # family ctf
	local f="$1" ctf="$2" body="$LF_RUN/mangle.rules.$$" want z old h b
	MANGLE_HOOKS=""; MANGLE_HOOKS_END=""; OUT=""
	{
		if [ "$ctf" = 1 ]; then
			o ":LF_CTF_IN - [0:0]"
			o ":LF_CTF_OUT - [0:0]"
			for z in $ZONES_ON; do
				zone_load "$z"
				ipt_ctf_zone "$z" "$f"
			done
			MANGLE_HOOKS="PREROUTING:LF_CTF_IN POSTROUTING:LF_CTF_OUT"
			o_flush
		fi
		fw_mangle_extra "$f"
		o_flush
	} > "$body"
	want=" $(awk '/^:/ { printf "%s ", substr($1, 2) }' "$body")"
	echo "*mangle"
	for old in $(ipt_chains "$f" mangle); do case "$want" in *" $old "*) ;; *) echo ":$old - [0:0]";; esac; done
	# every chain declared before any rule refers to it
	grep '^:' "$body"
	grep -v '^:' "$body"
	for h in $MANGLE_HOOKS; do
		ipt_jump "$f" mangle "${h%%:*}" "${h#*:}" 1
	done
	for h in $MANGLE_HOOKS_END; do
		ipt_jump "$f" mangle "${h%%:*}" "${h#*:}" 1 end
	done
	for old in $(ipt_chains "$f" mangle); do
		case "$want" in *" $old "*) continue;; esac
		for b in PREROUTING INPUT FORWARD OUTPUT POSTROUTING; do
			ipt_jump "$f" mangle "$b" "$old" 0
		done
		echo "-X $old"
	done
	echo "COMMIT"
	rm -f "$body"
}

# platform hooks (nothing to do on FreshTomato): before the rules are written,
# additions to the mangle table, after the rules are in place; another way to
# add the lag when netem can't (0 = it does now), stopping that again, and
# whether there is such a way here (asked before anything is set up)
fw_prepare() { :; }
fw_mangle_extra() { :; }
fw_after_rules() { :; }
fw_lag_fallback() { return 1; }
fw_lag_stop() { :; }
fw_lag_has_fallback() { return 1; }

# ---------------------------------------------------------------- backend API

# rules hooked in and the sets present
fw_exists() {
	$IPT -n -L LF_FWD >/dev/null 2>&1 && $IPT -C FORWARD -j LF_FWD 2>/dev/null
}

# sets + rules files for the configuration
fw_build() {
	local z f
	fw_modules
	# servers stay in the "seen" sets for two learning passes (min. 2 minutes)
	SEEN_TIMEOUT=$((G_INTERVAL * 2)); [ "$SEEN_TIMEOUT" -ge 120 ] || SEEN_TIMEOUT=120
	# (IPv6 refused earlier: every apply tries again - the settings may have changed)
	rm -f "$LF_RUN/v6.off"
	FW_V6=""; fw_v6
	$IPSET list -t 2>/dev/null | lfawk ipset_headers > "$LF_RUN/sets.have"
	SETS_HAVE="
$(cat "$LF_RUN/sets.have" 2>/dev/null)
"
	SETS_WANT=""; OUT=""
	{
		for f in $(fw_families); do
			if [ "$f" = 4 ]; then
				ipset_fill lf_priv4 hash:net inet "0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.0.2.0/24 192.168.0.0/16 198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/3"
			else
				ipset_fill lf_priv6 hash:net inet6 "::/127 ::ffff:0:0/96 2001:db8::/32 fc00::/7 fe80::/10 ff00::/8"
			fi
			ipset_want "lf_priv$f"
			[ "$f" = 4 ] && { ipset_fill lf_relay4 hash:net inet "$LF_RELAYS"; ipset_want lf_relay4; }
			for z in $ZONES_ON; do
				zone_load "$z"
				[ "$Z_MODE" = enforce ] && [ "$Z_HAS_REGION" = 0 ] && [ "$f" = 4 ] && \
					log warning "zone $z: no region drawn yet - every server is blocked except allow_ip"
				ipset_zone "$z" "$f"
				[ "$ZONE_DEVS" = 0 ] && [ "$f" = 4 ] && log warning "zone $z: no valid device address, zone is inactive"
			done
		done
		o_flush
	} > "$FW_RULES.ipset"
	OUT="$SETS_WANT"; o_flush > "$LF_RUN/sets.want"; OUT=""
	ipt_rules
}

# sets first (the rules refer to them), then the rules, then old sets away
fw_commit() {
	local n want
	rm -f "$LF_RUN/sets.wait"
	ipset_restore "$FW_RULES.ipset" || return 1
	ipset_restore "$FW_SETS" || return 1
	ipt_load_all || return 1
	# IPv6 switched off since the last apply: take the IPv6 rules away
	if ! fw_v6 && have "$IP6T_BIN" && $IP6T -n -L LF_FWD >/dev/null 2>&1; then
		ipt_remove 6
	fi
	want="
$(cat "$LF_RUN/sets.want")
"
	for n in $($IPSET list -n 2>/dev/null); do
		case "$n" in lf_*) case "$want" in *"
$n
"*) ;; *) $IPSET destroy "$n" 2>/dev/null;; esac;; esac
	done
	return 0
}

fw_post_apply() {
	# per-connection packet counts, for the packets/s of "active now" servers
	[ -w /proc/sys/net/netfilter/nf_conntrack_acct ] && [ "$(cat /proc/sys/net/netfilter/nf_conntrack_acct)" != 1 ] && \
		echo 1 > /proc/sys/net/netfilter/nf_conntrack_acct
	fw_ctf && echo 1 > "$LF_RUN/ctf.on" || rm -f "$LF_RUN/ctf.on"
	ipt_lag_apply
	fw_after_rules
	return 0
}

# ------------------------------------------------------------ lag simulator

# zones with the lag simulator on, as "zone:index" (index -> mark and tc band)
ipt_lag_zones() {
	local z n=0
	LAG_ZONES=""; LAG_OVER=""
	for z in $ZONES_ON; do
		zone_load "$z"
		[ "$Z_LAG" = 1 ] || continue
		# 16 queue bands: 3 for normal traffic, 12 zones, one spare
		[ "$n" -lt 12 ] || { LAG_OVER="$LAG_OVER $z"; continue; }
		n=$((n + 1))
		LAG_ZONES="$LAG_ZONES $z:$n"
	done
}

ipt_lag_mark() { # zone -> its mark, empty when the zone has no lag
	local zn
	[ "$LAG_SUPPORTED" = 1 ] || return 0
	for zn in $LAG_ZONES; do
		[ "${zn%%:*}" = "$1" ] && { printf '0x%08x' $(( ${zn#*:} << LAG_SHIFT )); return 0; }
	done
}

# netem arguments for the zone loaded with zone_load
# the kernel's queue timer: how finely it can time a packet's release, in ms
# (0: 1 ms or finer). Without high-resolution timers it ticks with the
# kernel's clock (100 Hz: every 10 ms), and netem holds each packet until the
# first tick after its time - half a step more on average.
lag_timer_step() {
	local hz
	hz="$(awk '{ print $4; exit }' "${LF_PSCHED:-/proc/net/psched}" 2>/dev/null)"
	case "$hz" in ""|*[!0-9a-fA-F]*) echo 0; return;; esac
	hz=$(printf '%d' "0x$hz" 2>/dev/null) || { echo 0; return; }
	if [ "$hz" -gt 0 ] && [ "$hz" -lt 1000 ]; then echo $(( (1000 + hz / 2) / hz )); else echo 0; fi
}

# microseconds as the milliseconds tc, lf-netem and lf-lagd take: 7500 -> 7.5
us_ms() {
	local f=$(($1 % 1000 + 1000))
	f="${f#1}"
	while :; do case "$f" in *0) f="${f%0}";; *) break;; esac; done
	echo "$(($1 / 1000))${f:+.$f}"
}

ipt_netem_args() {
	local a="limit 10000" dl=$((Z_LAG_DELAY * 1000)) jt=$((Z_LAG_JITTER * 1000)) st
	# both ways: the packets pass twice (out and back), so each pass gets half -
	# to the half millisecond (15 ms: 7.5 each way, not 7)
	if [ "$Z_LAG_DIR" = both ]; then dl=$((dl / 2)); jt=$((jt / 2)); fi
	# a coarse queue timer adds half its step on average: taken off, so the
	# extra ping matches the setting on average
	st="$(lag_timer_step)"
	if [ "$st" -gt 1 ] && [ "$dl" -gt 0 ]; then
		dl=$((dl - st * 500)); [ "$dl" -lt 0 ] && dl=0
	fi
	if [ "$dl" -gt 0 ] || [ "$jt" -gt 0 ]; then
		a="$a delay $(us_ms "$dl")ms"
		[ "$jt" -gt 0 ] && a="$a $(us_ms "$jt")ms"
	fi
	case "$Z_LAG_LOSS" in *[1-9]*) a="$a loss ${Z_LAG_LOSS}%";; esac
	echo "$a"
}

boot_id() { cat "$LF_BOOT_ID" 2>/dev/null || echo unknown; }
uptime_s() { awk '{ printf "%d", $1 }' /proc/uptime; }

# the kernel build and module netem works with ("works" holds for these only)
netem_id() {
	echo "$(uname -r 2>/dev/null) $(uname -v 2>/dev/null | tr -c 'A-Za-z0-9.:+\n' '_') $({ cksum || md5sum; } 2>/dev/null < "$LF_NETEM_KO" | awk '{ print $1 }')"
}
netem_ok() { [ -f "$LF_NETEM_OK" ] && [ "$(cat "$LF_NETEM_OK" 2>/dev/null)" = "$(netem_id)" ]; }

# the guard is this boot's (0), from an earlier boot (1), or there is none (2)
netem_guard() {
	local g t
	[ -f "$LF_NETEM_GUARD" ] || return 2
	read -r g t 2>/dev/null < "$LF_NETEM_GUARD"
	[ "$g" = "$(boot_id)" ] && [ "$(uptime_s)" -ge "${t:-0}" ] 2>/dev/null && return 0
	return 1
}

# before netem is used: 1 = the router restarted while netem was in use on an
# earlier boot - netem is not used
netem_trial() {
	netem_guard; case $? in 0) return 0;; 1) return 1;; esac
	echo "$(boot_id) $(uptime_s)" > "$LF_NETEM_GUARD"; sync
	return 0
}

# netem was not used after all (nothing set up): this boot's guard goes
netem_trial_unused() {
	netem_guard && { rm -f "$LF_NETEM_GUARD"; sync; }
	return 0
}

# netem stopped carrying traffic (lag switched off, LobbyFence stopped, a
# clean shutdown): a restart after this isn't netem's doing - this boot's
# guard goes. A guard from an earlier boot (a restart while netem was in use)
# stays.
netem_trial_stop() {
	netem_guard && { rm -f "$LF_NETEM_GUARD"; sync; }
	return 0
}

# packets that went through netem queues right now (0 when none / unknown)
netem_sent() {
	local d n=0 p
	for d in $(cat "$LF_RUN/lag.devs" 2>/dev/null); do
		case "$d" in queue*) continue;; esac
		p="$($TC -s qdisc show dev "$d" 2>/dev/null | awk '/^qdisc netem/ { on = 1; next } on && /Sent/ { for (i = 1; i < NF; i++) if ($(i + 1) ~ /^pkt/) s += $i; on = 0 } END { print s + 0 }')"
		case "$p" in ''|*[!0-9]*) ;; *) n=$((n + p));; esac
	done
	echo "$n"
}

# every pass: netem has carried game traffic for LF_NETEM_TRIAL seconds on
# this kernel and module -> recorded as working (the guard stays while in use)
netem_trial_check() {
	local g t
	netem_ok && return 0
	netem_guard || return 0
	[ -s "$LF_RUN/lag.devs" ] || return 0
	read -r g t 2>/dev/null < "$LF_NETEM_GUARD"
	[ $(( $(uptime_s) - ${t:-0} )) -ge "$LF_NETEM_TRIAL" ] || return 0
	[ "$(netem_sent)" -gt 0 ] || return 0
	netem_id > "$LF_NETEM_OK"; sync
	log notice "lag simulator: the netem module has carried game traffic for $LF_NETEM_TRIAL seconds - it works on this firmware"
}

# the netem module, loaded once
ipt_netem_load() {
	local err rc
	[ "$NETEM_BUILTIN" = 1 ] && return 0
	if ! netem_trial; then
		NETEM_ERR="netemcrash"; return 1
	fi
	grep -q '^sch_netem ' "${LF_PROC_MODULES:-/proc/modules}" 2>/dev/null && return 0
	if [ ! -f "$LF_NETEM_KO" ]; then
		netem_trial_unused
		NETEM_ERR="nonetem"; log warning "lag simulator: no netem module for kernel $(uname -r)"; return 1
	fi
	err="$(insmod "$LF_NETEM_KO" 2>&1)"; rc=$?
	if [ "$rc" -gt 128 ]; then
		# insmod itself was killed (a kernel oops while loading): never again
		NETEM_ERR="netemcrash"; echo crashed > "$LF_NETEM_GUARD"; sync
		log err "lag simulator: loading the netem module crashed ($rc) - it is not tried again: $err"
		return 1
	elif [ "$rc" != 0 ]; then
		netem_trial_unused
		NETEM_ERR="netemrefused"
		log warning "lag simulator: the kernel refused the netem module: $err $(dmesg 2>/dev/null | grep -i netem | tail -n 1)"
		return 1
	fi
	log notice "lag simulator: netem module loaded"
}

# tc could not set up netem: NETEM_WHY (its first line of output, empty when
# it said nothing) and its exit code -> NETEM_ERR, the error code for the map.
# "No such file or directory": the kernel has no netem; "Unknown qdisc": tc
# doesn't know it; anything else - or nothing at all - is tcfail, shown with
# tc's words or how it ended (a backend that can tell more replaces this)
fw_netem_fail() { # tc's exit code
	case "$NETEM_WHY" in
		*"nknown qdisc"*) NETEM_ERR=tcnonetem;;
		*"No such file or directory"*) NETEM_ERR=nonetem;;
		*) NETEM_ERR=tcfail;;
	esac
	[ -n "$NETEM_WHY" ] || NETEM_WHY="$(tc_silent_why "$1")"
}

# a netem queue on one band of ours (the zone loaded with zone_load): with tc -
# a backend whose tc can't may have another way. Output: what went wrong.
fw_netem_add() { # device parent handle
	# shellcheck disable=SC2046
	$TC qdisc add dev "$1" parent "$2" handle "$3" netem $(ipt_netem_args) 2>&1
}

# the filter that sends a lag zone's packets (its mark) to its band: tc, or
# (backend) another way. Output: what went wrong.
fw_filter_add() { # device parent mark/mask flowid
	$TC filter add dev "$1" parent "$2" protocol all prio 1 handle "$3" fw flowid "$4" 2>&1
}

# tc failed without a word: what its exit code says (above 128 it crashed -
# killed by signal code-128; 11 is a segmentation fault)
tc_silent_why() { # exit-code [program]
	if [ "$1" -gt 128 ] 2>/dev/null; then
		echo "${2:-tc} crashed without a message (signal $(($1 - 128))$([ "$1" = 139 ] && echo ': segmentation fault'))"
	else
		echo "${2:-tc} failed without a message (exit code $1)"
	fi
}

# where a zone's downloads leave (towards the device) and where uploads leave (WAN)
ipt_lag_devs() {
	local zones="$1" z a d out=""
	for z in $zones; do
		for a in $(cat "$LF_RUN/$z.dev" 2>/dev/null); do
			case "$a" in *:*|*/*) continue;; esac
			d="$($IPCMD route get "$a" 2>/dev/null | awk '{ for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit } }')"
			[ -n "$d" ] && case " $out " in *" $d "*) ;; *) out="$out $d";; esac
		done
	done
	[ -n "$out" ] || out="$(nvram get lan_ifname 2>/dev/null)"
	[ -n "$out" ] || out=br0
	LAG_DOWN_DEVS="$out"
	d="$($IPCMD route get 8.8.8.8 2>/dev/null | awk '{ for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit } }')"
	[ -n "$d" ] || d="$(nvram get "${NV_WAN_IF:-wan_iface}" 2>/dev/null)"
	LAG_UP_DEVS="$d"
}

# what somebody else put in a device's place for a queue (QoS, the bandwidth
# limiter: "cake 1:") - nothing when it is free: the kernel's default is there, or ours
lag_queue_taken() { # device
	$TC qdisc show dev "$1" 2>/dev/null | awk -v h="$LAG_HANDLE:" '/ root / { if ($3 != "0:" && !($2 == "prio" && $3 == h)) print $2, $3; exit }'
}

# A device has one such place. QoS uses the uploads' (WAN); Tomato's bandwidth limiter
# the downloads' (LAN), and without QoS the uploads' too. With one side taken, "both
# ways" goes on the free one alone, with all of the ping there - for the game it is
# the same ping.
# LAG_SIDE: that side (down|up); empty when both are free, when both are taken, and
# where something else can add the lag both ways (DD-WRT: lf-lagd).
# LAG_TAKEN: the other side's device, and what is there
ipt_lag_side() {
	local d q="" down="" up=""
	LAG_SIDE=""; LAG_TAKEN=""
	for d in $LAG_DOWN_DEVS; do
		q="$(lag_queue_taken "$d")"
		[ -z "$q" ] || { down="$d $q"; break; }
	done
	if [ -n "$LAG_UP_DEVS" ]; then
		q="$(lag_queue_taken "$LAG_UP_DEVS")"
		[ -z "$q" ] || up="$LAG_UP_DEVS $q"
	fi
	if [ -n "$up" ] && [ -z "$down" ]; then LAG_SIDE=down; LAG_TAKEN="$up"
	elif [ -n "$down" ] && [ -z "$up" ]; then LAG_SIDE=up; LAG_TAKEN="$down"; fi
	[ -n "$LAG_SIDE" ] && fw_lag_has_fallback && LAG_SIDE=""
	return 0
}

# a zone's settings as its lag is set up: "both ways" is the free side alone (LAG_SIDE)
lag_zone_load() { # zone
	zone_load "$1"
	[ "$Z_LAG_DIR" = both ] && [ -n "$LAG_SIDE" ] && Z_LAG_DIR="$LAG_SIDE"
	return 0
}

# ---- lf-lagd: LobbyFence's own lag helper, where netem can't be used (Asus
# routers, DD-WRT builds without a working netem). The zone's packets go to an
# NFQUEUE queue of their own (7401..7412), its lf-lagd holds them for the
# zone's delay; "--queue-bypass": without lf-lagd they pass without lag.
# (LF_LAGD and LAG_QBASE come from the backend)

lag_queue_target() { echo "NFQUEUE --queue-num $1 --queue-bypass"; }

# lf-lagd arguments for the zone loaded with zone_load: each packet waits
# once, so "both" gives each direction half the ping and jitter
lagd_args() {
	local dl=$((Z_LAG_DELAY * 1000)) jt=$((Z_LAG_JITTER * 1000))
	if [ "$Z_LAG_DIR" = both ]; then dl=$((dl / 2)); jt=$((jt / 2)); fi
	echo "-d $(us_ms "$dl") -j $(us_ms "$jt") -l $Z_LAG_LOSS"
}

lagd_runs() { # zone
	local p=""
	read -r p 2>/dev/null < "$LF_RUN/lagd.$1.pid"
	# really lf-lagd (not a finished one waiting to be reaped, nor a reused pid)
	[ -n "$p" ] && grep -q lf-lagd "/proc/$p/cmdline" 2>/dev/null
}

lagd_start() { # zone queue -> 0 when it runs
	local z="$1" q="$2" p n=0
	# shellcheck disable=SC2046
	"$LF_LAGD" -q "$q" $(lagd_args) </dev/null >/dev/null 2>"$LF_RUN/lagd.$z.log" 8>&- 9>&- &
	p=$!
	echo "$p" > "$LF_RUN/lagd.$z.pid"
	# it binds its queue at once - a failure shows within a moment (looked at
	# every tenth of a second, where the firmware can wait that short a time)
	while [ "$n" -lt 40 ]; do
		usleep 100000 2>/dev/null || { sleep 1; n=$((n + 9)); }
		kill -0 "$p" 2>/dev/null || break
		grep -q "delay" "$LF_RUN/lagd.$z.log" 2>/dev/null && return 0
		n=$((n + 1))
	done
	kill -0 "$p" 2>/dev/null && return 0
	log warning "lag simulator (zone $z): lf-lagd stopped: $(tail -n 1 "$LF_RUN/lagd.$z.log" 2>/dev/null)"
	rm -f "$LF_RUN/lagd.$z.pid"
	return 1
}

# every lf-lagd stopped - the ones started for the zones, and any left from
# before a crash of this script
lagd_stop_all() {
	local f p
	for f in "$LF_RUN"/lagd.*.pid; do
		[ -f "$f" ] || continue
		p="$(cat "$f")"
		# (only while it is lf-lagd: the number may belong to another program by now)
		[ -n "$p" ] && grep -q lf-lagd "/proc/$p/cmdline" 2>/dev/null && kill "$p" 2>/dev/null
		rm -f "$f"
	done
	for p in $(pidof lf-lagd 2>/dev/null); do kill "$p" 2>/dev/null; done
	rm -f "$LF_RUN"/lagd.*.restarts
}

# every pass: an lf-lagd that stopped is started again - 3 times, then its
# zone says so until the next Save & Apply
lagd_check() {
	local zn z n r
	for zn in $(cat "$LF_RUN/lag.zones" 2>/dev/null); do
		z="${zn%%:*}"; n="${zn#*:}"
		[ -f "$LF_RUN/lag.$z.err" ] && continue
		lagd_runs "$z" && continue
		r="$(cat "$LF_RUN/lagd.$z.restarts" 2>/dev/null)"; r=$((${r:-0} + 1))
		echo "$r" > "$LF_RUN/lagd.$z.restarts"
		if [ "$r" -gt 3 ]; then
			echo lagdfail > "$LF_RUN/lag.$z.err"
			log warning "lag simulator (zone $z): lf-lagd keeps stopping - switched off until the next Save & Apply"
			continue
		fi
		log notice "lag simulator (zone $z): lf-lagd was not running - starting it again"
		zone_load "$z"
		lagd_start "$z" $((LAG_QBASE + n)) || echo lagdfail > "$LF_RUN/lag.$z.err"
	done
	return 0
}

# our queue on a device: a prio qdisc (handle 7a:) whose first 3 bands carry
# everything as before, plus one netem band per lag zone picked by the mark
ipt_lag_dev() { # device "zone:index ..."
	local d="$1" zl="$2" root zn z n bands=3 b e rc
	root="$($TC qdisc show dev "$d" 2>/dev/null | awk '/ root / { print $2, $3; exit }')"
	case "$root" in
		""|*" 0:") ;;                                           # the kernel's default queue
		"prio $LAG_HANDLE:") $TC qdisc del dev "$d" root 2>/dev/null;;   # ours, from before
		*) NETEM_ERR="busy"; log warning "lag simulator: $d already has a queue ($root) - QoS or the bandwidth limiter is on"; return 1;;
	esac
	for zn in $zl; do bands=$((bands + 1)); done
	$TC qdisc add dev "$d" root handle $LAG_HANDLE: prio bands $bands priomap 1 2 2 2 1 2 0 0 1 1 1 1 1 1 1 1 2>/dev/null || \
		{ NETEM_ERR="notc"; return 1; }
	echo "$d" >> "$LF_RUN/lag.devs"
	for b in 1 2 3; do $TC qdisc add dev "$d" parent $LAG_HANDLE:$b handle 7$b: pfifo limit 1000 2>/dev/null; done
	b=3
	for zn in $zl; do
		z="${zn%%:*}"; n="${zn#*:}"; b=$((b + 1))
		lag_zone_load "$z"
		# (what tc says is kept - or, when it says nothing, how it ended: its
		# exit code, a crash)
		e="$(fw_netem_add "$d" "$LAG_HANDLE:$(printf '%x' $b)" "$(printf '%x' $((0x80 + n))):")" || {
			rc=$?
			NETEM_WHY="$(echo "$e" | grep . | head -n 1)"
			fw_netem_fail "$rc"
			log warning "lag simulator: $d: netem could not be set up: $NETEM_WHY"
			return 1
		}
		e="$(fw_filter_add "$d" "$LAG_HANDLE:" "$(printf '0x%x' $((n << LAG_SHIFT)))/$LAG_MASK" "$LAG_HANDLE:$(printf '%x' $b)")" || {
			NETEM_ERR="nofilter"; NETEM_WHY="$(echo "$e" | grep . | head -n 1)"
			log warning "lag simulator: $d: the filter for the lag band could not be set up: ${NETEM_WHY:-no message}"
			return 1
		}
	done
}

ipt_lag_clear() {
	local d
	for d in $(cat "$LF_RUN/lag.devs" 2>/dev/null); do
		case "$d" in queue*) continue;; esac       # (lf-lagd's queues: fw_lag_stop)
		$TC qdisc show dev "$d" 2>/dev/null | grep -q "^qdisc prio $LAG_HANDLE: root" && $TC qdisc del dev "$d" root 2>/dev/null
	done
	fw_lag_stop
	rm -f "$LF_RUN/lag.devs" "$LF_RUN"/lag.*.err "$LF_RUN/lag.zones" "$LF_RUN/lag.updev" "$LF_RUN/lag.detail" "$LF_RUN/lag.side"
}

ipt_lag_apply() {
	local zn z down="" up="" d taken="" note
	ipt_lag_clear
	LAG_SIDE=""; LAG_TAKEN=""
	[ "$LAG_SUPPORTED" = 1 ] || return 0
	ipt_lag_zones
	for z in $LAG_OVER; do
		echo toomany > "$LF_RUN/lag.$z.err"
		log warning "zone $z: at most 12 zones can use the lag simulator at once - not for this one"
	done
	[ -n "$LAG_ZONES" ] || { netem_trial_stop; return 0; }
	NETEM_ERR=""; NETEM_WHY=""
	if ! have "$TC"; then NETEM_ERR="notc"
	else ipt_netem_load
	fi
	if [ -z "$NETEM_ERR" ]; then
		ipt_lag_devs "$(for zn in $LAG_ZONES; do echo "${zn%%:*}"; done)"
		ipt_lag_side
		# a zone's mark goes to the download side, the upload side or both
		for zn in $LAG_ZONES; do
			lag_zone_load "${zn%%:*}"
			# (a zone that asks for the taken side alone: that can't be done, the other zones go on)
			case "$LAG_SIDE$Z_LAG_DIR" in downup|updown) taken="$taken ${zn%%:*}"; continue;; esac
			[ "$Z_LAG_DIR" != up ] && down="$down $zn"
			[ "$Z_LAG_DIR" != down ] && up="$up $zn"
		done
		if [ -z "$down$up" ]; then
			NETEM_ERR="busy"; log warning "lag simulator: ${LAG_TAKEN%% *} already has a queue (${LAG_TAKEN#* }) - QoS or the bandwidth limiter is on"
		fi
		if [ -n "$down" ]; then for d in $LAG_DOWN_DEVS; do ipt_lag_dev "$d" "$down" || break; done; fi
		if [ -z "$NETEM_ERR" ] && [ -n "$up" ]; then
			if [ -n "$LAG_UP_DEVS" ]; then ipt_lag_dev "$LAG_UP_DEVS" "$up" && echo "$LAG_UP_DEVS" > "$LF_RUN/lag.updev"
			else NETEM_ERR="nowan"; fi
		fi
	fi
	echo "$LAG_ZONES" > "$LF_RUN/lag.zones"
	if [ -z "$NETEM_ERR" ]; then
		for z in $taken; do
			echo "busy $LAG_SIDE" > "$LF_RUN/lag.$z.err"       # (and the side that is free)
			log warning "zone $z: no lag: ${LAG_TAKEN%% *} already has a queue (${LAG_TAKEN#* }) - QoS or the bandwidth limiter is on"
		done
		for zn in $LAG_ZONES; do
			z="${zn%%:*}"; note=""
			[ -f "$LF_RUN/lag.$z.err" ] && continue
			zone_load "$z"
			if [ "$Z_LAG_DIR" = both ] && [ -n "$LAG_SIDE" ]; then
				Z_LAG_DIR="$LAG_SIDE"; note=" - all of it on this side: ${LAG_TAKEN%% *} already has a queue (${LAG_TAKEN#* } - QoS or the bandwidth limiter)"
				# (the side and the taken device: for the page, and to see when it is free again)
				echo "$LAG_SIDE ${LAG_TAKEN%% *}" > "$LF_RUN/lag.side"
			fi
			log notice "zone $z: lag simulator on ($Z_LAG_DIR: $(ipt_netem_args))$note"
		done
		return 0
	fi
	ipt_lag_clear; echo "$LAG_ZONES" > "$LF_RUN/lag.zones"
	# the queues are gone again before carrying traffic: we got through
	# loading and setting up, the trial starts again on the next use
	[ "$NETEM_ERR" = netemcrash ] || netem_trial_unused
	# another way to add the lag on this platform? (DD-WRT: lf-lagd)
	if ! fw_lag_fallback; then
		[ "$NETEM_ERR" = busy ] && [ -n "$LAG_SIDE" ] && NETEM_ERR="busy $LAG_SIDE"      # (and the side that is free)
		for zn in $LAG_ZONES; do echo "$NETEM_ERR" > "$LF_RUN/lag.${zn%%:*}.err"; done
		# (the system's own words about it, for the page and the debug report)
		[ -n "$NETEM_WHY" ] && echo "$NETEM_WHY" > "$LF_RUN/lag.detail"
	fi
	for z in $LAG_OVER; do echo toomany > "$LF_RUN/lag.$z.err"; done
	return 0
}

# a WAN reconnect or network restart recreates devices and drops our queue
ipt_lag_check() {
	local d s
	# (lf-lagd carries the lag - DD-WRT without a working netem: its own check)
	if [ "$(cat "$LF_RUN/lag.kind" 2>/dev/null)" = nfqueue ]; then lagd_check; return 0; fi
	[ -s "$LF_RUN/lag.devs" ] || return 0
	netem_trial_check
	# the internet connection moved to another device (multi-WAN failover):
	# the uploads' queue has to move with it
	if [ -s "$LF_RUN/lag.updev" ]; then
		d="$($IPCMD route get 8.8.8.8 2>/dev/null | awk '{ for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit } }')"
		if [ -n "$d" ] && [ "$d" != "$(cat "$LF_RUN/lag.updev")" ]; then
			log notice "lag simulator: the internet connection is now on $d - moving the upload queue there"
			ipt_lag_apply
			return
		fi
	fi
	# one side was taken, and is free now (QoS switched off, another internet connection): both ways again
	if [ -s "$LF_RUN/lag.side" ]; then
		s=""; d=""; read -r s d 2>/dev/null < "$LF_RUN/lag.side"
		if [ -n "$d" ] && [ -z "$(lag_queue_taken "$d")" ]; then
			log notice "lag simulator: $d has room for a queue again - setting it up both ways"
			ipt_lag_apply
			return
		fi
	fi
	for d in $(cat "$LF_RUN/lag.devs"); do
		$TC qdisc show dev "$d" 2>/dev/null | grep -q "^qdisc prio $LAG_HANDLE: root" && continue
		log notice "lag simulator queue on $d went missing (network restart?) - setting it up again"
		ipt_lag_apply
		return
	done
}

# take every LobbyFence chain out of one family's tables
ipt_remove() { # 4|6
	local f="$1" cmd t c b
	cmd="$(ipt_of "$f")"
	if [ "$f" = 6 ]; then have "$IP6T_BIN" || return 0; else have "$IPT_BIN" || return 0; fi
	$cmd -n -L FORWARD >/dev/null 2>&1 || return 0     # (no IPv6 in this kernel)
	{
		for t in filter mangle; do
			$cmd -t "$t" -n -L >/dev/null 2>&1 || continue
			echo "*$t"
			for c in $(ipt_chains "$f" "$t"); do echo ":$c - [0:0]"; done
			[ "$t" = filter ] && ipt_jump "$f" filter FORWARD LF_FWD 0
			if [ "$t" = mangle ]; then
				for c in $(ipt_chains "$f" mangle); do
					for b in PREROUTING INPUT FORWARD OUTPUT POSTROUTING; do
						ipt_jump "$f" mangle "$b" "$c" 0
					done
				done
			fi
			for c in $(ipt_chains "$f" "$t"); do echo "-X $c"; done
			echo "COMMIT"
		done
	} > "$LF_RUN/remove.$f"
	grep -q '^[:-]' "$LF_RUN/remove.$f" && ipt_restore "$f" "$LF_RUN/remove.$f"
	rm -f "$LF_RUN/remove.$f"
}

fw_remove() {
	local n
	ipt_remove 4
	ipt_remove 6
	for n in $($IPSET list -n 2>/dev/null); do
		case "$n" in lf_*) $IPSET destroy "$n" 2>/dev/null;; esac
	done
	rm -f "$LF_RUN/ctf.on" "$LF_RUN/sets.last" "$LF_RUN/zones.applied" "$LF_RUN/sets.wait"
	# (what ip6tables could not do is found out again at the next start)
	rm -f "$LF_RUN/v6.off" "$LF_RUN/v6.noset" "$LF_RUN/v6.noct"
	ipt_lag_clear
	netem_trial_stop
	return 0
}

# once per learning pass: CTF switched on/off since the last apply -> rules again
fw_check() {
	local want=0 have=0
	ipt_lag_check
	fw_ctf && want=1
	[ -f "$LF_RUN/ctf.on" ] && have=1
	[ "$want" = "$have" ] && return 0
	log notice "hardware acceleration (CTF) changed - updating the rules"
	FW_V6=""
	ipt_rules && ipt_load_all
	fw_post_apply
}

# Tomato rebuilt its firewall (the "Firewall" script hook): the sets are still
# there, only the chains are gone - put them back without the full apply
fw_rules_only() {
	$IPSET list -n "lf_priv4" >/dev/null 2>&1 || return 1
	SEEN_TIMEOUT=$((G_INTERVAL * 2)); [ "$SEEN_TIMEOUT" -ge 120 ] || SEEN_TIMEOUT=120
	FW_V6=""
	ipt_rules || return 1
	ipt_load_all || return 1
	fw_post_apply
}

fw_zone_servers() {
	fw_v6
	lfawk ipset_load -v p="lf_$1" -v v6="$FW_V6" < "$LF_RUN/$1.servers"
}

# (each type on its own ports: its devices' addresses in <zone>.mip.<tag>)
fw_zone_mip() {
	local z="$1" g a l4 l6 v6=0
	OUT=""
	fw_v6 && v6=1
	for g in "" $Z_GROUPS; do
		G_TAG=""; [ -n "$g" ] && group_tag "$g"
		l4=""; l6=""
		while read -r a; do
			case "$a" in '') ;; *:*) l6="$l6 $a";; *) l4="$l4 $a";; esac
		done 2>/dev/null < "$LF_RUN/$z.mip${G_TAG:+.$G_TAG}"
		ipset_fill "lf_${z}_${G_TAG}mip4" hash:ip inet "$l4"
		[ "$v6" = 0 ] || ipset_fill "lf_${z}_${G_TAG}mip6" hash:ip inet6 "$l6"
	done
	o_flush
}

# Only the lines for sets the firewall has stay in the file (fw-nft.sh does the
# same): a zone that was just made or switched on is in the saved settings a
# moment before "reload" makes its sets. A learning pass right then met "the
# second set does not exist" - and ipset stops there, so the zones after it
# went without their servers. Returns 1 when some were left out: when no
# "reload" brings their sets within a minute, fw_complete has them built.
sets_known() { # file
	$IPSET list -n 2>/dev/null > "$LF_RUN/sets.names"
	[ -s "$LF_RUN/sets.names" ] || { rm -f "$LF_RUN/sets.names"; return 0; }
	if awk -v f="$LF_RUN/sets.names" 'BEGIN { while ((getline l < f) > 0) h[l] = 1; close(f) }
		{ n = $2; sub(/_t$/, "", n) } (n in h) { print; next } { m = 1 } END { exit m }' "$1" > "$1.known"; then
		rm -f "$1.known" "$LF_RUN/sets.names"
		return 0
	fi
	rm -f "$LF_RUN/sets.names"
	mv "$1.known" "$1"
	return 1
}

# (what had to be left out is written again next pass: 1, without an error)
fw_load_sets() {
	[ -s "$1" ] && $IPSET list -n lf_priv4 >/dev/null 2>&1 || return 1
	if sets_known "$1"; then
		rm -f "$LF_RUN/sets.wait"
		ipset_restore "$1"
		return
	fi
	[ -s "$LF_RUN/sets.wait" ] || now > "$LF_RUN/sets.wait"
	ipset_restore "$1"
	return 1
}

# ip6tables without the SET target: IPv6 servers are learned from the
# connection table instead, and "active now" means their packet count grew
v6_from_conntrack() { [ -f "$LF_RUN/v6.noset" ] && fw_v6; }

ipt_v6_active() { # zone -> "<addr> <seconds since its count grew> <packets>"
	local z="$1" st="$LF_RUN/$1.ct6" t
	t="$(awk '{ printf "%d", $1 }' /proc/uptime)"
	[ -f "$st" ] || : > "$st"
	ct_sent "$z" 6 | awk -v t="$t" -v f="$st" -v w="$LF_NOW_TIMEOUT" -v out="$st.new" '
		BEGIN { while ((getline l < f) > 0) { split(l, a, " "); pk[a[1]] = a[2]; lc[a[1]] = a[3] } printf "" > out }
		$2 < 0 { next }
		{ last = (($1 in pk) && $2 == pk[$1]) ? lc[$1] : t
		  print $1, $2, last > out
		  if (t - last <= w) printf "%s %d %.0f\n", $1, t - last, $2 }'
	mv "$st.new" "$st" 2>/dev/null
}

fw_seen() {
	{
		$IPSET list "lf_${1}_seen4" 2>/dev/null
		fw_v6 && $IPSET list "lf_${1}_seen6" 2>/dev/null
	} | lfawk ipset_members
	if v6_from_conntrack; then
		zone_load "$1"
		ct_sent "$1" 6 | awk '{ print $1 }'
	fi
}

# ...and of a zone that blocks relays, the ones its devices sent to on the zone's own ports
# (read after fw_seen: a server is put in here first, and stays a little longer)
fw_own() { # zone (zone_load done)
	{
		$IPSET list "lf_${1}_own4" 2>/dev/null
		fw_v6 && $IPSET list "lf_${1}_own6" 2>/dev/null
	} | lfawk ipset_members
	if v6_from_conntrack; then ct_sent "$1" 6 own | awk '{ print $1 }'; fi
}

# the learning loop's 2-second check, cheap: has the zone talked to a server it
# doesn't know since the last learning pass? (1 = no; 0 = yes or can't tell)
fw_new_traffic() {
	local o
	v6_from_conntrack && return 0           # (IPv6 then comes from the connection table)
	o="$($IPSET list "lf_${1}_nw4" 2>/dev/null; fw_v6 && $IPSET list "lf_${1}_nw6" 2>/dev/null)"
	case "$o" in
		*"Members:"?[0-9a-fA-F]*) return 0;;
		*"Members:"*) return 1;;
	esac
	return 0                                # (no such set - rules from an older version)
}

# a learning pass took the zone's servers in: start the quick check afresh
fw_new_reset() {
	$IPSET flush "lf_${1}_nw4" 2>/dev/null
	fw_v6 && $IPSET flush "lf_${1}_nw6" 2>/dev/null
	return 0
}

fw_now() {
	local z="$1" ls="$LF_RUN/$1.now.$$" pk="$LF_RUN/$1.ctp.$$"
	NOW_LIST=1   # (the packet counts are from the connection list - see active_rates)
	# An idle zone needs no packet counts. Check the same ipset snapshot
	# we will parse before scanning the router's entire connection table.
	{
		$IPSET list "lf_${z}_now4" 2>/dev/null
		fw_v6 && $IPSET list "lf_${z}_now6" 2>/dev/null
	} > "$ls" || :
	if grep -q '^[[:space:]]*[[:xdigit:]]*[.:]' "$ls"; then
		ct_sent "$z" > "$pk"
		lfawk ipset_ages -v window="$LF_NOW_TIMEOUT" -v pk="$pk" < "$ls"
	fi
	rm -f "$ls" "$pk"
	# Without an IPv6 SET target, IPv6 activity comes only from conntrack.
	v6_from_conntrack && ipt_v6_active "$z"
	return 0
}

fw_open_left() {
	{
		$IPSET list "lf_${1}_op4" 2>/dev/null
		fw_v6 && $IPSET list "lf_${1}_op6" 2>/dev/null
	} | lfawk ipset_expires
}

fw_override() {
	local z="$1" f fa
	OUT=""
	for f in $(fw_families); do
		fa=inet; [ "$f" = 6 ] && fa=inet6
		ipset_fill "lf_${z}_fa$f" hash:net "$fa" "$(addr_list "$f" $Z_ALLOW)"
		ipset_fill "lf_${z}_fb$f" hash:net "$fa" "$(addr_list "$f" $Z_BLOCK)"
		o_flush
	done > "$LF_RUN/override.ipset"
	ipset_restore "$LF_RUN/override.ipset" || return 1
	rm -f "$LF_RUN/override.ipset"
}

counters_load() {
	COUNTERS="$({
		$IPT -L -v -x -n 2>/dev/null
		fw_v6 && $IP6T -L -v -x -n 2>/dev/null
	} | lfawk ipt_counts)"
}

fw_diag() {
	fw_v6
	echo "IPv6: $(if [ -f "$LF_RUN/v6.off" ]; then echo "not filtered ($(v6_off_why))"; elif [ "$FW_V6" != 1 ]; then echo 'not in use'; elif [ -f "$LF_RUN/v6.noset" ]; then echo 'filtered, servers learned from the connection table'; elif [ -f "$LF_RUN/v6.noct" ]; then echo 'filtered, without the rules that look at connection states'; else echo filtered; fi)"
	echo "hardware acceleration (CTF): $(fw_ctf && echo 'on - game devices are marked so their traffic is still checked' || echo off)"
	fw_offload && echo "flow offloading: on"
	echo "lag simulator: $(if [ "$NETEM_BUILTIN" = 1 ]; then echo "netem is part of the kernel ($(uname -r))"; elif [ "$LAG_SUPPORTED" = 1 ]; then echo "netem module for $(uname -r) $(netem_loaded && echo loaded || echo 'not loaded')"; else echo "no netem module for $(uname -r)"; fi)"
	echo "  queue timer: $(st="$(lag_timer_step)"; [ "$st" -gt 0 ] && echo "steps of $st ms (netem's delay is set $(us_ms $((st * 500))) ms lower to match on average)" || echo "fine (1 ms or finer)")"
}

fw_status_json() {
	printf '"platform":"tomato","lag_supported":%s,"offload":%s,' "$([ "$LAG_SUPPORTED" = 1 ] && echo true || echo false)" \
		"$(fw_offload && echo true || echo false)"
	# "lag_step": the queue timer's step (the page says the lag is timed that coarsely)
	printf '"kernel":"%s","netem":%s,"lag_step":%s,' "$KREL" "$(netem_loaded && echo true || echo false)" "$(lag_timer_step)"
	printf '"ipv6":"%s",' "$(if [ -f "$LF_RUN/v6.off" ]; then echo off; elif ! fw_v6; then echo none; elif [ -f "$LF_RUN/v6.noset" ]; then echo no-learning; else echo on; fi)"
	printf '"ctf":%s,"conntrack":%s,"tc":%s,"pkg":"",' "$(fw_ctf && echo true || echo false)" \
		"$(have conntrack && echo true || echo false)" "$(have "$TC" && echo true || echo false)"
}

# for the debug report: the short state first - the automatic report keeps only
# the first 150 lines of this - then how many addresses each set holds (one line
# a zone) and LobbyFence's rules
fw_debug() {
	local t f v
	echo "lag simulator: $([ "$LAG_SUPPORTED" = 1 ] && echo supported || echo 'not supported')$(netem_loaded && { [ "$NETEM_BUILTIN" = 1 ] && echo ', netem built in' || echo ', netem loaded'; })"
	[ -s "$LF_RUN/lag.side" ] && awk '{ print "  both ways: all of it on the " $1 "load side - " $2 " has QoS or the bandwidth limiter" }' "$LF_RUN/lag.side"
	v="$(ls "$LF_RUN"/v6.* 2>/dev/null | sed 's#.*/##' | tr '\n' ' ')"
	echo "IPv6 state: ${v:-normal (no IPv6 fallback in use)}"
	[ -f "$LF_RUN/v6.refused" ] && echo "  $(head -n 1 "$LF_RUN/v6.refused")"
	[ -s "$LF_RUN/ipt.incomplete" ] && echo "the last rules load that was not complete: $(grep -v '^ ' "$LF_RUN/ipt.incomplete" | tail -n 1) (all of them: at the end)"
	echo
	echo "ipsets (how many addresses each holds):"
	# (the members counted where the kernel's header has no "Number of entries" -
	# a DD-WRT kernel 4.4 showed "?" for every set)
	$IPSET list 2>/dev/null | awk '
		function out(   z, k) {
			if (e == "?") e = m
			if (n !~ /^lf_/) return
			z = substr(n, 4); k = z
			if (match(z, /_[a-z0-9]+$/)) { k = substr(z, RSTART + 1); z = substr(z, 1, RSTART - 1) } else z = ""
			if (!(z in line)) { order[++nz] = z; line[z] = "" }
			line[z] = line[z] (line[z] == "" ? "" : ", ") k " " e
		}
		/^Name: / { if (n != "") out(); n = $2; e = "?"; m = 0; mem = 0; next }
		/^Number of entries: / { e = $4; next }
		/^Members:/ { mem = 1; next }
		mem && NF { m++ }
		END { if (n != "") out(); for (i = 1; i <= nz; i++) printf "  lf_%s%s: %s\n", order[i], (order[i] == "" ? "*" : "_*"), line[order[i]] }' | head -n 60
	if have "$TC"; then
		echo
		echo "traffic control:"
		$TC qdisc show 2>&1 | head -n 40
	fi
	echo
	for f in $(fw_families); do
		for t in mangle filter raw; do
			echo "$( [ "$f" = 6 ] && echo ip6tables || echo iptables ) -t $t (LobbyFence's rules):"
			$(ipt_of "$f") -t "$t" -S 2>&1 | grep -E 'LF_|lf_' | head -n 150
		done
	done
	if [ -f "$LF_RUN/v6.refused" ]; then
		echo
		case "$(head -n 1 "$LF_RUN/v6.refused")" in
			incomplete*) echo "IPv6 rules that were not all there after loading:";;
			*) echo "IPv6 rules that ip6tables refused:";;
		esac
		head -n 140 "$LF_RUN/v6.refused"
	fi
	if [ -s "$LF_RUN/ipt.incomplete" ]; then
		echo
		echo "rules files or loads that were not complete (newest last):"
		cat "$LF_RUN/ipt.incomplete"
	fi
	return 0
}
