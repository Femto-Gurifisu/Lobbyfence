#!/bin/sh
# LobbyFence's entry in FreshTomato's / Tomato64's menu (the firmware's own tomato.js), by the
# disk the firmware is on: laid over the file where the firmware is an image, put into the file
# itself on a plain disk - where an update of Tomato64 replaces the files one by one, which a
# copy laid over one of them must not stop.
#   usage: tomato_menu_unit.sh <new workdir> [the router's BusyBox]
#   (as root, it mounts things; the workdir must not be there yet - nothing is deleted)
[ -n "$LF_MENU_NS" ] || exec unshare -m env LF_MENU_NS=1 sh "$0" "$@"
W="$1"; BB="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../freshtomato/lobbyfence"
F=0; ok() { echo "PASS: $*"; }; no() { echo "FAIL: $*"; F=1; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1: wanted [$2], got [$3]"; fi; }

mkdir "$W" || { echo "FAIL: $W is there already, or can't be made"; exit 1; }
mkdir -p "$W/bin" "$W/run" "$W/home" "$W/home.off" "$W/www" "$W/small" "$W/new/www" "$W/modules/$(uname -r)"
touch "$W/home.off/.nomenu"
if [ -n "$BB" ]; then
	for a in $("$BB" --list); do [ "$a" = logger ] || ln -s "$BB" "$W/bin/$a"; done
	SH="$BB sh"; RPATH="$W/bin"
else
	SH=sh; RPATH="$W/bin:$PATH"
fi
printf '#!/bin/sh\nexit 0\n' > "$W/bin/logger"; chmod 755 "$W/bin/logger"
JS="$W/www/tomato.js"; HOME_DIR="$W/home"

# the two shapes the file comes in: as it is written (Tomato64), and minified, without a line
# end after the last line (FreshTomato)
plain() {
	cat <<'EOF'
var menu = [
['Status', 			'status', 0, [
	['Overview',			'overview.asp'],
	['Logs',			'log.asp']]],
null,
['About',			'about.asp'],
['Reboot...',			'javascript:reboot()'],
['Logout',			'javascript:logout()']
];
var re = /^\s*["']a\\b$/, about = 'about.asp';
EOF
}
mini() { printf '%s' 'var a=1,menu=[["Status","status",0,[["Overview","overview.asp"],["Logs","log.asp"]]],null,["About","about.asp"],["Logout","javascript:logout()"]],re=/^\s*a\\b$/;'; }
disk() { printf 'rootfs / rootfs rw 0 0\n/dev/root / %s %s,noatime 0 0\ndevtmpfs /dev devtmpfs rw 0 0\ntmpfs /run tmpfs rw 0 0\n' "$1" "${2:-rw}" > "$W/mounts"; }
lf() { env PATH="$RPATH" LF_HOME="$HOME_DIR" LF_RUN="$W/run" LF_TOMATO_JS="$JS" LF_MOUNTS="$W/mounts" LF_MODULES="$W/modules" LF_TOMATO_WWW="$W/www" LF_NVRAM=false $SH "$SCRIPT" "$@" 2>&1; }
over() { grep -c " $JS " /proc/mounts; }
entries() { grep -o '\["LobbyFence","ext/lobbyfence.asp"\],' "$JS" | wc -l | tr -d ' '; }
menu_of() { # the menu a browser makes of it
	node -e 'const vm=require("vm"),c={};vm.createContext(c);vm.runInContext(require("fs").readFileSync(process.argv[1],"utf8"),c);console.log(c.menu.map(m=>m?m[0]:"-").join(" ").replace("Reboot... ",""))' "$JS" 2>&1 | head -n 1
}
left() { ls "$W/www" | grep -v -x -e tomato.js -e about.asp; ls "$W/run" | grep tomato; }
says() { case "$3" in *"$2"*) ;; *) no "$1: says [$3]";; esac; }
# an update of Tomato64: its files unpacked over the ones there, with GNU tar as on the router
update() {
	"$1" | sed 's/logout()/logout(2)/' > "$W/new/www/tomato.js"
	tar -C "$W/new" -cf "$W/new.tar" ./www/tomato.js
	tar -xf "$W/new.tar" -C "$W" 2> "$W/tar.err"
}

# --- a plain disk: the entry goes into the file, nothing is laid over it
for s in plain mini; do
	for d in ext4 btrfs; do
		disk $d; $s > "$JS"; chmod 644 "$JS"; cp "$JS" "$W/orig"
		out="$(lf menu)"
		is "$d, $s file: added in front of About, nothing laid over" "1 0 Status - LobbyFence About Logout" "$(entries) $(over) $(menu_of)"
		says "$d, $s" "menu entry added" "$out"
		is "$d, $s file: rights as before, nothing left behind" "-rw-r--r-- " "$(ls -l "$JS" | cut -c1-10) $(left)"
		out="$(lf menu)"
		is "$d, $s file: not added twice" "1 menu entry is there" "$(entries) $out"
		update $s; is "$d, $s file: an update can replace the file" "0 0 1" "$? $(entries) $(grep -c 'logout(2)' "$JS")"
		lf menu >/dev/null
		is "$d, $s file: ...and the entry is in the new version's file after the next start" "1 0 1" "$(entries) $(over) $(grep -c 'logout(2)' "$JS")"
		$s > "$JS"; lf menu >/dev/null; lf menu-off
		is "$d, $s file: taken out again, the file says what the firmware's own does" "0 same " "$(entries) $([ "$(cat "$W/orig")" = "$(cat "$JS")" ] && echo same) $(left)"
	done
done
plain > "$JS"; cp "$JS" "$W/orig"; lf menu >/dev/null; lf menu-off
cmp -s "$W/orig" "$JS" && ok "taken out again: not a byte is different" || no "not the same file after menu-off"

# --- laid over by an older version of LobbyFence (that stops the update: the reason for all this)
disk ext4; plain > "$JS"; sed "s/\['About'/[\"LobbyFence\",\"ext\/lobbyfence.asp\"],&/" "$JS" > "$W/old.js"
mount --bind "$W/old.js" "$JS"; mount --bind "$W/old.js" "$JS"
update plain && no "test setup: a copy laid over the file did not stop the update" || ok "a copy laid over the file stops an update ($(head -n 1 "$W/tar.err"))"
lf menu >/dev/null
is "an older version's copy goes, the entry is in the file" "1 0" "$(entries) $(over)"
update plain; is "...and an update goes through" "0 1" "$? $(grep -c 'logout(2)' "$JS")"

# --- switched off (.nomenu)
lf menu >/dev/null; HOME_DIR="$W/home.off"; out="$(lf menu)"; HOME_DIR="$W/home"
is ".nomenu: taken out" "0" "$(entries)"
says ".nomenu" "switched off" "$out"

# --- no About entry to go by: nothing is changed
echo 'var menu = [["Status","status"]];' > "$JS"; cp "$JS" "$W/orig"; out="$(lf menu)"
cmp -s "$W/orig" "$JS" && [ "$(over)" = 0 ] && [ -z "$(left)" ] && ok "no About entry: the file stays as it is" || no "no About entry: $(cat "$JS")"
says "no About entry" "could not find the About entry" "$out"

# --- a full disk, and one that can't be written to: the file stays whole, nothing is laid over it
mount -t tmpfs -o size=64k tmpfs "$W/small"
JS="$W/small/tomato.js"
{ plain; i=0; while [ $i -lt 900 ]; do echo "// a line of the firmware's own number $i"; i=$((i + 1)); done; } > "$JS"; cp "$JS" "$W/orig"
out="$(lf menu)"
cmp -s "$W/orig" "$JS" && [ "$(over)" = 0 ] && [ "$(ls "$W/small")" = tomato.js ] && ok "a full disk: the file stays whole, no half written one is left" || no "full disk: $(ls -l "$W/small")"
says "full disk" "could not change" "$out"
plain > "$JS"; cp "$JS" "$W/orig"; mount -o remount,ro "$W/small"; disk ext4 ro
out="$(lf menu)"
cmp -s "$W/orig" "$JS" && [ "$(over)" = 0 ] && ok "a read-only disk: nothing is changed, and nothing laid over it either" || no "read-only disk: $(over)"
says "read-only disk" "could not change" "$out"
umount "$W/small"; JS="$W/www/tomato.js"

# --- a firmware image (FreshTomato: squashfs; Tomato64 on routers with flash: overlay): laid over, the file itself untouched
for d in squashfs overlay; do
	disk $d ro; mini > "$JS"; cp "$JS" "$W/orig"
	lf menu >/dev/null
	is "$d: a changed copy is laid over the file" "1 1 Status - LobbyFence About Logout" "$(entries) $(over) $(menu_of)"
	lf menu >/dev/null
	is "$d: once only" "1 1" "$(entries) $(over)"
	lf menu-off
	cmp -s "$W/orig" "$JS" && [ "$(over)" = 0 ] && [ -z "$(left)" ] && ok "$d: taken off, the file was never changed" || no "$d: $(over) $(left)"
done

# --- what counts is the disk the file is on, not the main one (nor one with a similar name)
disk squashfs ro; printf '/dev/sda1 %s ext4 rw 0 0\n' "$W" >> "$W/mounts"; plain > "$JS"; lf menu >/dev/null
is "the file on a disk of its own: into the file" "1 0" "$(entries) $(over)"; lf menu-off
disk squashfs ro; printf '/dev/sda1 %s ext4 rw 0 0\n' "$W/ww" >> "$W/mounts"; lf menu >/dev/null
is "a disk at a similar place: laid over, as on the main one" "1 1" "$(entries) $(over)"; lf menu-off

# --- the debug report says how it is there, and tells an update of Tomato64 that stopped half way
echo '<a href="x">Tomato64</a>' > "$W/www/about.asp"
dbg() { lf debug-extra | sed -n "s/^$1: //p"; }
disk ext4; plain > "$JS"
is "debug report: not added" "not added" "$(dbg 'menu entry')"
lf menu >/dev/null; is "debug report: in the file itself" "added, in $JS itself" "$(dbg 'menu entry')"; lf menu-off
disk squashfs ro; lf menu >/dev/null; is "debug report: laid over" "added" "$(dbg 'menu entry')"; lf menu-off
is "debug report: the Linux that runs is the one on the disk" "running $(uname -r), on the disk $(uname -r) " "$(dbg Linux)"
mkdir "$W/modules/9.9.9"
case "$(dbg Linux)" in *"9.9.9 - NOT the same: the last Tomato64 update is not complete"*) ok "debug report: says so after an update that stopped half way";; *) no "debug report: $(dbg Linux)";; esac

[ "$F" = 0 ] && echo "ALL MENU TESTS PASSED"
exit $F
