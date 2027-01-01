# LobbyFence firewall backend: nftables (OpenWrt fw4)
# Sourced by /usr/sbin/lobbyfence - see "firewall backend" there for the API.
#
# SPDX-License-Identifier: GPL-3.0-or-later

NFT="${NFT:-nft}"
TC="${LF_TC:-tc}"
IPCMD="${LF_IP:-ip}"
# lag simulator: firewall mark bits that send a zone's downloads to its netem queue
LAG_MASK=0x7f000000
LAG_PREF=4915
LAG_SUPPORTED=1
LF_ZONE_MAXLEN=48
# MediaTek's own hardware acceleration ("HNAT"; in GL.iNet's firmware: Network
# Acceleration) takes over every connection with 30 packets a second or more:
# the firewall then sees one packet a second of it - the counts were far too
# low, the lag simulator lost the game, and blocking a server in use didn't cut
# it off. Two things keep a game out of it:
#  * its limit is raised above what a game sends (some 30 to 130 packets a
#    second each way; downloads and videos have far more, and are still
#    accelerated). No higher than this: its counter ends at 255 in newer chips,
#    a limit above that would switch the acceleration off for everything
#  * it leaves connections alone that have a connection-tracking helper (FTP,
#    SIP ... need every packet looked at) - in the direction of the internet
#    only. So the game's get one that has nothing to do for them: Amanda's, of a
#    backup program (it looks for the program's own words in the packets, and
#    changes nothing).
HNAT_DIR="${LF_HNAT:-/sys/kernel/debug/hnat}"
HNAT_HELPER="${LF_HNAT_HELPER:-amanda}"
HNAT_LIMIT=200
HNAT_LIMIT_OWN=30
hnat_here() { [ -d "$HNAT_DIR" ]; }
# set the limit ("1 <packets a second>": the driver's "Set binding threshold").
# It can't be read back: hnat.limit says that LobbyFence has set it, and when
hnat_limit() { # packets a second
	[ -w "$HNAT_DIR/hnat_setting" ] || return 1
	echo "1 $1" 2>/dev/null > "$HNAT_DIR/hnat_setting" || return 1
	if [ "$1" = "$HNAT_LIMIT_OWN" ]; then rm -f "$LF_RUN/hnat.limit"; else echo "$1" > "$LF_RUN/hnat.limit"; fi
}
# once per learning pass: its driver loaded anew (GL.iNet's switch for it, off
# and on again) has its own limit back. Its folder is newer then
hnat_check() {
	[ -f "$LF_RUN/hnat.limit" ] && [ "$HNAT_DIR" -nt "$LF_RUN/hnat.limit" ] && hnat_limit "$HNAT_LIMIT"
}
# (is the helper there? kmod-nf-nathelper-extra has it: asked with a trial run
# that loads nothing - one the kernel doesn't know would refuse all the rules)
hnat_helper() {
	printf 'table inet %s_try {\nct helper keep { type "%s" protocol udp; }\nchain t {\nct state new ct helper set "keep"\n}\n}\n' \
		"$LF_TABLE" "$HNAT_HELPER" > "$LF_RUN/hnat.try"
	$NFT -c -f "$LF_RUN/hnat.try" >/dev/null 2>&1
	set -- $?
	rm -f "$LF_RUN/hnat.try"
	return "$1"
}
# the accelerator is here, in use, and the game's connections can't be kept out of it
hnat_open() { [ -f "$LF_RUN/hnat.open" ] && grep -q 'state=BIND' "$HNAT_DIR/all_entry" 2>/dev/null; }
FW_RULES="$LF_RUN/ruleset.nft"
FW_SETS="$LF_RUN/sets.nft"

# ------------------------------------------------------------- nft ruleset

emit_zone_sets() {
	local z="$1" f t g
	for f in 4 6; do
		[ "$f" = 4 ] && t=ipv4_addr || t=ipv6_addr
		cat <<-EOF
		set z_${z}_dev$f { type $t; flags interval; auto-merge; }
		set z_${z}_fa$f { type $t; flags interval; auto-merge; }
		set z_${z}_fb$f { type $t; flags interval; auto-merge; }
		set z_${z}_mip$f { type $t; }
		set z_${z}_seen$f { type $t; size 65535; flags dynamic,timeout; timeout ${SEEN_TIMEOUT}s; }
		set z_${z}_now$f { type $t; size 65535; flags dynamic,timeout; timeout ${NOW_TIMEOUT}s; gc-interval 5s; counter; }
		set z_${z}_in$f { type $t; size 262144; }
		set z_${z}_out$f { type $t; size 262144; }
		EOF
		# (kept a little longer than in "seen": see fw_own)
		[ "$Z_RELAYS" = 1 ] && echo "set z_${z}_own$f { type $t; size 65535; flags dynamic,timeout; timeout $((SEEN_TIMEOUT + 60))s; }"
		[ "$Z_BURST" -gt 0 ] && cat <<-EOF
		set z_${z}_burst$f { type $t; size $Z_BURST; flags dynamic,timeout; timeout ${Z_BURST_WIN}s; gc-interval 1s; }
		set z_${z}_open$f { type $t; size 1024; flags dynamic,timeout; timeout ${Z_BURST_OPEN}s; gc-interval 1s; }
		EOF
	done
	cat <<-EOF
	set z_${z}_mac { type ether_addr; }
	EOF
	# strict: the data centres inside the region (zone_nets; ten a line)
	if [ "$Z_STRICT" = 1 ]; then
		echo "set z_${z}_dc4 { type ipv4_addr; flags interval; auto-merge;"
		zone_nets "$z" | awk '{ printf "%s%s", (NR == 1 ? "elements = { " : NR % 10 == 1 ? ",\n" : ", "), $1 } END { if (NR) print " };" }'
		echo "}"
	fi
	# the devices of a type with ports of its own (zone_groups): sets of their own
	for g in $Z_GROUPS; do
		group_tag "$g"
		cat <<-EOF
		set z_${z}_${G_TAG}dev4 { type ipv4_addr; flags interval; auto-merge; }
		set z_${z}_${G_TAG}dev6 { type ipv6_addr; flags interval; auto-merge; }
		set z_${z}_${G_TAG}mip4 { type ipv4_addr; }
		set z_${z}_${G_TAG}mip6 { type ipv6_addr; }
		set z_${z}_${G_TAG}mac { type ether_addr; }
		EOF
	done
}

# emit the per-direction chain: emit_dir_chain <zone> <4|6> <o|i>
emit_dir_chain() {
	local z="$1" f="$2" d="$3" ipk peer
	[ "$f" = 4 ] && ipk=ip || ipk=ip6
	[ "$d" = o ] && peer=daddr || peer=saddr
	echo "chain z_${z}_$d$f {"
	echo "$ipk $peer @priv$f return"
	# (a helper can only be given with a connection's first packet)
	[ -n "$HNAT_ON" ] && echo 'ct state new ct helper set "keep"'
	# lag simulator: tag the game's packets so tc sends them through netem -
	# downloads by packet mark (seen on the LAN egress), uploads by connection
	# mark (copied back to the packet on the LAN ingress, before the firewall)
	if [ -n "$Z_LAG_MARK" ]; then
		[ "$d" = i ] && [ "$Z_LAG_DIR" != up ] && echo "meta mark set meta mark & 0x80ffffff | $Z_LAG_MARK"
		[ "$d" = o ] && [ "$Z_LAG_DIR" != down ] && echo "ct mark set ct mark & 0x80ffffff | $Z_LAG_MARK"
	fi
	echo "jump z_${z}_cm"
	# outbound: every packet keeps the server "seen" (long matches stay current);
	# inbound: new connections only
	if [ "$d" = o ]; then
		# "active now": your device sent to this server recently (a server can keep
		# sending for a while after the game has left it, so its packets don't count)
		echo "update @z_${z}_now$f { $ipk $peer }"
		echo "update @z_${z}_seen$f { $ipk $peer }"
	else
		echo "ct state new update @z_${z}_seen$f { $ipk $peer }"
	fi
	echo "$ipk $peer @z_${z}_fa$f return"
	echo "$ipk $peer @z_${z}_fb$f goto z_${z}_x"
	[ "$f$Z_RELAYS" = 41 ] && echo "ip $peer @relay4 goto z_${z}_x"
	if [ "$Z_BURST" -gt 0 ]; then
		# the device counts as "testing servers" while it is in the open set
		if [ "$d" = o ]; then
			echo "ct state new jump z_${z}_b$f"
			echo "$ipk saddr @z_${z}_open$f goto z_${z}_co"
		else
			echo "$ipk daddr @z_${z}_open$f goto z_${z}_co"
		fi
	fi
	echo "$ipk $peer @z_${z}_in$f return"
	echo "$ipk $peer @z_${z}_out$f goto z_${z}_x"
	# (one nobody has placed yet, but in a data centre inside the region)
	[ "$f$Z_STRICT" = 41 ] && echo "ip $peer @z_${z}_dc4 return"
	[ "$Z_STRICT" = 1 ] && echo "goto z_${z}_x"
	echo "}"
}

# One group's packets (zone_group done): the chains that pick the game's out of its devices'
# - z_<zone>_[<type>]po<4|6> for what the devices send, ...pi<4|6> for what comes to them - ->
# stdout; the jumps to them -> added to ZONE_JUMPS; the families it has devices in -> ZONE_FAMS.
# So every other device's traffic passes two rules a zone, not one for each kind of port; and
# with "goto" each packet is taken once, by the first rule that fits. (Rules that leave out
# what another one has taken went wrong: nft before 1.1 makes "sport != 3074 dport != 3074"
# one comparison, "not both of them" - packets were counted twice.)
group_chains() { # zone "nft protocol match"
	local z="$1" proto="$2" s="z_${1}_$G_TAG" lp rp pp tp f ipk a d sv dv peer to n r nl='
'
	lp="$(port_set "$G_LPORT")"
	rp="$(port_set "$G_RPORT")"
	pp="$(port_set "$G_PORT")"
	tp="$(port_set "$G_TPORT")"
	[ -z "$lp$rp$pp" ] && [ -n "$G_DEV4$G_DEV6$G_MACS" ] && \
		log warning "zone $z: no ports set, ALL $Z_PROTO traffic of its devices is filtered"

	for f in 4 6; do
		[ "$f" = 4 ] && ipk=ip || ipk=ip6
		eval "a=\"\$G_DEV$f\""
		[ -n "$a$G_MACS" ] || continue
		ZONE_FAMS="$ZONE_FAMS $f"
		[ -n "$a" ] && ZONE_JUMPS="$ZONE_JUMPS${nl}$ipk saddr @${s}dev$f jump ${s}po$f${nl}$ipk daddr @${s}dev$f jump ${s}pi$f"
		[ -n "$G_MACS" ] && ZONE_JUMPS="$ZONE_JUMPS${nl}meta nfproto ipv$f ether saddr @${s}mac jump ${s}po$f${nl}$ipk daddr @${s}mip$f jump ${s}pi$f"
		for d in o i; do
			# where the server's port, the device's port and the server's address are
			if [ "$d" = o ]; then sv=dport; dv=sport; peer=daddr; else sv=sport; dv=dport; peer=saddr; fi
			to="z_${z}_$d$f"
			# (against relays, what goes to the zone's own ports takes the way through z_<zone>_w:
			# see emit_zone_chains)
			[ "$d$Z_RELAYS" = o1 ] && to="z_${z}_w$f"
			echo "chain ${s}p$d$f {"
			[ -n "$lp$rp" ] && echo "$proto ${lp:+th $dv $lp }${rp:+th $sv $rp }goto $to"
			# either side: server port or device port
			[ -n "$pp" ] && printf '%s\n' "$proto th $sv $pp goto $to" "$proto th $dv $pp goto $to"
			[ -z "$lp$rp$pp" ] && echo "$proto goto $to"
			# server ports a zone for UDP filters over TCP as well
			[ -n "$tp" ] && echo "meta l4proto tcp th $sv $tp goto $to"
			# Against relays: every server on a high UDP port is checked like those on the zone's own
			# ports; over TCP, on high ports, the relays and the servers known to be outside only
			if [ "$Z_RELAYS" = 1 ]; then
				to="z_${z}_$d$f"; n="z_${z}_out$f"; [ "$f" = 4 ] && n="relay4 $n"
				# (up to the first port left out, and from the last one on)
				r="$((${LF_RELAY_NOT% *} - 1)), $((${LF_RELAY_NOT#* } + 1))-65535 }"
				echo "meta l4proto udp th $sv { $LF_RELAY_PORT-$r goto $to"
				for n in $n; do
					echo "meta l4proto tcp th $sv { $LF_RELAY_TPORT-$r $ipk $peer @$n goto $to"
				done
			fi
			echo "}"
		done
	done
}

# the zone's chains -> stdout, the jumps to them -> ZONE_JUMPS, its devices'
# addresses -> elements added to file $2 (ZONE_DEVS=1 when it has any)
emit_zone_chains() {
	local z="$1" proto f g s v ipk
	case "$Z_PROTO" in
		udp) proto="meta l4proto udp";;
		tcp) proto="meta l4proto tcp";;
		*) proto="meta l4proto { tcp, udp }";;
	esac

	# the zone's devices on its own ports, then each type that has its own
	ZONE_JUMPS=""; ZONE_FAMS=""; ZONE_DEVS=0
	for g in "" $Z_GROUPS; do
		zone_group "$g"
		group_chains "$z" "$proto"
		s="z_${z}_$G_TAG"
		for v in 4 6; do
			eval "[ -n \"\$G_DEV$v\" ] && echo \"add element inet $LF_TABLE ${s}dev$v { \$G_DEV$v }\"" >> "$2"
		done
		[ -n "$G_MACS" ] && echo "add element inet $LF_TABLE ${s}mac { $G_MACS }" >> "$2"
		[ -n "$G_DEV4$G_DEV6$G_MACS" ] && ZONE_DEVS=1
	done
	for f in 4 6; do
		case "$ZONE_FAMS" in *$f*) ;; *) continue;; esac
		emit_dir_chain "$z" "$f" o
		emit_dir_chain "$z" "$f" i
		# against relays the zone looks at every high port: the servers used on its own ports
		# are noted on the way in - of the others nobody can tell whose they are
		if [ "$Z_RELAYS" = 1 ]; then
			[ "$f" = 4 ] && ipk=ip || ipk=ip6
			echo "chain z_${z}_w$f {"
			echo "update @z_${z}_own$f { $ipk daddr }"
			echo "goto z_${z}_o$f"
			echo "}"
		fi
	done

	if [ "$Z_BURST" -gt 0 ]; then
		for f in 4 6; do
			[ "$f" = 4 ] && ipk=ip || ipk=ip6
			# a server that no longer fits into the size-limited burst set means
			# "more than Z_BURST servers at once": (re)open for this device
			echo "chain z_${z}_b$f {"
			echo "add @z_${z}_burst$f { $ipk daddr } return"
			echo "update @z_${z}_open$f { $ipk saddr }"
			echo "}"
		done
	fi

	# counts live in small chains: reading a chain is cheap, while reading a
	# named counter makes nft load every learned server first
	echo "chain z_${z}_cm {"
	echo "counter"
	echo "}"
	if [ "$Z_BURST" -gt 0 ]; then
		echo "chain z_${z}_co {"     # reached by goto: ends like the old "return"
		echo "counter"
		echo "}"
	fi
	echo "chain z_${z}_x {"
	[ "$G_LOG" = 1 ] && echo "limit rate 6/minute burst 3 packets log prefix \"lobbyfence $z: \" level info"
	echo "counter"
	[ "$Z_MODE" = enforce ] && echo "drop" || echo "return"
	echo "}"
}

# full ruleset + static elements + current classification -> $1
build_ruleset() {
	# servers stay in the "seen" sets for two learning passes (min. 2 minutes),
	# so "last seen" is accurate to about one pass
	SEEN_TIMEOUT=$((G_INTERVAL * 2)); [ "$SEEN_TIMEOUT" -ge 120 ] || SEEN_TIMEOUT=120
	# "active now": the device sent to the server within the last NOW_TIMEOUT seconds
	NOW_TIMEOUT=$LF_NOW_TIMEOUT
	local out="$1" z jumps="" body="$LF_RUN/chains.tmp" elems="$LF_RUN/elems.tmp" v a
	: > "$body"; : > "$elems"
	HNAT_ON=""; rm -f "$LF_RUN/hnat.open"
	if hnat_here; then
		hnat_helper && HNAT_ON=1
		[ -n "$HNAT_ON" ] || [ -w "$HNAT_DIR/hnat_setting" ] || : > "$LF_RUN/hnat.open"
	fi
	LAG_ZONES=""; local lagn=0
	for z in $ZONES_ON; do
		zone_load "$z"
		Z_LAG_MARK=""
		if [ "$Z_LAG" = 1 ] && [ "$lagn" -lt 127 ]; then
			lagn=$((lagn + 1))
			Z_LAG_MARK="$(printf '0x%08x' $((lagn << 24)))"
			LAG_ZONES="$LAG_ZONES $z:$lagn"
		fi
		emit_zone_sets "$z" >> "$body"
		emit_zone_chains "$z" "$elems" >> "$body"
		[ "$ZONE_DEVS" = 1 ] || log warning "zone $z: no valid device address, zone is inactive"
		jumps="$jumps$ZONE_JUMPS"
		[ "$Z_MODE" = enforce ] && [ "$Z_HAS_REGION" = 0 ] && \
			log warning "zone $z: no region drawn yet - every server is blocked except allow_ip"
		for v in 4 6; do
			a="$(addr_list "$v" $Z_ALLOW)"; [ -n "$a" ] && echo "add element inet $LF_TABLE z_${z}_fa$v { $a }" >> "$elems"
			a="$(addr_list "$v" $Z_BLOCK)"; [ -n "$a" ] && echo "add element inet $LF_TABLE z_${z}_fb$v { $a }" >> "$elems"
		done
	done
	{
		echo "table inet $LF_TABLE"
		echo "delete table inet $LF_TABLE"
		echo "table inet $LF_TABLE {"
		[ -n "$HNAT_ON" ] && echo "ct helper keep { type \"$HNAT_HELPER\" protocol udp; }"
		echo "set priv4 { type ipv4_addr; flags interval; elements = { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.0.0.0/24, 192.0.2.0/24, 192.168.0.0/16, 198.18.0.0/15, 198.51.100.0/24, 203.0.113.0/24, 224.0.0.0/3 }; }"
		echo "set priv6 { type ipv6_addr; flags interval; elements = { ::/127, ::ffff:0:0/96, 2001:db8::/32, fc00::/7, fe80::/10, ff00::/8 }; }"
		v="$(echo $LF_RELAYS | sed 's/ /, /g')"
		[ -z "$v" ] || v="elements = { $v };"
		echo "set relay4 { type ipv4_addr; flags interval; $v }"
		cat "$body"
		echo "chain forward {"
		echo "type filter hook forward priority $G_PRIORITY; policy accept;"
		[ -n "$jumps" ] && echo "$jumps" | sed '/^$/d'
		echo "}"
		echo "}"
		cat "$elems"
	} > "$out"
	rm -f "$body" "$elems"
}

# the LAN devices the game's downloads leave through (towards the console/PC/phone)
lag_devs() {
	local a d f out="" z
	[ -n "$G_LAG_DEV" ] && { echo "$G_LAG_DEV"; return; }
	for z in "$@"; do
		for a in $(cat "$LF_RUN/$z.dev" 2>/dev/null); do
			# IPv4 and IPv6 (a device may only have IPv6); link-local has no useful route
			case "$a" in fe80:*|FE80:*) continue;; *:*) f=-6;; *) f=-4;; esac
			d="$($IPCMD $f route get "$a" 2>/dev/null | awk '{ for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit } }')"
			[ -n "$d" ] && case " $out " in *" $d "*) ;; *) out="$out $d";; esac
		done
	done
	[ -n "$out" ] || out="$(uci -q get network.lan.device)"
	[ -n "$out" ] || out=br-lan
	echo $out
}

# remove everything the lag simulator set up
lag_clear() {
	local d n
	for d in $(cat "$LF_RUN/lag.devs" 2>/dev/null); do
		$TC filter del dev "$d" egress pref $LAG_PREF 2>/dev/null
		$TC filter del dev "$d" ingress pref $LAG_PREF 2>/dev/null
		$TC filter del dev "$d" ingress pref $((LAG_PREF - 1)) 2>/dev/null
		$TC filter del dev "$d" ingress pref $((LAG_PREF - 2)) 2>/dev/null
		# drop the clsact hook only if LobbyFence added it and nothing else uses it
		if grep -qx "$d" "$LF_RUN/lag.clsact" 2>/dev/null && [ -z "$($TC filter show dev "$d" egress 2>/dev/null)" ] \
			&& [ -z "$($TC filter show dev "$d" ingress 2>/dev/null)" ]; then
			$TC qdisc del dev "$d" clsact 2>/dev/null
		fi
	done
	for n in $(cat "$LF_RUN/lag.ifbs" 2>/dev/null); do
		$IPCMD link del "$n" 2>/dev/null
	done
	rm -f "$LF_RUN/lag.devs" "$LF_RUN/lag.hooks" "$LF_RUN/lag.wait" "$LF_RUN/lag.clsact" "$LF_RUN/lag.ifbs" \
		"$LF_RUN/lag.ctinfo" "$LF_RUN/lag.addrs" "$LF_RUN"/lag.*.err
}

# What a lag error says is missing, for lag_check to watch for: "tc" (the
# program) or the file of the kernel module (OpenWrt keeps them all in one
# folder). Nothing for an error a package doesn't fix.
lag_need() { # error
	local k="${LF_KMODS:-/lib/modules/$(uname -r 2>/dev/null)}"
	case "$1" in
		notc) echo tc;;
		noifb) echo "$k/ifb.ko";;
		nonetem) echo "$k/sch_netem.ko";;
		noctinfo) echo "$k/act_ctinfo.ko";;
		noclsact) echo "$k/sch_ingress.ko";;
		nofilter) echo "$k/cls_fw.ko";;
	esac
}
lag_have() { if [ "$1" = tc ]; then have "$TC"; else [ -e "$1" ]; fi; }

# a zone's lag could not start: say so, and if a package is missing, watch for it
lag_failed() { # zone error message
	local w
	echo "$2" > "$LF_RUN/lag.$1.err"
	[ -n "$3" ] && log warning "zone $1: lag simulator not active ($2): $3"
	w="$(lag_need "$2")"
	[ -n "$w" ] && ! lag_have "$w" && ! grep -qxF "$w" "$LF_RUN/lag.wait" 2>/dev/null && echo "$w" >> "$LF_RUN/lag.wait"
	return 0
}

# the lag zones' device addresses (the upload hooks match them)
lag_addrs() {
	local zn
	for zn in $LAG_ZONES; do cat "$LF_RUN/${zn%%:*}.dev" 2>/dev/null; done
}

# netem arguments for the zone loaded with zone_load
# microseconds as the milliseconds tc takes: 7500 -> 7.5
us_ms() {
	local f=$(($1 % 1000 + 1000))
	f="${f#1}"
	while :; do case "$f" in *0) f="${f%0}";; *) break;; esac; done
	echo "$(($1 / 1000))${f:+.$f}"
}

lag_netem_args() {
	local a="limit 10000" dl=$((Z_LAG_DELAY * 1000)) jt=$((Z_LAG_JITTER * 1000))
	# both ways: the packets pass the queue twice (out and back), so each pass
	# gets half - to the half millisecond, so the extra ping adds up to what was
	# asked for (15 ms: 7.5 each way, not 7)
	if [ "$Z_LAG_DIR" = both ]; then dl=$((dl / 2)); jt=$((jt / 2)); fi
	if [ "$dl" -gt 0 ] || [ "$jt" -gt 0 ]; then
		a="$a delay $(us_ms "$dl")ms"
		[ "$jt" -gt 0 ] && a="$a $(us_ms "$jt")ms"
	fi
	case "$Z_LAG_LOSS" in *[1-9]*) a="$a loss ${Z_LAG_LOSS}%";; esac
	echo "$a"
}

# Each lag zone gets its own ifb device with a netem queue. A filter on the LAN
# device's egress hook (clsact - the device's normal queue and SQM are left alone)
# redirects packets carrying the zone's firewall mark into it.
lag_apply() {
	local zn z n ifb d devs="" err zones="" e a pf m pr
	lag_clear
	[ -n "$LAG_ZONES" ] || return 0
	lag_addrs > "$LF_RUN/lag.addrs"
	for zn in $LAG_ZONES; do zones="$zones ${zn%%:*}"; done
	if ! have "$TC"; then
		for z in $zones; do lag_failed "$z" notc; done
		log warning "lag simulator needs the tc program (install tc-full)"
		return 1
	fi
	devs="$(lag_devs $zones)"
	for zn in $LAG_ZONES; do
		z="${zn%%:*}"; n="${zn#*:}"; ifb="lflag$n"
		zone_load "$z"
		err=""
		$IPCMD link del "$ifb" 2>/dev/null
		if ! e="$($IPCMD link add "$ifb" type ifb 2>&1)"; then
			err="noifb"
		else
			echo "$ifb" >> "$LF_RUN/lag.ifbs"
			$IPCMD link set "$ifb" up
			# shellcheck disable=SC2046
			if ! e="$($TC qdisc replace dev "$ifb" root netem $(lag_netem_args) 2>&1)"; then
				err="nonetem"
			fi
		fi
		if [ -z "$err" ]; then
			for d in $devs; do
				if ! $TC qdisc show dev "$d" 2>/dev/null | grep -q "qdisc clsact"; then
					if $TC qdisc add dev "$d" clsact 2>/dev/null; then
						echo "$d" >> "$LF_RUN/lag.clsact"
					else
						err="noclsact"; e="cannot add clsact to $d"; break
					fi
				fi
				grep -qx "$d" "$LF_RUN/lag.devs" 2>/dev/null || echo "$d" >> "$LF_RUN/lag.devs"
				# the upload side first: it needs the ctinfo module, and if that is
				# missing, the download side must not be left on by itself
				if [ "$Z_LAG_DIR" != down ]; then
					# uploads arrive before the firewall: copy the connection's mark onto
					# the packet first, then redirect like downloads. Only the zone's own
					# devices' packets: the copy replaces a packet's whole mark (other
					# programs may use it) and looks up its connection - work every
					# other device's traffic is spared
					for a in $(cat "$LF_RUN/$z.dev" 2>/dev/null); do
						case "$a" in
							fe80:*|FE80:*) continue;;   # (link-local: not game traffic)
							*:*) pf=ipv6; m="ip6 src $a"; pr=$((LAG_PREF - 2)); case "$a" in */*) ;; *) m="$m/128";; esac;;
							*) pf=ip; m="ip src $a"; pr=$((LAG_PREF - 1)); case "$a" in */*) ;; *) m="$m/32";; esac;;
						esac
						grep -qx "$d $a" "$LF_RUN/lag.ctinfo" 2>/dev/null && continue
						# shellcheck disable=SC2086
						if ! e="$($TC filter add dev "$d" ingress pref $pr protocol $pf \
							u32 match $m action ctinfo cpmark $LAG_MASK continue 2>&1)"; then
							err="noctinfo"; break 2
						fi
						echo "$d $a" >> "$LF_RUN/lag.ctinfo"
					done
					if ! e="$($TC filter add dev "$d" ingress pref $LAG_PREF protocol all \
						handle "$(printf '0x%x' $((n << 24)))/$LAG_MASK" fw action mirred egress redirect dev "$ifb" 2>&1)"; then
						err="nofilter"; break
					fi
				fi
				if [ "$Z_LAG_DIR" != up ] && ! e="$($TC filter add dev "$d" egress pref $LAG_PREF protocol all \
					handle "$(printf '0x%x' $((n << 24)))/$LAG_MASK" fw action mirred egress redirect dev "$ifb" 2>&1)"; then
					err="nofilter"; break
				fi
				# a device lag_check watches: the zone's hooks are all on it
				grep -qx "$d" "$LF_RUN/lag.hooks" 2>/dev/null || echo "$d" >> "$LF_RUN/lag.hooks"
			done
		fi
		if [ -n "$err" ]; then
			lag_failed "$z" "$err" "$(echo "$e" | head -n 1)"
		else
			log notice "zone $z: lag simulator on ($Z_LAG_DIR: $(lag_netem_args)) via $devs"
		fi
	done
}

# the LAN device can be recreated (network restart, Wi-Fi reload) and takes the
# lag filters with it: put them back if any went missing. A device that got
# another address (DHCP, a phone given by MAC) needs its upload hook anew. And
# once a package the lag simulator was missing is installed, it starts by itself.
lag_check() {
	local d w
	for w in $(cat "$LF_RUN/lag.wait" 2>/dev/null); do
		lag_have "$w" || continue
		log notice "lag simulator: $([ "$w" = tc ] && echo "the tc program" || echo "${w##*/}") is installed now - setting it up"
		lag_zones
		lag_apply
		return
	done
	[ -s "$LF_RUN/lag.devs" ] || return 0
	lag_zones
	if [ "$(lag_addrs)" != "$(cat "$LF_RUN/lag.addrs" 2>/dev/null)" ]; then
		log notice "lag simulator: a device's address changed - setting it up again"
		lag_apply
		return
	fi
	# (only the devices with every hook of a zone on them: after an error, the
	# setup is left as it is - not tried again on every pass)
	for d in $(cat "$LF_RUN/lag.hooks" 2>/dev/null); do
		$IPCMD link show dev "$d" >/dev/null 2>&1 || continue   # gone for now: try again next pass
		$TC filter show dev "$d" egress pref $LAG_PREF 2>/dev/null | grep -q . && continue
		$TC filter show dev "$d" ingress pref $LAG_PREF 2>/dev/null | grep -q . && continue
		log notice "lag simulator hook on $d went missing (network restart?) - setting it up again"
		lag_apply
		return
	done
}

# zones with the lag simulator on, as "zone:index" (same order as build_ruleset)
lag_zones() {
	local z n=0
	LAG_ZONES=""
	for z in $ZONES_ON; do
		zone_load "$z"
		[ "$Z_LAG" = 1 ] && [ "$n" -lt 127 ] || continue
		n=$((n + 1))
		LAG_ZONES="$LAG_ZONES $z:$n"
	done
}

# Ask for the table's small fixed set: listing the table, its names or its
# counters makes nft load every learned server first (~70 ms at 20000 servers)
table_exists() { $NFT list set inet "$LF_TABLE" priv4 >/dev/null 2>&1; }

nft_apply() { # file
	if ! $NFT -f "$1" 2> "$LF_RUN/nft.err"; then
		log err "nft rejected $1: $(head -n 3 "$LF_RUN/nft.err" | tr '\n' ' ')"
		return 1
	fi
	rm -f "$LF_RUN/nft.err"
}

# seconds the zone stays open (longest remaining timeout in its open sets)
open_left() {
	{ $NFT list set inet "$LF_TABLE" "z_${1}_open4" 2>/dev/null; $NFT list set inet "$LF_TABLE" "z_${1}_open6" 2>/dev/null; } | lfawk expires
}

flow_offload() {
	[ "$(uci -q get firewall.@defaults[0].flow_offloading)" = 1 ] || [ "$(uci -q get firewall.@defaults[0].flow_offloading_hw)" = 1 ]
}

# every zone's counts (match / hit / opened) from its small counting chains:
# counters_load, then counter_of z_<zone>_<name>
counters_load() {
	local z c
	COUNTERS="$(for z in $ZONES_ON; do
		for c in cm:match x:hit co:opened; do
			echo "@z_${z}_${c#*:}"
			$NFT list chain inet "$LF_TABLE" "z_${z}_${c%%:*}" 2>/dev/null
		done
	done | awk '/^@/ { n = substr($1, 2); v[n] = 0; o[++k] = n; next }
		/counter packets/ { for (i = 1; i < NF; i++) if ($i == "packets") v[n] += $(i + 1) }
		END { for (i = 1; i <= k; i++) print o[i], v[o[i]] }')"
}

# ---------------------------------------------------------------- backend API

fw_exists() { table_exists; }

# rules (and the static sets) -> $FW_RULES
fw_build() { build_ruleset "$FW_RULES"; }

# nft before 1.0 (OpenWrt 21.02 - GL.iNet's firmware 4.x has nft 0.9.6): in a
# file that replaces the table, the sets of the new table can't be filled after
# its block - nft looks for them in the table it just removed ("No such file or
# directory" at the set's name)
nft_old() {
	[ -n "${NFT_OLD:-}" ] || NFT_OLD="$($NFT --version 2>/dev/null | awk '{ v = $2; sub(/^v/, "", v); o = (v + 0 < 1) ? 1 : 0; print o; exit }')"
	[ "${NFT_OLD:-0}" = 1 ]
}

# load rules + learned sets ($FW_SETS) in one transaction - with an older nft,
# the table first and what goes into its sets right after, in a load of its own
fw_commit() {
	rm -f "$LF_RUN/sets.have" "$LF_RUN/sets.wait"
	awk '$1 == "set" && $3 == "{" { print $2 }' "$FW_RULES" > "$LF_RUN/sets.have.new"
	cat "$FW_SETS" >> "$FW_RULES"
	nft_commit || { rm -f "$LF_RUN/sets.have.new"; return 1; }
	mv "$LF_RUN/sets.have.new" "$LF_RUN/sets.have"
}

nft_commit() {
	if nft_old; then
		awk -v t="$FW_RULES.table" -v e="$FW_RULES.elements" 'BEGIN { o = t; printf "" > e }
			o == t && /^(add element|flush set) / { o = e } { print > o }' "$FW_RULES" || return 1
		nft_apply "$FW_RULES.table" || return 1
		[ -s "$FW_RULES.elements" ] && { nft_apply "$FW_RULES.elements" || return 1; }
		rm -f "$FW_RULES.table" "$FW_RULES.elements"
		return 0
	fi
	nft_apply "$FW_RULES"
}

fw_post_apply() {
	# per-connection packet counts (OpenWrt has them off): Ports seen's packet
	# column and the packets/s of "active now" servers
	[ -w /proc/sys/net/netfilter/nf_conntrack_acct ] && [ "$(cat /proc/sys/net/netfilter/nf_conntrack_acct)" != 1 ] && \
		echo 1 > /proc/sys/net/netfilter/nf_conntrack_acct
	if hnat_here && [ -n "$ZONES_ON" ]; then
		hnat_limit "$HNAT_LIMIT" || log warning "the router's hardware acceleration (MediaTek HNAT) doesn't let its limit be set - what the game's servers send can skip LobbyFence"
	elif [ -f "$LF_RUN/hnat.limit" ]; then
		hnat_limit "$HNAT_LIMIT_OWN"
	fi
	lag_apply
}

fw_remove() {
	table_exists && $NFT delete table inet "$LF_TABLE"
	rm -f "$LF_RUN/sets.have" "$LF_RUN/sets.wait"
	# (not for a restart, as an update does: in that second the accelerator would
	# take over a match under way, and keep it until it ends)
	[ -f "$LF_RUN/hnat.limit" ] && [ "$1" != restart ] && hnat_limit "$HNAT_LIMIT_OWN"
	lag_clear
}

# once per learning pass
fw_check() { hnat_check; lag_check; }

# set commands refreshing a zone's in/out sets from $LF_RUN/<zone>.servers
fw_zone_servers() { lfawk elements -v t="$LF_TABLE" -v p="z_$1" < "$LF_RUN/$1.servers"; }

# set commands for the current addresses of a zone's MAC devices
# ($LF_RUN/<zone>.mip, and <zone>.mip.<tag> for each type on its own ports)
fw_zone_mip() {
	local z="$1" a4 a6 g s m
	for g in "" $Z_GROUPS; do
		G_TAG=""; [ -n "$g" ] && group_tag "$g"
		s="z_${z}_${G_TAG}mip"; m="$LF_RUN/$z.mip${G_TAG:+.$G_TAG}"
		a4="$(grep -v ':' "$m" 2>/dev/null | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
		a6="$(grep ':' "$m" 2>/dev/null | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
		echo "flush set inet $LF_TABLE ${s}4"
		echo "flush set inet $LF_TABLE ${s}6"
		[ -n "$a4" ] && echo "add element inet $LF_TABLE ${s}4 { $a4 }"
		[ -n "$a6" ] && echo "add element inet $LF_TABLE ${s}6 { $a6 }"
	done
	return 0
}

# Only the commands for sets the loaded rules have (sets.have, written with them)
# stay in the file. A zone that was just made, switched on or split by device
# type is in the saved settings a moment before "apply" loads its rules: a
# learning pass right then met "No such file or directory" at its sets - and as
# a file is taken whole or not at all, the other zones' servers were refused
# with it. Returns 1 when some were left out.
sets_known() { # file
	[ -f "$LF_RUN/sets.have" ] || return 0
	awk -v f="$LF_RUN/sets.have" 'BEGIN { while ((getline l < f) > 0) h[l] = 1; close(f) }
		($5 in h) { print; next } { m = 1 } END { exit m }' "$1" > "$1.known" && { rm -f "$1.known"; return 0; }
	mv "$1.known" "$1"
	return 1
}

# apply set commands written by fw_zone_servers / fw_zone_mip. What had to be
# left out is written again next pass (1, without an error) - and when no
# "apply" brings its rules within a minute, fw_complete has them built
fw_load_sets() {
	[ -s "$1" ] && table_exists || return 1
	if sets_known "$1"; then
		rm -f "$LF_RUN/sets.wait"
		nft_apply "$1"
		return
	fi
	[ -s "$LF_RUN/sets.wait" ] || now > "$LF_RUN/sets.wait"
	[ -s "$1" ] && nft_apply "$1"
	return 1
}

# the learning pass: does the firewall have every zone of the saved settings?
fw_complete() {
	local t n
	read -r t 2>/dev/null < "$LF_RUN/sets.wait" || return 0
	n="$(now)"
	is_uint "$t" && [ "$n" -ge "$t" ] && [ $((n - t)) -lt 60 ] && return 0
	FW_MISSING="the saved settings are newer than the rules"
	return 1
}

# public addresses in a zone's "seen" sets, one per line
fw_seen() {
	{
		$NFT list set inet "$LF_TABLE" "z_${1}_seen4" 2>/dev/null
		$NFT list set inet "$LF_TABLE" "z_${1}_seen6" 2>/dev/null
	} | lfawk harvest
}

# ...and of a zone that blocks relays, the ones its devices sent to on the zone's own ports
# (read after fw_seen: a server is put in here first, and stays a little longer)
fw_own() {
	{
		$NFT list set inet "$LF_TABLE" "z_${1}_own4" 2>/dev/null
		$NFT list set inet "$LF_TABLE" "z_${1}_own6" 2>/dev/null
	} | lfawk harvest
}

# "<addr> <seconds since the device last sent to it> <packets>" for servers active now
# "<server> <seconds since the device last sent to it> <packets it sent>" for
# the servers a zone's devices sent to lately. The packets come from the set's
# counters - a kernel without counters in sets (Linux 5.4: GL.iNet's firmware
# 4.x) lists its elements without them: then from the connection list, as on
# routers with iptables. (Without packets the map can't tell game traffic from
# a server's occasional ping, and its "active now" list loses the servers.)
# NOW_LIST: 1 when they are from the connection list (see active_rates).
fw_now() {
	local z="$1" ls="$LF_RUN/$1.now.$$" pk="$LF_RUN/$1.nowpk.$$"
	NOW_LIST=""
	{ $NFT list set inet "$LF_TABLE" "z_${z}_now4" 2>/dev/null; $NFT list set inet "$LF_TABLE" "z_${z}_now6" 2>/dev/null; } > "$ls"
	if grep -q 'elements = ' "$ls" && ! grep -q ' packets [0-9]' "$ls"; then
		NOW_LIST=1
		ct_sent "$z" > "$pk"
		lfawk ages -v window="$LF_NOW_TIMEOUT" -v agepk="$pk" < "$ls"
	else
		lfawk ages -v window="$LF_NOW_TIMEOUT" < "$ls"
	fi
	rm -f "$ls" "$pk"
}

fw_open_left() { open_left "$1"; }

# swap a zone's allow/block sets for the current configuration (zone_load done)
# (nft before 1.0 holds what is added against what the set had before the same
# file's "flush": an address and a network around it, or one address less of
# two neighbours it had joined, "overlaps with an existing one" - and the whole
# file was refused. There, the sets are emptied in a load of its own first)
fw_override() {
	local z="$1" f a
	: > "$LF_RUN/override.nft"
	for f in 4 6; do
		echo "flush set inet $LF_TABLE z_${z}_fa$f" >> "$LF_RUN/override.nft"
		echo "flush set inet $LF_TABLE z_${z}_fb$f" >> "$LF_RUN/override.nft"
		a="$(addr_list "$f" $Z_ALLOW)"; [ -n "$a" ] && echo "add element inet $LF_TABLE z_${z}_fa$f { $a }" >> "$LF_RUN/override.nft"
		a="$(addr_list "$f" $Z_BLOCK)"; [ -n "$a" ] && echo "add element inet $LF_TABLE z_${z}_fb$f { $a }" >> "$LF_RUN/override.nft"
	done
	# (a zone whose rules are not loaded yet: they bring these lists along)
	sets_known "$LF_RUN/override.nft"
	if [ -s "$LF_RUN/override.nft" ] && nft_old; then
		grep '^flush set ' "$LF_RUN/override.nft" > "$LF_RUN/override.nft.flush"
		grep '^add element ' "$LF_RUN/override.nft" > "$LF_RUN/override.nft.add"
		nft_apply "$LF_RUN/override.nft.flush" || return 1
		[ -s "$LF_RUN/override.nft.add" ] && { nft_apply "$LF_RUN/override.nft.add" || return 1; }
		rm -f "$LF_RUN/override.nft.flush" "$LF_RUN/override.nft.add"
	elif [ -s "$LF_RUN/override.nft" ]; then
		nft_apply "$LF_RUN/override.nft" || return 1
	fi
	rm -f "$LF_RUN/override.nft"
}

# MediaTek's accelerator in the report: what it does with the servers in use
# right now ("BIND": it has taken the connection over). Only their addresses
# and its word for each: its table has every connection of the network, with
# MAC addresses and the router's own address on the internet.
hnat_debug() {
	local z t="$HNAT_DIR/all_entry"
	[ -n "$(head -c 1 "$t" 2>/dev/null)" ] || t="$HNAT_DIR/hnat_entry"
	echo "hardware acceleration (MediaTek HNAT): takes a connection over from $([ -f "$LF_RUN/hnat.limit" ] && echo "$HNAT_LIMIT packets a second on (set by LobbyFence; its own limit is $HNAT_LIMIT_OWN)" || echo "$HNAT_LIMIT_OWN packets a second on (its own limit - LobbyFence can't set it here)")"
	echo "  connection helper \"$HNAT_HELPER\" for the game's connections: $(hnat_helper && echo yes || echo "no (package kmod-nf-nathelper-extra)")"
	dmesg 2>/dev/null | grep -i 'binding threshold *=' | tail -n 1 | sed 's/^/  its driver: /'
	for z in $ZONES_ON; do fw_now "$z"; done | awk '{ print $1 }' | sort -u > "$LF_RUN/hnat.now"
	cat "$t" 2>/dev/null | awk -v f="$LF_RUN/hnat.now" '
		BEGIN { while ((getline l < f) > 0) o[++n] = l; close(f) }
		{ t++
		  if (!match($0, /(UNBIND|BIND|FIN|INVALID)/)) next
		  s = substr($0, RSTART, RLENGTH); k[s]++
		  for (i = 1; i <= n; i++) if (index($0, o[i] ":")) c[o[i] " " s]++ }
		END {
			printf "  its table: %d lines", t
			for (s in k) printf ", %d %s", k[s], s
			print ""
			for (i = 1; i <= n; i++) printf "  %s: taken over (BIND) %d, only seen (UNBIND) %d\n", o[i], c[o[i] " BIND"], c[o[i] " UNBIND"]
			if (!n) print "  (no game server in use right now)"
		}'
	rm -f "$LF_RUN/hnat.now"
}

# Qualcomm's accelerators (in the firmware of GL.iNet's Qualcomm models): what they
# take over skips the firewall. For the report: are they loaded, and at work?
accel_debug() {
	local m f s=""
	m="$(awk '$1 ~ /^(ecm|qca_nss_sfe|shortcut_fe|fast_classifier)$/ { printf " %s", $1 }' "${LF_PROC_MODULES:-/proc/modules}" 2>/dev/null)"
	[ -n "$m" ] || return 0
	for f in /sys/kernel/debug/ecm/front_end_ipv4_stop /sys/kernel/debug/ecm/*/stop; do
		[ -r "$f" ] && s="$s ${f#/sys/kernel/debug/ecm/}=$(head -c 8 "$f" 2>/dev/null)"
	done
	echo "hardware acceleration (Qualcomm): loaded:$m${s:+ - switched off (1) or not (0):$s}"
}

# platform fields for status.json
fw_status_json() {
	printf '"platform":"openwrt","lag_supported":true,'
	if hnat_open; then printf '"hnat":true,"offload":true,'; else printf '"offload":%s,' "$(flow_offload && echo true || echo false)"; fi
	printf '"conntrack":%s,' "$(have conntrack && echo true || echo false)"
	printf '"tc":%s,"pkg":"%s",' "$(have "$TC" && echo true || echo false)" "$(have apk && echo apk || echo opkg)"
}

# for the debug report: offloading, packages and lag first - the automatic report
# keeps only the first 150 lines of this - then the table without the (long)
# server lists
fw_debug() {
	echo "flow offloading: software $(uci -q get firewall.@defaults[0].flow_offloading || echo 0), hardware $(uci -q get firewall.@defaults[0].flow_offloading_hw || echo 0)"
	hnat_here && hnat_debug
	accel_debug
	echo "packages:"
	# (apk lists each with its architecture, origin and licence: the name and version are enough)
	if have apk; then apk list -I 2>/dev/null | awk '{ print $1 }'; elif have opkg; then opkg list-installed 2>/dev/null; fi | \
		grep -E '^(lobbyfence|luci-app-lobbyfence|nftables|kmod-sched|kmod-nft|kmod-netem|kmod-ifb|tc|conntrack|curl|firewall4)' | sed 's/^/  /'
	have "$TC" && { echo "traffic control (lag simulator):"; $TC qdisc show 2>&1 | head -n 40; }
	echo
	echo "nftables table inet $LF_TABLE (its rules, then its sets - server lists left out):"
	$NFT -t list table inet "$LF_TABLE" 2>&1 | nft_short 400
}
# nft's listing, shorter: the rules first, then every set on one line. (nft lists
# the sets first, each over several lines: with two zones a report was full
# before the first rule.) Cut after <n> lines, read to the end - see report_lines
nft_short() {
	awk -v max="$1" 'function out(l) { if (++n <= max) print l }
		/^\tset / { s = $2 ":"; next }
		s != "" {
			if ($0 ~ /^\t}/) { def[++sets] = s; s = "" }
			else { l = $0; sub(/^[ \t]+/, "", l); if (s !~ /:$/) l = "," l; s = s " " l; sub(/ ,/, ", ", s) }
			next
		}
		/^[ \t]*}?$/ { next }
		{ out($0) }
		END {
			for (i = 1; i <= sets; i++) out("\tset " def[i])
			if (n > max) printf "... (%d more lines)\n", n - max
		}'
}
