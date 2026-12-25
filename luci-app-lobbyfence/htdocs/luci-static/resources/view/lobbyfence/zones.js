'use strict';
'require view';
'require form';
'require uci';
'require ui';
'require fs';

/*
 * LobbyFence - settings and zones
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The page's text in the router's language: LobbyFence's own catalog
 * (lf-i18n.js and its i18n-<language>.json, as on the map page), else the
 * English it is written in - not LuCI's translations (a few of LuCI's words,
 * often meant for something else, in an English page). */
var _ = (function(g) {
	return function(s) {
		var t = g.LFI18N && g.LFI18N.tr(s);
		return t != null ? t : String(s);
	};
})(globalThis);

/* the table shows a choice by its name ("Enforce"), not the word the router
   keeps for it ("enforce") - LuCI's table writes the word */
function choiceText(o) {
	o.textvalue = function(section_id) {
		var v = this.cfgvalue(section_id), i;
		if (v == null || v === '')
			v = this.default;
		i = (this.keylist || []).indexOf(String(v));
		return i >= 0 ? '%h'.format(this.vallist[i]) : (v != null ? '%h'.format(v) : null);
	};
	return o;
}

/* LuCI's .format(), each %d number written the page's language's way
   (lf-i18n.js: 14,613 - 14.613 in German) */
function nfmt(s) {
	var I = globalThis.LFI18N;
	if (I && typeof I.fmt === 'function')
		return I.fmt.apply(I, arguments);
	return String(s).format.apply(String(s), Array.prototype.slice.call(arguments, 1));
}

/* the page's language: lf-i18n.js, fetched anew each time (see map.js) */
function i18nReady() {
	if (typeof window === 'undefined')
		return Promise.resolve();
	if (window.LFI18N)
		return window.LFI18N.load();
	var res = window.L && L.env && L.env.resource, src;
	if (!res || typeof window.fetch !== 'function')
		return Promise.resolve();
	src = String(res).replace(/\/resources\/?$/, '') + '/lobbyfence/lf-i18n.js';
	return window.fetch(src, { credentials: 'same-origin', cache: 'no-cache' }).then(function(r) {
		if (!r.ok)
			throw new Error('HTTP ' + r.status);
		return r.text();
	}).then(function(code) {
		if (!window.LFI18N) {
			window.LF_I18N_SRC = src;
			(new Function(code))();
		}
		return window.LFI18N && window.LFI18N.load();
	}).catch(function() {});
}

/* LuCI draws its menu and this page's tabs (Map, Zones) itself, with LuCI's
 * own translations - not LobbyFence's: where LobbyFence has the page's language
 * those two say what its pages say (Korean LuCI calls the tab 영역, its word for
 * firewall zones; LobbyFence's pages say 존); else LuCI's stay */
function luciTabs() {
	if (typeof window === 'undefined' || typeof document === 'undefined' || window.LF_PLATFORM || !document.querySelectorAll)
		return;
	var names = { map: _('Map'), zones: _('Zones') }, en = { map: 'Map', zones: 'Zones' };
	Array.prototype.forEach.call(document.querySelectorAll('a[href*="/admin/services/lobbyfence/"]'), function(a) {
		var m = /\/admin\/services\/lobbyfence\/(map|zones)\/?$/.exec(a.getAttribute('href') || ''), text = (a.textContent || '').trim();
		if (m && text !== names[m[1]] && (names[m[1]] !== en[m[1]] || text === en[m[1]]))
			a.textContent = names[m[1]];
	});
}

function validateCircle(section_id, value) {
	if (value == null || value === '')
		return true;
	var p = String(value).split(',');
	if (p.length !== 3)
		return _('Use latitude,longitude,radius_km - for example 50.11,8.68,800');
	var lat = +p[0], lon = +p[1], r = +p[2];
	if (!isFinite(lat) || lat < -90 || lat > 90)
		return _('Latitude must be between -90 and 90');
	if (!isFinite(lon) || lon < -180 || lon > 180)
		return _('Longitude must be between -180 and 180');
	if (!isFinite(r) || r <= 0)
		return _('Radius must be a positive number of kilometres');
	return true;
}

function validatePolygon(section_id, value) {
	if (value == null || value === '')
		return true;
	var pts = String(value).split(';');
	if (pts.length < 3)
		return _('A polygon needs at least 3 corners');
	for (var i = 0; i < pts.length; i++) {
		var q = pts[i].split(','), lat = +q[0], lon = +q[1];
		if (q.length !== 2 || !isFinite(lat) || !isFinite(lon) || lat < -90 || lat > 90 || lon < -540 || lon > 540)
			return nfmt(_('Corner %d is not "latitude,longitude"'), i + 1);
	}
	return true;
}

function validateCountry(section_id, value) {
	if (value == null || value === '' || /^[A-Za-z]{2}$/.test(value))
		return true;
	return _('Use a two-letter country code such as DE, US or JP');
}

/* LobbyFence as a home-screen app: opened from the home screen this page too
 * shows without LuCI's menus (lf-app.js - see map.js) */
(function() {
	if (typeof window === 'undefined' || typeof document === 'undefined') return;
	var res = window.L && L.env && L.env.resource, s;
	if (window.LF_PLATFORM || !res || !document.head || document.getElementById('lf-appjs'))
		return;
	s = document.createElement('script');
	s.id = 'lf-appjs';
	s.async = true;
	s.src = String(res).replace(/\/resources\/?$/, '') + '/lobbyfence/lf-app.js';
	document.head.appendChild(s);
})();

/* This page saves every change by itself, and after a save LuCI forgets the settings and
   reads them again: until they are back, the ones just saved stay ("Edit" pressed at that
   moment found no zone). The Map page does the same */
function keepWhileReading() {
	var st = uci.state, unload = uci.unload, load = uci.load, kept = null;
	if (!st || typeof unload !== 'function' || typeof load !== 'function')
		return;
	uci.unload = function() {
		kept = null;
		if (st.values && st.values.lobbyfence) {
			kept = {};
			uci.sections('lobbyfence').forEach(function(s) { kept[s['.name']] = Object.assign({}, uci.get('lobbyfence', s['.name'])); });
		}
		return unload.apply(uci, arguments);
	};
	uci.load = function() {
		var asked = load.apply(uci, arguments);   /* (first: LuCI only asks for what it does not have) */
		if (kept && !st.values.lobbyfence)
			st.values.lobbyfence = kept;          /* the answer takes their place */
		kept = null;
		return asked;
	};
}

return view.extend({
	load: function() {
		keepWhileReading();
		return Promise.all([
			uci.load('lobbyfence'),
			L.resolveDefault(fs.exec('/usr/sbin/lobbyfence', [ 'devices' ]), null),
			i18nReady()
		]);
	},

	render: function(data) {
		var devices = [];
		luciTabs();
		setTimeout(luciTabs, 1500);
		try { devices = JSON.parse((data && data[1] && data[1].code === 0 && data[1].stdout) || '[]'); } catch (e) {}
		var m, s, o;

		m = new form.Map('lobbyfence', _('LobbyFence - Zones'),
			_('A zone ties a game (its ports) on one or more of your devices to the regions its servers may be in. Draw the allowed regions on the <em>Map</em> page.'));

		/* ---------------------------------------------------- general */
		s = m.section(form.NamedSection, 'globals', 'globals', _('General settings'));
		s.addremove = false;

		o = s.option(form.Flag, 'enabled', _('Enable LobbyFence'));
		o.rmempty = false;

		o = s.option(form.Value, 'interval', _('Learning interval'),
			_('Seconds between passes that collect newly seen servers, locate them and update the filter.'));
		o.datatype = 'and(uinteger,range(15,3600))';
		o.placeholder = '20';

		o = s.option(form.Flag, 'log_blocked', _('Log blocked connections'),
			_('Writes a rate-limited line to the system log for every dropped connection attempt.'));

		o = s.option(form.Value, 'geo_url', _('Geolocation service'),
			_('Batch endpoint compatible with ip-api.com. The free ip-api.com service is HTTP only and for non-commercial use.'));
		o.placeholder = 'http://ip-api.com/batch';
		o.modalonly = true;

		o = s.option(form.Value, 'max_batches', _('Lookups per pass'),
			_('Each lookup locates up to 100 addresses. Requests are additionally limited to 14 per minute.'));
		o.datatype = 'and(uinteger,range(1,14))';
		o.placeholder = '4';

		o = s.option(form.Value, 'data_dir', _('Data directory'),
			_('Learned servers and locations are stored here so they survive a reboot.'));
		o.placeholder = '/etc/lobbyfence';

		/* ------------------------------------------------------- zones */
		s = m.section(form.GridSection, 'zone', _('Zones'));
		s.addremove = true;
		s.anonymous = false;
		s.sortable = true;
		s.nodescriptions = true;
		s.addbtntitle = _('Add zone…');
		/* a zone goes by its name. The section's own name (its id: "fortnite") is made
		   once, from what the zone was called when it was made, and stays the same when
		   its game or its name changes - the router's files and firewall sets go by it */
		s.sectiontitle = function(section_id) {
			var label = uci.get('lobbyfence', section_id, 'label'), I = globalThis.LFI18N;
			/* one named after its game on an English page: the game's name in the page's language */
			if (label && I && typeof I.zoneName === 'function')
				label = I.zoneName(label, uci.get('lobbyfence', section_id, 'game'));
			return label || section_id;
		};
		/* the box next to "Add zone…" takes that id (letters, digits, _), not the name -
		   the name is set in the dialog that opens (the Map page's New zone… asks for both) */
		s.renderSectionAdd = function() {
			var el = form.GridSection.prototype.renderSectionAdd.apply(this, arguments),
			    input = el && el.querySelector ? el.querySelector('.cbi-section-create-name') : null;
			if (input) {
				input.placeholder = _('Short id: a-z, 0-9, _');
				input.title = _('The zone\'s id on the router (letters, digits and _). Its name is set in the dialog that opens next.');
			}
			return el;
		};

		o = s.option(form.Flag, 'enabled', _('Enabled'));
		o.editable = true;
		o.rmempty = false;

		o = s.option(form.Value, 'label', _('Name'));
		o.placeholder = _('e.g. My shooter');
		o.modalonly = true;   /* (the table shows it as the zone's name) */

		o = s.option(form.ListValue, 'mode', _('Mode'),
			_('<strong>Enforce</strong> drops connections to servers located outside the region (the default). <strong>Monitor</strong> only learns servers and counts what would be blocked.'));
		o.value('enforce', _('Enforce'));
		o.value('monitor', _('Monitor'));
		o.default = 'enforce';
		choiceText(o);

		o = s.option(form.Flag, 'strict', _('Strict'),
			_('Also drop servers that have not been located yet (the default). A new server is usually located within a minute; allow it on the map if you need it sooner.'));
		o.default = '1';
		o.editable = true;

		o = s.option(form.DynamicList, 'device', _('Devices'),
			_('MAC address (recommended - covers all of the device\'s IPv4 and IPv6 addresses, best for phones) or an IPv4/IPv6 address or subnet.') + ' ' +
			_('A PC and a console in one zone: say which is which on the Map page (Devices…) - some games use other ports on each, and each device is then filtered on its own type\'s ports.'));
		o.datatype = 'or(macaddr,ipaddr)';
		o.rmempty = false;
		/* suggestions: devices on the network, shown with their name and addresses */
		devices.forEach(function(d) {
			var ips = (d.ipv4 || []).concat(d.ipv6 || []);
			o.value(d.mac, (d.name || _('Unnamed device')) + (ips.length ? ' - ' + ips.join(', ') : '') + ' (' + String(d.mac).toUpperCase() + ')');
		});

		o = s.option(form.ListValue, 'proto', _('Protocol'));
		o.value('udp', 'UDP');
		o.value('tcp', 'TCP');
		o.value('both', _('UDP and TCP'));
		o.default = 'udp';
		choiceText(o);

		/* the table: all of a zone's ports in one column - a game's are mostly the
		   servers' (a column of the "either side" ones alone said "none" for those) */
		o = s.option(form.DummyValue, '_ports', _('Ports'));
		o.modalonly = false;
		o.textvalue = function(section_id) {
			var parts = [];
			function add(opt, words) {
				var l = L.toArray(uci.get('lobbyfence', section_id, opt));
				if (l.length)
					parts.push(words.format(l.slice(0, 3).join(', ') + (l.length > 3 ? ' ' + nfmt(_('+%d more'), l.length - 3) : '')));
			}
			add('remote_port', _('server %s'));
			add('local_port', _('device %s'));
			add('port', _('either side %s'));
			add('tcp_port', _('server over TCP too %s'));
			return parts.length ? E('span', {}, [ parts.join('; ') ]) : E('em', {}, [ _('none - all of its traffic') ]);
		};

		o = s.option(form.DynamicList, 'port', _('Game ports (either side)'),
			_('Matches when the game server or your device uses one of these ports (e.g. 3074 for Call of Duty on consoles).'));
		o.datatype = 'portrange';
		o.modalonly = true;

		o = s.option(form.DynamicList, 'remote_port', _('Server ports'),
			_('Ports the game servers use (e.g. 7000-8000). Set some ports - without any, ALL traffic of the device is filtered.'));
		o.datatype = 'portrange';
		o.modalonly = true;

		o = s.option(form.DynamicList, 'local_port', _('Device ports'),
			_('Ports the game uses on your device.'));
		o.datatype = 'portrange';
		o.modalonly = true;

		o = s.option(form.DynamicList, 'tcp_port', _('Server ports over TCP too'),
			_('For a zone that filters UDP: server ports to filter over TCP as well. Some games go on over TCP when their server is blocked over UDP (Marvel Rivals: 7700-7799).'));
		o.datatype = 'portrange';
		o.modalonly = true;

		o = s.option(form.Flag, 'block_relays', _('Block relays'),
			_('Some games reach a blocked server through a relay, on another high port each time. This closes that way: the zone also checks every server on UDP ports from 10000 on by its location - also those of voice chats on its devices -, and always blocks relays that answer from all over the world. For Marvel Rivals this is on from the start.'));
		o.default = '0';
		o.modalonly = true;

		o = s.option(form.DynamicList, 'country', _('Allowed countries'),
			_('Servers located in these countries are allowed in addition to the circles.'));
		o.validate = validateCountry;
		o.modalonly = true;

		o = s.option(form.DynamicList, 'circle', _('Allowed circles'),
			_('latitude,longitude,radius_km - easier to edit on the Map page.'));
		o.validate = validateCircle;
		o.modalonly = true;

		o = s.option(form.DynamicList, 'polygon', _('Allowed polygons'),
			_('Corners as lat,lon;lat,lon;lat,lon... (at least 3) - draw them on the Map page instead.'));
		o.validate = validatePolygon;
		o.modalonly = true;

		o = s.option(form.DynamicList, 'allow_ip', _('Always allow'),
			_('Addresses or subnets that are never blocked, e.g. login, matchmaking or relay servers.'));
		o.datatype = 'ipaddr';
		o.modalonly = true;

		o = s.option(form.DynamicList, 'block_ip', _('Always block'));
		o.datatype = 'ipaddr';
		o.modalonly = true;

		o = s.option(form.Value, 'burst_servers', _('Open for server tests'),
			_('When this zone sees more than this many servers at once (a game testing data centres while you log in), it lets all of them through for a short while. Your region applies again as soon as it is over.') + ' ' +
			_('It varies by game: Apex Legends needs 2 or more, Call of Duty should stay at 0 (off). For other games start at 0 and raise it only if logging in or finding matches fails while filtering. 0 turns it off.'));
		o.datatype = 'and(uinteger,range(0,10000))';
		o.placeholder = '0';
		o.modalonly = true;

		o = s.option(form.Value, 'burst_open', _('Open for (seconds)'),
			_('How long the zone stays open after the last time it saw that many servers at once.'));
		o.datatype = 'and(uinteger,range(1,3600))';
		o.placeholder = '20';
		o.modalonly = true;

		o = s.option(form.Flag, 'lag', _('Lag simulator'),
			_('Makes this device\'s game connection worse on purpose (extra ping, jitter, packet loss) to test how a game plays on a bad connection. It only adds lag - it can never lower your ping. Needs the packages tc-full, kmod-netem, kmod-ifb and kmod-sched-core (plus kmod-sched-ctinfo for upload lag).'));
		o.modalonly = true;

		o = s.option(form.ListValue, 'lag_direction', _('Lag direction'),
			_('Both ways splits the extra ping half and half. Download only: the game\'s packets reach you late. Upload only: your packets reach the server late (needs kmod-sched-ctinfo).'));
		o.value('both', _('Both ways'));
		o.value('down', _('Download only'));
		o.value('up', _('Upload only'));
		o.default = 'both'; o.depends('lag', '1'); o.modalonly = true;

		o = s.option(form.Value, 'lag_delay', _('Extra ping (ms)'));
		o.datatype = 'and(uinteger,range(0,5000))'; o.placeholder = '0'; o.depends('lag', '1'); o.modalonly = true;

		o = s.option(form.Value, 'lag_jitter', _('Jitter (ms)'), _('How much the extra ping jumps up and down.'));
		o.datatype = 'and(uinteger,range(0,2000))'; o.placeholder = '0'; o.depends('lag', '1'); o.modalonly = true;

		o = s.option(form.Value, 'lag_loss', _('Packet loss (%)'), _('Share of the game\'s packets that are thrown away, e.g. 1 or 0.5.'));
		o.datatype = 'and(ufloat,max(100))'; o.placeholder = '0'; o.depends('lag', '1'); o.modalonly = true;

		o = s.option(form.Value, 'expire_days', _('Forget servers after (days)'),
			_('Servers not seen for this long are removed from the learned list. 0 keeps them forever.'));
		o.datatype = 'uinteger';
		o.placeholder = '30';
		o.modalonly = true;

		return m.render().then(function(node) {
			/* Save every change right away (like the "Save" button) so nothing is lost
			 * when switching tabs; changes take effect on "Save & Apply". */
			var timer = null;
			node.addEventListener('widget-change', function() {
				window.clearTimeout(timer);
				timer = window.setTimeout(function() {
					m.parse().then(function() {
						return uci.save();
					}).then(function() {
						if (ui.changes && typeof ui.changes.init === 'function')
							ui.changes.init();
					}).catch(function() { /* invalid input: keep it until it is fixed */ });
				}, 800);
			});
			return node;
		});
	}
});
