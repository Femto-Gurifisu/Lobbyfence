#!/bin/sh
# The lag simulator on OpenWrt (nft backend) when a kernel module it needs is
# missing - an OpenWrt 25.12 router without kmod-sched-ctinfo said "Failed to
# load TC action module" for upload lag. Checked: the download half is not left
# on by itself, the learning loop doesn't set it up again (and log it) on every
# pass, and once the module is installed the lag starts by itself, once.
# The real lag code, with stand-ins for tc and ip that keep their state in files.
#   usage: nft_lag_unit.sh <workdir> <busybox>
# SPDX-License-Identifier: GPL-3.0-or-later
W="$1"; BB="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
case "$W" in /*) ;; *) W="$PWD/$W";; esac
rm -rf "$W"; mkdir -p "$W/run" "$W/bin" "$W/tc" "$W/kmods"

# tc: filters and clsact hooks as lines in files; ctinfo only with its module's
# file there ("ctinfo.broken": refused even then, like a tc without it)
cat > "$W/bin/tc" <<'EOF'
#!/bin/sh
S="$FAKE_TC"; echo "$*" >> "$S/log"
case "$1 $2" in
qdisc\ show) [ -e "$S/clsact.$4" ] && echo "qdisc clsact ffff: parent ffff:fff1" || echo "qdisc noqueue 0: root refcnt 2"; exit 0;;
qdisc\ add) : > "$S/clsact.$4"; exit 0;;
qdisc\ del) rm -f "$S/clsact.$4"; exit 0;;
qdisc\ replace) exit 0;;
filter\ add)
	case " $* " in *" action ctinfo "*)
		if [ ! -e "$LF_KMODS/act_ctinfo.ko" ] || [ -e "$S/ctinfo.broken" ]; then
			echo "Error: Failed to load TC action module."; echo "We have an error talking to the kernel" >&2; exit 2
		fi;;
	esac
	echo "$4 $5 $7 $*" >> "$S/filters"; exit 0;;
filter\ show)
	if [ -n "$6" ]; then grep "^$4 $5 $7 " "$S/filters" 2>/dev/null; else grep "^$4 $5 " "$S/filters" 2>/dev/null; fi; exit 0;;
filter\ del)
	grep -v "^$4 $5 $7 " "$S/filters" > "$S/filters.n" 2>/dev/null; mv "$S/filters.n" "$S/filters"; exit 0;;
esac
echo "fake tc: $*" >&2; exit 1
EOF
cat > "$W/bin/ip" <<'EOF'
#!/bin/sh
a="$*"
case "$a" in *"route get "*) echo "${a##*get } dev br-lan src 192.168.1.1 uid 0";; esac
exit 0
EOF
chmod 755 "$W/bin/tc" "$W/bin/ip"

# one zone with the lag simulator on, its direction from a file
{
	echo "LF_RUN='$W/run'; LF_TABLE=lobbyfence; G_LAG_DEV=''; ZONES_ON=game"
	echo "log() { echo \"\$*\" >> '$W/log'; }"
	awk '/^have\(\) *\{/ { print }' "$REPO/files/usr/sbin/lobbyfence"
	cat <<EOF
zone_load() { Z_ID=game; Z_LAG=1; Z_LAG_DIR="\$(cat '$W/dir')"; Z_LAG_DELAY=80; Z_LAG_JITTER=10; Z_LAG_LOSS=0; }
. '$REPO/files/usr/share/lobbyfence/fw-nft.sh'
echo 192.168.1.100 > "\$LF_RUN/game.dev"
case "\$1" in
	apply) lag_zones; lag_apply;;
	check) lag_check;;
esac
exit 0
EOF
} > "$W/inside.sh"

FAIL=0
ok() { echo "PASS: $*"; }
no() { echo "FAIL: $*"; FAIL=1; }
lag() { # apply|check [tc]
	FAKE_TC="$W/tc" LF_TC="${2:-$W/bin/tc}" LF_IP="$W/bin/ip" LF_KMODS="$W/kmods" "$BB" sh "$W/inside.sh" "$1" 2>> "$W/stderr"
}
n_log() { grep -c "$1" "$W/log" 2>/dev/null; }
redirects() { cat "$W/tc/filters" 2>/dev/null | grep -c " pref 4915 .*mirred"; }

# --- upload lag without the ctinfo module
echo up > "$W/dir"
lag apply
[ "$(cat "$W/run/lag.game.err" 2>/dev/null)" = noctinfo ] && [ "$(redirects)" = 0 ] \
	&& grep -q "lag simulator not active (noctinfo): Error: Failed to load TC action module." "$W/log" \
	&& ok "upload lag without kmod-sched-ctinfo: not active (noctinfo), nothing redirected" \
	|| no "noctinfo: err=$(cat "$W/run/lag.game.err" 2>/dev/null) filters=$(cat "$W/tc/filters" 2>/dev/null) log=$(cat "$W/log")"
: > "$W/tc/log"
lag check; lag check; lag check
[ "$(n_log "went missing")" = 0 ] && [ "$(n_log "not active")" = 1 ] && ! grep -q "filter add" "$W/tc/log" \
	&& ok "and the learning loop leaves it be - not set up again (and logged) on every pass" \
	|| no "passes after noctinfo: $(cat "$W/log") / tc: $(cat "$W/tc/log")"

# --- both ways without it: the download half must not stay on by itself
echo both > "$W/dir"; : > "$W/log"
lag apply
[ "$(cat "$W/run/lag.game.err" 2>/dev/null)" = noctinfo ] && ! grep -q "br-lan egress 4915" "$W/tc/filters" 2>/dev/null \
	&& ok "both ways without it: not active, and no download redirect left on (the page says not active)" \
	|| no "both without ctinfo: $(cat "$W/tc/filters" 2>/dev/null)"

# --- the module gets installed: the next pass starts it, once
: > "$W/kmods/act_ctinfo.ko"; : > "$W/tc/log"
lag check
grep -q "act_ctinfo.ko is installed now - setting it up" "$W/log" && grep -q "zone game: lag simulator on (both: " "$W/log" \
	&& grep -q "br-lan egress 4915 " "$W/tc/filters" && grep -q "br-lan ingress 4915 " "$W/tc/filters" \
	&& grep -q "br-lan ingress 4914 .*match ip src 192.168.1.100/32 action ctinfo" "$W/tc/filters" \
	&& [ ! -e "$W/run/lag.game.err" ] && [ ! -e "$W/run/lag.wait" ] \
	&& ok "kmod-sched-ctinfo installed: the next pass starts the lag by itself, both ways" \
	|| no "after install: log=$(cat "$W/log") filters=$(cat "$W/tc/filters")"
: > "$W/tc/log"; lag check; lag check
! grep -q "filter add" "$W/tc/log" && [ "$(n_log "installed now")" = 1 ] \
	&& ok "and only once" || no "set up again: $(cat "$W/tc/log")"

# --- a network restart wipes the hooks: back once
rm -f "$W/tc/filters" "$W/tc/clsact.br-lan"
lag check
[ "$(redirects)" = 2 ] && [ "$(n_log "went missing")" = 1 ] && ok "hooks wiped by a network restart: put back" || no "restart: $(cat "$W/log")"
lag check
[ "$(n_log "went missing")" = 1 ] && ok "and not again on the next pass" || no "repairs every pass: $(cat "$W/log")"

# --- the module is there but tc still refuses it: no retry loop
: > "$W/tc/ctinfo.broken"; echo up > "$W/dir"; : > "$W/log"
lag apply
: > "$W/tc/log"; lag check; lag check
[ "$(cat "$W/run/lag.game.err" 2>/dev/null)" = noctinfo ] && [ ! -e "$W/run/lag.wait" ] && ! grep -q "filter add" "$W/tc/log" \
	&& [ "$(n_log "not active")" = 1 ] \
	&& ok "module there but refused anyway: said once, nothing to wait for, not tried every pass" \
	|| no "refused with the module there: wait=$(cat "$W/run/lag.wait" 2>/dev/null) log=$(cat "$W/log") tc=$(cat "$W/tc/log")"
rm -f "$W/tc/ctinfo.broken"

# --- download lag needs no ctinfo
rm -f "$W/kmods/act_ctinfo.ko"; echo down > "$W/dir"; : > "$W/log"
lag apply
grep -q "zone game: lag simulator on (down: " "$W/log" && [ ! -e "$W/run/lag.game.err" ] && ! grep -q "ctinfo" "$W/tc/filters" \
	&& ok "download lag works without kmod-sched-ctinfo" || no "down: $(cat "$W/log")"

# --- no tc at all: it starts once tc is installed
echo both > "$W/dir"; : > "$W/log"; : > "$W/kmods/act_ctinfo.ko"
lag apply "$W/bin/no-tc"
[ "$(cat "$W/run/lag.game.err" 2>/dev/null)" = notc ] && grep -qx tc "$W/run/lag.wait" 2>/dev/null \
	&& ok "no tc program: not active (notc), waiting for it" || no "notc: $(cat "$W/run/lag.game.err" 2>/dev/null) $(cat "$W/log")"
lag check "$W/bin/no-tc"
[ "$(n_log "installed now")" = 0 ] && ok "still none: nothing done" || no "notc retried without tc: $(cat "$W/log")"
lag check
grep -q "the tc program is installed now - setting it up" "$W/log" && grep -q "zone game: lag simulator on (both: " "$W/log" \
	&& ok "tc installed: the lag starts by itself" || no "after tc: $(cat "$W/log")"

# an odd delay both ways: half a millisecond each way (15 ms is 7.5 + 7.5, not 7 + 7)
odd="$("$BB" sh -c ". '$REPO/files/usr/share/lobbyfence/fw-nft.sh'; Z_LAG_DIR=both Z_LAG_DELAY=15 Z_LAG_JITTER=5 Z_LAG_LOSS=0; lag_netem_args; Z_LAG_DIR=down; lag_netem_args" 2>> "$W/stderr" | tr '\n' '|')"
[ "$odd" = "limit 10000 delay 7.5ms 2.5ms|limit 10000 delay 15ms 5ms|" ] && ok "an odd delay both ways: 7.5 ms each way" || no "odd: $odd"

[ -s "$W/stderr" ] && no "error output: $(head -n 5 "$W/stderr")"
[ "$FAIL" = 0 ] && echo "ALL NFT LAG TESTS PASSED" || exit 1
