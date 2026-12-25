#!/bin/sh
# Random zones, thousands of packets: does the firewall do with each one what the settings say?
# fw_model.py has a plain model of the settings, and sends the packets through a pretend router
# (LAN - router - WAN, each a network namespace) with the real program and the real firewall.
#   usage: fw_model_test.sh nft    <workdir> <busybox> <uci-prefix> <openwrt-checkout>
#          fw_model_test.sh tomato <workdir> <tomato-busybox> <full-busybox> <ipset>
#          fw_model_test.sh ddwrt  <workdir> <ddwrt-busybox> <its applet list> <full-busybox> <ipset> <lighttpd prefix>
#          fw_model_test.sh merlin <workdir> <merlin-busybox> <full-busybox> <ipset> <merlin-www-files-dir>
# SEEDS=1-30: which random zones. SIM=1: the packets are not sent, the rules are read and followed
# in Python (fw_rules.py) - with IPv6, which not every kernel for tests has; SIM=noset, SIM=noct:
# with an ip6tables that has no SET target, no connection-state match.
# Needs root and iproute2's ip.
K="$1"; shift; W="$1"
HERE="$(cd "$(dirname "$0")" && pwd)"
HOSTIP="$(command -v ip)"
case "$K" in
	nft) sh "$HERE/setup_env.sh" "$@" >/dev/null || exit 1;;
	tomato|ddwrt|merlin) sh "$HERE/${K}_env.sh" "$@" >/dev/null || exit 1;;
	*) echo "nft, tomato, ddwrt or merlin?"; exit 1;;
esac
. "$W/env.sh"
export $(sed -n 's/^export \([A-Z_0-9]*\)=.*/\1/p' "$W/env.sh")

unshare -n sleep 3000 & LAN=$!
unshare -n -m --propagation private sleep 3000 & RTR=$!
unshare -n sleep 3000 & WAN=$!
trap 'kill $LAN $RTR $WAN $GEO $(cat "$LF_RUN/daemon.pid" 2>/dev/null) 2>/dev/null' EXIT INT TERM
sleep 0.3
inr() { nsenter -t $RTR -n -m "$@"; }
[ "$K" = nft ] || inr mount --bind "$W/busybox-sh" "$(readlink -f /bin/sh)"
inr "$HOSTIP" link add rl type veth peer name veth0 netns $LAN
inr "$HOSTIP" link add rw type veth peer name veth1 netns $WAN
inr "$HOSTIP" link set lo up
inr "$HOSTIP" addr add 192.168.1.1/24 dev rl; inr "$HOSTIP" link set rl up
inr "$HOSTIP" addr add 10.99.0.1/24 dev rw; inr "$HOSTIP" link set rw up
nsenter -t $LAN -n "$HOSTIP" link set veth0 up; nsenter -t $WAN -n "$HOSTIP" link set veth1 up
inr "$HOSTIP" route add default via 10.99.0.2
inr python3 -c 'open("/proc/sys/net/ipv4/ip_forward", "w").write("1")'
nsenter -t $RTR -n -m python3 "$HERE/fake_geo.py" 8080 "$W/geo_calls.log" 100000 & GEO=$!
sleep 0.3
export LAN RTR WAN W HOSTIP
if [ "$K" = nft ]; then KIND=nft; else KIND=ipt; fi
python3 "$HERE/fw_model.py" $KIND "${SEEDS:-1-30}"
RC=$?
grep -E "rejected|refused|failed|error" "$W/run.log" 2>/dev/null | sort | uniq -c | head
exit $RC
