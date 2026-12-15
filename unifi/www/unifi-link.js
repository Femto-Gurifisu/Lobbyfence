/*
 * LobbyFence - its entry in UniFi Network's sidebar (added to UniFi's pages
 * by LobbyFence, /data/lobbyfence). UniFi has no add-on menus, so this copies
 * the sidebar's last entry, points the copy at LobbyFence's page and gives it
 * LobbyFence's icon - and puts it back whenever UniFi redraws the sidebar.
 * If UniFi changes its sidebar, the entry just doesn't show; nothing else
 * of UniFi's is touched.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
(function() {
	'use strict';
	var URL = '@LFURL@';
	var ID = 'lobbyfence-sidebar-link';
	/* LobbyFence's own icon, as on the Asus menu: the app icon (app-icon/icon.svg) - a
	   globe on a dark rounded square, the allowed region on it, a server inside (green)
	   and one outside (red) - drawn bolder for its small size. Colours as inline styles
	   on every shape, so UniFi's icon styles (one colour for the whole icon) don't paint
	   over them */
	var ICON = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="24px" height="24px" aria-hidden="true">' +
		'<defs><radialGradient id="lf-icon-bg" cx="35%" cy="25%" r="85%"><stop offset="0" style="stop-color:#1e2a3d"/><stop offset="1" style="stop-color:#0d131c"/></radialGradient>' +
		'<clipPath id="lf-globe-clip"><circle cx="256" cy="262" r="168"/></clipPath></defs>' +
		'<rect width="512" height="512" rx="112" style="fill:url(#lf-icon-bg);stroke:none"/>' +
		'<circle cx="256" cy="262" r="168" style="fill:#18212d;stroke:none"/>' +
		'<g clip-path="url(#lf-globe-clip)">' +
		'<ellipse cx="256" cy="262" rx="78" ry="168" style="fill:none;stroke:#3a4a5f;stroke-width:12"/><line x1="256" y1="90" x2="256" y2="434" style="fill:none;stroke:#3a4a5f;stroke-width:12"/>' +
		'<path d="M88 262h336M106 182c90 30 210 30 300 0M106 342c90-30 210-30 300 0" style="fill:none;stroke:#3a4a5f;stroke-width:12"/>' +
		'<circle cx="214" cy="222" r="92" style="fill:#3b82f6;fill-opacity:.3;stroke:#4c9bf0;stroke-width:16"/></g>' +
		'<circle cx="256" cy="262" r="168" style="fill:none;stroke:#5b6b80;stroke-width:12"/>' +
		'<circle cx="214" cy="222" r="32" style="fill:#22c55e;stroke:#0d131c;stroke-width:9"/>' +
		'<circle cx="352" cy="352" r="32" style="fill:#ef4444;stroke:#0d131c;stroke-width:9"/></svg>';
	/* (LobbyFence's own address, or behind UniFi's sign-in: /proxy/network/lobbyfence/ on UniFi's) */
	if (!/^https?:\/\//.test(URL) && URL !== '/proxy/network/lobbyfence/')
		return;

	function add() {
		if (document.getElementById(ID))
			return;
		/* the Network app's sidebar: the first list of links into /network/ */
		var a = document.querySelector('nav ul li a[href*="/network/"]');
		var ul = a && a.closest('ul');
		if (!ul || !ul.lastElementChild)
			return;
		var li = ul.lastElementChild.cloneNode(true);
		li.id = ID;
		var link = li.tagName === 'A' ? li : li.querySelector('a');
		if (!link)
			return;
		/* (the copy is plain HTML: UniFi's own click handling isn't copied) */
		link.setAttribute('href', URL);
		link.setAttribute('target', '_blank');
		link.setAttribute('rel', 'noopener');
		link.setAttribute('title', 'LobbyFence');
		link.setAttribute('aria-label', 'LobbyFence');
		link.removeAttribute('aria-current');
		/* (not shown as the page you're on, whichever entry was copied) */
		[ li, link ].forEach(function(el) {
			String(el.className || '').split(/\s+/).forEach(function(c) {
				if (/active|selected|current/i.test(c)) el.classList.remove(c);
			});
		});
		var old = link.querySelector('svg');
		var tmp = document.createElement('span');
		tmp.innerHTML = ICON;
		var svg = tmp.firstChild;
		if (old) {
			svg.setAttribute('class', old.getAttribute('class') || '');
			old.parentNode.replaceChild(svg, old);
		} else {
			link.insertBefore(svg, link.firstChild);
		}
		/* any text label the copied entry had (a wide sidebar) */
		Array.prototype.forEach.call(link.querySelectorAll('span, div'), function(el) {
			if (!el.querySelector('svg') && el.textContent.trim()) el.textContent = 'LobbyFence';
		});
		ul.appendChild(li);
	}

	/* UniFi redraws its sidebar as you move around: put the entry back each time */
	var queued = false;
	function soon() {
		if (queued)
			return;
		queued = true;
		window.requestAnimationFrame(function() { queued = false; add(); });
	}
	new MutationObserver(soon).observe(document.documentElement, { childList: true, subtree: true });
	add();
})();
