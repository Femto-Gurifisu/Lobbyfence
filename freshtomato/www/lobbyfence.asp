<!DOCTYPE html>
<!--
	LobbyFence for FreshTomato - the page in FreshTomato's own frame (menu,
	header). The map itself runs in a frame of its own (lobbyfence/app.asp):
	it needs a clean page, without tomato.js changing JavaScript's arrays.
	SPDX-License-Identifier: GPL-3.0-or-later
-->
<html lang="en-GB">
<head>
<meta http-equiv="content-type" content="text/html;charset=utf-8">
<meta name="robots" content="noindex,nofollow">
<base href="/">
<title>[<% ident(); %>] LobbyFence</title>
<link rel="stylesheet" type="text/css" href="tomato.css?rel=<% version(); %>">
<% css(); %>
<script src="tomato.js?rel=<% version(); %>"></script>
<!-- LobbyFence's text in the browser's language (FreshTomato has no language setting) -->
<script>window.LF_PLATFORM = 'tomato';</script>
<script src="/ext/lobbyfence/lf-i18n.js?v=@LFVER@"></script>
<script>

//	<% nvram(''); %>

function lfFit() {
	var f = document.getElementById('lf-frame');
	if (!f) return;
	var top = f.getBoundingClientRect().top + (window.pageYOffset || 0);
	f.style.height = Math.max(560, window.innerHeight - top - 16) + 'px';
}
/* phones: offer the map's own phone layout (no router menu around it) */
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
/* the router's menu is in tomato.js, which browsers keep for days: right after LobbyFence was
   installed they still have the one without its entry. Then a new copy is fetched, for this page
   and all the others, and the entry is put into the menu shown now (before "About", as there) */
function lfMenu() {
	var navi = document.getElementById('navi'), src = document.querySelector('script[src^="tomato.js"]'), a, i, l;
	if (!navi || !src || !window.fetch || navi.querySelector('a[href$="ext/lobbyfence.asp"]')) return;
	fetch(src.getAttribute('src'), { cache: 'reload', credentials: 'same-origin' }).then(function(r) { return r.text(); }).then(function(js) {
		if (js.indexOf('ext/lobbyfence.asp') < 0) return;       /* (the entry was switched off) */
		l = navi.querySelectorAll('a');
		for (i = 0; i < l.length; i++) if (/(^|\/)about\.asp$/.test(l[i].getAttribute('href') || '')) a = l[i];
		if (!a) return;
		l = a.cloneNode(true);
		l.setAttribute('href', 'ext/lobbyfence.asp'); l.textContent = 'LobbyFence';
		a.parentNode.insertBefore(l, a);
	}).catch(function() {});
}
function init() {
	if (typeof eventHandler === 'function') eventHandler();
	lfMenu();
	lfPhone();
	lfFit();
	window.addEventListener('resize', lfFit);
	if (window.LFI18N) window.LFI18N.load().then(function() { window.LFI18N.apply(document); });
}
</script>
<style>
	#lf-frame { display: block; width: 100%; min-height: 560px; border: 0; background: transparent; }
	/* the router's own line at the top; beside it the way to the map's own window: a button nobody misses, in every color
	   scheme (theirs style links and this line too: two ids, so that these rules win) */
	#lf-bar { display: flex; align-items: center; justify-content: flex-end; gap: 12px; margin: 0 2px 8px 0; }
	#content #ident { height: auto; margin: 0; padding: 0; }
	#content #lf-open { position: relative; z-index: 1; padding: 6px 14px; border: 1px solid #a86f00; border-radius: 6px;
		background: #ffc21a; color: #1d1600; font: bold 13px/1.3 Tahoma, Arial, sans-serif; white-space: nowrap; text-decoration: none; }
	#content #lf-open:hover, #content #lf-open:focus { background: #ffd968; }
	@keyframes lf-flash { 0% { background: #fff6d6; box-shadow: 0 0 0 0 rgba(255, 140, 0, .95); } 75% { box-shadow: 0 0 0 13px rgba(255, 140, 0, 0); } }
	#content #lf-open.lf-flash { animation: lf-flash 1.5s ease-out 10; }
	@media (prefers-reduced-motion: reduce) { #content #lf-open.lf-flash { animation: none; } }
	#lf-phone { display: none; margin: 6px 0 8px; padding: 12px; border-radius: 6px; background: #f0b400; color: #000;
		font-size: 120%; text-align: center; font-weight: bold; text-decoration: none; }
</style>
</head>

<body onload="init()">
<table id="container">
<tr><td colspan="2" id="header">
	<div class="title"><a href="/">FreshTomato</a></div>
	<div class="version">Version <% version(); %> on <% nv("t_model_name"); %></div>
</td></tr>
<tr id="body"><td id="navi"><script>navi()</script></td>
<td id="content">
<div id="lf-bar">
<div id="ident"><% ident(); %> | LobbyFence</div>
<a id="lf-open" href="ext/lobbyfence/app.asp" target="_blank" data-lf-i18n>Open full window &#x2197;</a>
</div>
<a id="lf-phone" href="ext/lobbyfence/app.asp" data-lf-i18n>On a phone? Open LobbyFence in phone layout &#x2197;</a>
<iframe id="lf-frame" src="ext/lobbyfence/app.asp?v=@LFVER@" title="LobbyFence" allow="fullscreen; clipboard-write" allowfullscreen></iframe>
</td></tr>
</table>
</body>
</html>
