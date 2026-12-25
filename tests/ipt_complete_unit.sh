#!/bin/sh
# Are LobbyFence's iptables rules all there - in both families? An Asus router
# once ended up with a complete IPv4 table and IPv6 rules without the zone, and
# nothing noticed. The real script (Merlin backend) against stand-ins for
# iptables / ip6tables that keep their tables in files, so a test can take a
# zone's chains away, make ip6tables lose them while loading, or not answer:
#   - each family's rules file holds the zone's chains, the temporary files
#     are the command's own
#   - a rules file that comes out without a zone is written again
#   - a learning pass puts back a zone's chains that went missing (IPv4 and
#     IPv6), and leaves the rules alone when iptables can't be asked
#   - IPv6 rules that are not all there after loading: IPv6 is left out (with
#     the reason in diag and the debug report), IPv4 goes on
#   - files and folders not writable by others, even with umask 0 (Asus)
#   - the debug report's time with its UTC offset (Asus calls local time "UTC")
#   usage: ipt_complete_unit.sh <workdir> [busybox]
W="$1"; BB="${2:-busybox}"
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
rm -rf "$W"; mkdir -p "$W/bin" "$W/bb" "$W/share" "$W/fw" "$W/data"; : > "$W/if_inet6"   # (the router has IPv6)
F=0; ok() { echo "PASS: $*"; }; no() { echo "FAIL: $*"; F=1; }

for a in $("$BB" --list); do ln -s "$(command -v "$BB" || echo "$BB")" "$W/bb/$a"; done
rm -f "$W/bb/logger"
for f in files/usr/share/lobbyfence/fw-ipt.sh files/usr/share/lobbyfence/fw-merlin.sh files/usr/share/lobbyfence/lobbyfence.awk \
	files/usr/share/lobbyfence/servers.txt files/usr/share/lobbyfence/server-networks.txt files/usr/share/lobbyfence/share-games.txt \
	freshtomato/functions.sh freshtomato/conf.awk; do
	ln -s "$REPO/$f" "$W/share/${f##*/}"
done

# iptables / ip6tables: the tables in $W/fw/<binary> as "<table> <-S line>";
# restore -n applies chain declarations (flushing them), -A / -I / -D / -X / -F.
# $W/fw/lossy6: ip6tables-restore drops whatever names the zone; fail6S: ip6tables -S fails
cat > "$W/bin/xt" <<'EOF'
#!/bin/sh
me="${0##*/}"; fam=4; case "$me" in ip6*) fam=6;; esac
bin="${me%-restore}"; st="$XT_DIR/$bin"; touch "$st"
builtin_of() { case "$1" in filter) echo "INPUT FORWARD OUTPUT";; mangle) echo "PREROUTING INPUT FORWARD OUTPUT POSTROUTING";; raw) echo "PREROUTING OUTPUT";; esac; }
if [ "$me" != "$bin" ]; then
	in="$XT_DIR/in.$$"; cat > "$in"
	[ "$fam" = 6 ] && [ -f "$XT_DIR/lossy6" ] && { grep -v 'LF_call_of_duty' "$in" > "$in.x"; mv "$in.x" "$in"; }
	awk -v st="$st" '
		BEGIN { while ((getline l < st) > 0) line[++n] = l; close(st) }
		function builtin(t, c) { return (t == "filter" && c ~ /^(INPUT|FORWARD|OUTPUT)$/) || (t == "mangle" && c ~ /^(PREROUTING|INPUT|FORWARD|OUTPUT|POSTROUTING)$/) || (t == "raw" && c ~ /^(PREROUTING|OUTPUT)$/) }
		function has(t, c,   i) { for (i = 1; i <= n; i++) if (line[i] == t " -N " c) return 1; return 0 }
		function drop(t, c, rules,   i, m, w) { m = 0; for (i = 1; i <= n; i++) { split(line[i], w, " ")
				if (w[1] == t && w[3] == c && (w[2] == "-A" || (!rules && w[2] == "-N"))) continue
				line[++m] = line[i] } n = m }
		/^\*/ { t = substr($1, 2); next }
		/^COMMIT/ { next }
		/^:/ { c = substr($1, 2); if (!builtin(t, c)) { if (!has(t, c)) line[++n] = t " -N " c; drop(t, c, 1) }; next }
		$1 == "-A" { line[++n] = t " " $0; next }
		$1 == "-I" { r = $0; sub(/^-I [^ ]+ [0-9]+ /, "", r); for (i = n; i >= 1; i--) line[i + 1] = line[i]; line[1] = t " -A " $2 " " r; n++; next }
		$1 == "-D" { r = t " -A" substr($0, 3); for (i = 1; i <= n; i++) if (line[i] == r) { for (j = i; j < n; j++) line[j] = line[j + 1]; n--; break }; next }
		$1 == "-X" { drop(t, $2, 0); next }
		$1 == "-F" { drop(t, $2, 1); next }
		END { for (i = 1; i <= n; i++) print line[i] > (st ".new") }' "$in" && { [ -f "$st.new" ] || : > "$st.new"; mv "$st.new" "$st"; }
	# lossy4 / lossy4once: iptables-restore takes the zone's rules, yet right after
	# the zone's chains are not there (what an Asus router's IPv4 did) - always / once
	if [ "$fam" = 4 ] && { [ -f "$XT_DIR/lossy4" ] || [ -f "$XT_DIR/lossy4once" ]; } && grep -q '^-A LF_call_of_duty_' "$in"; then
		rm -f "$XT_DIR/lossy4once"
		awk '!($1 == "filter" && $0 ~ /LF_call_of_duty_/)' "$st" > "$st.x" && mv "$st.x" "$st"
	fi
	rm -f "$in"; exit 0
fi
t=filter; chain=""; op=""
while [ $# -gt 0 ]; do
	case "$1" in
		-t) t="$2"; shift;;
		-S) op=S; case "$2" in ''|-*) ;; *) chain="$2"; shift;; esac;;
		-L) op=L; case "$2" in ''|-*) ;; *) chain="$2"; shift;; esac;;
		-C) op=C; chain="$2"; shift;;
		-h) echo "iptables v1.4.15 (stand-in)"; exit 0;;
	esac
	shift
done
case "$op" in
	S)
		[ "$fam" = 6 ] && [ -f "$XT_DIR/fail6S" ] && exit 1
		if [ -z "$chain" ]; then
			for b in $(builtin_of "$t"); do echo "-P $b ACCEPT"; done
			awk -v t="$t" '$1 == t && $2 == "-N" { $1 = ""; print substr($0, 2) }' "$st"
			awk -v t="$t" '$1 == t && $2 == "-A" { $1 = ""; print substr($0, 2) }' "$st"
		else
			case " $(builtin_of "$t") " in
				*" $chain "*) echo "-P $chain ACCEPT";;
				*) grep -qx "$t -N $chain" "$st" || exit 1; echo "-N $chain";;
			esac
			awk -v t="$t" -v c="$chain" '$1 == t && $2 == "-A" && $3 == c { $1 = ""; print substr($0, 2) }' "$st"
		fi;;
	L) [ -z "$chain" ] && exit 0; case " $(builtin_of "$t") " in *" $chain "*) exit 0;; esac; grep -qx "$t -N $chain" "$st";;
	C) grep -qx "$t -A $chain -j LF_FWD" "$st";;
esac
exit 0
EOF
chmod 755 "$W/bin/xt"
for n in iptables ip6tables iptables-restore ip6tables-restore; do ln -s xt "$W/bin/$n"; done
cat > "$W/bin/ipset" <<'EOF'
#!/bin/sh
case "$1" in
	restore|-exist) cat > /dev/null;;
	list) case "$2" in -n|-t) [ -n "$3" ] && exit 0;; '') ;; *) printf 'Name: %s\nType: hash:ip\nHeader: family inet\nMembers:\n' "$2";; esac;;
esac
exit 0
EOF
printf '#!/bin/sh\ncase "$1" in get) case "$2" in fc_disable) echo 1;; esac;; esac\nexit 0\n' > "$W/bin/nvram"
printf '#!/bin/sh\nexit 0\n' > "$W/bin/fc"; cp "$W/bin/fc" "$W/bin/modprobe"; cp "$W/bin/fc" "$W/bin/cru"
cat > "$W/bin/logger" <<EOF
#!/bin/sh
while [ \$# -gt 0 ]; do case "\$1" in -t|-p) shift 2;; --) shift; break;; *) break;; esac; done
echo "\$*" >> "$W/log"
EOF
chmod 755 "$W/bin"/*

cat > "$W/lobbyfence.conf" <<EOF
config globals 'globals'
	option enabled '1'
	option geo_url 'http://127.0.0.1:9/batch'
	option data_dir '$W/data'

config zone 'call_of_duty'
	option enabled '1'
	option mode 'enforce'
	option strict '1'
	list device 'c0:15:1b:aa:bb:01'
	option proto 'udp'
	list port '3074-3079'
	option platform 'ps'
	list circle '52.52,13.4,400'
EOF
: > "$W/ct"
# the main script the way the Merlin wrapper runs it - with Asus's umask 0
lf() {
	( umask 000; env -i PATH="$W/bin:$W/bb" HOME="$W" XT_DIR="$W/fw" LF_FW=merlin LF_SHARE="$W/share" LF_FUNCTIONS="$W/share/functions.sh" \
		LF_CONF_FILE="$W/lobbyfence.conf" LF_RUN="$W/run" LF_DATA_DEFAULT="$W/data" LF_LEASES="$W/leases" LF_CONNTRACK="$W/ct" \
		LF_IPV6=1 LF_IF_INET6="$W/if_inet6" LF_HOME="$W" LF_LAGD=/nonexistent TZ="${TZ_TEST:-UTC0}" "$BB" sh "$REPO/files/usr/sbin/lobbyfence" "$@" )
}
v6chains() { grep -c '^filter -N LF_call_of_duty_' "$W/fw/ip6tables" 2>/dev/null; }
v4chains() { grep -c '^filter -N LF_call_of_duty_' "$W/fw/iptables" 2>/dev/null; }

# --- an apply: both families complete, nobody's temporary files left
lf apply >/dev/null 2>"$W/err"
[ "$(v4chains)" = 6 ] && [ "$(v6chains)" = 6 ] && grep -q '^filter -A FORWARD -j LF_FWD$' "$W/fw/ip6tables" \
	&& ok "apply: the zone's chains in IPv4 and IPv6" || no "apply: v4 $(v4chains) v6 $(v6chains) $(cat "$W/err")"
ls "$W/run" | grep -q -E '^(zone\.rules|chains\.want|mangle\.rules|mchains\.want)' \
	&& no "temporary rule files left: $(ls "$W/run" | grep -E 'rules|want')" || ok "the rule writer's temporary files are its own and gone afterwards"

# --- files no one else can write, though the firmware's umask is 0
ww="$(find "$W/run" "$W/data" \( -type f -o -type d \) -perm -002 2>/dev/null | head -n 3)"
[ -z "$ww" ] && ok "umask 0 (Asus): nothing LobbyFence writes is writable by others" || no "world-writable: $ww"
lf stop >/dev/null 2>&1; rm -rf "$W/run"; mkdir -m 777 "$W/run"; : > "$W/run/old"; chmod 666 "$W/run/old"
lf apply >/dev/null 2>&1
[ -z "$(find "$W/run" -perm -002 2>/dev/null | head -n 1)" ] \
	&& ok "a RAM folder an older version left writable for everyone: no longer, nor its files" || no "still writable: $(ls -la "$W/run" | head -n 4)"

# --- a learning pass: a zone's chains gone from one family -> put back
: > "$W/log"
awk '!($1 == "filter" && $0 ~ /LF_call_of_duty_/)' "$W/fw/ip6tables" > "$W/t" && mv "$W/t" "$W/fw/ip6tables"
lf cycle >/dev/null 2>&1
[ "$(v6chains)" = 6 ] && grep -q "firewall rules incomplete (IPv6: zone call_of_duty), rebuilding them" "$W/log" \
	&& ok "learning pass: the IPv6 rules lost the zone (the Asus case) - noticed and put back" || no "v6 repair: $(v6chains) chains, log: $(cat "$W/log")"
: > "$W/log"
awk '!($1 == "filter" && $0 ~ /LF_call_of_duty_/)' "$W/fw/iptables" > "$W/t" && mv "$W/t" "$W/fw/iptables"
lf cycle >/dev/null 2>&1
[ "$(v4chains)" = 6 ] && grep -q "firewall rules incomplete (IPv4: zone call_of_duty), rebuilding them" "$W/log" \
	&& ok "learning pass: IPv4 hooked in but the zone missing - put back too" || no "v4 repair: $(v4chains) chains, log: $(cat "$W/log")"
: > "$W/log"
lf cycle >/dev/null 2>&1
grep -q -E "incomplete|missing|applied" "$W/log" && no "a pass with all rules there changed something: $(cat "$W/log")" || ok "all there: a pass leaves the rules alone"
# a zone saved but not applied yet (the page's Save & Apply is on its way):
# not taken for one whose chains went missing
cp "$W/lobbyfence.conf" "$W/conf.saved"
printf "\nconfig zone 'apex'\n\toption enabled '1'\n\tlist device '192.168.1.50'\n\tlist port '37000-40000'\n" >> "$W/lobbyfence.conf"
: > "$W/log"; lf cycle >/dev/null 2>&1
grep -q -E "incomplete|applied" "$W/log" && no "a zone not applied yet set off a rebuild: $(cat "$W/log")" || ok "a zone saved but not applied yet: no false alarm"
cp "$W/conf.saved" "$W/lobbyfence.conf"
# iptables can't be asked: never taken for "missing"
: > "$W/log"; awk '!($1 == "filter" && $0 ~ /LF_call_of_duty_/)' "$W/fw/ip6tables" > "$W/t" && mv "$W/t" "$W/fw/ip6tables"
: > "$W/fw/fail6S"
lf cycle >/dev/null 2>&1
rm -f "$W/fw/fail6S"
grep -q -E "incomplete|applied" "$W/log" && no "rebuilt on a failed listing: $(cat "$W/log")" || ok "ip6tables doesn't answer: nothing is rebuilt on a guess"
lf cycle >/dev/null 2>&1; [ "$(v6chains)" = 6 ] && ok "... and once it answers, the missing chains are put back" || no "after answer: $(v6chains)"

# --- ip6tables loses the zone while loading: IPv6 left out, IPv4 goes on
awk '!($1 == "filter" && $0 ~ /LF_call_of_duty_/)' "$W/fw/ip6tables" > "$W/t" && mv "$W/t" "$W/fw/ip6tables"
: > "$W/log"; : > "$W/fw/lossy6"
lf apply >/dev/null 2>&1; rc=$?
rm -f "$W/fw/lossy6"
[ "$rc" = 0 ] && [ "$(v4chains)" = 6 ] && [ -f "$W/run/v6.off" ] && ! grep -q 'LF_' "$W/fw/ip6tables" \
	&& grep -q "IPv6 rules incomplete - IPv6 traffic is not filtered: they were loaded, but the firewall lacks zone call_of_duty" "$W/log" \
	&& ok "IPv6 not all there after loading: IPv6 left out (said why), IPv4 filters on" || no "lossy v6: rc=$rc v4=$(v4chains) off=$([ -f "$W/run/v6.off" ] && echo y) v6: $(grep -c LF_ "$W/fw/ip6tables") log: $(cat "$W/log")"
d="$(lf diag 2>/dev/null)"; r="$(lf debug 2>/dev/null)"
echo "$d" | grep -q "IPv6: not filtered (its rules were not all there after loading - see the debug report)" \
	&& echo "$r" | grep -q "IPv6 rules that were not all there after loading:" && echo "$r" | grep -q "^incomplete .*lacks zone call_of_duty" \
	&& ok "diag and the debug report say so" || no "diag/debug: $(echo "$d" | grep IPv6:) / $(echo "$r" | grep -A1 'IPv6 rules that')"
: > "$W/log"; lf cycle >/dev/null 2>&1
grep -q -E "incomplete|applied" "$W/log" && no "IPv6 left out, yet the pass rebuilds: $(cat "$W/log")" || ok "IPv6 left out: no rebuild on every pass"
lf apply >/dev/null 2>&1
[ ! -f "$W/run/v6.off" ] && [ "$(v6chains)" = 6 ] && ok "the next apply tries IPv6 again" || no "retry: off=$([ -f "$W/run/v6.off" ] && echo y) v6=$(v6chains)"

# --- the rules file itself comes out without the zone (whatever emptied the
# zone's part - another command, the shell): written again
cat > "$W/once.sh" <<EOF
LF_RUN="$W/run"; LF_SHARE="$W/share"; LF_LAGD=/nonexistent; IPT=lf_ipt4
PATH="$W/bin:$W/bb"; XT_DIR="$W/fw"; export XT_DIR
have() { type "\$1" >/dev/null 2>&1; }
log() { echo "\$*" >> "$W/log2"; }
addr_list() { :; }
mac_list() { echo c0:15:1b:aa:bb:01; }
num_fix() { :; }
words_fix() { :; }
zone_nets() { echo 45.12.0.0/24; echo 45.13.128.0/17; }   # (a strict zone: the data centres inside the region)
. "\$LF_SHARE/fw-merlin.sh"
FW_V6=1
zl() { Z_ID=game; Z_PROTO=udp; Z_LPORT=""; Z_RPORT=3074; Z_PORT=""; Z_BURST=0; Z_STRICT=1; Z_MODE=enforce; Z_LAG=0; Z_LAG_DIR=both; Z_DEV=c0:15:1b:aa:bb:01; Z_ALLOW=""; Z_BLOCK=""; Z_GROUPS=""; }
zone_load() { zl; }
zone_group() { G_TAG=""; G_LPORT="\$Z_LPORT"; G_RPORT="\$Z_RPORT"; G_PORT="\$Z_PORT"; G_DEV4=""; G_DEV6=""; G_MACS=c0:15:1b:aa:bb:01; }
ZONES_ON=game; LAG_SUPPORTED=0
# the first IPv6 file comes out the way the Asus router's did: no zone in it
eval "\$(sed -n '/^ipt_rules_write() {/,/^}/p' "\$LF_SHARE/fw-ipt.sh" | sed '1s/^ipt_rules_write/real_ipt_rules_write/')"
first=1
ipt_rules_write() {
	if [ "\$1" = 6 ] && [ "\$first" = 1 ]; then first=0; printf '*filter\n:LF_FWD - [0:0]\nCOMMIT\n' > "\$FW_RULES.6"; return 0; fi
	real_ipt_rules_write "\$@"
}
ipt_rules; echo "rc=\$?" > "$W/once.rc"
EOF
: > "$W/log2"
"$BB" sh "$W/once.sh" 2>"$W/once.err"
grep -q '^:LF_game_o6 ' "$W/run/rules.6" && grep -q "the IPv6 rules came out without zone game - writing them again" "$W/log2" && grep -q rc=0 "$W/once.rc" \
	&& ok "a rules file that came out without the zone is written again (and it says so)" || no "rewrite: $(cat "$W/log2" "$W/once.rc" "$W/once.err" 2>/dev/null | head -n 5)"

# --- iptables-restore takes the IPv4 rules, yet right after the zone's chains are not
# there (an Asus router, switching a zone to Monitor): taken out and loaded again at once
lf apply >/dev/null 2>&1
: > "$W/log"; rm -f "$W/run/last_error" "$W/run/ipt.incomplete"; : > "$W/fw/lossy4once"
lf apply >/dev/null 2>"$W/err"; rc=$?
[ "$rc" = 0 ] && [ "$(v4chains)" = 6 ] && grep -q '^filter -A FORWARD -j LF_FWD$' "$W/fw/iptables" && [ ! -f "$W/run/apply.failed" ] \
	&& grep -q "the IPv4 rules were loaded, but the firewall lacks zone call_of_duty - taking them out and loading them again" "$W/log" \
	&& ! grep -q -e "lacks zone call_of_duty\$" -e "could not be put in place" "$W/log" && [ ! -s "$W/run/last_error" ] \
	&& ok "IPv4 rules loaded yet not all there: loaded again at once - the apply works, no error on record" \
	|| no "reload once: rc=$rc v4=$(v4chains) failed=$([ -f "$W/run/apply.failed" ] && echo y) log: $(cat "$W/log") err: $(cat "$W/err")"
r="$(lf debug 2>/dev/null)"
echo "$r" | grep -q "^rules files or loads that were not complete (newest last):" \
	&& echo "$r" | grep -q "IPv4, load 1 of 2: the firewall lacks zone call_of_duty$" \
	&& echo "$r" | grep -q "^  declared: LF_FWD LF_call_of_duty_po4 " \
	&& echo "$r" | grep -q "^  the firewall right after: [0-9]* chain(s) in its filter table, jumps to LF_FWD: 1, LobbyFence chains: LF_FWD$" \
	&& ok "...the debug report has what the file declared and what the firewall had right after" \
	|| no "debug note: $(echo "$r" | grep -A4 'not all there right after')"
: > "$W/log"; rm -f "$W/run/last_error"; : > "$W/fw/lossy4"
lf apply >/dev/null 2>&1; rc=$?
rm -f "$W/fw/lossy4"
[ "$rc" != 0 ] && [ "$(grep -c 'taking them out and loading them again' "$W/log")" = 1 ] \
	&& grep -q "the IPv4 rules were loaded, but the firewall lacks zone call_of_duty\$" "$W/log" && grep -q "could not be put in place" "$W/log" \
	&& ok "still not there after loading them again: the apply fails as before (one more load, not a loop)" \
	|| no "reload persistent: rc=$rc log: $(cat "$W/log")"
lf cycle >/dev/null 2>&1
[ "$(v4chains)" = 6 ] && grep -q '^filter -A FORWARD -j LF_FWD$' "$W/fw/iptables" && ok "...and the next learning pass puts them in" || no "after: $(v4chains)"

# --- a rules file whose zone part went missing while the firewall has the zone's chains:
# it still declares them (to empty them) and deletes them - caught, written again
mkdir -p "$W/fw2"
cat > "$W/xonce.sh" <<EOF
LF_RUN="$W/run"; LF_SHARE="$W/share"; LF_LAGD=/nonexistent; IPT=lf_ipt4
PATH="$W/bin:$W/bb"; XT_DIR="$W/fw2"; export XT_DIR
have() { type "\$1" >/dev/null 2>&1; }
log() { echo "\$*" >> "$W/log3"; }
addr_list() { :; }
mac_list() { echo c0:15:1b:aa:bb:01; }
num_fix() { :; }
words_fix() { :; }
zone_nets() { echo 45.12.0.0/24; echo 45.13.128.0/17; }   # (a strict zone: the data centres inside the region)
. "\$LF_SHARE/fw-merlin.sh"
FW_V6=1
zone_load() { Z_ID=game; Z_PROTO=udp; Z_LPORT=""; Z_RPORT=3074; Z_PORT=""; Z_BURST=0; Z_STRICT=1; Z_MODE=enforce; Z_LAG=0; Z_LAG_DIR=both; Z_DEV=c0:15:1b:aa:bb:01; Z_ALLOW=""; Z_BLOCK=""; Z_GROUPS=""; }
zone_group() { G_TAG=""; G_LPORT="\$Z_LPORT"; G_RPORT="\$Z_RPORT"; G_PORT="\$Z_PORT"; G_DEV4=""; G_DEV6=""; G_MACS=c0:15:1b:aa:bb:01; }
ZONES_ON=game; LAG_SUPPORTED=0
ipt_rules && ipt_load_all; echo "first=\$?" > "$W/xonce.rc"
eval "\$(sed -n '/^ipt_zone() {/,/^}/p' "\$LF_SHARE/fw-ipt.sh" | sed '1s/^ipt_zone/real_ipt_zone/')"
# (once: a file says so - the zones' part is made in a subshell)
rm -f "$W/lost.once"
ipt_zone() { if [ "\$2" = 4 ] && [ ! -f "$W/lost.once" ]; then : > "$W/lost.once"; return 0; fi; real_ipt_zone "\$@"; }
ipt_rules; echo "second=\$?" >> "$W/xonce.rc"
EOF
: > "$W/log3"
"$BB" sh "$W/xonce.sh" 2>"$W/xonce.err"
grep -q first=0 "$W/xonce.rc" && grep -q second=0 "$W/xonce.rc" && grep -q "the IPv4 rules came out without zone game - writing them again" "$W/log3" \
	&& grep -q '^:LF_game_o4 ' "$W/run/rules.4" && ! grep -q '^-X LF_game_' "$W/run/rules.4" \
	&& grep -q "IPv4 rules file, write 1 of 2: it came out without zone game$" "$W/run/ipt.incomplete" \
	&& grep -q "^  zones: game; their part: 0 bytes; open files: [0-9]* (limit [0-9a-z]*)$" "$W/run/ipt.incomplete" \
	&& grep -q "^  the shell and the tools said: nothing$" "$W/run/ipt.incomplete" \
	&& ok "a rules file that would delete the zone's chains is caught too, and written again (a note says how it came out)" \
	|| no "-X file: $(cat "$W/xonce.rc" "$W/log3" "$W/xonce.err" 2>/dev/null | head -n 6) / $(grep -c '^-X' "$W/run/rules.4") / $(tail -n 3 "$W/run/ipt.incomplete" 2>/dev/null)"

# --- the GT-AXE16000's case: its IPv6 rules file came out without the zone because
# the file the zone's part was written to was gone right after ("their part: no
# file"). Whatever removes files in the RAM folder while the part is made: the
# part is not in a file any more, so it can't be lost that way
cat > "$W/gone.sh" <<EOF
LF_RUN="$W/run"; LF_SHARE="$W/share"; LF_LAGD=/nonexistent; IPT=lf_ipt4
PATH="$W/bin:$W/bb"; XT_DIR="$W/fw3"; export XT_DIR
have() { type "\$1" >/dev/null 2>&1; }
log() { echo "\$*" >> "$W/log4"; }
addr_list() { :; }
mac_list() { echo c0:15:1b:aa:bb:01; }
num_fix() { :; }
words_fix() { :; }
zone_nets() { echo 45.12.0.0/24; echo 45.13.128.0/17; }   # (a strict zone: the data centres inside the region)
. "\$LF_SHARE/fw-merlin.sh"
FW_V6=1
zone_load() { Z_ID=game; Z_PROTO=udp; Z_LPORT=""; Z_RPORT=3074; Z_PORT=""; Z_BURST=0; Z_STRICT=1; Z_MODE=enforce; Z_LAG=0; Z_LAG_DIR=both; Z_DEV=c0:15:1b:aa:bb:01; Z_ALLOW=""; Z_BLOCK=""; Z_GROUPS=""; }
zone_group() { G_TAG=""; G_LPORT="\$Z_LPORT"; G_RPORT="\$Z_RPORT"; G_PORT="\$Z_PORT"; G_DEV4=""; G_DEV6=""; G_MACS=c0:15:1b:aa:bb:01; }
ZONES_ON=game; LAG_SUPPORTED=0
eval "\$(sed -n '/^ipt_zone() {/,/^}/p' "\$LF_SHARE/fw-ipt.sh" | sed '1s/^ipt_zone/real_ipt_zone/')"
# (while the zone's part is made, every file in the RAM folder but the rules and their error file goes)
ipt_zone() { real_ipt_zone "\$@"; for x in "$W/run"/*; do case "\$x" in */rules.[46]|*/rules.err.*) ;; *) [ -f "\$x" ] && rm -f "\$x";; esac; done; }
ipt_rules; echo "rc=\$?" > "$W/gone.rc"
EOF
mkdir -p "$W/fw3"; : > "$W/log4"; rm -f "$W/run/ipt.incomplete"
"$BB" sh "$W/gone.sh" 2>"$W/gone.err"
grep -q rc=0 "$W/gone.rc" && grep -q '^:LF_game_o4 ' "$W/run/rules.4" && grep -q '^:LF_game_o6 ' "$W/run/rules.6" \
	&& grep -q -- '^-A LF_game_o6 ' "$W/run/rules.6" && ! grep -q "came out without" "$W/log4" && [ ! -s "$W/gone.err" ] \
	&& ok "files taken out of the RAM folder while the rules are written: the zone's part is still in both files" \
	|| no "gone: $(cat "$W/gone.rc" "$W/log4" "$W/gone.err" 2>/dev/null | head -n 5) / $(grep -c LF_game "$W/run/rules.6" 2>/dev/null)"

# --- the debug report says how many files are open (a "can't create" trouble shows there)
lf debug 2>/dev/null | grep -q "^open files: this report [0-9][0-9]*, the learning loop [0-9?]* (limit [0-9a-z]*)$" \
	&& ok "debug report: files open in the report and in the learning loop" || no "open files: $(lf debug 2>/dev/null | grep '^open files')"

# --- the learning loop's error output says when it was written and when the loop started
echo "lobbyfence-main: line 1: can't open /tmp/lobbyfence/pending: no such file" > "$W/run/daemon.err"
echo "123 1796161650" > "$W/run/daemon.alive"
r="$(lf debug 2>/dev/null | grep -A2 '^==== Error output of the learning loop')"
echo "$r" | grep -q "^(last written [0-9-]* [0-9:]*; the learning loop running now started 2026-12-01 21:47:30)$" && echo "$r" | grep -q "can't open" \
	&& ok "debug report: the loop's error output with when it was written and when the loop started" || no "daemon.err section: $r"
lf debug clear >/dev/null 2>&1
[ -f "$W/run/daemon.err" ] && [ ! -s "$W/run/daemon.err" ] && ok "Clear empties the loop's old error output too (the file stays: the loop writes to it)" \
	|| no "after clear: $(ls -la "$W/run/daemon.err" 2>&1)"
rm -f "$W/run/daemon.err" "$W/run/daemon.alive"

# --- error output of the learning loop gets a line naming the step it came during
# (a "Segmentation fault" alone does not say which program it was)
mkdir -p "$W/run3"
cat > "$W/phase.sh" <<EOF
LF_RUN="$W/run3"; LF_IS_DAEMON=1
$(sed -n '/^lf_phase() {/,/^}/p; /^lf_err_step() {/,/^}/p' "$REPO/files/usr/sbin/lobbyfence")
: > "\$LF_RUN/daemon.err"; : > "\$LF_RUN/daemon.err.seen"
lf_phase "checking the firewall rules"
sleep 1
echo "Segmentation fault" >> "\$LF_RUN/daemon.err"
lf_phase "collecting the servers the games used"
lf_phase "locating new servers (geolocation service)"
EOF
"$BB" sh "$W/phase.sh" 2>/dev/null
[ "$(sed -n 1p "$W/run3/daemon.err")" = "Segmentation fault" ] \
	&& sed -n 2p "$W/run3/daemon.err" | grep -q "^  ^ during: checking the firewall rules ([0-9-]* [0-9:]*)$" \
	&& [ "$(wc -l < "$W/run3/daemon.err" | tr -d ' ')" = 2 ] \
	&& ok "the learning loop's error output says which step it came during (once)" || no "error step: $(cat "$W/run3/daemon.err")"

# --- a crash while the server lists are updated is pinned to the part it came
# in (a DD-WRT router's loop hit "Segmentation fault" in that step now and then):
# the real learning loop, with an "ip" that crashes when asked for the IPv6 neighbours
printf '#!/bin/sh\ncase "$*" in *neigh*) kill -SEGV $$;; esac\nexit 0\n' > "$W/bin/ip"
chmod 755 "$W/bin/ip"
rm -f "$W/run/daemon.err" "$W/run/daemon.alive" "$W/run/daemon.pid"
lf daemon >/dev/null 2>&1 &
i=0; while [ "$i" -lt 60 ] && ! grep -q "during: .*devices" "$W/run/daemon.err" 2>/dev/null; do sleep 1; i=$((i + 1)); done
kill "$(cat "$W/run/daemon.pid" 2>/dev/null)" 2>/dev/null; wait 2>/dev/null
# (since 1.5.0 the read is tried again; the note names it, the pin the zone's step)
grep -q "^neighbour table: Segmentation fault (try 1)$" "$W/run/daemon.err" 2>/dev/null \
	&& grep -q "^  ^ during: updating the firewall's server lists: finding call_of_duty's devices" "$W/run/daemon.err" \
	&& ok "a crash while the server lists are updated is named (reading the neighbour table) and pinned to the zone's step" \
	|| no "crash part: $(head -n 8 "$W/run/daemon.err" 2>&1 | tr '\n' '/')"
rm -f "$W/bin/ip" "$W/run/daemon.err" "$W/run/daemon.alive" "$W/run/daemon.pid"

# --- sorting a zone's servers by the region fails half-way (a crash, /tmp
# full): its last verdicts stay, nothing half-done is taken as a change, and it
# is done again next pass
mkdir -p "$W/run4/state"
{
	echo "LF_RUN=\"$W/run4\"; LF_STATE=\"$W/run4/state\"; LF_VERSION=x; Z_CIRCLES=\"1,2,3\""
	sed -n '/^now() {/p; /^is_uint() {/p; /^zone_relays() {/p; /^classify_zone() {/,/^}/p' "$REPO/files/usr/sbin/lobbyfence"
	echo 'lfawk() { sf=""; while [ $# -gt 0 ]; do case "$1" in statef=*) sf="${1#statef=}";; esac; shift; done'
	echo '	echo "1.2.3.4 in" > "$sf"; echo "1.2.3.4 50 8 DE 1 in"; return 139; }'
	echo 'echo "5.6.7.8 50 8 DE 1 out" > "$LF_RUN/z.servers"'
	echo 'classify_zone z; echo "rc=$?"'
} > "$W/cls.sh"
r="$("$BB" sh "$W/cls.sh" 2>&1)"
[ "$r" = "rc=1" ] && [ "$(cat "$W/run4/z.servers")" = "5.6.7.8 50 8 DE 1 out" ] && [ ! -e "$W/run4/z.state.tmp" ] \
	&& [ ! -e "$W/run4/z.servers.tmp" ] && [ -e "$W/run4/z.new" ] \
	&& ok "a failed sort by region: the last verdicts stay, no half state, done again next pass" \
	|| no "failed sort: $r / $(ls "$W/run4")"

# --- live-rate files of deleted zones go (a map still showing the zone asked just after its clean-up)
mkdir -p "$W/run5"; : > "$W/run5/live.a.prev"; : > "$W/run5/live.apex_legends.prev"
{
	echo "LF_RUN=\"$W/run5\"; ZONES=\"a b\""
	sed -n '/^sweep_live() {/,/^}/p' "$REPO/files/usr/sbin/lobbyfence"
	echo 'sweep_live'
} > "$W/sweep.sh"
"$BB" sh "$W/sweep.sh"
[ -e "$W/run5/live.a.prev" ] && [ ! -e "$W/run5/live.apex_legends.prev" ] \
	&& ok "a deleted zone's live-rate file is swept, a zone's own stays" || no "sweep: $(ls "$W/run5")"

# --- a deleted zone's files go - its lag simulator's too (the debug report listed
# lf-lagd logs of zones deleted long before)
mkdir -p "$W/run6/state" "$W/data6/zones"
for z in a old; do
	echo "1.2.3.4 1700000000" > "$W/run6/state/$z.ips"
	for f in "$z.servers" "lagd.$z.log" "lagd.$z.restarts" "lag.$z.err"; do echo x > "$W/run6/$f"; done
done
{
	echo "LF_RUN=\"$W/run6\"; LF_STATE=\"$W/run6/state\"; G_DATA=\"$W/data6\"; ZONES=\"a\""
	echo 'keep_servers() { :; }; log() { :; }; sweep_live() { :; }'
	sed -n '/^cleanup_zones() {/,/^}/p' "$REPO/files/usr/sbin/lobbyfence"
	echo 'cleanup_zones'
} > "$W/cleanup.sh"
"$BB" sh "$W/cleanup.sh"
[ -e "$W/run6/lagd.a.log" ] && [ -e "$W/run6/lag.a.err" ] && [ -e "$W/run6/a.servers" ] && [ -e "$W/run6/state/a.ips" ] \
	&& [ -z "$(ls "$W/run6" "$W/run6/state" | grep old)" ] \
	&& ok "a deleted zone's learned servers and lag simulator files go, a zone's own stay" || no "cleanup: $(ls "$W/run6" "$W/run6/state")"

# --- the debug report's time: the UTC offset, not the zone's name
r="$(TZ_TEST='UTC-1DST,M3.5.0/2,M10.5.0/3' lf debug 2>/dev/null | grep '^report made:')"
echo "$r" | grep -q -E '^report made: [0-9-]+ [0-9:]+ \+0[12]00 \([0-9-]+ [0-9:]+ UTC\)' \
	&& ok "report time with its offset and in UTC (Asus calls UTC+1 \"UTC\")" || no "report time: $r"

[ "$F" = 0 ] && echo "ALL FIREWALL COMPLETENESS TESTS PASSED"
exit "$F"
