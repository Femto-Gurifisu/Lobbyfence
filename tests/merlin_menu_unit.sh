#!/bin/sh
# LobbyFence's entry of its own in Merlin's left menu: added at the end of the
# menu list, once, next to another add-on's "Addons" menu, removed again by
# menu-off; on a menu file without that shape, a tab under Administration.
#   usage: merlin_menu_unit.sh <workdir> [shell]
W="$1"; SH="${2:-sh}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../asuswrt-merlin/lobbyfence"
rm -rf "$W"; mkdir -p "$W/run" "$W/home"
F=0; ok() { echo "PASS: $*"; }; no() { echo "FAIL: $*"; F=1; }

# Merlin's menuTree.js, shortened: same shape as the firmware's
# (release/src/router/www/require/modules/menuTree.js) - tabs, the list closing
# with "]," on its own line, then "exclude: {"
T="$(printf '\t')"
fixture() {
	cat > "$1" <<'EOF'
define(function(){
	var menuTree = {
		list: [
			{
				menuName: "Network Map",
				index: "menu_Index",
				tab: [
					{url: "index.asp", tabName: "__HIDE__"},
					{url: "NULL", tabName: "__INHERIT__"}
				]
			},
			{
				menuName: "Administration",
				index: "menu_Setting",
				tab: [
					{url: "Advanced_OperationMode_Content.asp", tabName: "Operation Mode"},
					{url: "Advanced_System_Content.asp", tabName: "System"},
					{url: "Tools_OtherSettings.asp", tabName: "Tweaks"},
					{url: "NULL", tabName: "__INHERIT__"}
				]
			},
			{
				menuName: "Network Tools",
				index: "menu_NekworkTool",
				tab: [
					{url: "Main_Analysis_Content.asp", tabName: "Network Analysis"},
					{url: "NULL", tabName: "__INHERIT__"}
				]
			}
		],
		exclude: {
			menus: function(){ return []; },
			tabs: function(){ return []; }
		}
	};
	return menuTree;
});
EOF
}

# the script's menu functions, on their own
awk '/^MENU_ICON_JS=/ { print; next } /^menu_mounted\(\)/ || /^menu_strip\(\)/ || /^menu_insert\(\)/ || /^menu_link\(\)/ || /^menu_unlink\(\)/ { f = 1 }
	f { print } f && /^}/ && !/^menu_mounted/ { f = 0; print "" } /^menu_mounted\(\)/ { f = 0 }' "$SCRIPT" > "$W/menu.sh"
grep -q "^menu_unlink()" "$W/menu.sh" || { echo "FAIL: menu functions not found"; exit 1; }

run() { # command
	cat > "$W/t.sh" <<EOT
LF_RUN="$W/run"; LF_HOME="$W/home"; MENU_JS="$W/menuTree.js"; MENU_TMP="$W/tmp-menuTree.js"
have() { [ "\$1" != flock ] && type "\$1" >/dev/null 2>&1; }
log() { echo "log: \$*" >> "$W/log"; }
mount() { echo "mount \$*" >> "$W/mounts"; }
umount() { echo "umount \$*" >> "$W/mounts"; }
. "$W/menu.sh"
$1
EOT
	$SH "$W/t.sh"
}
js_ok() { # file: the menu file still loads, and lists these menu indexes
	command -v node >/dev/null 2>&1 || { echo "(node missing: $1 not loaded)"; return 0; }
	node -e '
		var m; global.define = function(f) { m = f(); };
		require("vm").runInThisContext(require("fs").readFileSync(process.argv[1], "utf8"));
		console.log(m.list.map(function(x) { return x.index + "=" + x.tab.map(function(t) { return t.url; }).join(","); }).join(" "));
	' "$1"
}

echo user5.asp > "$W/run/webui_page"
fixture "$W/menuTree.js"

# --- its own entry
out="$(run "menu_link verbose")"
L="$(js_ok "$W/tmp-menuTree.js")"
case "$L" in
	*"menu_NekworkTool=Main_Analysis_Content.asp,NULL menu_LobbyFence=user5.asp,NULL") ok "LobbyFence is the last menu, its page the one tab ($out)";;
	"(node"*) grep -q 'index: "menu_LobbyFence"' "$W/tmp-menuTree.js" && ok "entry added (not loaded: no node)" || no "not added";;
	*) no "menu list: $L";;
esac
grep -q '{url: "NULL", tabName: "__HIDE__"}' "$W/tmp-menuTree.js" && ok "no tab row on LobbyFence's page (__HIDE__)" || no "tab row"
grep -q '"user5.asp", tabName: "LobbyFence"},$' "$W/tmp-menuTree.js" && no "also a tab under Administration" || ok "no tab under Administration"

cmp -s "$W/menuTree.js" "$W/menuTree.js" && grep -q "mount -o bind $W/tmp-menuTree.js $W/menuTree.js" "$W/mounts" \
	&& ok "the edited copy laid over the menu file" || no "mount: $(cat "$W/mounts")"

[ "$(grep -c '// LobbyFence menu icon$' "$W/tmp-menuTree.js")" = 1 ] && tail -n 1 "$W/tmp-menuTree.js" | grep -q '// LobbyFence menu icon$' \
	&& ok "the menu's icon rule added once, at the end" || no "icon: $(grep -c 'menu icon' "$W/tmp-menuTree.js")"
if command -v node >/dev/null 2>&1; then
	icon="$(node -e '
		var added = [], el = { appendChild: function(n) { added.push(n); } };
		global.document = { head: el, documentElement: el, getElementById: function(id) { return added.filter(function(s) { return s.id === id; })[0] || null; },
			createElement: function() { return { appendChild: function(t) { this.text = t; } }; }, createTextNode: function(t) { return t; } };
		global.define = function(f) { f(); };
		var src = require("fs").readFileSync(process.argv[1], "utf8");
		require("vm").runInThisContext(src); require("vm").runInThisContext(src);
		console.log(added.length + " " + added[0].id + " " + /^\.menu_LobbyFence\{background:url\(data:image\/svg\+xml,%3Csvg[^)]*\) no-repeat center;background-size:30px 30px\}$/.test(added[0].text));
	' "$W/tmp-menuTree.js" 2>&1)"
	[ "$icon" = "1 lf-menu-icon true" ] && ok "on a page: one style rule draws the icon (menu_LobbyFence), loaded twice still one" || no "icon rule: $icon"
	svg="$(node -e 'var t = require("fs").readFileSync(process.argv[1], "utf8"); var m = /svg\+xml,([^)]*)\)/.exec(t); console.log(decodeURIComponent(m[1]));' "$W/tmp-menuTree.js")"
	case "$svg" in "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 512 512'>"*"<rect width='512' height='512' rx='112' fill='url(#b)'/>"*"fill='#22c55e'"*"fill='#ef4444'"*"</svg>")
		ok "the icon is LobbyFence's app icon (the globe on its dark rounded square, a server inside, green, and one outside, red)";; *) no "svg: $svg";; esac
fi

# --- 1.4.9-test30's entry without the icon: the icon added
grep -v '// LobbyFence menu icon$' "$W/tmp-menuTree.js" > "$W/noicon"; cat "$W/noicon" > "$W/tmp-menuTree.js"
run "menu_link" > /dev/null
[ "$(grep -c '// LobbyFence menu icon$' "$W/tmp-menuTree.js")" = 1 ] && [ "$(grep -c 'menu_LobbyFence"' "$W/tmp-menuTree.js")" = 1 ] \
	&& ok "an entry from before without its icon: the icon added, still one entry" || no "icon upgrade"

# --- 1.4.9-test31's icon (a shield): replaced by the current one
sed -i 's|^;(function().*// LobbyFence menu icon$|;(function(){/* old icon */})(); // LobbyFence menu icon|' "$W/tmp-menuTree.js"
run "menu_link" > /dev/null
[ "$(grep -c '// LobbyFence menu icon$' "$W/tmp-menuTree.js")" = 1 ] && ! grep -q "old icon" "$W/tmp-menuTree.js" && grep -q "22c55e" "$W/tmp-menuTree.js" \
	&& ok "an older icon replaced by the current one" || no "icon replace: $(grep -c 'menu icon' "$W/tmp-menuTree.js")"

# --- again: once only
cp "$W/tmp-menuTree.js" "$W/once"
out="$(run "menu_link verbose")"
cmp -s "$W/once" "$W/tmp-menuTree.js" && [ "$out" = "menu entry is there" ] && ok "a second run changes nothing" || no "second run: $out / $(grep -c LobbyFence "$W/tmp-menuTree.js")"

# --- another add-on's Addons menu (added the way jackyaz's add-ons do: before "],")
n="$(grep -n "^${T}${T}\],\$" "$W/tmp-menuTree.js" | cut -d: -f1)"
sed -i "${n}i ,\\
{\\
menuName: \"Addons\",\\
index: \"menu_Addons\",\\
tab: [\\
{url: \"user2.asp\", tabName: \"scMerlin\"},\\
{url: \"NULL\", tabName: \"__HIDE__\"}\\
]\\
}" "$W/tmp-menuTree.js"
L="$(js_ok "$W/tmp-menuTree.js")"
case "$L" in *"menu_LobbyFence=user5.asp,NULL menu_Addons=user2.asp,NULL"|"(node"*) ok "another add-on's menu after it still loads";; *) no "with Addons: $L";; esac

# --- a new page slot after a reboot: the old entry replaced, the Addons menu kept
echo user7.asp > "$W/run/webui_page"
run "menu_link" > /dev/null
L="$(js_ok "$W/tmp-menuTree.js")"
[ "$(grep -c 'index: "menu_LobbyFence"' "$W/tmp-menuTree.js")" = 1 ] && grep -q '"user7.asp", tabName: "LobbyFence"' "$W/tmp-menuTree.js" \
	&& ! grep -q user5.asp "$W/tmp-menuTree.js" && case "$L" in *menu_Addons=user2.asp*|"(node"*) true;; *) false;; esac \
	&& ok "new page slot: one entry, pointing at it; the Addons menu kept" || no "new slot: $L"

# --- 1.4.8's tab under Administration: moved to the entry of its own
fixture "$W/tmp-menuTree.js"
sed -i '/url: "Tools_OtherSettings.asp", tabName:/a {url: "user7.asp", tabName: "LobbyFence"},' "$W/tmp-menuTree.js"
run "menu_link" > /dev/null
L="$(js_ok "$W/tmp-menuTree.js")"
! grep -q '^{url: "user7.asp", tabName: "LobbyFence"},$' "$W/tmp-menuTree.js" && case "$L" in *"menu_LobbyFence=user7.asp,NULL"|"(node"*) true;; *) false;; esac \
	&& ok "1.4.8's tab under Administration moved to the menu of its own" || no "upgrade: $L"

# --- menu-off
run "menu_unlink"
L="$(js_ok "$W/tmp-menuTree.js")"
! grep -q LobbyFence "$W/tmp-menuTree.js" && case "$L" in *menu_LobbyFence*) false;; *) true;; esac \
	&& ok "menu-off removes it and its icon, the file still loads" || no "unlink: $L"
touch "$W/home/.nomenu"; run "menu_link" > /dev/null; rm -f "$W/home/.nomenu"
grep -q LobbyFence "$W/tmp-menuTree.js" && no ".nomenu ignored" || ok ".nomenu: no entry"

# --- a menu file of another shape: the tab under Administration, as before
rm -f "$W/tmp-menuTree.js"
printf '%s\n' 'var x = [' '{url: "Tools_OtherSettings.asp", tabName: "Tweaks"},' '];' > "$W/menuTree.js"
out="$(run "menu_link verbose")"
grep -A1 'Tools_OtherSettings.asp' "$W/tmp-menuTree.js" | grep -q '^{url: "user7.asp", tabName: "LobbyFence"},$' \
	&& ! grep -q 'menu icon' "$W/tmp-menuTree.js" && ok "no menu list found: a tab under Administration instead, no icon rule ($out)" || no "fallback: $(cat "$W/tmp-menuTree.js")"
out="$(run "menu_link verbose")"
[ "$(grep -c LobbyFence "$W/tmp-menuTree.js")" = 1 ] && ok "fallback tab added once ($out)" || no "fallback twice"
run "menu_unlink"; grep -q LobbyFence "$W/tmp-menuTree.js" && no "fallback tab not removed" || ok "menu-off removes the fallback tab"

[ "$F" = 0 ] && echo "ALL PASS" || { echo "SOME FAILED"; exit 1; }
