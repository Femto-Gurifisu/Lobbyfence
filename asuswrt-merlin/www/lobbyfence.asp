<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">
<!--
	LobbyFence for Asuswrt-Merlin - the add-on page in the router's own frame
	(menu, header; mounted as /userN.asp, an entry of its own in the left menu). The map
	runs in a frame of its own (/user/lobbyfence/app.asp).
	SPDX-License-Identifier: GPL-3.0-or-later
-->
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
<meta http-equiv="X-UA-Compatible" content="IE=Edge"/>
<meta http-equiv="Content-Type" content="text/html; charset=utf-8"/>
<meta http-equiv="Pragma" content="no-cache"/>
<meta http-equiv="Expires" content="-1"/>
<link rel="shortcut icon" href="images/favicon.png"/>
<link rel="icon" href="images/favicon.png"/>
<title>LobbyFence</title>
<link rel="stylesheet" type="text/css" href="index_style.css"/>
<link rel="stylesheet" type="text/css" href="form_style.css"/>
<!-- the router's own scripts, in the order Merlin's pages load them: state.js uses jQuery
     while it loads (3006 firmware) - without it the router's header, menu and tabs are not drawn -->
<script language="JavaScript" type="text/javascript" src="/js/jquery.js"></script>
<script language="JavaScript" type="text/javascript" src="/state.js"></script>
<script language="JavaScript" type="text/javascript" src="/general.js"></script>
<script language="JavaScript" type="text/javascript" src="/validator.js"></script>
<script language="JavaScript" type="text/javascript" src="/popup.js"></script>
<script language="JavaScript" type="text/javascript" src="/help.js"></script>
<!-- LobbyFence's text in the router's language -->
<script>window.LF_PLATFORM = 'merlin';</script>
<script src="/user/lobbyfence/lf-i18n.js?v=@LFVER@"></script>
<style>
	#lf-frame { display: block; width: 100%; height: 900px; border: 0; background: transparent; border-radius: 4px; }
	/* the way to the map's own window: a button nobody misses */
	#FormTitle #lf-open { float: right; position: relative; z-index: 1; margin: -6px 4px 0 14px; padding: 6px 14px; border: 1px solid #a86f00;
		border-radius: 6px; background: #ffc21a; color: #1d1600; font: bold 13px/1.3 Arial, Helvetica, sans-serif; text-shadow: none;
		white-space: nowrap; text-decoration: none; }
	#FormTitle #lf-open:hover, #FormTitle #lf-open:focus { background: #ffd968; }
	@keyframes lf-flash { 0% { background: #fff6d6; box-shadow: 0 0 0 0 rgba(255, 140, 0, .95); } 75% { box-shadow: 0 0 0 13px rgba(255, 140, 0, 0); } }
	#FormTitle #lf-open.lf-flash { animation: lf-flash 1.5s ease-out 10; }
	@media (prefers-reduced-motion: reduce) { #FormTitle #lf-open.lf-flash { animation: none; } }
	#lf-phone { display: none; margin: 8px 0 10px; padding: 14px; border-radius: 6px; background: #FFCC00; color: #000;
		font-size: 28px; line-height: 1.3; text-align: center; font-weight: bold; text-decoration: none; }
</style>
<script>
function SetCurrentPage() {
	document.form.next_page.value = window.location.pathname.substring(1);
	document.form.current_page.value = window.location.pathname.substring(1);
}
/* the frame reaches down to the end of the router's menu on the left (no empty
   grey space under it beside the menu), and in a tall window to the window's
   bottom - the map's page scrolls inside it. (The menu's own height only: the
   column around it grows with the frame.) */
function lfFit() {
	var f = document.getElementById('lf-frame');
	if (!f) return;
	var sy = window.pageYOffset || document.documentElement.scrollTop || 0;
	var top = f.getBoundingClientRect().top + sy;
	var h = window.innerHeight - top - 16, menu = 0;
	['mainMenu', 'subMenu'].forEach(function(id) {
		var m = document.getElementById(id);
		if (m && m.offsetHeight) menu = Math.max(menu, m.getBoundingClientRect().bottom + sy);
	});
	if (menu) h = Math.max(h, menu - top - 6);
	h = Math.round(Math.min(1400, Math.max(560, h)));
	if (f.style.height !== h + 'px') f.style.height = h + 'px';
	/* the map no taller than the window, so it is seen whole, and no taller
	   than it is wide: the whole world is a square, above it there would be
	   nothing but empty sea (the frame's own room below the map goes to the
	   panel and the server list) */
	try {
		var r = f.contentDocument && f.contentDocument.documentElement, w = r && r.querySelector('.lf-mapwrap');
		if (r) r.style.setProperty('--lf-maph', Math.round(Math.max(440, Math.min(h * 0.72, window.innerHeight - 24, w && w.clientWidth || 698))) + 'px');
	} catch (e) {}
}
/* phones: ASUS's pages are desktop-sized - offer the map's own phone layout */
function lfPhone() {
	var phone = false;
	try { phone = window.matchMedia('(pointer: coarse)').matches && Math.min(screen.width, screen.height) < 820; } catch (e) {}
	if (phone) document.getElementById('lf-phone').style.display = 'block';
	else lfFlash();
}
/* the button to the full window flashes for 15 seconds once the page is seen, or until it is pointed at */
function lfFlash() {
	var a = document.getElementById('lf-open');
	if (document.hidden) { document.addEventListener('visibilitychange', lfFlash, { once: true }); return; }
	a.className = 'lf-flash';
	a.onmouseenter = a.onfocus = function() { a.className = ''; };
}
/* the map page starts only once the router has drawn its menu: show_menu()
   moves the page's content into a new box (browser_compatibility), and a frame
   that is moved loads its page again - the map loaded twice. And the router's
   menu and header no longer wait for the map page (the page's load event waits
   for everything in the frame): no black box where the menu goes */
function lfStart() {
	var f = document.getElementById('lf-frame');
	if (f && f.getAttribute('data-src') && f.getAttribute('src') === 'about:blank') f.src = f.getAttribute('data-src');
}
function initial() {
	SetCurrentPage();
	show_menu();
	setTimeout(lfStart, 0);
	lfPhone();
	lfFit();
	window.addEventListener('resize', lfFit);
	document.getElementById('lf-frame').addEventListener('load', lfFit);
	setTimeout(lfFit, 500);
	/* the menu drawn or changed later (other add-ons' entries, the router's fonts) */
	try { new ResizeObserver(function() { lfFit(); }).observe(document.getElementById('mainMenu')); } catch (e) {}
	if (window.LFI18N) window.LFI18N.load().then(function() { window.LFI18N.apply(document); });
}
</script>
</head>
<body onload="initial();" class="bg">
<div id="TopBanner"></div>
<div id="Loading" class="popup_bg"></div>
<iframe name="hidden_frame" id="hidden_frame" src="" width="0" height="0" frameborder="0"></iframe>
<form method="post" name="form" action="start_apply.htm" target="hidden_frame">
<input type="hidden" name="current_page" value=""/>
<input type="hidden" name="next_page" value=""/>
<input type="hidden" name="group_id" value=""/>
<input type="hidden" name="modified" value="0"/>
<input type="hidden" name="action_mode" value="apply"/>
<input type="hidden" name="action_wait" value="5"/>
<input type="hidden" name="first_time" value=""/>
<input type="hidden" name="action_script" value=""/>
<input type="hidden" name="preferred_lang" id="preferred_lang" value="<% nvram_get("preferred_lang"); %>"/>
<input type="hidden" name="firmver" value="<% nvram_get("firmver"); %>"/>
<table class="content" align="center" cellpadding="0" cellspacing="0">
<tr>
<td width="17">&nbsp;</td>
<td valign="top" width="202">
<div id="mainMenu"></div>
<div id="subMenu"></div>
</td>
<td valign="top">
<div id="tabMenu" class="submenuBlock"></div>
<table width="98%" border="0" align="left" cellpadding="0" cellspacing="0">
<tr>
<td align="left" valign="top">
<table width="760px" border="0" cellpadding="5" cellspacing="0" bordercolor="#6b8fa3" class="FormTitle" id="FormTitle">
<tr>
<td bgcolor="#4D595D" colspan="3" valign="top">
<div>&nbsp;</div>
<div class="formfonttitle">LobbyFence <a id="lf-open" href="/user/lobbyfence/app.asp" target="_blank" data-lf-i18n>Open full window &#x2197;</a></div>
<div style="margin:10px 0 10px 5px;" class="splitLine"></div>
<div class="formfontdesc" data-lf-i18n>Game servers by region: which servers your games may use, on a map. Changes take effect with Save &amp; Apply inside the page.</div>
<a id="lf-phone" href="/user/lobbyfence/app.asp" data-lf-i18n>On a phone? Open LobbyFence in phone layout &#x2197;</a>
<iframe id="lf-frame" src="about:blank" data-src="/user/lobbyfence/app.asp?v=@LFVER@" title="LobbyFence" allow="fullscreen; clipboard-write" allowfullscreen="true"></iframe>
</td>
</tr>
</table>
</td>
</tr>
</table>
</td>
<td width="10" align="center" valign="top">&nbsp;</td>
</tr>
</table>
</form>
<div id="footer"></div>
</body>
</html>
