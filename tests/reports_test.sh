#!/bin/sh
# Automatic reports (lobbyfence reports): what goes - with the personal data
# taken out - and when: after a crash or an error (at most one every 6 hours,
# the same problem once), once a week, never when switched off, and after a
# failed send only once the wait is over. Against fake_form.py standing in for
# the reports' Google Form; the router script runs on the given BusyBox with a
# stand-in firewall backend.
#   usage: reports_test.sh <workdir> <busybox>
W="$1"; BB="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
PORT=8097
EXTRA=
rm -rf "$W"; mkdir -p "$W/share" "$W/run" "$W/data" "$W/bin" "$W/bb"
for a in $("$BB" --list); do ln -s "$BB" "$W/bb/$a"; done
rm -f "$W/bb/logger" "$W/bb/logread"
ln -s "$(command -v curl)" "$W/bin/curl"
printf '#!/bin/sh\nwhile [ $# -gt 0 ]; do case "$1" in -t|-p) shift 2;; --) shift; break;; *) break;; esac; done\necho "LOG: $*" >> %s/run.log\n' "$W" > "$W/bin/logger"
chmod +x "$W/bin/logger"
cp "$REPO/files/usr/share/lobbyfence/lobbyfence.awk" "$REPO/files/usr/share/lobbyfence/servers.txt" \
	"$REPO/files/usr/share/lobbyfence/share-games.txt" "$REPO/files/usr/share/lobbyfence/server-networks.txt" \
	"$REPO/freshtomato/functions.sh" "$REPO/freshtomato/conf.awk" "$W/share/"
cat > "$W/share/fw-stub.sh" <<EOF
LF_ZONE_MAXLEN=16
FW_SETS="$W/run/sets.txt"
fw_exists() { return 0; }
fw_build() { :; }; fw_commit() { :; }; fw_post_apply() { :; }; fw_remove() { :; }; fw_check() { :; }
fw_zone_servers() { :; }; fw_zone_mip() { :; }; fw_load_sets() { :; }; fw_override() { :; }
fw_seen() { :; }
fw_now() { :; }; fw_open_left() { echo 0; }; counters_load() { COUNTERS=""; }
fw_status_json() { printf '"platform":"stub",'; }
fw_debug() {
	echo "traffic control:"; echo "qdisc noqueue 0: dev lo root refcnt 2"; echo "qdisc mq 0: dev eth1 root"; echo "qdisc cake 8001: dev eth0 root bandwidth 80Mbit"
	echo "table inet lobbyfence {"; echo "  ip saddr 192.168.1.100 ether saddr 30:c5:99:aa:bb:01 ip daddr != 192.168.0.0/16 counter"; echo "  ip6 saddr fe80::/10 accept"
	# (long, from a program that complains when its reader stops early - as OpenWrt's "head" did)
	( trap '' PIPE; awk 'BEGIN { for (i = 1; i <= 5000; i++) print "  rule " i " of jamie_s_ps5" }' | head -n 5000 )
	echo "}"
}
EOF
# (Asus's firmware version looks like an address)
cat > "$W/bin/nvram" <<'EOF'
#!/bin/sh
case "$2" in firmver) echo 3.0.0.4;; buildno) echo 388.11;; esac
EOF
chmod +x "$W/bin/nvram"
echo "90000.00 1.00" > "$W/uptime"
# everything a real router could hold that says who or where someone is
cat > "$W/lobbyfence.conf" <<EOF
config globals 'globals'
	option enabled '1'
	option interval '20'
	option geo_url 'https://pro.ip-api.com/batch?key=SECRETKEY123'
	option data_dir '$W/data'
	option home '40.71234,-74.00567'
	option home_label 'Springfield Gardens, Queens'

config zone 'jamie_s_ps5'
	option enabled '1'
	option label 'Jamie Doe PS5'
	option mode 'enforce'
	option game 'cod'
	option platform 'ps'
	list device '30:c5:99:aa:bb:01'
	list device '192.168.1.100'
	list device '2a02:8071:1234:5600::42'
	list device_type '30:c5:99:aa:bb:01=ps'
	list remote_port '3074'
	list circle '40.71234,-74.00567,500'
	list polygon '40.1,-74.1;40.2,-74.2;40.3,-74.0'
	list country 'US'
	list allow_ip '45.10.20.30'
	list block_ip '80.20.30.40'

config zone 'fortnite'
	option enabled '1'
	option label 'Fortnite'
	option game 'fortnite'
	list device '192.168.1.101'
	list remote_port '9000-9199'
EOF
printf '1796500000 30:c5:99:aa:bb:01 192.168.1.100 Jamies-iPhone 01:30:c5:99:aa:bb:01\n1796500000 30:c5:99:aa:bb:02 192.168.1.101 * *\n' > "$W/leases"
echo "Doe-Home-Router" > "$W/hostname"
T0="$(date +%s)"
cat > "$W/run/log" <<EOF
2026-12-06 03:26:49 info: zone jamie_s_ps5: learned 35 new server address(es)
2026-12-06 03:26:50 info: zone jamie_s_ps5: allow 45.10.20.30 2a01:4f8:1c1c:a1b2::1
2026-12-06 03:26:51 warning: zone jamie_s_ps5: ignoring invalid address '30:c5:99:aa:bb:01x'
2026-12-06 03:26:52 notice: device Jamies-iPhone (30:c5:99:aa:bb:01, 192.168.1.100) on Doe-Home-Router
EOF
printf 'awk: cmd. line:1: Call to undefined function near 192.168.1.100\n  ^ during: classifying zone jamie_s_ps5 (2026-12-06 03:30:01)\n' > "$W/run/daemon.err"
echo "$T0 nft rejected z_jamie_s_ps5_in4: element 45.10.20.30 near 40.71234,-74.00567" > "$W/run/last_error"
crash() { # time
	printf '=== crash %s %s\nwhat: the learning loop stopped (test)\nlast step: classifying zone jamie_s_ps5\nlog (last 15 lines):\n  zone jamie_s_ps5: learned 2 new server address(es) from 45.10.20.30 for Jamies-iPhone\n' "$1" "$(date '+%F %T')" >> "$W/data/crash.log"
}
crash $((T0 - 100))
FAIL=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAIL=1; }
lf() { env -i PATH="$W/bin:$W/bb" LF_SHARE="$W/share" LF_FW=stub LF_FUNCTIONS="$W/share/functions.sh" LF_CONF_FILE="$W/lobbyfence.conf" \
	LF_RUN="$W/run" LF_DATA_DEFAULT="$W/data" LF_LEASES="$W/leases" LF_HOSTNAME_FILE="$W/hostname" \
	LF_DEBUG_EXTRA="$EXTRA" LF_PROC_UPTIME="$W/uptime" LF_REPORT_URL="http://127.0.0.1:$PORT/forms/d/e/r/formResponse" "$BB" sh "$REPO/files/usr/sbin/lobbyfence" "$@"; }
posts() { [ -f "$W/form.log" ] && wc -l < "$W/form.log" | tr -d ' ' || echo 0; }
# the learning loop for a moment: until the form got answer number $1 (or a few seconds)
run_loop() {
	# (the loop starts at most one try every 10 minutes: each step here stands for later)
	[ "${KEEP_TRIED:-}" = 1 ] || rm -f "$W/run/report.tried"
	lf daemon >/dev/null 2>&1 & D=$!
	n=0; while [ "$(posts)" -lt "$1" ] && [ $n -lt "${2:-16}" ]; do sleep 0.5; n=$((n + 1)); done
	sleep 1
	# (stopped the way the service stops it: TERM to the loop itself)
	kill "$(cat "$W/run/daemon.pid" 2>/dev/null)" 2>/dev/null
	n=0; while [ -f "$W/run/daemon.alive" ] && [ $n -lt 100 ]; do sleep 0.2; n=$((n + 1)); done
	wait $D 2>/dev/null
	n=0; while [ -d "$W/run/report.lock" ] && [ $n -lt 20 ]; do sleep 0.5; n=$((n + 1)); done
}
python3 "$HERE/fake_form.py" $PORT "$W/form.log" entry.1529171049 "lobbyfence-report 1" "LobbyFence received the report." & FORM=$!
trap 'kill $FORM 2>/dev/null' EXIT INT TERM
sleep 0.5

# what is personal must not be in a report - checked in what is shown and in what is sent
leaks() { # file -> the personal data found in it (nothing when clean)
	python3 - "$1" <<'PY'
import re, sys
t = open(sys.argv[1], encoding="utf-8", errors="replace").read()
low = t.lower()
bad = [w for w in ["jamie", "doe-home", "springfield", "queens", "iphone", "secretkey123", "pro.ip-api.com",
                   "40.71234", "74.00567", "40.1,", "30:c5:99", "192.168.1.100", "192.168.1.101", "45.10.20.30",
                   "80.20.30.40", "2a02:8071", "2a01:4f8", "home-router", "doe ps5"] if w in low]
ok4 = {"0.0.0.0", "127.0.0.1", "255.255.255.255"}
for m in re.finditer(r"(?<![\d.])(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})(/\d+)?(?![\d.])", t):
    a, pre = m.group(1), m.group(2)
    o = [int(x) for x in a.split(".")]
    private = o[0] == 10 or o[0] == 127 or (o[0] == 172 and 16 <= o[1] <= 31) or (o[0] == 192 and o[1] == 168)
    if a not in ok4 and not (private and pre and int(pre[1:]) < 32):
        bad.append(m.group(0))
for m in re.finditer(r"(?<![0-9a-fA-F:])[0-9a-fA-F]{2}([:-][0-9a-fA-F]{2}){5}(?![0-9a-fA-F])", t):
    bad.append(m.group(0))
print(" ".join(bad))
PY
}

# --- what a report holds
# (the learning loop's last step can name a zone)
echo "updating the firewall's server lists: sorting jamie_s_ps5's servers by the region" > "$W/run/phase"
out="$(lf reports preview 2>"$W/err.log")"; rc=$?
echo "$out" > "$W/preview.txt"
[ $rc = 0 ] && [ "$(echo "$out" | head -n 2 | tr '\n' '|')" = "lobbyfence-report 1|reason: preview|" ] \
	&& pass "preview: a report, starting with lobbyfence-report 1 and its reason" || fail "preview rc=$rc: $(head -n 3 "$W/preview.txt") / $(head -n 5 "$W/err.log")"
l="$(leaks "$W/preview.txt")"
[ -z "$l" ] && pass "no names, places, MACs, addresses or keys in it" || fail "personal data in the report: $l"
grep -q '^zone zone1: on, game cod, enforce, strict, udp, set up for ps' "$W/preview.txt" && grep -q '^zone fortnite: on, game fortnite' "$W/preview.txt" \
	&& pass "a zone named after its owner is zone1; one named after its game keeps its name" || fail "zone lines: $(grep '^zone ' "$W/preview.txt")"
grep -q 'devices: 3 (by MAC 1, IPv4 1, IPv6 1), types: ps 1' "$W/preview.txt" && grep -q 'region: 1 circle(s), 1 polygon(s), 1 countr(y/ies) - where: left out; always allow 1, always block 1' "$W/preview.txt" \
	&& pass "the zone's devices, region and lists: how many, not which" || fail "zone details: $(grep -E 'devices:|region:' "$W/preview.txt")"
grep -q '^home: set (where: left out)' "$W/preview.txt" && grep -q 'geolocation service: another one' "$W/preview.txt" \
	&& pass "home and a geolocation service of one's own: only that they are set" || fail "settings: $(grep -E '^home|geolocation' "$W/preview.txt")"
grep -q 'zone zone1: allow <ip1> <ip6-1>' "$W/preview.txt" && grep -q 'device <device> (<mac1>, <lan1>) on <router>' "$W/preview.txt" \
	&& grep -q 'element <ip1> near <coords>' "$W/preview.txt" \
	&& pass "in the logs: addresses numbered (the same one the same number), names replaced" || fail "log lines: $(grep -E 'allow|device|element' "$W/preview.txt")"
grep -q 'Call to undefined function near <lan1>' "$W/preview.txt" && grep -q '^=== crash ' "$W/preview.txt" && grep -q 'last step: classifying zone zone1' "$W/preview.txt" \
	&& pass "error output and crash records are in it" || fail "errors/crashes: $(grep -E 'undefined|=== crash|last step' "$W/preview.txt")"
grep -q 'ip daddr != 192.168.0.0/16' "$W/preview.txt" && grep -q 'ip6 saddr fe80::/10' "$W/preview.txt" \
	&& pass "a private network with its prefix stays (the firewall rules still read)" || fail "rules: $(grep -E 'daddr|ip6 saddr' "$W/preview.txt")"
[ "$(wc -c < "$W/preview.txt")" -le 40000 ] && grep -q '^==== End of report' "$W/preview.txt" \
	&& pass "whole and at most 40 KB ($(wc -c < "$W/preview.txt") bytes)" || fail "size $(wc -c < "$W/preview.txt"), end missing?"
grep -q "^last step: updating the firewall's server lists: sorting zone1's servers by the region" "$W/preview.txt" \
	&& pass "the learning loop's last step: without the zone's own name" || fail "last step: $(grep '^last step' "$W/preview.txt")"
grep -q '^  rule 200 of zone1' "$W/preview.txt" && ! grep -q '^  rule 300 ' "$W/preview.txt" && grep -q '^\.\.\. ([0-9]* more lines)' "$W/preview.txt" \
	&& ! grep -q -e 'I/O error' -e 'Broken pipe' "$W/preview.txt" && pass "a long firewall part: cut with a note, no program complaining about it" \
	|| fail "firewall part: $(grep -n -e 'rule 2[0-9][0-9] ' -e 'more lines' -e 'error' -e 'pipe' "$W/preview.txt" | tail -n 5)"
[ "$(grep -n -e '^==== Files' -e '^==== Processes' -e '^==== Firewall' -e '^==== End' "$W/preview.txt" | sed 's/.*==== //' | tr '\n' ' ')" = "Files Processes Firewall End of report " ] \
	&& pass "the firewall part comes last (a report too long loses its end)" || fail "order: $(grep '^====' "$W/preview.txt" | tr '\n' ' ')"
grep -q '^qdisc cake 8001: dev eth0' "$W/preview.txt" && ! grep -q -e '^qdisc noqueue' -e '^qdisc mq' "$W/preview.txt" && grep -q 'default queue: left out' "$W/preview.txt" \
	&& pass "network devices with the default queue take no room" || fail "qdiscs: $(grep qdisc "$W/preview.txt")"
grep -q '^nvram firmver: 3_0_0_4$' "$W/preview.txt" && grep -q '^nvram buildno: 388.11$' "$W/preview.txt" \
	&& pass "Asus's firmware version is not taken for an address" || fail "firmware version: $(grep '^nvram' "$W/preview.txt")"
# OpenWrt's listing: nft prints every set over several lines, all of them before the first rule
{
	sed -n '/^nft_short() {/,/^}/p' "$REPO/files/usr/share/lobbyfence/fw-nft.sh"
	echo 'nft_short 400 < "$1"; echo "--"; nft_short 10 < "$1"; echo "--"; echo "Error: No such file or directory" | nft_short 400'
} > "$W/nft_short.sh"
python3 - "$W/listing" <<'PY'
import sys
out = ["table inet lobbyfence {"]
for z in "123":
    for s in range(1, 18):
        out += [f"\tset z_{z}_s{s} {{", "\t\ttype ipv4_addr", "\t\tsize 65535", "\t\tflags dynamic,timeout", "\t}", ""]
for z in "123":
    for c in range(1, 7):
        out += [f"\tchain z_{z}_c{c} {{", "\t\tudp dport { 3074, 30000-45000 } return", "\t\tdrop", "\t}", ""]
out += ["\tchain forward {", "\t\ttype filter hook forward priority -5; policy accept;", "\t}", "}"]
open(sys.argv[1], "w").write("\n".join(out) + "\n")
PY
env PATH="$W/bb" "$BB" sh "$W/nft_short.sh" "$W/listing" > "$W/short.txt" 2>&1
python3 - "$W/short.txt" <<'PY' && pass "OpenWrt's firewall listing: every rule first, then each set on a line of its own" || fail "nft listing: $(head -c 400 "$W/short.txt")"
import sys
full, cut, err = open(sys.argv[1]).read().split("--\n")
l = full.splitlines()
first = next(i for i, x in enumerate(l) if x.startswith("\tset "))
assert l[:3] == ["table inet lobbyfence {", "\tchain z_1_c1 {", "\t\tudp dport { 3074, 30000-45000 } return"], l[:3]
assert sum(x.startswith("\tchain ") for x in l[:first]) == 19 and "\t\ttype filter hook forward priority -5; policy accept;" in l[:first]
assert len(l) - first == 51 and l[first] == "\tset z_1_s1: type ipv4_addr, size 65535, flags dynamic,timeout", l[first]
assert cut.splitlines()[-1] == f"... ({len(l) - 10} more lines)" and len(cut.splitlines()) == 11, cut
assert err == "Error: No such file or directory\n", err
PY
no_scratch() {
	for f in "$W/run"/report.*; do
		case "$f" in *.raw|*.names|*.generic|*.alias|*.sig|*.preview|*.body|*.txt) [ ! -f "$f" ] || return 1;; esac
	done
	return 0
}
grep -q 'jamie' "$W/lobbyfence.conf" && no_scratch \
	&& pass "nothing of it left behind on the router" || fail "temporary files left: $(ls "$W/run" | grep report)"

st="$(lf reports status)"
python3 -c "import json,sys,re; d=json.loads(sys.argv[1]); assert d['auto']==1 and re.match('^[0-9a-f]{8}$', d['id']) and d['last']==0, d" "$st" \
	&& pass "status: on unless switched off, with this router's random number ($st)" || fail "status: $st"
id="$(python3 -c "import json,sys; print(json.loads(sys.argv[1])['id'])" "$st")"
[ "$(lf reports status | python3 -c "import json,sys; print(json.load(sys.stdin)['id'])")" = "$id" ] && grep -q "\"reports\":1" "$W/run/status.json" 2>/dev/null || lf cycle >/dev/null 2>&1
grep -q '"reports":1' "$W/run/status.json" && pass "the status file says they are on (for the page's notice)" || fail "status.json: $(head -c 200 "$W/run/status.json")"

# --- sending one now
# Open a preview while the sender is gathering its last lines, before it
# removes names. Both reports must retain their own reason and name list.
cat > "$W/bin/preview" <<EOF
#!/bin/sh
LF_DEBUG_EXTRA= "$BB" sh "$REPO/files/usr/sbin/lobbyfence" reports preview > "$W/overlap.txt"
EOF
chmod +x "$W/bin/preview"
lf reports auto off >/dev/null
EXTRA="$W/bin/preview" lf reports now > "$W/now.out" 2>&1; rc=$?
lf reports auto on >/dev/null
no_scratch && grep -q '^reason: preview' "$W/overlap.txt" && [ -z "$(leaks "$W/overlap.txt")" ] \
	&& pass "preview during a send: a separate, clean preview" || fail "overlapping preview"
python3 - "$W/form.log" "$W/sent.txt" <<'PY' && pass "sent: one answer, in the report form's field" || fail "send now: rc=$rc $(cat "$W/now.out") $(cat "$W/form.log" 2>/dev/null | head -c 300)"
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1])]
assert len(rows) == 1, rows
r = rows[0]
assert r["path"].endswith("/formResponse") and r["fields"] == ["entry.1529171049"], r
assert r["text"].startswith("lobbyfence-report 1\nreason: manual\n"), r["text"][:80]
open(sys.argv[2], "w").write(r["text"])
PY
l="$(leaks "$W/sent.txt")"
[ $rc = 0 ] && [ -z "$l" ] && grep -q "router: $id " "$W/sent.txt" && pass "what was sent is just as clean, and carries the router's number" || fail "sent report: rc=$rc leaks: $l"
read -r t ok why fails pt < "$W/data/reports.last"
[ "$ok" = 1 ] && [ "$why" = manual ] && [ -f "$W/data/reports.seen" ] && grep -q 'report sent to LobbyFence (manual' "$W/run/log" \
	&& pass "remembered as sent ($(cat "$W/data/reports.last")), and logged" || fail "after send: $(cat "$W/data/reports.last") / $(tail -n 2 "$W/run/log")"

# --- the first time the loop looks: what went wrong before is not sent at once
rm -f "$W/data/reports.seen" "$W/data/reports.next" "$W/data/reports.last" "$W/run/report.checked"; : > "$W/form.log"
run_loop 1 6
nx="$(cat "$W/data/reports.next" 2>/dev/null)"; now="$(date +%s)"
[ "$(posts)" = 0 ] && [ -f "$W/data/reports.seen" ] && [ "$nx" -ge $((now + 86000)) ] && [ "$nx" -le $((now + 172800)) ] \
	&& pass "first look: earlier problems not sent at once, the first weekly report in 1-2 days" || fail "first look: posts $(posts), next '$nx' (now $now)"

# --- a crash: sent at once
crash "$(date +%s)"
run_loop 1
python3 -c "
import json,sys
r=[json.loads(l) for l in open('$W/form.log')]
assert len(r)==1 and r[0]['text'].split('\n')[1]=='reason: crash', [x['text'][:60] for x in r]" \
	&& pass "a new crash: a report goes at once (reason: crash)" || fail "crash: posts $(posts) $(head -c 200 "$W/form.log")"
read -r t ok why fails pt < "$W/data/reports.last"
[ "$why" = crash ] && [ "$pt" = "$t" ] && [ ! -f "$W/run/report.due" ] && pass "its time is kept for the 6-hour gap" || fail "reports.last: $(cat "$W/data/reports.last")"

# --- another crash an hour later: waits for the gap
sleep 1; crash "$(date +%s)"
run_loop 2 6
[ "$(posts)" = 1 ] && [ "$(cat "$W/run/report.due" 2>/dev/null)" = crash ] && pass "a second crash within 6 hours: waits (due: crash)" || fail "within the gap: posts $(posts), due '$(cat "$W/run/report.due" 2>/dev/null)'"
read -r t ok why fails pt < "$W/data/reports.last"
echo "$t $ok $why $fails $((pt - 21601))" > "$W/data/reports.last"
run_loop 2
[ "$(posts)" = 2 ] && [ ! -f "$W/run/report.due" ] && pass "once the 6 hours are over it goes" || fail "after the gap: posts $(posts)"

# --- a try that never got as far as sending: not started again on every pass
read -r t ok why fails pt < "$W/data/reports.last"; echo "$t $ok $why $fails $((pt - 21601))" > "$W/data/reports.last"
echo crash > "$W/run/report.due"; date +%s > "$W/run/report.tried"
KEEP_TRIED=1 run_loop 3 6
[ "$(posts)" = 2 ] && pass "at most one try every 10 minutes" || fail "tried again within 10 minutes: posts $(posts)"
rm -f "$W/run/report.due"

# --- an error in the loop's error output: a report; the same error again: none
read -r t ok why fails pt < "$W/data/reports.last"; echo "$t $ok $why $fails $((pt - 21601))" > "$W/data/reports.last"
sleep 1; echo "sh: /usr/share/lobbyfence/fw-nft.sh: line 12: syntax error at 192.168.1.100" >> "$W/run/daemon.err"
run_loop 3
[ "$(posts)" = 3 ] && tail -n 1 "$W/form.log" | grep -q 'reason: error' && pass "new error output: a report (reason: error)" || fail "error: posts $(posts)"
read -r t ok why fails pt < "$W/data/reports.last"; echo "$t $ok $why $fails $((pt - 21601))" > "$W/data/reports.last"
sleep 1; echo "sh: /usr/share/lobbyfence/fw-nft.sh: line 99: syntax error at 192.168.1.100" >> "$W/run/daemon.err"
run_loop 4 6
[ "$(posts)" = 3 ] && pass "the same error again (other numbers): not sent again" || fail "same error sent again: posts $(posts)"

# --- the weekly one
echo $(($(date +%s) - 5)) > "$W/data/reports.next"
echo "600.00 1.00" > "$W/uptime"
run_loop 4 6
[ "$(posts)" = 3 ] && pass "a weekly one due while the router just started waits until it is up for an hour" || fail "weekly right after the start: posts $(posts)"
echo "3700.00 1.00" > "$W/uptime"
run_loop 4
nx="$(cat "$W/data/reports.next")"; now="$(date +%s)"
[ "$(posts)" = 4 ] && tail -n 1 "$W/form.log" | grep -q 'reason: weekly' && [ "$nx" -ge $((now + 604800 - 10900)) ] && [ "$nx" -le $((now + 604800 + 10900)) ] \
	&& pass "weekly: sent when due, the next one a week later" || fail "weekly: posts $(posts), next $nx (now $now)"

# --- switched off: nothing goes, not even a crash
out="$(lf reports auto off)"
crash "$(date +%s)"; echo $(($(date +%s) - 5)) > "$W/data/reports.next"
read -r t ok why fails pt < "$W/data/reports.last"; echo "$t $ok $why $fails 0" > "$W/data/reports.last"
run_loop 5 6
[ "$out" = off ] && [ -f "$W/data/reports.off" ] && [ "$(posts)" = 4 ] && grep -q '"reports":0' "$W/run/status.json" \
	&& lf reports status | grep -q '"auto":0' && pass "switched off: nothing is sent (crash and weekly due)" || fail "off: '$out', posts $(posts)"
lf reports auto maybe >/dev/null 2>&1 && fail "reports accepted a bad argument" || pass "reports refuses bad arguments"

# An automatic worker can start after the switch was turned off, or the
# switch can be turned off while it is still collecting the report.
before="$(cat "$W/data/reports.last")"
lf reports _auto crash > "$W/queued.out" 2>&1
[ "$(posts)" = 4 ] && [ "$(cat "$W/data/reports.last")" = "$before" ] \
	&& pass "a queued worker respects auto off" || fail "queued worker sent after auto off"
lf reports auto on >/dev/null
EXTRA="touch $W/data/reports.off" lf reports _auto weekly > "$W/building.out" 2>&1
[ -f "$W/data/reports.off" ] && [ "$(posts)" = 4 ] && [ "$(cat "$W/data/reports.last")" = "$before" ] && no_scratch && [ ! -d "$W/run/report.lock" ] \
	&& pass "switched off during collection: no send, no retry, lock released" || fail "switched off during collection"

# --- a failed send: tried again only after the wait
[ "$(lf reports auto on)" = on ] && [ ! -f "$W/data/reports.off" ] || fail "switching on again"
touch "$W/form.log.down"
run_loop 5 8
read -r t ok why fails pt < "$W/data/reports.last"
[ "$ok" = 0 ] && [ "$fails" = 1 ] && grep -q 'could not send the report' "$W/run/log" && pass "the form not answering: counted as failed ($(cat "$W/data/reports.last"))" || fail "failure: $(cat "$W/data/reports.last")"
rm -f "$W/form.log.down"; : > "$W/form.log"
run_loop 1 6
[ "$(posts)" = 0 ] && pass "not tried again before the wait (2 hours) is over" || fail "retried at once: posts $(posts)"
echo "$((t - 7300)) $ok $why $fails $pt" > "$W/data/reports.last"
run_loop 1
read -r t ok why fails pt < "$W/data/reports.last"
[ "$(posts)" = 1 ] && [ "$ok" = 1 ] && [ "$fails" = 0 ] && pass "after the wait it goes, and the failures are forgotten" || fail "retry: posts $(posts), $(cat "$W/data/reports.last")"

# --- a stale lock (a send stopped half way) does not stop the reports for good
mkdir "$W/run/report.lock"; echo $(($(date +%s) - 4000)) > "$W/run/report.lock/at"
lf reports now >/dev/null 2>&1 && [ ! -d "$W/run/report.lock" ] && pass "a lock left by a stopped send is taken over after an hour" || fail "stale lock"
mkdir "$W/run/report.lock"; date +%s > "$W/run/report.lock/at"
lf reports now >/dev/null 2>&1 && fail "two sends at once" || pass "one send at a time"
rm -rf "$W/run/report.lock"

# --- the debug report says how the automatic reports stand
lf debug > "$W/debug.txt" 2>&1
grep -q '^automatic reports: on; last: ' "$W/debug.txt" && pass "the debug report shows them" || fail "debug: $(grep 'automatic reports' "$W/debug.txt")"

[ "$(grep -c 'stopped without a clean exit' "$W/run/crash.log" "$W/data/crash.log" 2>/dev/null | awk -F: '{ n += $NF } END { print n + 0 }')" = 0 ] \
	&& pass "the learning loops started here stopped cleanly (no crash records of their own)" || fail "crash records from the test's loops: $(grep -h 'what:' "$W/run/crash.log" 2>/dev/null | head -3)"

[ "$FAIL" = 0 ] && echo "ALL PASSED" || echo "SOME FAILED"
exit $FAIL
