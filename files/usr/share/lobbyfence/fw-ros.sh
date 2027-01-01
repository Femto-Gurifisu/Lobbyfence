# LobbyFence firewall backend: RouterOS (MikroTik), from a container on the router
# Sourced by the lobbyfence script - see "firewall backend" there for the API.
#
# LobbyFence can't put programs or rules of its own into RouterOS. It runs in a
# container there and asks RouterOS for everything through its API (lf-ros, one
# lasting connection - see mikrotik/lf-ros.c): its rules are RouterOS's own (IP >
# Firewall > Filter Rules, in chains of their own: lfa-..., lfb-...), its lists
# RouterOS's address lists (lf-...), which stay in memory - the flash is written
# when the settings change only.
#
#  * One rule in "forward", the first one there, leads into LobbyFence's chains. It
#    works for the addresses in the list lf-on alone: all of them, for five
#    minutes, said again every minute while LobbyFence runs. Without it (the
#    container stopped, crashed or taken out, the router starting up) RouterOS
#    works as if the rules were not there.
#  * FastTrack: RouterOS takes a running connection past its firewall. The game's
#    connections are accepted in LobbyFence's chains before that rule sees them.
#    New ones that LobbyFence lets through go on to the router's own rules.
#  * What a rule puts into a list shows up about a second later, and the time
#    RouterOS shows for an entry is only looked at again when it has run out. So how
#    long ago a device last sent to a server comes from the connection list.
#
# SPDX-License-Identifier: GPL-3.0-or-later

LF_ROS="${LF_ROS:-lf-ros}"
LAG_SUPPORTED=0
LF_ZONE_MAXLEN=16
FW_RULES="$LF_RUN/rules"
FW_SETS="$LF_RUN/sets.ros"
# how long the rules work without LobbyFence saying so again, and how often it does (seconds)
ROS_ON=300
ROS_ON_EVERY=60
# the router's neighbours, leases and connections, as files (lf-ros writes them)
LF_ARP="$LF_RUN/ros.arp"
LF_LEASES="$LF_RUN/ros.leases"
LF_CONNTRACK="$LF_RUN/ros.ct"
LF_IF_INET6="$LF_RUN/ros.v6"

# (what it says goes to the learning loop's error output, and stays as the last reason)
ros() {
	local rc
	"$LF_ROS" "$@" 2> "$LF_RUN/ros.err.$$"
	rc=$?
	[ -s "$LF_RUN/ros.err.$$" ] && { cat "$LF_RUN/ros.err.$$" >&2; cp "$LF_RUN/ros.err.$$" "$LF_RUN/ros.err" 2>/dev/null; }
	rm -f "$LF_RUN/ros.err.$$"
	return "$rc"
}
ros_why() { head -n 1 "$LF_RUN/ros.err" 2>/dev/null | cut -c1-300; }

# --------------------------------------------- what other routers have as programs

# the router's log (System: Log) instead of logger: from "notice" up - LobbyFence's own log has all
logger() {
	local lvl=notice
	while [ $# -gt 0 ]; do
		case "$1" in
			-p) lvl="${2##*.}"; shift 2;;
			-t) shift 2;;
			--) shift; break;;
			*) break;;
		esac
	done
	case "$lvl" in info|debug) return 0;; esac
	"$LF_ROS" log "$lvl" "LobbyFence: $*" >/dev/null 2>&1
}

# what the router's log has about LobbyFence and its container, for the debug report (not the
# commands RouterOS notes there: the one that made the container has the page's sign-in address)
logread() {
	"$LF_ROS" get /log time,topics,message 2>/dev/null | \
		awk -F'\t' '$2 ~ /^(script|container|firewall)/ && $3 !~ /#t=/ { sub(/,.*/, "", $2); print $1, $2 ":", $3 }'
}

# "conntrack -D -d <address>": the connections with a server end
conntrack() {
	case "$1 $2" in "-D -d") "$LF_ROS" kick "$3" >/dev/null;; esac
	return 0
}

# was this one asked for so short a time ago (hundredths of a second)? In a file: many of these
# questions come from a part of the script that runs by itself
ros_fresh() { # name hundredths
	local t at=""
	read -r at 2>/dev/null < "$LF_RUN/$1.at"
	is_uint "$at" || return 1
	cs_now t
	[ "$t" -ge "$at" ] && [ $((t - at)) -lt "$2" ]
}
ros_asked() { local t; cs_now t; echo "$t" > "$LF_RUN/$1.at"; }

# the default routes and neighbours, as "ip" shows them (asked for anew every two seconds at most)
ip() {
	case "$*" in
		"-4 route show default") ros_net; cat "$LF_RUN/ros.route4" 2>/dev/null;;
		"-6 route show default") cat "$LF_RUN/ros.route6" 2>/dev/null;;
		"-6 neigh show") cat "$LF_RUN/ros.neigh6" 2>/dev/null;;
	esac
	return 0
}
ros_net() {
	ros_fresh ros.net 200 && return 0
	ros net "$LF_RUN" && ros_asked ros.net
}

# the connection list of the zones' devices, in the kernel's format (at most once a second)
ROS_CT_ASKED=""
fw_ct() {
	local z d d4="" d6=""
	[ -n "$ROS_CT_ASKED" ] && ros_fresh ros.ct 100 && return 0
	ROS_CT_ASKED=1
	for z in $ZONES_ON; do
		while read -r d; do
			case "$d" in
				''|*/*) ;;
				*:*) case " $d6 " in *" $d "*) ;; *) d6="$d6 $d";; esac;;
				*) case " $d4 " in *" $d "*) ;; *) d4="$d4 $d";; esac;;
			esac
		done 2>/dev/null < "$LF_RUN/$z.dev"
		# (a whole network as a device: all connections then)
		grep -q '\.[0-9]*/' "$LF_RUN/$z.dev" 2>/dev/null && d4=all
		grep -q ':.*/' "$LF_RUN/$z.dev" 2>/dev/null && d6=all
	done
	{
		[ -z "$d4" ] || ros ct 4 $( [ "$d4" = all ] || echo $d4)
		[ -z "$d6" ] || ! fw_v6 || ros ct 6 $( [ "$d6" = all ] || echo $d6)
	} > "$LF_CONNTRACK.$$" && mv "$LF_CONNTRACK.$$" "$LF_CONNTRACK" && ros_asked ros.ct
	rm -f "$LF_CONNTRACK.$$"
}

# --------------------------------------------------------------- helpers

# IPv6 filtering: only when the router has a way out over IPv6 (LF_IPV6=0|1 overrides)
FW_V6=""
fw_v6() {
	if [ -z "$FW_V6" ]; then
		case "${LF_IPV6:-auto}" in
			0) FW_V6=0;;
			1) FW_V6=1;;
			*) FW_V6=0; [ -s "$LF_RUN/ros.route6" ] && FW_V6=1;;
		esac
	fi
	[ "$FW_V6" = 1 ]
}
fw_families() { fw_v6 && echo "4 6" || echo 4; }
# "4:lf-<zone>-<list> 6:lf-<zone>-<list>"
ros_lists() { local n o=""; for n in "$@"; do o="$o 4:lf-$n"; fw_v6 && o="$o 6:lf-$n"; done; echo "$o"; }

# lines put together here with "o" and written in one go with "o_flush"
OUT=""
o() {
	OUT="$OUT$1
"
	case "${#OUT}" in ?????*) o_flush;; esac
}
o_flush() { [ -z "$OUT" ] || { printf '%s' "$OUT"; OUT=""; }; }

# a list with exactly the members of $3 ("a, b, c", as addr_list writes it) -> o
ros_fill() { # family name members
	local a l="$3"
	o "= $1 lf-$2"
	words_fix l
	set -f
	for a in $l; do o "$a"; done
	set +f
}

# "3074 3075-3079" -> lists RouterOS takes (15 numbers at most, a range counts 2),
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
		[ "$a" = "$b" ] && { c=1; t="$a"; } || { c=2; t="$a-$b"; }
		if [ $((w + c)) -gt 15 ]; then all="$all$out "; out=""; w=0; fi
		out="${out:+$out,}$t"; w=$((w + c))
	done
	set +f
	eval "$1=\$all\$out"
}

# --------------------------------------------------------------- rules

T="	"
# one rule: r <chain without "lf@-"> <action> ["name=value"...] -> o
r() {
	local l="chain=lf@-$1${T}action=$2" x
	shift 2
	for x in "$@"; do [ -z "$x" ] || l="$l$T$x"; done
	o "$l"
}

# the game ports of one group of the zone's devices (zone_group done): the devices'
# outgoing packets go from chain $1 to $3, their incoming ones from $2 to $4. $5: where
# the outgoing ones on the zone's own ports go instead (what is looked at against relays goes to $3)
ros_port_rules() { # out-chain in-chain out-target in-target family [own-ports-target]
	local po="$1" pi="$2" t="jump-target=lf@-$3" i="jump-target=lf@-$4" f="$5" g="jump-target=lf@-${6:-$3}" protos p lp rp pp tp l d s n
	case "$Z_PROTO" in udp) protos=udp;; tcp) protos=tcp;; *) protos="udp tcp";; esac
	port_chunks lp "$G_LPORT"; port_chunks rp "$G_RPORT"; port_chunks pp "$G_PORT"; port_chunks tp "$G_TPORT"
	for p in $protos; do
		if [ -n "$lp$rp" ]; then
			for l in ${lp:-ANY}; do for d in ${rp:-ANY}; do
				[ "$l" = ANY ] && l=""
				[ "$d" = ANY ] && d=""
				r "$po" jump "$g" "protocol=$p" "${l:+src-port=$l}" "${d:+dst-port=$d}"
				r "$pi" jump "$i" "protocol=$p" "${l:+dst-port=$l}" "${d:+src-port=$d}"
			done; done
		fi
		# either side: server port or device port
		for l in $pp; do r "$po" jump "$g" "protocol=$p" "port=$l"; r "$pi" jump "$i" "protocol=$p" "port=$l"; done
		[ -z "$lp$rp$pp" ] && { r "$po" jump "$g" "protocol=$p"; r "$pi" jump "$i" "protocol=$p"; }
	done
	# server ports a zone for UDP filters over TCP as well
	for l in $tp; do r "$po" jump "$g" protocol=tcp "dst-port=$l"; r "$pi" jump "$i" protocol=tcp "src-port=$l"; done
	# Against relays: every server on a high UDP port is checked like those on the zone's own
	# ports; over TCP, on high ports, the relays and the servers known to be outside only
	if [ "$Z_RELAYS" = 1 ]; then
		# (up to the first port left out, and from the last one on)
		n="$((${LF_RELAY_NOT% *} - 1)),$((${LF_RELAY_NOT#* } + 1))-65535"
		r "$po" jump "$t" protocol=udp "dst-port=$LF_RELAY_PORT-$n"
		r "$pi" jump "$i" protocol=udp "src-port=$LF_RELAY_PORT-$n"
		for s in $([ "$f" = 4 ] && echo lf-relay) "lf-$Z_ID-out"; do
			r "$po" jump "$t" protocol=tcp "dst-port=$LF_RELAY_TPORT-$n" "dst-address-list=$s"
			r "$pi" jump "$i" protocol=tcp "src-port=$LF_RELAY_TPORT-$n" "src-address-list=$s"
		done
	fi
	return 0
}

# a packet the zone blocks (what it matches follows). Monitor mode: counted, and that is all
ros_block() { # chain match
	if [ "$Z_MODE" = enforce ]; then
		r "$1" jump "jump-target=lf@-$Z_ID-x" "$2"
	else
		[ "$G_LOG" = 1 ] && r "$1" log "$2" "limit=6/1m,3:packet" "log-prefix=LobbyFence $Z_ID"
		r "$1" return "$2" "comment=LobbyFence $Z_ID: blocked"
	fi
}

# which packets belong to the zone: its devices and their game ports - the devices on the
# zone's ports, then each type that has ports of its own. From the devices they go to chain
# $4, to them to $5 ($6: see ros_port_rules), by way of chains "<zone>-<type><$3>o" and "...i"
ros_match() { # zone family name out-target in-target [own-ports-target]
	local z="$1" f="$2" l="lf-$1" g d mac macs c
	for g in "" $Z_GROUPS; do
		zone_group "$g"
		c="$z-$G_TAG$3"
		eval "d=\"\$G_DEV$f\""
		if [ -n "$d" ]; then
			r fwd jump "jump-target=lf@-${c}o" "src-address-list=$l-${G_TAG}dev"
			r fwd jump "jump-target=lf@-${c}i" "dst-address-list=$l-${G_TAG}dev"
		fi
		if [ -n "$G_MACS" ]; then
			macs="$G_MACS"; words_fix macs
			for mac in $macs; do r fwd jump "jump-target=lf@-${c}o" "src-mac-address=$mac"; done
			r fwd jump "jump-target=lf@-${c}i" "dst-address-list=$l-${G_TAG}mip"
		fi
		ros_port_rules "${c}o" "${c}i" "$4" "$5" "$f" "${6:-}"
	done
}

# chains and rules of one zone for one family (zone_load done). A connection that runs is
# accepted at the end: so it is not taken past the firewall (FastTrack); a new one still
# goes through the router's own rules. ROS_KEEP=1 (more than one zone): that is done after
# all zones have seen the packet - a device can be in two of them (ros_rules)
ros_zone() { # zone family
	local z="$1" f="$2" l="lf-$1" g w="" seen="address-list-timeout=${SEEN_TIMEOUT}s" open="comment=LobbyFence $1: opened"

	[ "$f" != 4 ] || for g in "" $Z_GROUPS; do
		zone_group "$g"
		[ -z "$G_LPORT$G_RPORT$G_PORT" ] && [ -n "$G_DEV4$G_DEV6$G_MACS" ] && \
			log warning "zone $z: no ports set, ALL $Z_PROTO traffic of its devices is filtered"
	done
	[ "$Z_RELAYS" = 1 ] && w="$z-w"
	ros_match "$z" "$f" p "$z-o" "$z-i" "$w"
	# against relays the zone looks at every high port: the servers used on its own ports are
	# noted on the way in - of the others nobody can tell whose they are
	if [ -n "$w" ]; then
		r "$w" add-dst-to-address-list "address-list=$l-own" "address-list-timeout=$((SEEN_TIMEOUT + 60))s"
		r "$w" jump "jump-target=lf@-$z-o"
	fi

	# outbound (device -> server)
	r "$z-o" return dst-address-list=lf-priv
	r "$z-o" passthrough "comment=LobbyFence $z: checked"
	# "active now", and every packet keeps the server "seen" (long matches stay current)
	r "$z-o" add-dst-to-address-list "address-list=$l-now" "address-list-timeout=${LF_NOW_TIMEOUT}s"
	r "$z-o" add-dst-to-address-list "address-list=$l-seen" "$seen"
	r "$z-o" jump "jump-target=lf@-$z-do"
	[ "$ROS_KEEP" = 1 ] || r "$z-o" accept connection-state=established,related

	# inbound (server -> device): new connections count as "seen"
	r "$z-i" return src-address-list=lf-priv
	r "$z-i" passthrough "comment=LobbyFence $z: checked"
	r "$z-i" add-src-to-address-list "address-list=$l-seen" "$seen" connection-state=new
	r "$z-i" jump "jump-target=lf@-$z-di"
	[ "$ROS_KEEP" = 1 ] || r "$z-i" accept connection-state=established,related

	# may this server be used? (back = yes)
	r "$z-do" return "dst-address-list=$l-fa"
	ros_block "$z-do" "dst-address-list=$l-fb"
	[ "$f$Z_RELAYS" = 41 ] && ros_block "$z-do" dst-address-list=lf-relay
	if [ "$Z_BURST" -gt 0 ]; then
		r "$z-do" jump "jump-target=lf@-$z-b" connection-state=new
		r "$z-do" return "src-address-list=$l-op" "$open"
	fi
	r "$z-do" return "dst-address-list=$l-in"
	ros_block "$z-do" "dst-address-list=$l-out"
	r "$z-do" add-dst-to-address-list "address-list=$l-nw" "$seen"
	# (one nobody has placed yet, but in a data centre inside the region)
	[ "$f$Z_STRICT" = 41 ] && r "$z-do" return "dst-address-list=$l-dc"
	[ "$Z_STRICT" = 1 ] && ros_block "$z-do" ""

	r "$z-di" return "src-address-list=$l-fa"
	ros_block "$z-di" "src-address-list=$l-fb"
	[ "$f$Z_RELAYS" = 41 ] && ros_block "$z-di" src-address-list=lf-relay
	[ "$Z_BURST" -gt 0 ] && r "$z-di" return "dst-address-list=$l-op" "$open"
	r "$z-di" return "src-address-list=$l-in"
	ros_block "$z-di" "src-address-list=$l-out"
	r "$z-di" add-src-to-address-list "address-list=$l-nw" "$seen" connection-state=new
	[ "$f$Z_STRICT" = 41 ] && r "$z-di" return "src-address-list=$l-dc"
	[ "$Z_STRICT" = 1 ] && ros_block "$z-di" ""

	# "open for server tests": more than N new servers within the time - the limit
	# takes that many of them (RouterOS's: its burst and one), and one more each time
	# the time has gone by; the next one (re)opens the zone for the device
	if [ "$Z_BURST" -gt 0 ]; then
		r "$z-b" return "dst-address-list=$l-bu"
		r "$z-b" add-dst-to-address-list "address-list=$l-bu" "address-list-timeout=${Z_BURST_WIN}s"
		r "$z-b" return "limit=1/${Z_BURST_WIN}s,$((Z_BURST - 1)):packet"
		r "$z-b" add-src-to-address-list "address-list=$l-op" "address-list-timeout=${Z_BURST_OPEN}s"
	fi
	if [ "$Z_MODE" = enforce ]; then
		[ "$G_LOG" = 1 ] && r "$z-x" log "limit=6/1m,3:packet" "log-prefix=LobbyFence $z"
		r "$z-x" drop "comment=LobbyFence $z: blocked"
	fi
	return 0
}

# all rules for one family (a line each, as "lf-ros rules" takes them); the first one is the way in
ros_rules() { # family
	local z f="$1"
	ROS_KEEP=0
	case "$ZONES_ON" in *" "*) ROS_KEEP=1;; esac
	o "chain=forward${T}action=jump${T}jump-target=lf@-fwd${T}src-address-list=lf-on${T}comment=LobbyFence: only the game servers you allow (this rule has to stay above FastTrack)"
	for z in $ZONES_ON; do zone_load "$z"; ros_zone "$z" "$f"; done
	if [ "$ROS_KEEP" = 1 ]; then
		for z in $ZONES_ON; do zone_load "$z"; ros_match "$z" "$f" k keep keep; done
		r keep accept connection-state=established,related
	fi
	# (no zone at all: a chain that does nothing)
	r fwd return
	o_flush
}

# the zone's lists of the settings (what is learned: refresh_sets); ZONE_DEVS=1 when it has a device
ros_zone_lists() { # zone family
	local z="$1" f="$2" g d
	ZONE_DEVS=0
	for g in "" $Z_GROUPS; do
		zone_group "$g"
		eval "d=\"\$G_DEV$f\""
		ros_fill "$f" "$z-${G_TAG}dev" "$d"
		LISTS_WANT="$LISTS_WANT $f:lf-$z-${G_TAG}dev $f:lf-$z-${G_TAG}mip"
		[ -n "$G_DEV4$G_DEV6$G_MACS" ] && ZONE_DEVS=1
	done
	ros_fill "$f" "$z-fa" "$(addr_list "$f" $Z_ALLOW)"
	ros_fill "$f" "$z-fb" "$(addr_list "$f" $Z_BLOCK)"
	for g in fa fb in out seen now nw; do LISTS_WANT="$LISTS_WANT $f:lf-$z-$g"; done
	[ "$Z_RELAYS" = 1 ] && LISTS_WANT="$LISTS_WANT $f:lf-$z-own"
	[ "$Z_BURST" -gt 0 ] && LISTS_WANT="$LISTS_WANT $f:lf-$z-bu $f:lf-$z-op"
	# strict: the data centres inside the region (zone_nets) - up to some thousands, so
	# not one by one through the shell
	if [ "$f$Z_STRICT" = 41 ]; then
		o "= 4 lf-$z-dc"
		o_flush
		zone_nets "$z"
		LISTS_WANT="$LISTS_WANT 4:lf-$z-dc"
	fi
}

# ---------------------------------------------------------------- backend API

# the way into the rules is there, and the rules of the last apply behind it? (when RouterOS
# can't be asked right now, nobody can tell: that is not "missing" - fw_check says so)
ros_check() { # family
	local s n
	read -r s n 2>/dev/null < "$LF_RUN/ros.sum$1" || { ROS_MISSING="nothing was loaded yet"; return 1; }
	ROS_MISSING="$("$LF_ROS" check "$1" "$s" "$n" 2>&1)" && return 0
	case "$ROS_MISSING" in *"RouterOS"*) ROS_MISSING=""; return 0;; esac
	return 1
}
fw_exists() {
	[ -s "$LF_RUN/ros.sum4" ] || return 1
	ros_check 4 && return 0
	case "$ROS_MISSING" in *"way into its rules is"*) return 1;; esac
	return 0
}
fw_complete() {
	local t n
	if read -r t 2>/dev/null < "$LF_RUN/sets.wait"; then
		n="$(now)"
		is_uint "$t" && [ "$n" -ge "$t" ] && [ $((n - t)) -lt 60 ] || { FW_MISSING="the saved settings are newer than the rules"; return 1; }
	fi
	ros_check 4 || { FW_MISSING="$ROS_MISSING"; return 1; }
	fw_v6 && { ros_check 6 || { FW_MISSING="IPv6: $ROS_MISSING"; return 1; }; }
	return 0
}

# lists + rules files for the configuration
fw_build() {
	local z f
	# servers stay in the "seen" lists for two learning passes (min. 2 minutes)
	SEEN_TIMEOUT=$((G_INTERVAL * 2)); [ "$SEEN_TIMEOUT" -ge 120 ] || SEEN_TIMEOUT=120
	rm -f "$LF_RUN/ros.net.at"; ros_net || { log err "RouterOS can't be asked: $(ros_why)"; return 1; }
	FW_V6=""; fw_v6 && : > "$LF_IF_INET6" || rm -f "$LF_IF_INET6"
	LISTS_WANT=""; OUT=""
	{
		for f in $(fw_families); do
			if [ "$f" = 4 ]; then
				ros_fill 4 priv "0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.0.2.0/24 192.168.0.0/16 198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/3"
				ros_fill 4 relay "$LF_RELAYS"
				LISTS_WANT="$LISTS_WANT 4:lf-relay"
			else
				ros_fill 6 priv "::/127 ::ffff:0:0/96 2001:db8::/32 fc00::/7 fe80::/10 ff00::/8"
			fi
			LISTS_WANT="$LISTS_WANT $f:lf-priv $f:lf-on"
			for z in $ZONES_ON; do
				zone_load "$z"
				[ "$Z_MODE" = enforce ] && [ "$Z_HAS_REGION" = 0 ] && [ "$f" = 4 ] && \
					log warning "zone $z: no region drawn yet - every server is blocked except allow_ip"
				ros_zone_lists "$z" "$f"
				[ "$ZONE_DEVS" = 0 ] && [ "$f" = 4 ] && log warning "zone $z: no valid device address, zone is inactive"
			done
		done
		o_flush
	} > "$FW_RULES.lists"
	for z in $LISTS_WANT; do echo "$z"; done > "$LF_RUN/lists.want"
	for f in $(fw_families); do
		ros_rules "$f" > "$FW_RULES.$f"
	done
	return 0
}

# the lists first (the rules refer to them), then the rules, then old lists away
fw_commit() {
	local f s kind sum n old v6=0
	rm -f "$LF_RUN/sets.wait"
	fw_v6 && v6=1
	# (the first time since LobbyFence started: lists an earlier run left behind in the router's memory)
	if [ ! -s "$LF_RUN/lists.last" ]; then
		for f in 4 6; do ros get "$([ "$f" = 6 ] && echo /ipv6 || echo /ip)/firewall/address-list" list 2>/dev/null | \
			awk -v f="$f" '/^lf-/ && !s[$0]++ { print f ":" $0 }'; done > "$LF_RUN/lists.last"
	fi
	cat "$FW_RULES.lists" "$FW_SETS" > "$FW_RULES.in"
	ros lists < "$FW_RULES.in" > /dev/null || { log err "RouterOS did not take the lists: $(ros_why)"; return 1; }
	rm -f "$FW_RULES.in"
	for f in $(fw_families); do
		s="$(ros rules "$f" < "$FW_RULES.$f")" || { log err "RouterOS did not take the rules (IPv$f): $(ros_why)"; [ "$f" = 6 ] && { rm -f "$LF_RUN/ros.sum6"; continue; }; return 1; }
		read -r kind sum n <<EOF
$s
EOF
		echo "$sum $n" > "$LF_RUN/ros.sum$f"
	done
	# IPv6 gone since the last apply: its rules lead nowhere from now on
	[ "$v6" = 1 ] || { [ ! -f "$LF_RUN/ros.sum6" ] || ros clear 6:lf-on; rm -f "$LF_RUN/ros.sum6"; }
	ros_on || { log err "RouterOS did not switch the rules on: $(ros_why)"; return 1; }
	old="$(awk -v f="$LF_RUN/lists.want" 'BEGIN { while ((getline l < f) > 0) w[l] = 1 } !($0 in w)' "$LF_RUN/lists.last")"
	[ -z "$old" ] || ros clear $old
	cp "$LF_RUN/lists.want" "$LF_RUN/lists.last"
	echo "$ZONES_ON" > "$LF_RUN/zones.applied"
	return 0
}

ROS_ON_AT=""
ros_on() {
	cs_now ROS_ON_AT
	ros on "$ROS_ON" $(fw_families)
}

# connections that went past the firewall before the rules were there (or while they were off)
# come back through it: they end, and the game's next packet starts them again
ros_unfast() {
	local z f="$LF_RUN/ros.fast" s
	fw_ct
	grep -F '[FASTTRACK]' "$LF_CONNTRACK" 2>/dev/null > "$f"
	if [ -s "$f" ]; then
		for z in $ZONES_ON; do
			zone_load "$z"
			s="$(LF_CONNTRACK="$f"; fw_ct() { :; }; ct_sent "$z" | awk '{ print $1 }')"
			[ -z "$s" ] || ros kick $s > /dev/null
		done
	fi
	rm -f "$f"
	return 0
}

fw_post_apply() {
	rm -f "$LF_RUN/ros.ct.at"
	ros_unfast
	return 0
}

# "stop", "restart" and a router shutting down: the rules lead nowhere from now on, and stay for
# the next start (they are written to the flash). Switched off in the settings, or taken out
# for good ("uninstall"): away with them and the lists
fw_remove() {
	case "$1" in
		stop|restart|shutdown) ros off;;
		*) ros remove $(cat "$LF_RUN/lists.last" "$LF_RUN/lists.want" 2>/dev/null | sort -u); rm -f "$LF_RUN/lists.last";;
	esac
	rm -f "$LF_RUN/ros.sum4" "$LF_RUN/ros.sum6" "$LF_RUN/sets.last" "$LF_RUN/zones.applied" "$LF_RUN/sets.wait"
	return 0
}

# once per learning pass: is RouterOS there? IPv6 come or gone since the last apply?
fw_check() {
	local was=0 is=0
	if ! ros ping > /dev/null; then
		[ -f "$LF_RUN/ros.down" ] || { : > "$LF_RUN/ros.down"; log err "RouterOS can't be asked: $(ros_why) - the rules go on for up to five minutes"; }
		return 0
	fi
	[ ! -f "$LF_RUN/ros.down" ] || { rm -f "$LF_RUN/ros.down"; log notice "RouterOS answers again"; ros_on; }
	rm -f "$LF_RUN/ros.net.at"; ros_net
	[ -f "$LF_RUN/ros.sum6" ] && was=1
	FW_V6=""; fw_v6 && is=1
	if [ "$was" != "$is" ]; then
		log notice "IPv6 $([ "$is" = 1 ] && echo 'has a way out now' || echo 'has no way out any more') - updating the rules"
		do_apply
	fi
	rm -f "$LF_RUN/ros.ct.at"
	ros_unfast
	return 0
}

# every 2 s in the learning loop: what is new in the zones, all in one question - and the word
# that the rules go on working
fw_tick() {
	local t
	cs_now t
	[ -n "$ROS_ON_AT" ] && [ "$t" -ge "$ROS_ON_AT" ] && [ $((t - ROS_ON_AT)) -lt $((ROS_ON_EVERY * 100)) ] || ros_on
	ROS_NEW=""
	[ -z "$ZONES_ON" ] || ROS_NEW="$(ros members $(for t in $ZONES_ON; do ros_lists "$t-nw"; done))" || ROS_NEW="?"
	ROS_NEW="$ROS_NEW
"
}

# has the zone talked to a server it doesn't know since the last learning pass?
fw_new_traffic() {
	case "$ROS_NEW" in *" lf-$1-nw
"*) return 0;; esac
	return 1
}
# a learning pass took the zone's servers in: start the quick check afresh
fw_new_reset() { ros clear $(ros_lists "$1-nw"); return 0; }

# <zone>.servers -> the lists of those inside and outside
fw_zone_servers() {
	fw_v6
	awk -v z="$1" -v v6="$FW_V6" '$2 == "in" || $2 == "out" { s = $2 (index($1, ":") ? 6 : 4); l[s] = l[s] $1 "\n" }
		END { for (f = 4; f <= (v6 ? 6 : 4); f += 2) printf "= %d lf-%s-in\n%s= %d lf-%s-out\n%s", f, z, l["in" f], f, z, l["out" f] }' "$LF_RUN/$1.servers"
}

# the current addresses of its MAC devices (each type on its own ports: in <zone>.mip.<tag>)
fw_zone_mip() {
	local z="$1" g a l4 l6
	OUT=""
	fw_v6
	for g in "" $Z_GROUPS; do
		G_TAG=""; [ -n "$g" ] && group_tag "$g"
		l4=""; l6=""
		while read -r a; do
			case "$a" in '') ;; *:*) l6="$l6 $a";; *) l4="$l4 $a";; esac
		done 2>/dev/null < "$LF_RUN/$z.mip${G_TAG:+.$G_TAG}"
		ros_fill 4 "$z-${G_TAG}mip" "$l4"
		[ "$FW_V6" = 0 ] || ros_fill 6 "$z-${G_TAG}mip" "$l6"
	done
	o_flush
}

# (a zone that was just made or switched on is in the saved settings a moment before "reload"
# makes its rules: its lists harm nobody. When no reload comes within a minute, fw_complete
# has the rules built)
fw_load_sets() {
	local z a
	[ -s "$1" ] || return 1
	ros lists < "$1" > /dev/null || { log err "RouterOS did not take the lists: $(ros_why)"; return 1; }
	a=" $(cat "$LF_RUN/zones.applied" 2>/dev/null) "
	for z in $ZONES_ON; do
		case "$a" in *" $z "*) ;; *) [ -s "$LF_RUN/sets.wait" ] || now > "$LF_RUN/sets.wait"; return 0;; esac
	done
	rm -f "$LF_RUN/sets.wait"
}

# addresses in a zone's lists, once each
ros_members() { ros members $(ros_lists "$@") | awk '!s[$1]++ { print $1 }' | lfawk public; }
fw_seen() { ros_members "$1-seen"; }
fw_own() { ros_members "$1-own"; }

# "active now": "<address> <seconds since the device last sent> <packets>". The servers are the
# ones in the list "now"; how long ago comes from their packet count - it is kept from one look
# to the next (a server that is blocked has no connection: there the list's word has to do)
fw_now() {
	local z="$1" ls="$LF_RUN/$1.now.$$" pk="$LF_RUN/$1.ctp.$$" st="$LF_RUN/$1.rosnow" t
	NOW_LIST=1   # (the packet counts are from the connection list - see active_rates)
	ros members $(ros_lists "$z-now") > "$ls"
	if [ -s "$ls" ]; then
		fw_ct
		cs_now t
		ct_sent "$z" > "$pk"
		[ -f "$st" ] || : > "$st"
		awk -v t="$t" -v w="$LF_NOW_TIMEOUT" -v pk="$pk" -v st="$st" -v new="$st.$$" '
			BEGIN {
				while ((getline l < pk) > 0) { split(l, a, " "); p[a[1]] = a[2] }
				while ((getline l < st) > 0) { split(l, a, " "); was[a[1]] = a[2]; at[a[1]] = a[3] }
				printf "" > new
			}
			!s[$1]++ {
				if (($1 in p) && p[$1] >= 0) {
					last = (($1 in was) && was[$1] == p[$1] && at[$1] <= t) ? at[$1] : t
					print $1, p[$1], last > new
					age = int((t - last) / 100 + 0.5)
					if (age <= w) printf "%s %d %.0f\n", $1, age, p[$1]
				} else {
					age = ($2 < 0 || $2 > w) ? 0 : w - $2
					printf "%s %d -1\n", $1, age
				}
			}' "$ls"
		mv "$st.$$" "$st" 2>/dev/null
	fi
	rm -f "$ls" "$pk"
	return 0
}

fw_open_left() { ros members $(ros_lists "$1-op") | awk '$2 > m { m = $2 } END { print m + 0 }'; }

fw_override() {
	local z="$1" f
	OUT=""
	for f in $(fw_families); do
		ros_fill "$f" "$z-fa" "$(addr_list "$f" $Z_ALLOW)"
		ros_fill "$f" "$z-fb" "$(addr_list "$f" $Z_BLOCK)"
		o_flush
	done > "$LF_RUN/override.ros"
	ros lists < "$LF_RUN/override.ros" > /dev/null || { log err "RouterOS did not take the lists: $(ros_why)"; return 1; }
	rm -f "$LF_RUN/override.ros"
}

# "LobbyFence <zone>: checked|blocked|opened<tab><packets>" -> "z_<zone>_match|hit|opened <packets>"
counters_load() {
	COUNTERS="$([ ! -s "$LF_RUN/ros.sum4" ] || ros counters $(fw_families) | awk -F'\t' '
		BEGIN { n["checked"] = "match"; n["blocked"] = "hit"; n["opened"] = "opened" }
		split($1, a, /: | /) == 3 && a[1] == "LobbyFence" && (a[3] in n) { c["z_" a[2] "_" n[a[3]]] += $2 }
		END { for (k in c) printf "%s %.0f\n", k, c[k] }')"
}

fw_diag() {
	fw_v6
	echo "RouterOS: $(ros get /system/resource version,board-name,architecture-name,uptime,cpu-load,free-memory | awk -F'\t' '{ printf "%s on %s (%s), up for %s, %s%% busy, %.0f MB memory free", $1, $2, $3, $4, $5, $6 / 1048576 }')"
	echo "IPv6: $([ "$FW_V6" = 1 ] && echo filtered || echo 'not in use')"
	echo "the way into the rules: $(ros_check 4 && echo "in place, on for $(ros members 4:lf-on | awk 'NR == 1 { print $2; f = 1 } END { if (!f) print 0 }') s more" || echo "$ROS_MISSING")"
	echo "lag simulator: not on RouterOS"
}

fw_status_json() {
	printf '"platform":"mikrotik","lag_supported":false,"offload":false,"ipv6":"%s","conntrack":true,"tc":false,"pkg":"",' "$(fw_v6 && echo on || echo none)"
}

# for the debug report: the short state first, then how many addresses each list holds and the rules
fw_debug() {
	local f p
	fw_diag
	for f in $(fw_families); do
		p="$([ "$f" = 6 ] && echo /ipv6 || echo /ip)/firewall"
		echo
		echo "address lists (IPv$f, how many addresses each holds):"
		ros get "$p/address-list" list | awk '/^lf-/ { n[$0]++ } END { for (k in n) printf "  %s: %d\n", k, n[k] }' | sort | head -n 80
		echo
		echo "filter rules (IPv$f): LobbyFence's, and those in \"forward\" (packets, chain, action, ...):"
		ros get "$p/filter" packets,chain,action,jump-target,protocol,src-port,dst-port,port,src-address-list,dst-address-list,src-mac-address,connection-state,address-list,address-list-timeout,limit,in-interface-list,connection-nat-state,disabled,comment | \
			awk -F'\t' 'BEGIN { split("packets chain action to proto sport dport port src dst mac state list for limit in nat disabled comment", n, " ") }
				$2 ~ /^lf[ab]-/ || $2 == "forward" { o = sprintf("%9s %s %s", $1, $2, $3); for (i = 4; i <= NF; i++) if ($i != "" && !(i == 18 && $i == "false")) o = o " " n[i] "=" $i; print "  " o }' | head -n 220
	done
	return 0
}
